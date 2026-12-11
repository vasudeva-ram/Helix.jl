# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# measure_container.jl — what the hosted server costs:
# memory, warm-up and solve times of the ten tutorial models, solved through
# the HTTP API of the Docker image, under a given CPU and memory limit.
#
# Usage, from the repo root, after `docker build -t helix:b2 .`:
#   julia --project=. web/backend/measure_container.jl [cpus] [memory] [passes] [image] [env] [only]
#   (defaults: 8, 7g, 2, helix:b2, "", all ten)
#   env:  extra container settings, "K=V,K=V" (e.g. MALLOC_ARENA_MAX=2)
#   only: solve just the tutorials whose path contains this text
#
# Prints one line per measurement and writes a JSON record to
# measurements-<cpus>cpu-<memory>.json in the working directory.
# Memory is the container's cgroup (memory.current sampled every second, and
# memory.peak): what a host bills and what its limit is enforced against.
# Pass 1 solves each model for the first time in the server process; pass 2
# solves it again (what a later visitor sees).

using HTTP, JSON3, Dates

const ROOT  = normpath(joinpath(@__DIR__, "..", ".."))
const CPUS  = length(ARGS) >= 1 ? ARGS[1] : "8"
const MEM   = length(ARGS) >= 2 ? ARGS[2] : "7g"
const PASSES = length(ARGS) >= 3 ? parse(Int, ARGS[3]) : 2
const IMAGE = length(ARGS) >= 4 ? ARGS[4] : "helix:b2"
const EXTRA_ENV = length(ARGS) >= 5 && !isempty(ARGS[5]) ? split(ARGS[5], ",") : String[]
const ONLY  = length(ARGS) >= 6 ? ARGS[6] : ""
const NAME  = "helix-measure"
const PORT  = 2158
const BASE  = "http://127.0.0.1:$PORT"
const DOCKER = Sys.which("docker") === nothing ? "/usr/local/bin/docker" : Sys.which("docker")

# Site order (the tutorials index).
const TUTORIALS = [
    "rbc/RBC-Tutorial.yaml", "krusell_smith/KrusellSmith-Tutorial.yaml",
    "nk/NK-Tutorial.yaml", "one-asset-hank/OneAssetHANK-Tutorial.yaml",
    "two-beta/TwoBeta-Tutorial.yaml", "tank/TANK-Tutorial.yaml",
    "olg/OLG-Tutorial.yaml", "labor-search-hank/LaborSearch-Tutorial.yaml",
    "nk2/NK2-Tutorial.yaml", "two-asset-hank/TwoAssetHANK-Tutorial.yaml",
]

gib(b) = round(b / 2^30, digits = 2)
stamp() = Dates.format(now(), "HH:MM:SS")
say(x...) = (println(stamp(), "  ", x...); flush(stdout))

cgroup(file) = try
    parse(Int, strip(read(`$DOCKER exec $NAME cat /sys/fs/cgroup/$file`, String)))
catch
    -1
end

# Memory sampler: memory.current every second into `samples` while `on[]`.
function sampler(samples::Vector{Int}, on::Base.RefValue{Bool})
    @async while on[]
        m = cgroup("memory.current")
        m > 0 && push!(samples, m)
        sleep(1)
    end
end

container_running() = strip(read(ignorestatus(`$DOCKER inspect -f '{{.State.Running}}' $NAME`), String)) == "true"
container_death() = strip(read(ignorestatus(`$DOCKER inspect -f 'OOMKilled={{.State.OOMKilled}} exit={{.State.ExitCode}}' $NAME`), String))

health() = try
    JSON3.read(HTTP.get("$BASE/api/health"; readtimeout = 5, retry = false,
                        status_exception = false).body)
catch
    nothing
end

"The job's buffered events, replayed from the start (the job is finished)."
function job_events(id)
    body = String(HTTP.get("$BASE/api/jobs/$id/events?from=0"; readtimeout = 60).body)
    evs = Dict{String, Any}[]
    for block in split(body, "\n\n")
        t = match(r"event: (\w+)", block); d = match(r"data: (.*)", block)
        (t === nothing || d === nothing) && continue
        push!(evs, Dict("type" => t[1], "data" => JSON3.read(d[1])))
    end
    return evs
end

function solve(file, session)
    yaml = read(joinpath(ROOT, "tutorials", file), String)
    samples = Int[]; on = Ref(true); task = sampler(samples, on)
    t0 = time()
    r = HTTP.post("$BASE/api/solve", ["Content-Type" => "application/json"],
                  JSON3.write(Dict("yaml" => yaml, "session_id" => session));
                  status_exception = false)
    if r.status != 202
        on[] = false; wait(task)
        return Dict("model" => file, "status" => "refused", "http" => r.status,
                    "body" => String(r.body))
    end
    id = JSON3.read(r.body).job_id
    snap = nothing
    while true
        snap = try
            JSON3.read(HTTP.get("$BASE/api/jobs/$id"; retry = false).body)
        catch
            nothing
        end
        if snap === nothing && !container_running()
            # The server died mid-solve: record how, and what memory it reached.
            on[] = false; wait(task)
            return Dict{String, Any}("model" => file, "status" => "server died",
                "wall_s" => round(time() - t0, digits = 1), "died" => container_death(),
                "mem_peak_sampled" => maximum(samples; init = -1), "mem_after" => -1)
        end
        snap !== nothing && snap.status in ("done", "failed", "cancelled") && break
        sleep(1)
    end
    wall = time() - t0
    on[] = false; wait(task)
    res = filter(e -> e["type"] == "results", job_events(id))
    out = Dict{String, Any}(
        "model" => file, "status" => snap.status, "wall_s" => round(wall, digits = 1),
        "stages" => [(s.title, s.seconds) for s in snap.stages],
        "mem_peak_sampled" => isempty(samples) ? -1 : maximum(samples),
        "mem_after" => cgroup("memory.current"),
        "error" => snap.error,
    )
    if !isempty(res)
        d = res[end]["data"]
        out["converged"] = get(d, :converged, nothing)
        out["final_residual"] = get(d, :final_residual, nothing)
        out["method"] = get(d, :method, nothing)
    end
    return out
