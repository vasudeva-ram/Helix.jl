# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# hosting.jl — where this server runs, and what follows from it (2026-10-02).
#
# The server is HOSTED unless it was started in local mode. `Helix.serve()`
# and `web/start.sh` start it so: the server is then the user's own, on
# their own machine, and a model's function file runs as it does in the REPL.
# A bare `web/backend/server.jl` — the Docker image, any external deployment —
# is hosted, and default-deny:
#   - a model file must stand alone: no `function_file:` (Julia code), no
#     `use:` (a path on the server's disk). Refused at /api/solve before a job
#     exists, and again by the parser itself under `Helix.HOSTED_SOLVE`.
#   - request bodies, the size of a loaded model file, the queue, the number
#     of solved models held, and each solve's run time are limited.
# In both modes: the function file's name must be a bare `.jl` file name (it
# is joined onto the job's folder), and finished jobs and idle sessions are
# swept on a timer.
#
# The limits are read from the environment; the defaults are placeholders
# until measurements of the hosting container set them.

# Everything below is read when the server STARTS (`Settings(mode; …)`, called
# by `run`), never while Helix is loaded or precompiled: a value read then
# would be the build machine's, stored in the package image.

_env_int(name, default) = something(tryparse(Int, get(ENV, name, "")), default)

"""
    Settings(mode; host, port, site_dir)

What one running server is: its mode (`:local`, the user's own machine;
`:worker`, a hosted server for one session, reached only through its host
agent, web/backend/host_agent.jl; `:hosted`), where it listens, the folder of
the built website, and its limits. The limits and the retention times are read
from the environment here; a local server has no limits beyond the queue's
size.
"""
struct Settings
    mode              :: String    # "local" | "worker" | "hosted"
    is_local          :: Bool
    is_worker         :: Bool
    host              :: String
    port              :: Int
    site_dir          :: String    # the built website ("" when there is none)
    # Hosted limits.
    max_request_bytes :: Int
    max_yaml_nodes    :: Int
    max_queued        :: Int       # the job queue holds 64
    max_sessions      :: Int
    job_time_limit    :: Int       # seconds; 0 = none
    # Past the time limit by this much, a solve that has not reached a stop
    # check (a hang inside a compile) marks the server unhealthy on /api/health.
    job_stuck_grace   :: Int
    # The memory watch (jobs.jl): a solve is stopped when the machine's
    # available memory falls below this many MB, before an overrun ends the
    # machine. Read from the container's cgroup
    # when it has a limit (the container shares the machine), else
    # /proc/meminfo; Linux only; set explicitly, it also runs elsewhere, on the
    # free memory Julia reports (for tests). 0 = no watch.
    memory_floor_mb   :: Int
    memory_floor_set  :: Bool
    # Retention, both modes (seconds).
    job_retention     :: Int
    session_idle      :: Int
    sweep_interval    :: Int
    # The results warm-up (app.jl): on a hosted worker only.
    results_warmup    :: Bool
end

function Settings(mode::Symbol; host::AbstractString, port::Integer, site_dir::AbstractString)
    mode in (:local, :worker, :hosted) ||
        error("Helix.Server: the mode is :local, :worker or :hosted, not $(repr(mode)).")
    lm, wm = mode === :local, mode === :worker
    return Settings(
        string(mode), lm, wm, String(host), Int(port), String(site_dir),
        lm ? typemax(Int) : _env_int("HELIX_MAX_REQUEST_BYTES", 256 * 1024),
        lm ? typemax(Int) : _env_int("HELIX_MAX_YAML_NODES", 50_000),
        lm ? 64 : _env_int("HELIX_MAX_QUEUED", 8),
        lm ? typemax(Int) : _env_int("HELIX_MAX_SESSIONS", 16),
        lm ? 0 : _env_int("HELIX_JOB_TIME_LIMIT", 30 * 60),
        _env_int("HELIX_JOB_STUCK_GRACE", 15 * 60),
        lm ? 0 : _env_int("HELIX_MEMORY_FLOOR_MB", 400),
        haskey(ENV, "HELIX_MEMORY_FLOOR_MB"),
        _env_int("HELIX_JOB_RETENTION", lm ? 24 * 3600 : 3600),
        _env_int("HELIX_SESSION_IDLE",  lm ? 24 * 3600 : 3600),
        _env_int("HELIX_SWEEP_INTERVAL", 300),
        wm && get(ENV, "HELIX_RESULTS_WARMUP", "1") != "0")
end

const _SETTINGS = Ref{Union{Nothing, Settings}}(nothing)

"The running server's settings (set by `run`)."
settings() = _SETTINGS[]::Settings

_kb(n) = "$(round(Int, n / 1024)) KB"

"The time limit in words: \"30 minutes\", \"20 seconds\"."
time_limit_text() = settings().job_time_limit % 60 == 0 ?
    "$(settings().job_time_limit ÷ 60) minute$(settings().job_time_limit == 60 ? "" : "s")" :
    "$(settings().job_time_limit) seconds"

