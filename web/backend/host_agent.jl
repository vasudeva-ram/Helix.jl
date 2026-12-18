# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# host_agent.jl — the host agent: one per host container. It starts and ends
# the container's workers —
# each a Helix server in worker mode (`server.jl --worker`), started from the
# sysimage when there is one and listening on this machine only — keeps the
# list of which session owns which worker, and forwards the front's requests
# to that worker.
#
# Usage, from the repo root:
#   julia --project=. web/backend/host_agent.jl
#
# Settings (environment variables):
#   HELIX_HOST, HELIX_PORT      where the agent listens (default 127.0.0.1:2050;
#                               on Railway "::", the private network). Not
#                               2049: the front calls the agent with Node's
#                               fetch, which refuses that port (NFS).
#   HELIX_HOST_SECRET           when set, every request must carry it in the
#                               X-Helix-Secret header (the front sends it)
#   HELIX_SPARES                workers kept warm for the next session (default 1)
#   HELIX_MAX_WORKERS           workers at most, spares included (default 6)
#   HELIX_WORKER_THREADS        solver threads per worker (default 2)
#   HELIX_WORKER_MEMORY_LIMIT   GB; a worker above it is ended (default 12)
#   HELIX_WORKER_IDLE           seconds without a request before a session's
#                               worker ends (default 1800)
#   HELIX_HOST_MEMORY_GB        the memory the workers share (default: the
#                               container's limit, else this machine's memory)
#   HELIX_HOST_MARGIN_MB        kept free beyond the workers and the agent (1024)
#   HELIX_WORKER_START_MB       the room a new worker needs (2500)
#   HELIX_SYSIMAGE              the sysimage workers start from (default: none)
#   HELIX_FIRST_WORKER_PORT     workers listen from this port up (default 23100)
#   HELIX_DRAIN_FILE            when this file appears, the agent drains (below);
#                               web/backend/agent.sh sets it and makes the file
#                               on SIGTERM (default: none, no drain)
#   HELIX_JOB_TIME_LIMIT        a solve's time limit, seconds (default 1800;
#                               the workers read it too, src/server/hosting.jl)
#   HELIX_FORCE_END_GRACE       seconds past the limit before a worker whose
#                               solve has not stopped is ended (default 60)
#   HELIX_DRAIN_SECONDS         how long a drain waits for running solves
#                               (default: Railway's draining time,
#                               RAILWAY_DEPLOYMENT_DRAINING_SECONDS, less 60 s;
#                               without it 1800)
#
# Routes (JSON):
#   GET  /host/health              200 {"status": "ok", "draining"}, with no
#                                  secret: the health check
#   GET  /host/status              the workers, their sessions and memory, the
#                                  room left (`room_bytes`) and the room with no
#                                  worker (`capacity_bytes`)
#   POST /host/assign              {session_id}: give the session a worker — a
#                                  warm spare if there is one
#   POST /host/release             {session_id}: end the session's worker
#   any  /host/s/<session>/<path>  forwarded to the session's worker as /<path>,
#                                  the job event stream included. A session
#                                  with no worker gets 410 and the reason.
#                                  A solve (POST …/api/solve) that carries
#                                  X-Helix-Need-MB, its model's expected peak
#                                  (web/front/lib/estimate.mjs), is admitted
#                                  only if it fits: else 503 {"error":
#                                  "host_full"}, and the front's queue tries
#                                  again.
#
# The drain.
# Railway replaces a host copy by sending its first process SIGTERM, then
# SIGKILL after the service's draining time. agent.sh, the first process, makes
# HELIX_DRAIN_FILE on SIGTERM; the monitor sees it and the agent drains: it gives
# no session a worker (assign answers 503 "draining", and the front asks another
# copy), ends its spares, takes no new solve on a session's worker (410, so the
# front starts the solve on another copy), and ends each session's worker once
# its solve has ended and the front has stopped asking it for a minute (the
# front copies the results first). Once no worker is left, the agent exits. A
# solve still running when HELIX_DRAIN_SECONDS have passed is ended, with the
# reason "restart", which the front reports as HX-SITE-RESTARTED, not as
# memory; the agent answers for 30 s more so that the front can learn why.
#
# A worker is ended when it passes its memory limit, when its session has been
# idle for HELIX_WORKER_IDLE seconds with no solve running, or on release. Each
# worker starts with a high oom_score_adj (Linux), so that if the container
# runs out of memory, Linux stops a worker rather than this agent.
#
# Memory: each worker counts for what it holds, a worker still starting for
# HELIX_WORKER_START_MB, and a worker with an admitted solve for the larger of
# what it holds and the solve's expected peak, until the worker reports its job
# ended. The room is the host's memory less the margin, the agent and the
# workers so counted. A new worker (a spare, or one for a session) is started
# only when the room covers HELIX_WORKER_START_MB, and a solve that would fit
# without the idle spares ends them.

