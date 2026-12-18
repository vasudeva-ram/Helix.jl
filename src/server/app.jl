# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# app.jl — the Helix HTTP server: sessions, the router, the built website's
# files, and `run`, which starts it all.
#
# web/backend/server.jl is a launcher of a few lines that calls
# `Helix.Server.run`. Nothing here
# runs while Helix is loaded: `run` builds the settings, makes the job folders,
# starts the runner, listens, and warms up.
#
# Threads (`--threads=auto,3`): solves use the default pool; request handlers
# run on the interactive pool, with spares so serving survives a handler that
# waits on the compiler.

# ── Session store ─────────────────────────────────────────────────────────────
# Maps session_id::String → Dict with :yaml, :solved_model, etc. Every access
# stamps :touched; the retention sweep (hosting.jl) forgets idle sessions.
const SESSIONS = Dict{String, Dict{Symbol, Any}}()
const SESSIONS_LOCK = ReentrantLock()

function get_or_create_session(session_id::String)
    lock(SESSIONS_LOCK) do
        sess = get!(SESSIONS, session_id, Dict{Symbol, Any}())
        sess[:touched] = time()
        sess
    end
end

function set_session_value!(session_id::String, key::Symbol, value)
    lock(SESSIONS_LOCK) do
        sess = get!(SESSIONS, session_id, Dict{Symbol, Any}())
        sess[:touched] = time()
        sess[key] = value
    end
end

function get_session_value(session_id::String, key::Symbol)
    lock(SESSIONS_LOCK) do
        sess = get(SESSIONS, session_id, nothing)
        isnothing(sess) && return nothing
        sess[:touched] = time()
        get(sess, key, nothing)
    end
end

# ── Cross-origin requests ─────────────────────────────────────────────────────
# None are allowed (2026-10-02, hosting.jl). The site and the API share one
# origin — the built site is served by this process, and Vite's dev server
# proxies /api — so no CORS header is sent, and another web page cannot read
# an answer. It could still SEND a simple cross-site POST (a form post needs
# no preflight), so the routes that do work require a JSON body (below).
cors_headers() = Pair{String, String}[]

# The routes that do work take JSON only: a JSON POST from another origin
# needs a preflight, which fails without CORS headers.
const JSON_ONLY_ROUTES = ("/api/solve", "/api/admit", "/api/precheck", "/api/store")
_is_json(req) = startswith(lowercase(HTTP.header(req, "Content-Type", "")), "application/json")

function json_response(status::Int, body; extra_headers=[])
    return HTTP.Response(status,
        vcat(cors_headers(), ["Content-Type" => "application/json"], extra_headers),
        JSON3.write(body))
end

function error_response(status::Int, msg::String)
    return json_response(status, Dict("error" => msg))
end

# ── Built frontend (static files) ────────────────────────────────────────────
# Served only when the settings name a built website (`site_dir`). Any path
# that is not a file gets index.html, so the site's own routes (/workspace,
# /tutorials/…) load on a refresh or a typed URL.

const CONTENT_TYPES = Dict(
    ".html" => "text/html; charset=utf-8",
    ".js"   => "text/javascript; charset=utf-8",
    ".css"  => "text/css; charset=utf-8",
    ".json" => "application/json",
    ".svg"  => "image/svg+xml",
    ".png"  => "image/png",
    ".jpg"  => "image/jpeg",
    ".ico"  => "image/x-icon",
    ".woff" => "font/woff",
    ".woff2"=> "font/woff2",
    ".ttf"  => "font/ttf",
    ".mp4"  => "video/mp4",
    ".webm" => "video/webm",
    ".txt"  => "text/plain; charset=utf-8",
    ".yaml" => "text/yaml; charset=utf-8",
    ".md"   => "text/markdown; charset=utf-8",
)

