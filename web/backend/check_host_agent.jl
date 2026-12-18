# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# check_host_agent.jl — the host agent and its workers, end to end, on this
# machine. Takes several minutes: each worker
# loads Helix and warms up.
#
# Usage, from the repo root:
#   julia --project=. web/backend/check_host_agent.jl
#
# Starts an agent on a spare port with one spare worker and checks that: the
# spare warms up; a session gets it, and the agent starts a new spare; RBC
# solves through the agent, its progress stream included, resumed part-way
# with Last-Event-ID; the results download; a second session gets its own
# worker; a released session's requests answer 410 with the reason; a worker
# above its memory limit is ended; an idle session's worker is ended; a solve
# that does not fit in the host's memory is refused, one that fits only without
# the idle spare ends it, and a solve is held until its job ends (no new worker
# starts meanwhile). The drain, with the agent
# started as the host image starts it, by agent.sh, and stopped with SIGTERM:
# no new session, the spare ended, a running solve finishes and the agent exits
# once its worker is released; and a solve still running at the drain's end is
# ended with the reason "restart", and the agent exits after it has said so.
# A solve past its time limit that does not stop has its worker ended, and a
# release carries the front's reason. Last, that no worker outlives its agent.

using HTTP, JSON3, Test

const ROOT   = normpath(joinpath(@__DIR__, "..", ".."))
const JULIA  = joinpath(Sys.BINDIR, Base.julia_exename())
const PORT   = 2161
const BASE   = "http://127.0.0.1:$PORT"
const SECRET = "check-secret"
const RBC    = read(joinpath(ROOT, "tutorials", "rbc", "RBC-Tutorial.yaml"), String)
const KS     = read(joinpath(ROOT, "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml"), String)
const TA     = read(joinpath(ROOT, "tutorials", "two-asset-hank", "TwoAssetHANK-Tutorial.yaml"), String)
const HDR    = ["X-Helix-Secret" => SECRET]

say(x...) = (println("[check] ", x...); flush(stdout))

# Each agent's workers get ports of their own, so that a worker still
# shutting down from the previous agent cannot answer for a new one.
const NEXT_WORKER_PORT = Ref(23400)

function start_agent(; script = false, env...)
    log = tempname() * "_agent.log"
    # script: as the host image starts it (agent.sh, which drains on SIGTERM).
    cmd = script ? Cmd(`sh $(joinpath(@__DIR__, "agent.sh")) --startup-file=no`; dir = ROOT) :
                   `$JULIA --startup-file=no --project=$ROOT $(joinpath(@__DIR__, "host_agent.jl"))`
    cmd = addenv(cmd,
                 "HELIX_PORT" => string(PORT), "HELIX_HOST_SECRET" => SECRET,
                 "HELIX_FIRST_WORKER_PORT" => string(NEXT_WORKER_PORT[]),
                 [string(k) => string(v) for (k, v) in env]...)
    NEXT_WORKER_PORT[] += 100
    io = open(log, "w")
    p = run(pipeline(cmd; stdout = io, stderr = io); wait = false)
    close(io)
    for _ in 1:120
        try
            HTTP.get("$BASE/host/status", HDR; retry = false, connect_timeout = 1)
            return p, log
        catch
            sleep(1)
        end
    end
    error("the agent did not start; log: $log")
end

status() = JSON3.read(HTTP.get("$BASE/host/status", HDR; retry = false).body)
post(path, body) = HTTP.post("$BASE$path", vcat(HDR, ["Content-Type" => "application/json"]),
                             JSON3.write(body); retry = false, status_exception = false)

function wait_until(f, what; timeout = 900)
    t0 = time()
    while time() - t0 < timeout
        f() && return round(Int, time() - t0)
        sleep(2)
    end
    error("timed out waiting for: $what")
end

"The job's SSE events from `after` on, until `done` (or `stop_after` events)."
function read_events(session, job_id; after = 0, stop_after = typemax(Int))
    evs = Dict{String, Any}[]
    hdr = vcat(HDR, after > 0 ? ["Last-Event-ID" => string(after)] : Pair{String, String}[])
    HTTP.open("GET", "$BASE/host/s/$session/api/jobs/$job_id/events", hdr; retry = false) do io
        startread(io)
        buf = ""
        while !eof(io)
            buf *= String(readavailable(io))
            while (i = findfirst("\n\n", buf)) !== nothing
                block = buf[1:first(i) - 1]; buf = buf[last(i) + 1:end]
                d = Dict{String, Any}()
                for line in split(block, '\n')
                    startswith(line, "id: ")    && (d["seq"]  = parse(Int, line[5:end]))
                    startswith(line, "event: ") && (d["type"] = String(line[8:end]))
                end
                haskey(d, "type") || continue
                push!(evs, d)
                (d["type"] == "done" || length(evs) >= stop_after) && return
            end
        end
    end
    return evs