using HTTP
using JSON3
using Sockets

const ROOT = normpath(joinpath(@__DIR__, "..", ".."))

_env_int(name, default)   = something(tryparse(Int, get(ENV, name, "")), default)
_env_float(name, default) = something(tryparse(Float64, get(ENV, name, "")), default)

const HOST                = get(ENV, "HELIX_HOST", "127.0.0.1")
const PORT                = _env_int("HELIX_PORT", 2050)
const SECRET              = get(ENV, "HELIX_HOST_SECRET", "")
const SPARES              = _env_int("HELIX_SPARES", 1)
const MAX_WORKERS         = _env_int("HELIX_MAX_WORKERS", 6)
const WORKER_THREADS      = _env_int("HELIX_WORKER_THREADS", 2)
const WORKER_MEMORY_LIMIT = round(Int, _env_float("HELIX_WORKER_MEMORY_LIMIT", 12.0) * 2^30)
const WORKER_IDLE         = _env_int("HELIX_WORKER_IDLE", 1800)
const SYSIMAGE            = get(ENV, "HELIX_SYSIMAGE", "")
const FIRST_WORKER_PORT   = _env_int("HELIX_FIRST_WORKER_PORT", 23100)
const HOST_MEMORY_GB      = _env_float("HELIX_HOST_MEMORY_GB", 0.0)
const HOST_MARGIN         = _env_int("HELIX_HOST_MARGIN_MB", 1024) * 2^20
const WORKER_START        = _env_int("HELIX_WORKER_START_MB", 2500) * 2^20
const RESERVATION_GRACE   = 10         # seconds an admitted solve is held before its end is looked for
const MONITOR_INTERVAL    = 5          # seconds between memory and idle checks
const LOG_DIR             = mktempdir(; prefix = "helix_workers_")
const DRAIN_FILE          = get(ENV, "HELIX_DRAIN_FILE", "")
const DRAIN_SECONDS       = _env_int("HELIX_DRAIN_SECONDS",
    haskey(ENV, "RAILWAY_DEPLOYMENT_DRAINING_SECONDS") ?
        max(0, _env_int("RAILWAY_DEPLOYMENT_DRAINING_SECONDS", 0) - 60) : 1800)
const DRAIN_IDLE          = 60         # seconds a finished session's worker is kept while draining
const DRAIN_LINGER        = 30         # seconds the agent answers after ending a solve at the deadline
const RESTART_REASON      = "restart: Helix servers are restarting"
# The time limit always holds (Vasudeva, 2026-12-08). A solve stops at its next
# check after the limit; one inside a long call (a compile, a symbolic solve)
# reaches none. Its worker reports itself "stuck" (`/api/health`, 503) once
# HELIX_FORCE_END_GRACE seconds have passed beyond the limit (the workers get it
# as HELIX_JOB_STUCK_GRACE), and the monitor ends it. The front shows the
# limit's own message (HX-SITE-TIME-LIMIT) for the reason below.
const JOB_TIME_LIMIT      = _env_int("HELIX_JOB_TIME_LIMIT", 30 * 60)
const FORCE_END_GRACE     = _env_int("HELIX_FORCE_END_GRACE", 60)
const TIME_LIMIT_REASON   = "time limit: " * (JOB_TIME_LIMIT % 60 == 0 ?
    "$(JOB_TIME_LIMIT ÷ 60) minute$(JOB_TIME_LIMIT == 60 ? "" : "s")" : "$(JOB_TIME_LIMIT) seconds")
const DRAINING            = Ref(false)
const DRAIN_DEADLINE      = Ref(Inf)

# ── Workers ──────────────────────────────────────────────────────────────────