# The part of a file that a Range header asks for ("bytes=a-b", "bytes=a-",
# "bytes=-n"), as (first, last) counted from zero; `nothing` when the header is
# not one such range (the whole file is sent), `false` when the range lies
# outside the file.
function byte_range(header::AbstractString, size::Integer)
    m = match(r"^bytes=(\d*)-(\d*)$", strip(header))
    (m === nothing || (isempty(m[1]) && isempty(m[2]))) && return nothing
    a = tryparse(Int, m[1]); b = tryparse(Int, m[2])
    (isempty(m[1]) || a !== nothing) && (isempty(m[2]) || b !== nothing) || return nothing
    if a === nothing
        b == 0 && return false
        first, last = max(0, size - b), size - 1
    else
        first, last = a, b === nothing ? size - 1 : min(b, size - 1)
    end
    return (first > last || first >= size) ? false : (first, last)
end

# A video player asks for a clip in parts (a Range header), and some browsers
# play nothing without the answer 206, so a part is served when one is asked for.
function handle_static(path::AbstractString, range::AbstractString = "")
    isempty(settings().site_dir) && return error_response(404, "Not found: $path")
    index = joinpath(settings().site_dir, "index.html")
    isfile(index) || return error_response(404, "Not found: $path")
    rel  = lstrip(HTTP.unescapeuri(path), '/')
    file = normpath(joinpath(settings().site_dir, rel))
    # Stay inside the site's folder; anything else (or a directory) falls back to the site.
    if !startswith(file, joinpath(settings().site_dir, "")) || !isfile(file)
        file = index
    end
    ext   = lowercase(splitext(file)[2])
    ctype = get(CONTENT_TYPES, ext, "application/octet-stream")
    # Vite's hashed assets never change under the same name; index.html does.
    cache = startswith(rel, "assets/") && file != index ?
        "public, max-age=31536000, immutable" : "no-cache"
    body    = read(file)
    headers = ["Content-Type" => ctype, "Cache-Control" => cache, "Accept-Ranges" => "bytes"]
    part    = file == index ? nothing : byte_range(range, length(body))
    part === false && return HTTP.Response(416,
        ["Content-Range" => "bytes */$(length(body))", "Accept-Ranges" => "bytes"], UInt8[])
    part === nothing && return HTTP.Response(200, headers, body)
    first, last = part
    return HTTP.Response(206,
        vcat(headers, ["Content-Range" => "bytes $first-$last/$(length(body))"]),
        body[first+1:last+1])
end

# ── Solver warm-up state ──────────────────────────────────────────────────────
# Reported by /api/health, and what `Helix.serve()` waits for before it opens
# the browser. "warming" while the boot-time prewarm (below) runs; "ready"
# once it is done, or at once when the tutorials are in Helix's package image
# and no results warm-up runs; "failed" if the warm-up raised; "cold" when
# there is no background prewarm (a single-threaded start without the tutorials
# in the image). In the last two cases the first solve compiles as it runs.
const SOLVER_STATE           = Ref("warming")
const SOLVER_WARMUP_SECONDS  = Ref{Union{Nothing, Float64}}(nothing)
# The results warm-up (below): on a hosted worker only
# (`settings().results_warmup`); its seconds once done.
const RESULTS_WARMUP_SECONDS = Ref{Union{Nothing, Float64}}(nothing)

# What this server lets a workspace do, in /api/health: the site grays a control
# because the server says so, not because it recognized a mode by name. The
# front (web/front) answers the same for our servers.
server_capabilities() = Dict(
    "function_files"         => settings().is_local,   # a model's Julia function file runs
    "load_own_steady_states" => settings().is_local,   # `use:` a .helixss file the user chose
    "download_steady_states" => true,         # Results → a loadable .helixss file
)

