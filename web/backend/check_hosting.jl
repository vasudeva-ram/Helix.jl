# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# check_hosting.jl — the server's hosting policy, checked over HTTP against
# real server processes (2026-10-02; src/server/hosting.jl).
#
# Usage, from the repo root (takes a few minutes: each server loads Helix):
#   julia --project=. web/backend/check_hosting.jl
#
# Starts four servers, one after another, on spare ports (never 2048, the
# usual one):
#   A  hosted (no --local), short retention — refusals, limits, a clean solve,
#      the retention sweep;
#   B  hosted with a 20-second time limit — a solve stopped by it;
#   D  hosted with a memory floor no machine is above — a solve stopped by the
#      memory watch (HX-SITE-OUT-OF-MEMORY);
#   C  --local — function files allowed, their names checked, a function-file
#      model solved end to end; a saved steady state downloaded from A's solve,
#      sent with "Choose a file…" (/api/store) and loaded by `use:`; and
#      --local refusing a non-loopback address.
# Exits non-zero if any check fails.

using HTTP, JSON3, Test, Base64

const ROOT   = normpath(joinpath(@__DIR__, "..", ".."))
const SERVER = joinpath(@__DIR__, "server.jl")
const JULIA  = joinpath(Sys.BINDIR, Base.julia_exename())
const RBC    = read(joinpath(ROOT, "tutorials", "rbc", "RBC-Tutorial.yaml"), String)
const KS     = read(joinpath(ROOT, "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml"), String)
# A solve that takes minutes on every machine, the host image included (there a
# tutorial has nothing to compile, and Krusell–Smith ends within 10 s).
const TA     = read(joinpath(ROOT, "tutorials", "two-asset-hank", "TwoAssetHANK-Tutorial.yaml"), String)
const USERFN = read(joinpath(ROOT, "test", "models", "user_fn_demo", "UserFnDemo.yaml"), String)

with_ff(yaml, name)  = replace(yaml, r"^name: .*$"m => m -> m * "\nfunction_file: \"$name\""; count = 1)
with_use(yaml)       = replace(yaml, "    initial:\n" => "    initial:\n      use: baseline_ss\n"; count = 1)
# The tutorial's initial steady state loaded from `loc` instead of searched.
use_only(yaml, loc)  = replace(yaml, r"    initial:\n(      .*\n)+" => "    initial:\n      use: $loc\n"; count = 1)
store_body(sid, name, bytes) = Dict("session_id" => sid, "name" => name, "content" => base64encode(bytes))
STORE = UInt8[]   # the steady state downloaded from A's solve, sent to C

"Start a server; return (process, base URL) once /api/health answers."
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

function start_server(port; args = String[], env = Dict{String, String}())
    log = joinpath(mktempdir(), "server.log")
    cmd = addenv(`$JULIA --project=$ROOT --threads=auto,3 $SERVER $args`,
                 "HELIX_PORT" => string(port), env...)
    proc = run(pipeline(cmd; stdout = log, stderr = log); wait = false)
    base = "http://127.0.0.1:$port"
    t0 = time()
    while process_running(proc) && time() - t0 < 600
        try
            HTTP.get("$base/api/health"; readtimeout = 5, retry = false, status_exception = false)
            return proc, base, log
        catch
            sleep(2)
        end
    end
    error("server on port $port did not start; log: $log\n" * read(log, String))
end

post(base, path, body) = HTTP.post("$base$path", ["Content-Type" => "application/json"],
                                   JSON3.write(body); status_exception = false, readtimeout = 60)
getj(base, path) = (r = HTTP.get("$base$path"; status_exception = false); (r.status, JSON3.read(r.body)))

"Wait for a job to reach a terminal status; return its snapshot."
function wait_job(base, id; timeout = 900)
    t0 = time()
    while time() - t0 < timeout
        _, snap = getj(base, "/api/jobs/$id")
        snap.status in ("done", "failed", "cancelled") && return snap
        sleep(2)
    end
    error("job $id did not finish in $timeout s")
end

function stop(proc)
    stop_server(proc)
    wait(proc)
end

@testset "hosting policy over HTTP" begin