mutable struct Worker
    n         :: Int
    port      :: Int
    process   :: Base.Process
    state     :: Symbol                  # :starting | :ready | :ended
    session   :: Union{Nothing, String}
    started   :: Float64
    ready_at  :: Union{Nothing, Float64}
    last_used :: Float64                 # the last request forwarded to it
    memory    :: Int                     # bytes, at the last reading
    log_path  :: String
    reserved  :: Int                     # bytes held for an admitted solve, 0 when none
    reserved_at :: Float64
end

const WORKERS    = Worker[]                    # every worker not yet ended
const BY_SESSION = Dict{String, Worker}()
const ENDED      = Dict{String, String}()      # session → why its worker ended
const SIGNALLED  = Base.Process[]               # ended workers sent SIGTERM, not yet gone
const EXITING    = Ref(false)                   # the agent's exit has begun (`atexit`)
const LOCK       = ReentrantLock()
const COUNT      = Ref(0)

say(x...) = (println("[host] ", x...); flush(stdout))
_gb(b) = round(b / 2^30, digits = 2)

"Start a worker; it becomes a spare once its warm-up is done."
function start_worker!()
    lock(LOCK) do
        n    = (COUNT[] += 1)
        port = FIRST_WORKER_PORT + mod(n - 1, 1000)
        log_path = joinpath(LOG_DIR, "worker-$n.log")
        julia = joinpath(Sys.BINDIR, Base.julia_exename())
        sys   = isempty(SYSIMAGE) ? String[] : ["--sysimage=$SYSIMAGE"]
        # Two interactive threads keep the worker's own routes answering while
        # its solve compiles (server.jl, "HTTP.jl handles every connection").
        cmd = `$julia --startup-file=no --project=$ROOT $sys --threads=$WORKER_THREADS,2
               $(joinpath(@__DIR__, "server.jl")) --worker`
        cmd = addenv(cmd, "HELIX_HOST" => "127.0.0.1", "HELIX_PORT" => string(port),
                     "OPENBLAS_NUM_THREADS" => "1", "HELIX_JOB_TIME_LIMIT" => string(JOB_TIME_LIMIT),
                     "HELIX_JOB_STUCK_GRACE" => string(FORCE_END_GRACE),
                     "HELIX_AGENT_PID" => string(getpid()))
        io   = open(log_path, "w")
        proc = run(pipeline(cmd; stdout = io, stderr = io); wait = false)
        close(io)
        Sys.islinux() && try
            write("/proc/$(getpid(proc))/oom_score_adj", "1000")
        catch err
            say("worker $n: could not raise its oom_score_adj ($(sprint(showerror, err)))")
        end
        w = Worker(n, port, proc, :starting, nothing, time(), nothing, time(), 0, log_path, 0, 0.0)
        push!(WORKERS, w)
        say("worker $n: starting on port $port (log $log_path)")
        Threads.@spawn _await_ready(w)
        return w
    end
end

# A worker is ready when its server answers and its warm-up has finished
# (`solver` is "ready"; "failed" and "cold" also take solves, compiling as
# they run).
function _await_ready(w::Worker)
    while process_running(w.process) && w.state === :starting
        st = _worker_json(w, "/api/health")
        if st !== nothing && get(st, :solver, "") in ("ready", "failed", "cold")
            w.state    = :ready
            w.ready_at = time()
            say("worker $(w.n): ready after $(round(Int, w.ready_at - w.started)) s ($(st[:solver]))")
            return
        end
        sleep(1)
    end
end

"""
Is the worker's solve past the time limit and the grace (its `/api/health`
answers 503 "stuck", src/server/app.jl)? `false` when it does not answer.
"""
function _stuck(w::Worker)
    try
        r = HTTP.get("http://127.0.0.1:$(w.port)/api/health"; readtimeout = 5,
                     connect_timeout = 2, retry = false, status_exception = false)
        r.status == 503 && get(JSON3.read(r.body), :status, "") == "stuck"
    catch
        false
    end
end

"GET a worker route and parse its JSON, or `nothing` if the worker does not answer."
function _worker_json(w::Worker, path::String; timeout = 5)
    try
        r = HTTP.get("http://127.0.0.1:$(w.port)$path"; readtimeout = timeout,
                     connect_timeout = 2, retry = false, status_exception = false)
        r.status == 200 ? JSON3.read(r.body) : nothing
    catch
        nothing
    end
end