# ── Router ────────────────────────────────────────────────────────────────────
function router(req::HTTP.Request)
    method = req.method
    path   = HTTP.URI(req.target).path

    # Preflight: answered, but with no CORS headers, so it fails.
    method == "OPTIONS" && return HTTP.Response(204, cors_headers())
    (method == "POST" && path in JSON_ONLY_ROUTES && !_is_json(req)) &&
        return error_response(415, "Send the request as application/json.")

    try
        if method == "POST" && path == "/api/store"
            return handle_store_upload(req)
        elseif method == "POST" && path == "/api/precheck"
            return handle_precheck(req)
        elseif method == "POST" && path == "/api/solve"
            return handle_solve_submit(req)
        elseif method == "POST" && path == "/api/admit"
            return handle_admit(req)
        elseif method == "GET" && path == "/api/stages"
            return handle_stages(req)
        elseif method == "GET" && (m = match(r"^/api/jobs/([0-9a-f]+)$", path)) !== nothing
            return handle_job_status(req, String(m[1]))
        elseif method == "GET" && (m = match(r"^/api/jobs/([0-9a-f]+)/log$", path)) !== nothing
            return handle_job_log(req, String(m[1]))
        elseif method == "POST" && (m = match(r"^/api/jobs/([0-9a-f]+)/stop$", path)) !== nothing
            return handle_job_stop(req, String(m[1]))
        elseif method == "GET" && startswith(path, "/api/download/yaml")
            return handle_download_yaml(req)
        elseif method == "GET" && startswith(path, "/api/download/results")
            return handle_download_results(req)
        elseif method == "GET" && path == "/api/figure/options"
            return handle_figure_options(req)
        elseif method == "GET" && path == "/api/figure/ss_values"
            return handle_figure_ss_values(req)
        elseif method == "GET" && path == "/api/figure/ss_distribution"
            return handle_figure_ss_distribution(req)
        elseif method == "GET" && path == "/api/figure/ss_policies"
            return handle_figure_ss_policies(req)
        elseif method == "GET" && path == "/api/figure/ss_lorenz"
            return handle_figure_ss_lorenz(req)
        elseif method == "GET" && path == "/api/figure/dist_irfs"
            return handle_figure_dist_irfs(req)
        elseif method == "GET" && path == "/api/figure/bundle"
            return handle_figure_bundle(req)
        elseif method == "GET" && path == "/api/health"
            # 503 while a solve is stuck past the time limit (hosting.jl), so a
            # platform health check can restart the server.
            stuck = runner_stuck()
            return json_response(stuck ? 503 : 200, Dict(
                "status"         => stuck ? "stuck" : "ok",
                "helix_version"  => string(pkgversion(Helix)),
                "mode"           => settings().mode,
                "capabilities"   => server_capabilities(),
                "solver"         => SOLVER_STATE[],
                "warmup_seconds" => SOLVER_WARMUP_SECONDS[],
                # the results warm-up: its seconds, or nothing when it
                # did not run or did not complete
                "results_warmup_seconds" => RESULTS_WARMUP_SECONDS[]))
        elseif method == "GET" && path == "/api/worker"
            # For the host agent (host_agent.jl) and the front (web/front): a
            # busy worker is not ended or paused for being idle.
            return json_response(200, Dict("busy" => runner_busy(), "solver" => SOLVER_STATE[]))
        elseif method == "GET" && !startswith(path, "/api/")
            return handle_static(path, HTTP.header(req, "Range", ""))
        else
            return error_response(404, "Not found: $path")
        end
    catch e
        @error "Request handler error" exception=(e, catch_backtrace()) path method
        return error_response(500, "Internal server error: $(sprint(showerror, e))")
    end
end

# ── The event stream and the handler pool ────────────────────────────────────

