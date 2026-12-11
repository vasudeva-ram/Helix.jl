# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# check_figure_bundle.jl — the figure bundle (GET /api/figure/bundle) against
# the figure routes themselves, on real solves.
#
# Usage, from the repo root:
#   julia --project=. web/backend/check_figure_bundle.jl [OUT] [key ...]
#
# Starts one hosted server (no --local) on a spare port, solves each tutorial
# (web/front/tutorials.json; default all ten, and bench/hosting/
# KrusellSmith-Ending.yaml, whose ending steady state differs from its initial
# one) in its own session, then:
#   - fetches the bundle, timing it and measuring its size;
#   - asks the route itself for every answer the bundle holds, and checks the
#     two are equal (status, and the body as JSON);
#   - checks that the bundle holds every request the Results tab can send
#     (the keys of `Helix.Server._bundle_requests`, built here again from the
#     options answer, independently, from the views' controls);
#   - saves the bundle in OUT (default bench/scratch_jbi/chunk7_2026-12-08/
#     figure_bundle), for web/front/test/e2e.mjs --figures.
# Prints one line per tutorial, with the bundle's size against the front's
# limit for one session's copies (16 MB, web/front/lib/sessions.mjs), and a
# summary; exits non-zero on a mismatch or a missing answer.

using HTTP, JSON3

const ROOT   = normpath(joinpath(@__DIR__, "..", ".."))
const SERVER = joinpath(@__DIR__, "server.jl")
const JULIA  = joinpath(Sys.BINDIR, Base.julia_exename())
const OUT    = length(ARGS) >= 1 ? abspath(ARGS[1]) : joinpath(ROOT, "bench", "scratch_jbi", "chunk7_2026-12-08", "figure_bundle")
const TUTS   = JSON3.read(read(joinpath(ROOT, "web", "front", "tutorials.json"), String)).tutorials
# A model whose ending steady state differs from its initial one, so that the
# Results tab's "ending" and "both" choices are checked too (no tutorial has
# one; added 2026-12-08). A key is a tutorial's name or a model file's path.
const ENDING_MODEL = "bench/hosting/KrusellSmith-Ending.yaml"
const KEYS   = length(ARGS) >= 2 ? ARGS[2:end] : vcat([String(k) for k in keys(TUTS)], [ENDING_MODEL])
model_file(key) = endswith(key, ".yaml") ? joinpath(ROOT, key) : joinpath(ROOT, TUTS[Symbol(key)].file)
model_name(key) = replace(basename(key), ".yaml" => "")
mkpath(OUT)

# Stop the server: SIGTERM, then SIGKILL if it has not gone 10 s later. A
# Julia process stopped while it compiles can hang in its exit for good
# (2026-12-08: its exit hooks wait on the compile the signal interrupted).
function stop_server(proc)
    process_running(proc) || return
    kill(proc)
    t0 = time()
    while process_running(proc) && time() - t0 < 10
        sleep(0.5)
    end
    process_running(proc) && kill(proc, Base.SIGKILL)
end

function start_server(port)
    log = joinpath(OUT, "server.log")
    cmd = addenv(`$JULIA --project=$ROOT --threads=auto,3 $SERVER`, "HELIX_PORT" => string(port))
    proc = run(pipeline(cmd; stdout = log, stderr = log); wait = false)
    base = "http://127.0.0.1:$port"
    t0 = time()
    while process_running(proc) && time() - t0 < 900
        try
            HTTP.get("$base/api/health"; readtimeout = 5, retry = false, status_exception = false)
            return proc, base
        catch
            sleep(2)
        end
    end
    error("server did not start; log: $log")
end

get_raw(base, path) = HTTP.get("$base$path"; status_exception = false, readtimeout = 600, retry = false)

function wait_job(base, id; timeout = 3600)
    t0 = time()
    while time() - t0 < timeout
        r = get_raw(base, "/api/jobs/$id")
        snap = JSON3.read(r.body)
        snap.status in ("done", "failed", "cancelled") && return snap
        sleep(2)
    end
    error("job $id did not finish in $timeout s")
end

# The direct request for a bundle key (the inverse of `_bundle_key` in
# src/server/routes/figures_route.jl): "path|k=v|k=v".
function direct_path(key::String, sid::String)
    parts = split(key, '|')
    q = Pair{String,String}["id" => sid]
    for p in parts[2:end]
        k, v = split(p, '='; limit = 2)
        push!(q, String(k) => String(v))
    end
    return String(parts[1]), q
end