# ── Refusals as HTTP responses ───────────────────────────────────────────────

"A registry message as JSON fields: `id`, `title` (the headline) and `message` (the body)."
function refusal_fields(id::Symbol; kwargs...)
    entry = Helix.registry_entry(id)
    return Dict{String, Any}(
        "id"      => Helix._registry_id(id),
        "title"   => something(Helix._render_headline(entry; kwargs...), ""),
        "message" => Helix._render_body(entry; kwargs...),
    )
end

"""
A refusal from the message registry as a JSON error response. `error` is the
message itself (what every route's callers already show); `id` and `title`
let the site lay it out as the registry does.
"""
function refusal_response(status::Int, id::Symbol; kwargs...)
    f = refusal_fields(id; kwargs...)
    f["error"] = f["message"]
    return json_response(status, f)
end

too_large_response(limit) = refusal_response(413, :HX_SITE_TOO_LARGE; limit)

# ── Request bodies ───────────────────────────────────────────────────────────

"""
The request's body as a JSON object, or `nothing` when it is not JSON or is
JSON of another kind (a list, a number): the routes read fields from it, and
answer 400 without one.
"""
function json_object(req::HTTP.Request)
    body = try JSON3.read(String(req.body)) catch; return nothing end
    return body isa JSON3.Object ? body : nothing
end

"""
    read_body_capped(stream) -> Union{Vector{UInt8}, Nothing, Symbol}

The request body; `nothing` when it is larger than the setting
`max_request_bytes` (the rest was read and dropped, so the refusal can be
answered); `:close` when it is larger than 16 times that, too large even to
drop — the caller
closes the connection without an answer. HTTP.jl requires the whole body to be
read before the response (`closeread` throws otherwise), and its `read(stream,
n)` returns one network read, not `n` bytes; hence the loop, in bounded reads
(a chunked body declares its own chunk sizes).
"""
function read_body_capped(stream::HTTP.Stream)
    settings().max_request_bytes == typemax(Int) && return read(stream)
    ceiling  = 16 * settings().max_request_bytes
    declared = tryparse(Int, HTTP.header(stream.message, "Content-Length", ""))
    (declared !== nothing && declared > ceiling) && return :close
    buf = IOBuffer()
    n   = 0
    while !eof(stream)
        chunk = readavailable(stream, 64 * 1024)
        n += length(chunk)
        n > ceiling && return :close
        n <= settings().max_request_bytes && write(buf, chunk)
    end
    return n > settings().max_request_bytes ? nothing : take!(buf)
end

# ── Model files ──────────────────────────────────────────────────────────────

"""
    yaml_entries(x, cap) -> Int

The entries of a loaded YAML document, counting a part that an alias reuses
once per use; stops counting past `cap`. A few hundred bytes of anchors and
aliases can stand for billions of entries, which every later walk of the
document would visit; the byte limit alone does not catch that.
"""
function yaml_entries(x, cap::Int, n::Base.RefValue{Int} = Ref(0))
    n[] += 1
    n[] > cap && return n[]
    if x isa AbstractDict
        for v in values(x)
            yaml_entries(v, cap, n) > cap && break
        end
    elseif x isa AbstractVector
        for v in x
            yaml_entries(v, cap, n) > cap && break
        end
    end
    return n[]
end

yaml_too_large(d) = settings().max_yaml_nodes != typemax(Int) && yaml_entries(d, settings().max_yaml_nodes) > settings().max_yaml_nodes

"Is `name` a bare Julia file name — no folder, no `..` — that can be joined onto a job's folder?"
function function_file_name_ok(name)
    name isa AbstractString || return false
    return !isempty(name) && basename(name) == name && !startswith(name, ".") &&
           endswith(name, ".jl") && !occursin('\\', name) && !occursin('/', name) &&
           !occursin('\0', name)
end

"""
    model_refusal(yaml) -> Union{Nothing, Tuple{Int, Symbol, NamedTuple}}

What this server refuses in a model file, whatever the queue: the HTTP status,
the registry id and its values. A file that does not load or lower is not
refused here: the job reports it, as a build would. /api/admit asks this when
a model is loaded into the workspace; /api/solve asks it again.
"""
function model_refusal(yaml::AbstractString)
    ncodeunits(yaml) > settings().max_request_bytes &&
        return (413, :HX_SITE_TOO_LARGE, (; limit = _kb(settings().max_request_bytes)))
    d = try YAML.load(yaml) catch; return nothing end
    yaml_too_large(d) && return (413, :HX_SITE_TOO_LARGE, (; limit = "$(settings().max_yaml_nodes) entries"))
    lowered = try Helix.lower_model_yaml(d) catch; return nothing end
    if !settings().is_local
        refusal = Helix.hosted_refusal(lowered)
        refusal === nothing || return (422, refusal...)
    end
    ff = lowered isa AbstractDict ? get(lowered, "function_file", nothing) : nothing
    (ff === nothing || function_file_name_ok(ff)) ||
        return (422, :HX_SITE_FUNCTION_FILE_NAME, (; file = string(ff)))
    return nothing