"""
End a worker: ask it to stop, and stop it after 10 s if it has not. A worker
sent SIGTERM while it compiles can hang in Julia's exit for good (seen
2026-12-08: the exit hooks wait on the compile the signal interrupted), so
the SIGKILL is not optional; the agent's own exit sends it too (`atexit`, below).
"""
function end_worker!(w::Worker, why::String)
    first = lock(LOCK) do
        w.state === :ended && return false
        w.state = :ended
        filter!(x -> x !== w, WORKERS)
        if w.session !== nothing
            delete!(BY_SESSION, w.session)
            ENDED[w.session] = why
        end
        push!(SIGNALLED, w.process)
        return true
    end
    first || return nothing
    say("worker $(w.n): ending ($why)")
    process_running(w.process) && kill(w.process)                 # SIGTERM
    Threads.@spawn begin
        sleep(10)
        process_running(w.process) && kill(w.process, Base.SIGKILL)
        lock(() -> filter!(p -> p !== w.process, SIGNALLED), LOCK)
    end
    return nothing
end

_spares() = count(w -> w.session === nothing && w.state in (:starting, :ready), WORKERS)

function top_up_spares!()
    (DRAINING[] || EXITING[]) && return
    lock(LOCK) do
        while _spares() < SPARES && length(WORKERS) < MAX_WORKERS && room_bytes() >= WORKER_START
            start_worker!()
        end
    end
end

"""
    assign!(session) -> Worker or nothing

The session's worker: the one it has, else a warm spare, else a spare still
warming up, else a new worker if the host has room. `nothing` when it has none.
"""
function assign!(session::String)
    DRAINING[] && return nothing
    w = lock(LOCK) do
        w = get(BY_SESSION, session, nothing)
        w === nothing || return w
        i = findfirst(x -> x.session === nothing && x.state === :ready, WORKERS)
        i === nothing && (i = findfirst(x -> x.session === nothing && x.state === :starting, WORKERS))
        w = i !== nothing ? WORKERS[i] :
            length(WORKERS) < MAX_WORKERS && room_bytes() >= WORKER_START ? start_worker!() : nothing
        w === nothing && return nothing
        w.session   = session
        w.last_used = time()
        BY_SESSION[session] = w
        delete!(ENDED, session)
        say("worker $(w.n): given to session $session")
        w
    end
    top_up_spares!()
    return w
end

# Memory a worker holds: on Linux its proportional share of the pages it
# uses (shared library and sysimage pages split among the workers that map
# them); on macOS its resident size (which leaves out compressed memory).
function memory_bytes(pid::Integer)
    if Sys.islinux()
        for (file, field) in (("smaps_rollup", "Pss:"), ("status", "VmRSS:"))
            path = "/proc/$pid/$file"
            isfile(path) || continue
            for line in eachline(path)
                startswith(line, field) &&
                    return 1024 * parse(Int, split(line)[2])
            end
        end
        return 0
    else
        out = try read(`ps -o rss= -p $pid`, String) catch; "" end
        return 1024 * something(tryparse(Int, strip(out)), 0)
    end
end

"The container's memory in use and its limit (Linux cgroup v2), or `nothing`."
function container_memory()
    cur, max = "/sys/fs/cgroup/memory.current", "/sys/fs/cgroup/memory.max"
    (isfile(cur) && isfile(max)) || return nothing
    lim = strip(read(max, String))
    return (used = parse(Int, strip(read(cur, String))),
            limit = lim == "max" ? nothing : parse(Int, lim))
end

"""
The memory the workers share: HELIX_HOST_MEMORY_GB when set, else the
container's limit, else this machine's memory.
"""
function host_memory()
    HOST_MEMORY_GB > 0 && return round(Int, HOST_MEMORY_GB * 2^30)
    cm = container_memory()
    cm !== nothing && cm.limit !== nothing && return cm.limit
    return Int(Sys.total_memory())
end

# What a worker counts for (the header's "Memory" paragraph).
_counted(w::Worker) = w.state === :starting ? max(w.memory, WORKER_START) : max(w.memory, w.reserved)

"""
    room_bytes(; w = nothing, need = 0) -> Int

The memory left for more: the host's, less the margin, the agent and every
worker as counted. With `w` and `need`: as if `w` held a solve needing `need`
bytes. Negative when over. Call with LOCK held when the answer decides.
"""
function room_bytes(; w = nothing, need = 0)
    used = memory_bytes(getpid()) + sum((_counted(x) for x in WORKERS if x !== w); init = 0)
    w === nothing || (used += max(w.memory, need))
    return host_memory() - HOST_MARGIN - used