# The keys the Results tab can ask for, from the options answer, written from
# the views' controls (web/frontend/src/components/results): Which (initial
# alone when the ending steady state is the same), Across (the endogenous
# dimensions), Share of (agents or a policy), Split by (none or another
# dimension; an agent without a grid splits by its exogenous ones).
function expected_keys(o)
    W = o.ending_same ? ["initial"] : ["initial", "ending", "both"]
    P = [String(p) for p in o.policies]
    keys = Set{String}(["options"])
    for w in W
        push!(keys, "ss_values|steady_state=$w")
        isempty(P) || push!(keys, "ss_lorenz|steady_state=$w")
    end
    o.has_distribution || return keys
    for d in o.dimensions
        d.type == "endogenous" || continue
        sps = vcat([""], [String(e.name) for e in o.dimensions
                          if e.name != d.name && (!o.gridless || e.type == "exogenous")])
        for w in W, sp in sps
            spq = isempty(sp) ? "" : "|split_by=$sp"
            for y in vcat([""], P)
                push!(keys, "ss_distribution|dimension=$(d.name)$spq|steady_state=$w" *
                            (isempty(y) ? "" : "|y_value=$y"))
            end
            isempty(P) || push!(keys, "ss_policies|dimension=$(d.name)$spq|steady_state=$w|y_values=$(join(P, ","))")
        end
    end
    return keys
end

qs(q) = join(("$k=$(HTTP.escapeuri(v))" for (k, v) in q), "&")

function check_one(base, key)
    yaml = read(model_file(key), String)
    sid = "bundle-" * model_name(key)
    t0 = time()
    r = HTTP.post("$base/api/solve", ["Content-Type" => "application/json"],
                  JSON3.write(Dict("yaml" => yaml, "session_id" => sid)); status_exception = false)
    r.status in (200, 202) || return (key = key, error = "solve refused: $(r.status) $(String(r.body))")
    snap = wait_job(base, JSON3.read(r.body).job_id)
    solve_s = time() - t0
    snap.status == "done" || return (key = key, error = "solve $(snap.status)")

    t1 = time()
    br = get_raw(base, "/api/figure/bundle?id=$sid")
    bundle_s = time() - t1
    br.status == 200 || return (key = key, error = "bundle $(br.status) $(String(br.body))")
    write(joinpath(OUT, "$(model_name(key)).bundle.json"), br.body)
    answers = JSON3.read(br.body).answers
    ending_same = answers[:options].body.ending_same
    # The ending model must offer the ending choices, or it checks nothing new.
    key == ENDING_MODEL && ending_same &&
        return (key = key, error = "the ending steady state equals the initial one")
    missing_keys = sort(collect(setdiff(expected_keys(answers[:options].body), String.(keys(answers)))))
    extra_keys   = sort(collect(setdiff(String.(keys(answers)), expected_keys(answers[:options].body))))

    mismatches = String[]
    statuses = Dict{Int, Int}()
    bytes_by_kind = Dict{String, Int}()
    for (k, a) in pairs(answers)
        key_s = String(k)
        kind, q = key_s == "options" ? ("options", ["id" => sid]) : direct_path(key_s, sid)
        statuses[a.status] = get(statuses, a.status, 0) + 1
        bytes_by_kind[kind] = get(bytes_by_kind, kind, 0) + length(JSON3.write(a.body))
        d = get_raw(base, "/api/figure/$kind?$(qs(q))")
        if d.status != a.status || JSON3.read(d.body) != a.body
            push!(mismatches, key_s)
        end
    end

    return (key = key, ending_same = ending_same, solve_s = round(solve_s; digits = 1), bundle_s = round(bundle_s; digits = 2),
            bundle_mb = round(length(br.body) / 2^20; digits = 3), answers = length(answers),
            statuses = statuses,
            kb_by_kind = Dict(k => round(v / 1024; digits = 1) for (k, v) in bytes_by_kind),
            mismatches = mismatches, missing_keys = missing_keys, extra_keys = extra_keys)
end

proc, base = start_server(2091)
results = Any[]
try
    for key in KEYS
        res = try
            check_one(base, key)
        catch e
            (key = key, error = sprint(showerror, e))
        end
        println(JSON3.write(res))
        flush(stdout)
        push!(results, res)
    end
finally
    stop_server(proc)
end
write(joinpath(OUT, "summary.json"), JSON3.write(results))
bad = [r for r in results if haskey(r, :error) || !isempty(r.mismatches) ||
                               !isempty(r.missing_keys) || !isempty(r.extra_keys)]
println(isempty(bad) ? "ALL $(length(results)) MATCH" : "FAILED: $(join([r.key for r in bad], ", "))")
exit(isempty(bad) ? 0 : 1)