end

record = Dict{String, Any}("cpus" => CPUS, "memory" => MEM, "image" => IMAGE,
                           "env" => EXTRA_ENV, "only" => ONLY,
                           "date" => string(now()), "runs" => Any[])

run(ignorestatus(`$DOCKER rm -f $NAME`), devnull, devnull, devnull)
img = JSON3.read(read(`$DOCKER image inspect $IMAGE`, String))[1]
record["image_bytes"] = img.Size
say("image $IMAGE: $(gib(img.Size)) GiB; starting with --cpus=$CPUS --memory=$MEM")

# Time-limit off for measuring; everything else at its hosted default.
t_start = time()
envargs = reduce(vcat, (["-e", String(kv)] for kv in EXTRA_ENV); init = String[])
run(`$DOCKER run -d --name $NAME --cpus=$CPUS --memory=$MEM --memory-swap=$MEM
     -e HELIX_THREADS=$CPUS -e HELIX_JOB_TIME_LIMIT=0 $envargs -p $PORT:2048 $IMAGE`, devnull, devnull, devnull)
try
    boot_samples = Int[]; on = Ref(true); task = sampler(boot_samples, on)
    h = nothing
    while (h = health()) === nothing
        time() - t_start > 1200 && error("server did not answer in 20 minutes")
        sleep(1)
    end
    record["server_up_s"] = round(time() - t_start, digits = 1)
    say("server answers after $(record["server_up_s"]) s (mode $(h.mode))")
    while (h = health()) !== nothing && h.solver == "warming"
        time() - t_start > 2400 && error("solver did not warm up in 40 minutes")
        sleep(2)
    end
    on[] = false; wait(task)
    record["solver_ready_s"] = round(time() - t_start, digits = 1)
    record["solver_state"] = h === nothing ? "unknown" : h.solver
    record["warmup_s"] = h === nothing ? nothing : h.warmup_seconds
    record["mem_boot_peak_sampled"] = maximum(boot_samples; init = -1)
    sleep(5)
    record["mem_idle_after_warmup"] = cgroup("memory.current")
    say("solver $(record["solver_state"]) after $(record["solver_ready_s"]) s; ",
        "idle memory $(gib(record["mem_idle_after_warmup"])) GiB, ",
        "boot peak $(gib(record["mem_boot_peak_sampled"])) GiB")

    for pass in 1:PASSES, file in filter(f -> occursin(ONLY, f), TUTORIALS)
        r = solve(file, "m$(pass)_" * replace(splitext(basename(file))[1], r"[^A-Za-z0-9]" => ""))
        r["pass"] = pass
        push!(record["runs"], r)
        if r["status"] == "server died"
            say("pass $pass  $(rpad(file, 46)) SERVER DIED ($(r["died"])) after $(r["wall_s"]) s; ",
                "last sampled memory $(gib(r["mem_peak_sampled"])) GiB")
            record["died"] = r["died"]
            break
        end
        say("pass $pass  $(rpad(file, 46)) $(rpad(r["status"], 8)) ",
            haskey(r, "wall_s") ? "$(lpad(r["wall_s"], 7)) s  peak $(gib(r["mem_peak_sampled"])) GiB  after $(gib(r["mem_after"])) GiB" : string(get(r, "http", "")),
            get(r, "converged", true) == false ? "  NOT CONVERGED" : "")
    end
    get(record, "died", nothing) === nothing || error("the server died: $(record["died"])")
    record["mem_peak_cgroup"] = cgroup("memory.peak")
    record["oom_kills"] = try
        m = match(r"oom_kill (\d+)", read(`$DOCKER exec $NAME cat /sys/fs/cgroup/memory.events`, String))
        m === nothing ? -1 : parse(Int, m[1])
    catch
        -1
    end
    say("cgroup memory.peak over the whole run: $(gib(record["mem_peak_cgroup"])) GiB; oom kills: $(record["oom_kills"])")
finally
    record["container_log_tail"] = try
        io = IOBuffer()
        run(pipeline(`$DOCKER logs --tail 80 $NAME`; stdout = io, stderr = io))
        String(take!(io))
    catch
        ""
    end
    run(ignorestatus(`$DOCKER rm -f $NAME`), devnull, devnull, devnull)
    tag = join(filter(!isempty, [isempty(EXTRA_ENV) ? "" : replace(join(EXTRA_ENV, "_"), r"[^A-Za-z0-9_=.-]" => ""),
                                 isempty(ONLY) ? "" : replace(ONLY, r"[^A-Za-z0-9]" => "")]), "-")
    out = "measurements-$(CPUS)cpu-$(MEM)$(isempty(tag) ? "" : "-" * tag).json"
    open(io -> JSON3.pretty(io, record), out, "w")
    say("wrote $out")
end