end

"""
    submit_refusal(yaml) -> Union{Nothing, HTTP.Response}

What /api/solve refuses before a job exists, as the response to send: the
model file (`model_refusal`), then a full queue.
"""
function submit_refusal(yaml::AbstractString)
    r = model_refusal(yaml)
    r === nothing || return refusal_response(r[1], r[2]; r[3]...)
    n_waiting = lock(() -> count(j -> j.status in (:queued, :running), values(JOBS)), JOBS_LOCK)
    n_waiting >= settings().max_queued && return refusal_response(503, :HX_SITE_BUSY; n = n_waiting)
    return nothing
end

"""
    POST /api/admit  {yaml} -> {admitted: true} | {admitted: false, id, title, message}

Would this server solve the model? The workspace asks when a model is loaded
or edited, so a refusal shows before Solve is pressed. The answer is 200
whenever the request itself can be read: a refusal is the content, not an
error.
"""
function handle_admit(req::HTTP.Request)
    body = json_object(req)
    body === nothing && return error_response(400, "Invalid JSON body")
    yaml = get(body, :yaml, nothing)
    yaml isa AbstractString || return error_response(400, "Missing field: yaml")
    r = model_refusal(yaml)
    r === nothing && return json_response(200, Dict("admitted" => true))
    f = refusal_fields(r[2]; r[3]...)
    f["admitted"] = false
    return json_response(200, f)
end

"""
Is the request addressed to this machine? Checked on a `--local` server only:
it runs function files, and a web page whose domain is made to resolve to
127.0.0.1 (DNS rebinding) would otherwise reach it as if same-origin.
"""
function host_ok(req::HTTP.Request)
    settings().is_local || return true
    h = HTTP.header(req, "Host", "")
    name = startswith(h, "[") ? first(split(h, "]")) * "]" : first(split(h, ":"))
    return lowercase(name) in ("127.0.0.1", "localhost", "[::1]")
end

"A session id the client chose: letters, digits, `-` and `_`, at most 64."
session_id_ok(s::AbstractString) = occursin(r"^[A-Za-z0-9_-]{1,64}$", s)

# ── Health ───────────────────────────────────────────────────────────────────

"""
Is the job runner stuck — a solve still running `job_stuck_grace` seconds past
the time limit, so it never reached a stop check? Hosted only (no limit
locally). /api/health answers 503 while it is.
"""
function runner_stuck(now::Float64 = time())
    settings().job_time_limit > 0 || return false
    lock(JOBS_LOCK) do
        any(j -> j.status === :running && j.started !== nothing &&
                 now - j.started > settings().job_time_limit + settings().job_stuck_grace, values(JOBS))
    end
end

# ── Retention ────────────────────────────────────────────────────────────────

"""
    sweep!(now) -> (jobs, sessions)

Forget finished jobs older than `job_retention` (their log and staged folder
are deleted), sessions idle longer than `session_idle`, and — hosted — the
least recently used sessions beyond `max_sessions`, each of which may hold a
solved model in memory. A session with a job queued or running is kept.
Returns how many of each were removed.
"""
function sweep!(now::Float64 = time())
    old_jobs = lock(JOBS_LOCK) do
        gone = [j for j in values(JOBS)
                if _terminal(j) && j.finished !== nothing && now - j.finished > settings().job_retention]
        foreach(j -> delete!(JOBS, j.id), gone)
        gone
    end
    for j in old_jobs
        rm(j.log_path; force = true)
        isempty(j.stage_dir) || rm(j.stage_dir; force = true, recursive = true)
    end
    busy = lock(JOBS_LOCK) do
        Set(j.session_id for j in values(JOBS) if j.status in (:queued, :running))
    end
    n_sessions = lock(SESSIONS_LOCK) do
        touched(s) = get(SESSIONS[s], :touched, 0.0)
        idle = [s for s in keys(SESSIONS) if !(s in busy) && now - touched(s) > settings().session_idle]
        foreach(s -> delete!(SESSIONS, s), idle)
        over = length(SESSIONS) - settings().max_sessions
        lru = over > 0 ?
            first(sort!([s for s in keys(SESSIONS) if !(s in busy)]; by = touched), over) :
            String[]
        foreach(s -> delete!(SESSIONS, s), lru)
        length(idle) + length(lru)
    end
    return (jobs = length(old_jobs), sessions = n_sessions)
end

function start_sweeper!()
    Threads.@spawn while true
        sleep(settings().sweep_interval)
        try
            r = sweep!()
            (r.jobs + r.sessions > 0) &&
                @info "Swept $(r.jobs) finished job(s) and $(r.sessions) session(s)."
        catch err
            @warn "Retention sweep failed" exception = (err, catch_backtrace())
        end
    end
end