# The job event stream is SSE and needs the raw HTTP.Stream; every other route
# goes through the regular request/response router.
function _route_stream(stream::HTTP.Stream)
    path = HTTP.URI(stream.message.target).path
    if !host_ok(stream.message)
        # A --local server answers only requests addressed to this machine
        # (hosting.jl: DNS rebinding).
        closeread(stream)
        HTTP.setstatus(stream, 421)
        startwrite(stream)
        write(stream, "Misdirected request")
    elseif stream.message.method == "GET" && occursin(r"^/api/jobs/[0-9a-f]+/events$", path)
        handle_job_events_stream(stream)
    else
        # For non-streaming routes: read the body from the stream into req.body,
        # close the read end, then delegate to the regular router.
        # This mirrors what HTTP.streamhandler does internally — with HTTP.listen
        # the body is NOT pre-loaded into req.body; it must be explicitly read.
        # Hosted, the read stops at the request-size limit (hosting.jl).
        req  = stream.message
        body = read_body_capped(stream)
        if body === :close
            close(stream.stream)   # too large even to drop: no answer
            return nothing
        end
        closeread(stream)
        resp = if body === nothing
            too_large_response(_kb(settings().max_request_bytes))
        else
            req.body = body
            router(req)
        end
        HTTP.setstatus(stream, resp.status)
        for (k, v) in resp.headers
            HTTP.setheader(stream, k => v)
        end
        startwrite(stream)
        write(stream, resp.body)
    end
end

# HTTP.jl handles every connection with a sticky @async task on the accept
# loop's thread (Servers.jl listenloop). Two failure modes observed when
# handlers share threads with a running solve:
#   1. A handler blocking NATIVELY (waiting on the Julia compiler lock while a
#      long compile runs; Enzyme's took minutes) wedges its thread — and, sticky,
#      every request with it, /api/health included.
#   2. Handlers spawned to the DEFAULT pool starve during the Jacobian stage:
#      the solve's non-yielding compute (@threads loops, codegen) occupies all
#      default workers, so a queued handler task waits multiple seconds.
# So: run handlers on the INTERACTIVE pool (where the accept loop lives, kept
# free of solve compute), and start the server with spare interactive threads
# (--threads=auto,3) so one JIT-blocked handler cannot wedge the rest. The
# boot-time warm-up below makes that blocking rare in the first place.
_client_gone(err) = err isa Base.IOError &&
    err.code in (Base.UV_EPIPE, Base.UV_ECONNRESET, Base.UV_ECANCELED)

function stream_router(stream::HTTP.Stream)
    try
        fetch(Threads.@spawn :interactive _route_stream(stream))
    catch err
        # A client that timed out and hung up mid-stall (observed during peak
        # solve compiles) makes our late write EPIPE — routine, not an error.
        e = err isa TaskFailedException ? err.task.exception : err
        _client_gone(e) || rethrow()
    end
    return nothing
end

const SERVER = Ref{Any}(nothing)    # the listening server, set by `run`

# ── Boot sequence: warm the serving paths, THEN start the solver prewarm ─────
# Every route is exercised once by self-request so its JIT happens now, while
# the compiler lock is free. Only then is the solver warm-up kicked off —
# a request arriving mid-prewarm runs already-compiled handlers and stays
# responsive.

function _warm_serving_paths!()
    base = "http://$(settings().host):$(settings().port)"
    # A synthetic finished job exercises snapshot, log, and the full SSE
    # replay-to-done cycle without running a solve.
    wjob = SolveJob(_new_job_id(), "warmup", "", joinpath(JOBS_DIR[], "warmup.log"))
    write(wjob.log_path, "warmup\n")
    lock(() -> (JOBS[wjob.id] = wjob), JOBS_LOCK)
    push_event!(wjob, "stage", Dict("stage" => "model_setup", "title" => "Model setup"))
    push_event!(wjob, "stage_done", Dict("stage" => "model_setup", "seconds" => 0.0))
    wjob.status = :done
    push_event!(wjob, "done", Dict())
    try
        HTTP.get("$base/api/health")
        HTTP.get("$base/api/stages")
        HTTP.post("$base/api/admit", ["Content-Type" => "application/json"],
                  JSON3.write(Dict("yaml" => "name: warmup\nfunction_file: warmup.jl\n")))
        HTTP.get("$base/api/jobs/$(wjob.id)")
        HTTP.post("$base/api/jobs/$(wjob.id)/stop")   # finished job: a no-op answer
        HTTP.get("$base/api/jobs/$(wjob.id)/log")
        HTTP.get("$base/api/jobs/$(wjob.id)/events")
        # Submit path: an invalid model fails in milliseconds on the runner but
        # compiles the whole submit → enqueue → fail → events chain.
        r = HTTP.post("$base/api/solve",
            ["Content-Type" => "application/json"],
            JSON3.write(Dict("yaml" => "not: [valid", "session_id" => "warmup")))
        wid = JSON3.read(r.body).job_id
        HTTP.get("$base/api/jobs/$wid/events")   # blocks until its done event
    catch err
        @warn "Serving-path warm-up incomplete" exception = err
    finally
        lock(() -> (delete!(JOBS, wjob.id)), JOBS_LOCK)
    end
    return nothing