@testset "A: hosted — refusals, limits, a clean solve, retention" begin
    # Retention 15 s, not 5: the RBC solve below ends while the server's
    # boot-time warm-up may still be compiling (a model without a household
    # block no longer waits for it, 2026-10-31), and the first requests after
    # it then compile beside the warm-up. With 5 s the session was once
    # forgotten before its download (1 run in 2 on the merged main).
    proc, base, log = start_server(2148; env = Dict(
        "HELIX_JOB_RETENTION" => "15", "HELIX_SESSION_IDLE" => "15", "HELIX_SWEEP_INTERVAL" => "2"))
    try
        st, h = getj(base, "/api/health")
        @test st == 200 && h.mode == "hosted" && h.status == "ok"
        @test h.capabilities.function_files == false &&
              h.capabilities.load_own_steady_states == false &&
              h.capabilities.download_steady_states == true
        # A saved file of the user's own is not taken on our servers.
        @test post(base, "/api/store", store_body("a1", "x.helixss", UInt8[1])).status == 403
        # Nor a function file (the Model section's "Choose a file…" is greyed out).
        @test post(base, "/api/store", store_body("a1", "x.jl", UInt8[0x31])).status == 403

        # Admission: a tutorial is admitted; a function file is refused, by name.
        r = JSON3.read(post(base, "/api/admit", Dict("yaml" => RBC)).body)
        @test r.admitted == true
        r = JSON3.read(post(base, "/api/admit", Dict("yaml" => with_ff(RBC, "evil.jl"))).body)
        @test r.admitted == false && r.id == "HX-SITE-FUNCTION-FILE" && occursin("`evil.jl`", r.message)

        # /api/solve refuses before a job exists.
        resp = post(base, "/api/solve", Dict("yaml" => with_ff(RBC, "evil.jl"), "session_id" => "a1"))
        b = JSON3.read(resp.body)
        @test resp.status == 422 && b.id == "HX-SITE-FUNCTION-FILE" && !haskey(b, :job_id)
        resp = post(base, "/api/solve", Dict("yaml" => with_use(RBC), "session_id" => "a1"))
        @test resp.status == 422 && JSON3.read(resp.body).id == "HX-SITE-USE"

        # Size: a body over the limit, and a small file whose aliases expand.
        resp = post(base, "/api/solve", Dict("yaml" => RBC * "#" * "x"^300_000, "session_id" => "a1"))
        @test resp.status == 413 && JSON3.read(resp.body).id == "HX-SITE-TOO-LARGE"
        # Far over the limit: the connection is dropped without an answer.
        @test_throws HTTP.RequestError post(base, "/api/solve",
                                            Dict("yaml" => "x"^5_000_000, "session_id" => "a1"))
        @test getj(base, "/api/health")[1] == 200   # and the server carries on
        bomb = "a: &a [1,1,1,1,1,1,1,1,1,1]\n" *
               join(("$(c): &$(c) [*$(p),*$(p),*$(p),*$(p),*$(p),*$(p),*$(p),*$(p),*$(p),*$(p)]"
                     for (p, c) in zip("abcde", "bcdef")), "\n") * "\n"   # 10^6 entries
        resp = post(base, "/api/solve", Dict("yaml" => bomb, "session_id" => "a1"))
        @test resp.status == 413 && occursin("entries", JSON3.read(resp.body).message)

        # A session id is a short token.
        resp = post(base, "/api/solve", Dict("yaml" => RBC, "session_id" => "../../x"))
        @test resp.status == 400

        # Cross-origin: no CORS headers, and a form-style POST does no work.
        r = HTTP.request("OPTIONS", "$base/api/solve"; status_exception = false)
        @test !HTTP.hasheader(r, "Access-Control-Allow-Origin")
        r = HTTP.post("$base/api/solve", ["Content-Type" => "text/plain"],
                      JSON3.write(Dict("yaml" => RBC)); status_exception = false)
        @test r.status == 415

        # A body that is JSON but not an object is a bad request, not a fault
        # of the server.
        for path in ("/api/solve", "/api/admit", "/api/precheck")
            @test post(base, path, [1, 2]).status == 400
        end

        # A steady state that does not converge: the job fails, its `results`
        # event says so (`converged: false`, the signal on which the site keeps
        # the Results tab closed), and the Results routes answer plainly.
        @assert occursin("        rk: 0.085, (0.0, 1.0)\n", RBC) && occursin("solution:\n", RBC)
        stopped = replace(replace(RBC, "        rk: 0.085, (0.0, 1.0)\n" => "        rk: 0.3, (0.25, 1.0)\n"; count = 1),
                          "solution:\n" => "solution:\n  ss_reduction: false\n"; count = 1)
        resp = post(base, "/api/solve", Dict("yaml" => stopped, "session_id" => "a9"))
        @test resp.status == 202
        id = JSON3.read(resp.body).job_id
        @test wait_job(base, id).status == "failed"
        sse = String(HTTP.get("$base/api/jobs/$id/events"; readtimeout = 30).body)
        res = [JSON3.read(m[1]) for m in eachmatch(r"event: results\ndata: (.*)\n", sse)]
        @test length(res) == 1 && res[1].converged == false && res[1].solve_stopped == true
        for path in ("/api/figure/options?id=a9", "/api/figure/bundle?id=a9",
                     "/api/download/results?id=a9&format=json", "/api/download/results?id=a9&format=helixss")
            r = HTTP.get("$base$path"; status_exception = false)
            @test r.status == 409 && occursin("did not converge", String(r.body))
        end
        @test HTTP.get("$base/api/download/yaml?id=a9"; status_exception = false).status == 200

        # A tutorial solves on the hosted server.
        resp = post(base, "/api/solve", Dict("yaml" => RBC, "session_id" => "a2"))
        @test resp.status == 202
        id = JSON3.read(resp.body).job_id
        snap = wait_job(base, id)
        @test snap.status == "done"
        # The site's Monitor gets the solve summary's two figures as an event,
        # and the compile watcher's events alternate, ending "not compiling".
        sse  = String(HTTP.get("$base/api/jobs/$id/events"; readtimeout = 30).body)
        evts = [(m[1], JSON3.read(m[2])) for m in eachmatch(r"event: (\w+)\ndata: (.*)\n", sse)]
        sums = [d for (t, d) in evts if t == "summary"]
        @test length(sums) == 1 && sums[1].seconds > 0 && 0 <= sums[1].compile <= sums[1].seconds + 1
        acts = [d.compiling for (t, d) in evts if t == "activity"]
        @test all(acts[i] != acts[i+1] for i in 1:length(acts)-1) && (isempty(acts) || acts[end] == false)
        @test HTTP.get("$base/api/download/results?id=a2&format=json"; status_exception = false).status == 200
        # The solve's steady states as one loadable file, named after the model.
        r = HTTP.get("$base/api/download/results?id=a2&format=helixss"; status_exception = false)
        @test r.status == 200 && HTTP.header(r, "Content-Type") == "application/zip"
        @test occursin("filename=\"RBC-representative-agent.helixss\"", HTTP.header(r, "Content-Disposition"))
        @test r.body[1:2] == UInt8['P', 'K']          # a zip archive
        append!(STORE, r.body)

        # Retention: the finished job and the idle session are forgotten.
        sleep(22)
        @test HTTP.get("$base/api/jobs/$id"; status_exception = false).status == 404
        r = HTTP.get("$base/api/download/results?id=a2&format=json"; status_exception = false)
        @test r.status == 404 && JSON3.read(r.body).id == "HX-SITE-EXPIRED"
    finally
        stop(proc)
    end