end

function monitor_tick!(now::Float64 = time())
    EXITING[] && return nothing
    !DRAINING[] && !isempty(DRAIN_FILE) && isfile(DRAIN_FILE) && begin_drain!(now)
    for w in lock(() -> copy(WORKERS), LOCK)
        if !process_running(w.process)
            p = w.process
            end_worker!(w, p.termsignal != 0 ? "stopped by signal $(p.termsignal)" :
                           "exited (code $(p.exitcode))")
            continue
        end
        w.memory = memory_bytes(getpid(w.process))
        if w.reserved > 0 && now - w.reserved_at > RESERVATION_GRACE
            st = _worker_json(w, "/api/worker")
            if st !== nothing && get(st, :busy, true) === false
                w.reserved = 0
                say("worker $(w.n): its solve has ended ($(_gb(w.memory)) GB in use)")
            end
        end
        if w.memory > WORKER_MEMORY_LIMIT
            end_worker!(w, "memory: $(_gb(w.memory)) GB, above the limit of $(_gb(WORKER_MEMORY_LIMIT)) GB")
        elseif w.session !== nothing && w.state === :ready && JOB_TIME_LIMIT > 0 && _stuck(w)
            end_worker!(w, TIME_LIMIT_REASON)
        elseif w.session !== nothing && now - w.last_used > WORKER_IDLE
            st = _worker_json(w, "/api/worker")
            busy = st !== nothing && get(st, :busy, false) === true
            idle = round(Int, now - w.last_used)
            busy || end_worker!(w, "idle: no request for " *
                                   (idle < 120 ? "$idle s" : "$(idle ÷ 60) minutes"))
        end
    end
    DRAINING[] ? drain_tick!(now) : top_up_spares!()
    return nothing
end

"Start the drain (the header's paragraph): no new session or solve from now on."
function begin_drain!(now::Float64 = time())
    DRAINING[] = true
    DRAIN_DEADLINE[] = now + DRAIN_SECONDS
    say("draining: no new sessions; waiting up to $(DRAIN_SECONDS) s for running solves")
    return nothing
end

"Whether a worker has a solve admitted or running."
_busy(w::Worker) = w.reserved > 0 ||
    (w.session !== nothing && get(something(_worker_json(w, "/api/worker"), Dict()), :busy, false) === true)

"One step of the drain: end what is done; at the deadline end the rest; exit when none is left."
function drain_tick!(now::Float64 = time())
    late = now > DRAIN_DEADLINE[]
    for w in lock(() -> copy(WORKERS), LOCK)
        if w.session === nothing
            end_worker!(w, "the host is draining")
        elseif late
            end_worker!(w, RESTART_REASON)
        elseif now - w.last_used > DRAIN_IDLE && !_busy(w)
            end_worker!(w, RESTART_REASON)
        end
    end
    if isempty(lock(() -> copy(WORKERS), LOCK))
        late && sleep(DRAIN_LINGER)
        say("drained: no worker left; exiting")
        exit(0)
    end
    return nothing
end

function start_monitor!()
    Threads.@spawn while true
        sleep(MONITOR_INTERVAL)
        try
            monitor_tick!()
        catch err
            say("monitor: ", sprint(showerror, err))
        end
    end
end

# ── Routes ───────────────────────────────────────────────────────────────────

function _json(stream::HTTP.Stream, status::Int, body)
    HTTP.setstatus(stream, status)
    HTTP.setheader(stream, "Content-Type" => "application/json")
    startwrite(stream)
    write(stream, JSON3.write(body))
    return nothing
end

function status_body()
    now = time()
    ws = lock(() -> copy(WORKERS), LOCK)
    return Dict(
        "workers" => [Dict("n" => w.n, "state" => string(w.state), "session" => w.session,
                           "memory_bytes" => w.memory, "reserved_bytes" => w.reserved,
                           "idle_seconds" => round(Int, now - w.last_used)) for w in ws],
        "room_bytes"          => lock(() -> room_bytes(), LOCK),
        "host_memory"         => host_memory(),
        # The room with no worker at all: the largest solve this host can take.
        "capacity_bytes"      => host_memory() - HOST_MARGIN - memory_bytes(getpid()),
        "spares"              => count(w -> w.session === nothing && w.state === :ready, ws),
        "max_workers"         => MAX_WORKERS,
        "worker_memory_limit" => WORKER_MEMORY_LIMIT,
        "container_memory"    => container_memory(),
        "draining"            => DRAINING[],
    )