end


# Boot-time prewarm: a long-lived server process
# compiles the solver's shared code once, in the background, at boot. The first
# solve that arrives before the warm-up finishes JOINS it (get_jacobian's
# join-don't-race rule). (Built for Enzyme's ~2-minute AD-rule compile; Helix
# no longer uses Enzyme, 2026-11-01.)
# The results warm-up: on a hosted
# worker, after the solver warm-up and before the worker reports "ready", one
# small household model is solved through this server's own routes, and its
# figure bundle and downloads are asked for, so the front's copy after a
# visitor's first solve does not wait on their first-use compile (~5 of the
# ~6 s measured 2026-11-06). The model is the Krusell–Smith tutorial on small
# grids (20 points, T = 61) under a name no tutorial or visitor uses. Its job
# and session are then deleted and memory returned: the worker still meets
# one visitor's model only. A failure is logged; the worker still becomes
# ready. Off with HELIX_RESULTS_WARMUP=0; only a worker runs it
# (`settings().results_warmup`). (RESULTS_WARMUP_SECONDS is defined with
# SOLVER_STATE above: /api/health reads it during the serving-path warm-up.)

function _warmup_model_yaml()
    y = read(joinpath(pkgdir(Helix), "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml"), String)
    y2 = replace(y, r"^name: .*$"m => "name: \"Helix worker warm-up (household)\"";
                 count = 1)
    y2 = replace(y2, r"(double_exponential\(n = )200\b" => s"\g<1>20"; count = 1)
    y2 = replace(y2, r"(- param: \"T\"\n(?:\s+description: .*\n)?\s+value: )\d+" => s"\g<1>61"; count = 1)
    occursin("double_exponential(n = 20,", y2) && occursin("value: 61", y2) ||
        @warn "Results warm-up: the Krusell–Smith tutorial changed shape; warming on its full grids."
    return y2
end

function _warm_results_paths!()
    base = "http://$(settings().host):$(settings().port)"
    sid  = "warmup" * _new_job_id()
    jid  = nothing
    t0   = time()
    try
        r = HTTP.post("$base/api/solve", ["Content-Type" => "application/json"],
                      JSON3.write(Dict("yaml" => _warmup_model_yaml(), "session_id" => sid)))
        jid = String(JSON3.read(r.body).job_id)
        HTTP.get("$base/api/jobs/$jid/events")          # blocks until its done event
        st = JSON3.read(HTTP.get("$base/api/jobs/$jid").body)
        get(st, :status, "") == "done" || error("the warm-up solve ended $(get(st, :status, "?"))")
        HTTP.get("$base/api/figure/bundle?id=$sid")
        for fmt in ("json", "csv", "helixss")
            HTTP.get("$base/api/download/results?id=$sid&format=$fmt")
        end
        HTTP.get("$base/api/download/yaml?id=$sid")
        RESULTS_WARMUP_SECONDS[] = time() - t0
        @info "Results warm-up complete ($(round(RESULTS_WARMUP_SECONDS[]; digits = 1)) s)."
    catch err
        @warn "Results warm-up incomplete; the first copy after a solve compiles as it runs." exception = err
    finally
        lock(() -> (jid === nothing || delete!(JOBS, jid)), JOBS_LOCK)
        lock(() -> delete!(SESSIONS, sid), SESSIONS_LOCK)
        return_memory!()
    end
    return nothing