end

@testset "B: hosted — the time limit stops a solve" begin
    proc, base, log = start_server(2148; env = Dict("HELIX_JOB_TIME_LIMIT" => "20"))
    try
        resp = post(base, "/api/solve", Dict("yaml" => TA, "session_id" => "b1"))
        @test resp.status == 202
        id = JSON3.read(resp.body).job_id
        snap = wait_job(base, id)
        @test snap.status == "failed"
        @test snap.error !== nothing && occursin("HX-SITE-TIME-LIMIT", snap.error)
        @test occursin("time limit", String(HTTP.get("$base/api/jobs/$id/log").body))
    finally
        stop(proc)
    end
end

@testset "D: hosted — the memory watch stops a solve" begin
    # A floor no machine is above: the watch stops the solve at its next check.
    proc, base, log = start_server(2151; env = Dict("HELIX_MEMORY_FLOOR_MB" => "100000000"))
    try
        resp = post(base, "/api/solve", Dict("yaml" => RBC, "session_id" => "d1"))
        @test resp.status == 202
        id = JSON3.read(resp.body).job_id
        snap = wait_job(base, id)
        @test snap.status == "failed"
        @test snap.error !== nothing && occursin("HX-SITE-OUT-OF-MEMORY", snap.error)
        sse = String(HTTP.get("$base/api/jobs/$id/events"; readtimeout = 30).body)
        @test occursin("\"id\":\"HX-SITE-OUT-OF-MEMORY\"", sse)
    finally
        stop(proc)
    end
end