end

agent, log = start_agent(HELIX_SPARES = 1, HELIX_MAX_WORKERS = 3, HELIX_WORKER_IDLE = 3600)
say("agent started; log $log")
try
    @testset "host agent" begin
        t = wait_until(() -> status()[:spares] == 1, "a warm spare")
        say("spare warm after $t s")

        r = post("/host/assign", Dict("session_id" => "s1"))
        @test r.status == 200
        @test JSON3.read(r.body)[:state] == "ready"
        wait_until(() -> count(w -> w[:session] === nothing, status()[:workers]) == 1,
                   "a new spare"; timeout = 30)
        @test length(status()[:workers]) == 2

        r = HTTP.post("$BASE/host/s/s1/api/solve", vcat(HDR, ["Content-Type" => "application/json"]),
                      JSON3.write(Dict("yaml" => RBC, "session_id" => "s1")); retry = false)
        @test r.status == 202
        job = JSON3.read(r.body)[:job_id]
        first_part = read_events("s1", job; stop_after = 3)
        @test length(first_part) == 3
        rest = read_events("s1", job; after = first_part[end]["seq"])
        @test rest[1]["seq"] == first_part[end]["seq"] + 1        # resumed, nothing lost
        @test rest[end]["type"] == "done"
        @test any(e -> e["type"] == "results", rest)
        say("RBC solved through the agent; $(length(first_part) + length(rest)) events")

        r = HTTP.get("$BASE/host/s/s1/api/download/results?id=s1&format=json", HDR; retry = false)
        @test r.status == 200
        @test haskey(JSON3.read(r.body), :sequences)

        r = post("/host/assign", Dict("session_id" => "s2"))
        @test r.status == 200
        ws = status()[:workers]
        @test length(unique(w[:n] for w in ws if w[:session] !== nothing)) == 2

        @test JSON3.read(post("/host/release", Dict("session_id" => "s1")).body)[:released]
        r = HTTP.get("$BASE/host/s/s1/api/worker", HDR; retry = false, status_exception = false)
        @test r.status == 410
        @test JSON3.read(r.body)[:reason] == "released"
    end
finally
    kill(agent); wait(agent)
end

# Admission by memory, on a host given 8 GB
# with one spare: a solve whose expected peak does not fit even without the
# spare is refused before it reaches the worker, and the spare stays; one that
# fits only without the spare ends it and is held until its job ends; while it
# is held, no new worker is started for lack of room.
agent, log = start_agent(HELIX_SPARES = 1, HELIX_MAX_WORKERS = 3, HELIX_WORKER_IDLE = 3600,
                         HELIX_HOST_MEMORY_GB = 8)
try
    @testset "admission by memory" begin
        wait_until(() -> status()[:spares] == 1, "a warm spare"; timeout = 600)
        @test post("/host/assign", Dict("session_id" => "a1")).status == 200
        wait_until(() -> length(status()[:workers]) == 2 && status()[:spares] == 1, "a new spare"; timeout = 600)
        solve(need_mb) = HTTP.post("$BASE/host/s/a1/api/solve",
                                   vcat(HDR, ["Content-Type" => "application/json", "X-Helix-Need-MB" => string(need_mb)]),
                                   JSON3.write(Dict("yaml" => RBC, "session_id" => "a1")); retry = false, status_exception = false)
        mine(st)  = only(filter(w -> w[:session] == "a1", st[:workers]))
        spare(st) = only(filter(w -> w[:session] === nothing, st[:workers]))
        st = status()
        mem, room, smem = mine(st)[:memory_bytes], st[:room_bytes], spare(st)[:memory_bytes]
        say("a1's worker $(round(mem / 2^30, digits = 2)) GB, the spare $(round(smem / 2^30, digits = 2)) GB, ",
            "room $(round(room / 2^30, digits = 2)) GB")

        r = solve(64_000)
        @test r.status == 503
        @test JSON3.read(r.body)[:error] == "host_full"
        @test mine(status())[:reserved_bytes] == 0
        @test length(status()[:workers]) == 2              # the spare kept: it would not have helped

        # The room and the spare's memory, less 1 GB: fits only without the spare.
        need = (mem + room + smem - 2^30) ÷ 2^20
        r = solve(need)
        @test r.status == 202
        job = JSON3.read(r.body)[:job_id]
        @test length(status()[:workers]) == 1              # the spare ended to make room
        @test mine(status())[:reserved_bytes] == need * 2^20
        @test post("/host/assign", Dict("session_id" => "a2")).status == 503
        @test length(status()[:workers]) == 1

        @test read_events("a1", job)[end]["type"] == "done"
        t = wait_until(() -> mine(status())[:reserved_bytes] == 0, "the hold released"; timeout = 60)
        say("the hold was released $t s after the job ended")
        # The room is back. A new spare may have started meanwhile, and one
        # still starting counts for HELIX_WORKER_START_MB (2.5 GB): count it
        # back in (found 2026-12-07: 0.75 GB of room, with a spare
        # starting).
        st = status()
        spares = sum((w[:state] == "starting" ? max(w[:memory_bytes], 2500 * 2^20) : w[:memory_bytes])
                     for w in st[:workers] if w[:session] === nothing; init = 0)
        say("room $(round(st[:room_bytes] / 2^30, digits = 2)) GB, spares $(round(spares / 2^30, digits = 2)) GB")
        @test st[:room_bytes] + spares > 2^30
    end