end

"""
Start the solver warm-up in the background, and set `SOLVER_STATE` as it ends
("ready", "failed"), or to "cold" at once on a single thread. With the
tutorials in Helix's package image there is no solver warm-up: the state is
"ready" at once, or, on a hosted worker with more than one thread, after the
results warm-up.
"""
function _start_solver_warmup!()
    # With tutorials in Helix's package image there is no solver warm-up: the
    # code it would compile is in the image. On the user's own computer
    # (Vasudeva, 2026-12-07; the measurement is at `_auto_prewarm_wanted`) and
    # on a hosted worker alike (Vasudeva, 2026-12-08:
    # on Railway the warm-up took 13 s of a worker's start and saved 1.1–1.5 s
    # of its first solve; with "all" on the Mac, 7 s for under 1 s). A hosted
    # worker still runs the results warm-up, which the image does not cover.
    in_image = Helix._workload_in_image()
    if in_image && !(settings().results_warmup && Threads.nthreads() > 1)
        SOLVER_STATE[] = "ready"
        return nothing
    end
    if Threads.nthreads() > 1
        if !in_image
            @info "Warming up the solver (compiling the code every solve shares)..."
            Helix.prewarm(background = true)
        end
        Threads.@spawn begin
            t0 = time()
            try
                err = nothing
                if !in_image
                    Helix.prewarm()   # latched — waits on the in-flight warm-up task
                    SOLVER_WARMUP_SECONDS[] = time() - t0
                    # prewarm() keeps its own error rather than raising it (the
                    # first real Jacobian then pays the compile), so check here.
                    err = Helix._PREWARM_ERR[]
                end
                if err === nothing
                    settings().results_warmup && _warm_results_paths!()
                    SOLVER_STATE[] = "ready"
                    in_image || @info "Solver warm-up complete ($(round(Int, SOLVER_WARMUP_SECONDS[])) s). Each model still compiles its own code on its first solve."
                else
                    SOLVER_STATE[] = "failed"
                    @warn "Solver warm-up did not complete; the first solve compiles as it runs." exception = err
                end
            catch err
                SOLVER_STATE[] = "failed"
                @warn "Solver warm-up did not complete; the first solve compiles as it runs." exception = err
            end
        end
    else
        SOLVER_STATE[] = "cold"
        @warn "Server started single-threaded — no solver warm-up; the first solve compiles as it runs. Start with --threads=auto."
    end
    return nothing
end

# A worker belongs to its host agent. An agent ended by a signal does not end
# its children (Julia runs no atexit on SIGTERM),
# so a worker whose parent has changed (the agent gone, the worker handed to
# another process) ends itself.
function _watch_host_agent!()
    (settings().is_worker && Sys.isunix()) || return nothing
    # The agent's id as the agent gave it at launch (HELIX_AGENT_PID): a worker
    # whose agent ended while Helix loaded has had launchd or init as its
    # parent since, and would take that for its agent (found 2026-12-08: a
    # spare started just before its agent's exit ran on, ownerless).
    agent = something(tryparse(Cint, get(ENV, "HELIX_AGENT_PID", "")), ccall(:getppid, Cint, ()))
    Threads.@spawn while true
        if ccall(:getppid, Cint, ()) != agent
            @warn "The host agent (process $agent) has gone; this worker ends."
            flush(stderr); flush(stdout)
            # `_exit`, not `exit`: Julia's exit hooks can hang for good after a
            # SIGTERM that came mid-compile (2026-12-08), and they would hold
            # this worker, and its memory, with no agent left to end it.
            ccall(:_exit, Cvoid, (Cint,), 0)
        end
        sleep(5)
    end
    return nothing