@testset "C: local — function files run, their names are checked" begin
    proc, base, log = start_server(2149; args = ["--local"])
    try
        st, h = getj(base, "/api/health")
        @test h.mode == "local"
        @test h.capabilities.function_files && h.capabilities.load_own_steady_states &&
              h.capabilities.download_steady_states
        # Only requests addressed to this machine (DNS rebinding).
        r = HTTP.get("$base/api/health", ["Host" => "evil.example:2149"]; status_exception = false)
        @test r.status == 421
        r = HTTP.get("$base/api/health", ["Host" => "localhost:2149"]; status_exception = false)
        @test r.status == 200
        r = JSON3.read(post(base, "/api/admit", Dict("yaml" => USERFN)).body)
        @test r.admitted == true
        for bad in ("../evil.jl", "sub/evil.jl", "evil.txt", ".hidden.jl")
            r = JSON3.read(post(base, "/api/admit",
                                Dict("yaml" => replace(USERFN, "\"UserFnDemo.jl\"" => "\"$bad\""))).body)
            @test r.admitted == false && r.id == "HX-SITE-FUNCTION-FILE-NAME"
        end
        # A function file that was not chosen in the workspace is looked for
        # only among the tutorials (tutorials/), no longer in the whole
        # checkout: this one is in test/models/, so the job fails.
        resp = post(base, "/api/solve", Dict("yaml" => USERFN, "session_id" => "c1"))
        @test resp.status == 202
        snap = wait_job(base, JSON3.read(resp.body).job_id)
        @test snap.status == "failed"

        # The Model section's "Choose a file…": a function file is sent, kept
        # with the session under its own name, and written beside the model of
        # a job that names it. Under a name found nowhere in the repo, the
        # solve can only have used the file that was sent.
        src = read(joinpath(ROOT, "test", "models", "user_fn_demo", "UserFnDemo.jl"))
        r = post(base, "/api/store", store_body("c3", "ChosenFns.jl", src))
        @test r.status == 200 && JSON3.read(r.body).name == "ChosenFns.jl"
        for bad in ("../evil.jl", ".hidden.jl")
            @test post(base, "/api/store", store_body("c3", bad, src)).status == 400
        end
        @test post(base, "/api/store", store_body("c3", "bin.jl", UInt8[0xff, 0xfe, 0x00])).status == 400
        resp = post(base, "/api/solve", Dict("yaml" => replace(USERFN, "\"UserFnDemo.jl\"" => "\"ChosenFns.jl\""),
                                             "session_id" => "c3"))
        @test resp.status == 202
        snap = wait_job(base, JSON3.read(resp.body).job_id)
        @test snap.status == "done"

        # "Choose a file…": the steady state downloaded from A's solve is sent,
        # checked, kept with the session and loaded by `use:` (no search).
        name = "rbc_saved.helixss"
        r = post(base, "/api/store", store_body("c2", name, STORE))
        @test r.status == 200 && JSON3.read(r.body).name == name &&
              collect(JSON3.read(r.body).labels) == ["ending", "initial"]
        @test post(base, "/api/store", store_body("c2", "../x.helixss", STORE)).status == 400
        @test post(base, "/api/store", store_body("c2", "x.txt", STORE)).status == 400
        @test post(base, "/api/store", store_body("c2", "bad.helixss", UInt8[1, 2, 3])).status == 400
        resp = post(base, "/api/solve", Dict("yaml" => use_only(RBC, name), "session_id" => "c2"))
        @test resp.status == 202
        id = JSON3.read(resp.body).job_id
        snap = wait_job(base, id)
        @test snap.status == "done"
        @test occursin("Using steady state point provided in `$name`",
                       String(HTTP.get("$base/api/jobs/$id/log").body))
        # A file the workspace was never given stops with the site's own message.
        resp = post(base, "/api/solve", Dict("yaml" => use_only(RBC, "other.helixss"), "session_id" => "c2"))
        snap = wait_job(base, JSON3.read(resp.body).job_id)
        @test snap.status == "failed" && occursin("HX-SITE-STORE-MISSING", something(snap.error, ""))
    finally
        stop(proc)
    end

    # --local on a non-loopback address refuses to start.
    log = joinpath(mktempdir(), "server.log")
    cmd = addenv(`$JULIA --project=$ROOT $SERVER --local`, "HELIX_PORT" => "2150",
                 "HELIX_HOST" => "0.0.0.0")
    p = run(pipeline(ignorestatus(cmd); stdout = log, stderr = log))
    @test p.exitcode != 0
    @test occursin("listens on this machine only", read(log, String))
end

end