finally
    kill(agent); wait(agent)
end

# The memory limit and the idle end, with settings that make them fire at once.
agent, log = start_agent(HELIX_SPARES = 0, HELIX_MAX_WORKERS = 2,
                         HELIX_WORKER_MEMORY_LIMIT = 0.2, HELIX_WORKER_IDLE = 3600)
try
    @testset "memory limit" begin
        @test post("/host/assign", Dict("session_id" => "m1")).status == 200
        wait_until(() -> isempty(status()[:workers]), "the worker ended for memory"; timeout = 120)
        r = HTTP.get("$BASE/host/s/m1/api/worker", HDR; retry = false, status_exception = false)
        @test r.status == 410
        @test startswith(JSON3.read(r.body)[:reason], "memory")
    end
finally
    kill(agent); wait(agent)
end

agent, log = start_agent(HELIX_SPARES = 0, HELIX_MAX_WORKERS = 2, HELIX_WORKER_IDLE = 20)
try
    @testset "idle end" begin
        @test post("/host/assign", Dict("session_id" => "i1")).status == 200
        wait_until(() -> isempty(status()[:workers]), "the idle worker ended"; timeout = 600)
        r = HTTP.get("$BASE/host/s/i1/api/worker", HDR; retry = false, status_exception = false)
        @test startswith(JSON3.read(r.body)[:reason], "idle")
    end
    @testset "secret" begin
        r = HTTP.get("$BASE/host/status"; retry = false, status_exception = false)
        @test r.status == 403
    end
finally
    kill(agent); wait(agent)
end

# The drain, as on Railway: the agent started by agent.sh, then SIGTERM.
solve_on(session, yaml) = HTTP.post("$BASE/host/s/$session/api/solve", vcat(HDR, ["Content-Type" => "application/json"]),
                                    JSON3.write(Dict("yaml" => yaml, "session_id" => session));
                                    retry = false, status_exception = false)
health() = JSON3.read(HTTP.get("$BASE/host/health"; retry = false).body)

agent, log = start_agent(; script = true, HELIX_SPARES = 1, HELIX_MAX_WORKERS = 3, HELIX_WORKER_IDLE = 3600,
                         HELIX_DRAIN_SECONDS = 900)
try
    @testset "drain: a running solve finishes, then the agent exits" begin
        wait_until(() -> status()[:spares] == 1, "a warm spare"; timeout = 600)
        @test post("/host/assign", Dict("session_id" => "d1")).status == 200
        wait_until(() -> status()[:spares] == 1, "a new spare"; timeout = 600)
        r = solve_on("d1", KS)
        @test r.status == 202
        job = JSON3.read(r.body)[:job_id]
        sleep(2)
        kill(agent)                                       # SIGTERM to agent.sh
        t = wait_until(() -> health()[:draining], "the drain"; timeout = 30)
        say("draining $t s after SIGTERM")
        @test status()[:draining]
        r = post("/host/assign", Dict("session_id" => "d2"))
        @test r.status == 503
        @test JSON3.read(r.body)[:state] == "draining"
        wait_until(() -> all(w -> w[:session] !== nothing, status()[:workers]), "the spare ended"; timeout = 30)
        @test length(status()[:workers]) == 1
        @test process_running(agent)
        evs = read_events("d1", job)
        @test evs[end]["type"] == "done"
        @test any(e -> e["type"] == "results", evs)
        say("the running solve finished during the drain")
        r = HTTP.get("$BASE/host/s/d1/api/download/results?id=d1&format=json", HDR; retry = false)
        @test r.status == 200                             # the front's copy
        @test JSON3.read(post("/host/release", Dict("session_id" => "d1")).body)[:released]
        t = wait_until(() -> !process_running(agent), "the agent's exit"; timeout = 60)
        say("the agent exited $t s after the release")
        @test agent.exitcode == 0
    end