end

# ── Start ────────────────────────────────────────────────────────────────────

"""
The folder of the built website: `HELIX_SITE_DIR`; else `web/frontend/dist` in
the Helix checkout (a development checkout, the hosted image); else the
release's artifact (an installed copy, ReleaseArtifacts.jl). "" when none of
them holds a website.
"""
function site_dir()
    for d in (get(ENV, "HELIX_SITE_DIR", ""), joinpath(pkgdir(Helix), "web", "frontend", "dist"),
              something(Helix.release_artifact_dir(Helix.SITE_ARTIFACT), ""))
        (!isempty(d) && isfile(joinpath(d, "index.html"))) && return normpath(d)
    end
    return ""
end

const _LOOPBACK = ("127.0.0.1", "localhost", "::1")

"""
    Helix.Server.run(; mode = :hosted, host, port, wait = true)

Start the Helix server in this process and, with `wait`, block until it stops.

`mode` is `:local` (the user's own machine: function files run, no limits; it
listens on this machine only), `:worker` (a hosted server for one session,
behind its host agent) or `:hosted` (default-deny: a model that names a
function file or `use:`s a path is refused, and the request, queue, memory and
run-time limits apply). `host` and `port` default to `HELIX_HOST` and
`HELIX_PORT`, else 127.0.0.1 and 2048.

`Helix.serve()` is the way to run Helix on one's own computer; it starts this
in a second Julia process. Start Julia with `--threads=auto,3`.
"""
function run(; mode::Symbol = :hosted,
               host::AbstractString = get(ENV, "HELIX_HOST", "127.0.0.1"),
               port::Integer = something(tryparse(Int, get(ENV, "HELIX_PORT", "")), 2048),
               wait::Bool = true)
    SERVER[] === nothing || error("Helix.Server is already running in this process.")
    st = Settings(mode; host, port, site_dir = site_dir())
    # A local server runs the model's Julia code: it must not be reachable from
    # another machine.
    st.is_local && !(st.host in _LOOPBACK) &&
        error("A local server runs function files, so it listens on this machine only. " *
              "Unset HELIX_HOST, or start the server in another mode.")
    st.is_worker && !(st.host in _LOOPBACK) &&
        error("A worker is reached only through its host agent, so it listens on this " *
              "machine only.")
    _SETTINGS[] = st
    JOBS_DIR[]  = mktempdir(; prefix = "helix_jobs_")
    CHECK_DIR[] = mktempdir(; prefix = "helix_checks_")
    JOB_QUEUE[] = Channel{SolveJob}(64)
    SOLVER_STATE[] = "warming"

    url = "http://$(st.host):$(st.port)"
    if st.is_local
        @info "Helix backend starting on $url (local: function files run, no limits)"
    elseif st.is_worker
        @info "Helix worker starting on $url (hosted rules; one session, through its host agent)"
    else
        @info "Helix backend starting on $url (hosted: function files and `use:` refused)" max_request = _kb(st.max_request_bytes) max_yaml_entries = st.max_yaml_nodes max_queued = st.max_queued max_sessions = st.max_sessions time_limit_s = st.job_time_limit
    end
    isempty(st.site_dir) || @info "Serving the built site at $url."

    # Solve jobs run on one serial runner task (the symbolic layer is not safe
    # under concurrent solves; queued jobs wait their turn).
    start_job_runner!()
    start_sweeper!()

    SERVER[] = HTTP.listen!(stream_router, st.host, st.port)

    @info "Warming serving paths (pre-compiling route handlers)..."
    _warm_serving_paths!()
    @info "Serving paths warm."
    _start_solver_warmup!()
    _watch_host_agent!()

    wait && Base.wait(SERVER[])
    return SERVER[]
end