end

_session_from_body(stream::HTTP.Stream) = _session_of(_json_body(stream))
_json_body(stream::HTTP.Stream) = try JSON3.read(read(stream)) catch; nothing end
function _session_of(body)
    s = body isa AbstractDict ? get(body, :session_id, nothing) : nothing
    return s isa AbstractString && occursin(r"^[A-Za-z0-9_-]{1,64}$", s) ? String(s) : nothing
end

const FORWARDED_REQUEST_HEADERS  = ("content-type", "accept", "last-event-id")
const DROPPED_RESPONSE_HEADERS   = ("transfer-encoding", "connection", "content-length")

"""
Forward one request (its body already read) to the session's worker. The job
event stream (SSE) is passed on as it arrives; every other answer is passed on
whole.
"""
function forward(stream::HTTP.Stream, w::Worker, target::String, body::Vector{UInt8})
    req  = stream.message
    headers = [k => v for (k, v) in req.headers if lowercase(k) in FORWARDED_REQUEST_HEADERS]
    url = "http://127.0.0.1:$(w.port)$target"
    w.last_used = time()
    if occursin(r"^/api/jobs/[0-9a-f]+/events", target)
        HTTP.open(req.method, url, headers; readtimeout = 0, retry = false) do http
            r = startread(http)
            HTTP.setstatus(stream, r.status)
            for (k, v) in r.headers
                lowercase(k) in DROPPED_RESPONSE_HEADERS || HTTP.setheader(stream, k => v)
            end
            startwrite(stream)
            while !eof(http)
                write(stream, readavailable(http))
                flush(stream)
                w.last_used = time()
            end
        end
    else
        r = HTTP.request(req.method, url, headers, body; retry = false,
                         status_exception = false, readtimeout = 600)
        HTTP.setstatus(stream, r.status)
        for (k, v) in r.headers
            lowercase(k) in DROPPED_RESPONSE_HEADERS || HTTP.setheader(stream, k => v)
        end
        startwrite(stream)
        write(stream, r.body)
    end
    return nothing
end

# A worker still starting is not listening yet: wait for it (up to the
# warm-up's length) before forwarding.
function _wait_listening(w::Worker; timeout = 600)
    deadline = time() + timeout
    while time() < deadline && w.state !== :ended
        _worker_json(w, "/api/health"; timeout = 2) === nothing || return true
        sleep(1)
    end
    return false
end

# The secret compared in a time that does not depend on where the two differ.
function _secret_ok(given::AbstractString)
    a, b = codeunits(given), codeunits(SECRET)
    length(a) == length(b) || return false
    return reduce(|, (x ⊻ y for (x, y) in zip(a, b)); init = 0x00) == 0x00
end