finally
    process_running(agent) && (kill(agent); kill(agent))
    wait(agent)
end

agent, log = start_agent(; script = true, HELIX_SPARES = 0, HELIX_MAX_WORKERS = 2, HELIX_WORKER_IDLE = 3600,
                         HELIX_DRAIN_SECONDS = 5)
try
    @testset "drain: a solve still running at its end is ended as a restart" begin
        @test post("/host/assign", Dict("session_id" => "d3")).status == 200
        wait_until(() -> any(w -> w[:state] == "ready", status()[:workers]), "the worker ready"; timeout = 600)
        r = solve_on("d3", KS)
        @test r.status == 202
        sleep(2)
        kill(agent)
        wait_until(() -> isempty(status()[:workers]), "the solve ended at the drain's end"; timeout = 60)
        r = HTTP.get("$BASE/host/s/d3/api/worker", HDR; retry = false, status_exception = false)
        @test r.status == 410
        @test startswith(JSON3.read(r.body)[:reason], "restart")
        @test process_running(agent)                      # it lingers so the front can learn why
        t = wait_until(() -> !process_running(agent), "the agent's exit"; timeout = 90)
        say("the agent exited $t s after ending the solve")
        @test agent.exitcode == 0
    end
finally
    process_running(agent) && (kill(agent); kill(agent))
    wait(agent)
end

# The time limit always holds (2026-12-08): a solve that does not stop at the
# limit, here a two-asset solve whose first compile runs long past a limit of
# one second with no grace, has its worker ended by the agent, with the reason
# the front shows as HX-SITE-TIME-LIMIT. And a release carries the front's reason.
# The model is the tutorial with one more parameter, used by no equation: a
# custom model, which compiles in every image. The tutorial itself has nothing
# to compile in the host image, stops by itself at the limit, and its worker
# is rightly never ended (found on Railway, 2026-12-17).
const TA_CUSTOM = let anchor = "calibration:\n  parameters:\n"
    occursin(anchor, TA) || error("check_host_agent: the two-asset tutorial changed: no `$anchor`")
    replace(TA, anchor => anchor * "    - param: \"unused_check\"\n      description: \"A parameter no equation uses\"\n      value: 1.0\n"; count = 1)
end
agent, log = start_agent(HELIX_SPARES = 0, HELIX_MAX_WORKERS = 2, HELIX_WORKER_IDLE = 3600,
                         HELIX_JOB_TIME_LIMIT = 1, HELIX_FORCE_END_GRACE = 0)
try
    @testset "time limit: a solve that does not stop has its worker ended" begin
        @test post("/host/assign", Dict("session_id" => "t1")).status == 200
        wait_until(() -> any(w -> w[:state] == "ready", status()[:workers]), "the worker ready"; timeout = 600)
        r = solve_on("t1", TA_CUSTOM)
        @test r.status == 202
        t = wait_until(() -> isempty(status()[:workers]), "the worker ended past the limit"; timeout = 120)
        say("the worker was ended $t s after the solve began")
        r = HTTP.get("$BASE/host/s/t1/api/worker", HDR; retry = false, status_exception = false)
        @test r.status == 410
        @test JSON3.read(r.body)[:reason] == "time limit: 1 seconds"
    end
    @testset "a release carries the front's reason" begin
        @test post("/host/assign", Dict("session_id" => "t2")).status == 200
        r = post("/host/release", Dict("session_id" => "t2", "reason" => "stopped: the solve did not stop after Stop"))
        @test JSON3.read(r.body)[:released] == true
        r = HTTP.get("$BASE/host/s/t2/api/worker", HDR; retry = false, status_exception = false)
        @test r.status == 410
        @test JSON3.read(r.body)[:reason] == "stopped: the solve did not stop after Stop"
    end
finally
    process_running(agent) && kill(agent)
    wait(agent)
end

# No worker outlives its agent. The idle test above ends a worker while it is
# still compiling at start-up, and its agent exits soon after: a worker sent
# SIGTERM mid-compile can hang in Julia's exit for good (2026-12-08), so the
# agent's exit must SIGKILL it (host_agent.jl, `atexit`).
@testset "no worker outlives its agent" begin
    sleep(12)
    pat = joinpath(ROOT, "web", "backend", "server.jl") * " --worker"
    left = try
        readlines(`pgrep -f $pat`)
    catch
        String[]                                          # pgrep exits 1 when it finds none
    end
    isempty(left) || say("workers left running: ", join(left, ", "))
    @test isempty(left)
end