function route(stream::HTTP.Stream)
    req    = stream.message
    target = req.target
    path   = HTTP.URI(target).path
    # The health check needs no secret and says only that the agent answers
    # (Railway's check at each deploy).
    req.method == "GET" && path == "/host/health" &&
        return _json(stream, 200, Dict("status" => "ok", "draining" => DRAINING[]))
    if !isempty(SECRET) && !_secret_ok(HTTP.header(req, "X-Helix-Secret", ""))
        return _json(stream, 403, Dict("error" => "forbidden"))
    end
    if req.method == "GET" && path == "/host/status"
        return _json(stream, 200, status_body())
    elseif req.method == "POST" && path == "/host/assign"
        s = _session_from_body(stream)
        s === nothing && return _json(stream, 400, Dict("error" => "missing or invalid session_id"))
        w = assign!(s)
        w === nothing && return _json(stream, 503, Dict("state" => DRAINING[] ? "draining" : "full"))
        return _json(stream, 200, Dict("state" => string(w.state), "worker" => w.n))
    elseif req.method == "POST" && path == "/host/release"
        body = _json_body(stream)
        s = _session_of(body)
        # The front's reason, for the log and the session's 410 (a Stop the
        # solve did not reach: "stopped: …"); else "released".
        why = body isa AbstractDict ? get(body, :reason, nothing) : nothing
        why = why isa AbstractString && !isempty(why) ? first(String(why), 200) : "released"
        w = s === nothing ? nothing : lock(() -> get(BY_SESSION, s, nothing), LOCK)
        w === nothing || end_worker!(w, why)
        return _json(stream, 200, Dict("released" => w !== nothing))
    elseif (m = match(r"^/host/s/([A-Za-z0-9_-]{1,64})(/.*)$", target)) !== nothing
        # The body is read before any answer, a refusal included: answering a
        # POST with its body unread breaks the connection (found 2026-11-05).
        body = read(stream)
        closeread(stream)
        session = String(m[1])
        w = lock(() -> get(BY_SESSION, session, nothing), LOCK)
        if w === nothing
            why = lock(() -> get(ENDED, session, "no worker"), LOCK)
            return _json(stream, 410, Dict("error" => "no_worker", "reason" => why))
        end
        is_solve = req.method == "POST" && HTTP.URI(String(m[2])).path == "/api/solve"
        if is_solve && DRAINING[]
            # A new solve goes to another host copy: the front starts it there.
            end_worker!(w, RESTART_REASON)
            return _json(stream, 410, Dict("error" => "no_worker", "reason" => RESTART_REASON))
        end
        _wait_listening(w) || return _json(stream, 503, Dict("error" => "worker_not_ready"))
        need_mb = tryparse(Int, HTTP.header(req, "X-Helix-Need-MB", ""))
        if is_solve && need_mb !== nothing
            room = lock(LOCK) do
                need = need_mb * 2^20
                r = room_bytes(; w, need)
                # A spare is a convenience: a solve that would fit without the
                # idle spares ends them, and the spares come back when there is
                # room again (top_up_spares!).
                spares = filter(x -> x.session === nothing, WORKERS)
                if r < 0 && r + sum(_counted, spares; init = 0) >= 0
                    for x in spares
                        r >= 0 && break
                        end_worker!(x, "making room for a solve")
                        r = room_bytes(; w, need)
                    end
                end
                r >= 0 && (w.reserved = need; w.reserved_at = time())
                r
            end
            room < 0 && return _json(stream, 503, Dict("error" => "host_full", "room_bytes" => room))
            say("worker $(w.n): solve admitted, $(need_mb) MB held ($(_gb(room)) GB left)")
        end
        return forward(stream, w, String(m[2]), body)
    end
    return _json(stream, 404, Dict("error" => "not found: $path"))
end

function handle(stream::HTTP.Stream)
    try
        route(stream)
    catch err
        e = err isa TaskFailedException ? err.task.exception : err
        e isa Base.IOError || say("request ", stream.message.target, ": ", sprint(showerror, e))
    end
    return nothing
end

# ── Start ────────────────────────────────────────────────────────────────────

# The agent's exit (the drain's end, SIGTERM, an error) ends every worker:
# SIGTERM, then SIGKILL for any still running 10 s later, those ended earlier
# included, whose own 10 s task ends with the agent.
# The monitor would run on meanwhile and start a spare to replace one ended
# here (found 2026-12-08: such a spare ran on, ownerless): EXITING stops it,
# and the list is read again before the SIGKILL.
atexit() do
    EXITING[] = true
    procs() = lock(() -> vcat([w.process for w in WORKERS], SIGNALLED), LOCK)
    foreach(p -> process_running(p) && kill(p), procs())
    t0 = time()
    while any(process_running, procs()) && time() - t0 < 10
        sleep(0.5)
    end
    foreach(p -> process_running(p) && kill(p, Base.SIGKILL), procs())
end

# Listening beyond this machine (Railway's private network) without the secret
# would let any service on that network reach the workers: refuse to start.
HOST in ("127.0.0.1", "::1", "localhost") || !isempty(SECRET) ||
    error("host_agent.jl: HELIX_HOST is $HOST, beyond this machine, and HELIX_HOST_SECRET is not set. " *
          "Set the secret (the front sends it), or listen on 127.0.0.1.")

const SERVER = HTTP.listen!(handle, HOST, PORT)
say("listening on $HOST:$PORT; spares $SPARES, at most $MAX_WORKERS workers, ",
    "$WORKER_THREADS threads each, memory limit $(_gb(WORKER_MEMORY_LIMIT)) GB, ",
    "host memory $(_gb(host_memory())) GB less $(_gb(HOST_MARGIN)) GB, ",
    "idle $(WORKER_IDLE) s, sysimage $(isempty(SYSIMAGE) ? "none" : SYSIMAGE); worker logs in $LOG_DIR")
top_up_spares!()
start_monitor!()
wait(SERVER)
