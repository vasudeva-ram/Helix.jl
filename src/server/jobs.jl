# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# jobs.jl — the job model: a solve as a background job.
#
# A solve is a background JOB: submitting returns an id immediately, the
# browser subscribes to the job's event stream, and leaving the tab does not
# stop the solve. Events are buffered with sequence numbers so a subscriber
# can replay from any point (SSE Last-Event-ID) — reconnects are lossless.
#
# Jobs run STRICTLY SERIALLY on one runner task: the symbolic layer
# (MTK/Symbolics) is not safe under concurrent solves, and the invariant is
# one symbolic task in flight, ever (the prefetch worker inside a solve is
# that one task). Queued jobs report their queue position.
#
# Stop solve (2026-08-28): POST /api/jobs/<id>/stop asks a job to stop. A
# queued job is retired on the spot; a running one is stopped cooperatively —
# the solve polls `Helix.SOLVE_CANCEL` at stage boundaries and heartbeat
# pokes and throws `SolveCancelled`, which the runner turns into the terminal
# `cancelled` status (the log gets the HX-RUN-STOPPED closer). The browser
# also stops the job it abandons when it submits a new one or resets.
#
# Event vocabulary (each event also carries "seq"):
#   status      {status: queued|running|done|failed|cancelled, queue_position?}
#   stage       {stage, title}                — stage began (SolveFlow enum)
#   stage_done  {stage, seconds}              — stage finished
#   stage_resume {stage, title, seconds}      — a finished stage runs on
#   message     {class, text, sub?, id?, indent, level, t, pre} — one CURATED
#               feed line of the Monitor: emitted by the flow/registry emitters
#               exactly where the REPL screen prints, via FLOW_EVENT_SINK.
#               class ∈ print|progress|info|warning|error|banner; id = the
#               HX-… registry id where one exists; level = 0 for a header,
#               1 for a sub-line of the header above it (the REPL indents
#               it); t = seconds since the job started.
#   search      {state, mode, iter, alpha, seconds, t} — a search's live
#               state (SolveFlow `_search_event`): state running|done; mode
#               iter (iter = the iteration under way, alpha < 1 while its
#               step is halved) or check (timed checks); seconds = time
#               already spent in the running unit. The REPL's live line.
#   activity    {compiling}                   — the solve starts or stops
#               compiling (`_watch_job`)
#   summary     {seconds, compile}            — the solve summary's two figures
#   log         {line}                        — one raw-log line, verbatim
#   converged   {converged, n_iterations, final_residual?} — read off the
#               transition's closing line (`_emit_line_events`)
#   ss_values   {var => value, ...}           — initial-SS values
#   results     {session_id, sequences, ...}  — final payload
#   error       {message, id?}
#   done        {}                            — terminal, stream closes
#
# The raw log: every job tees the solve's stdout to a per-job log file,
# retrievable during and after the run (GET /api/jobs/<id>/log) — the
# Monitor's "show the full log" view.

using Base.ScopedValues: with

# ── Job struct and registry ──────────────────────────────────────────────────

mutable struct SolveJob
    id         :: String
    session_id :: String
    yaml       :: String
    status     :: Symbol                    # :queued | :running | :done | :failed | :cancelled
    events     :: Vector{Dict{String, Any}} # append-only; events[i]["seq"] == i
    cond       :: Threads.Condition         # signals new events / status changes
    cancel     :: Base.RefValue{Bool}       # Helix.SOLVE_CANCEL for this job's solve
    stage      :: Union{Nothing, String}    # title of the stage in flight (for the closer)
    log_path   :: String
    stage_dir  :: String                    # the staged model files ("" until staged)
    timed_out  :: Base.RefValue{Bool}       # stopped by the hosted time limit, not the user
    out_of_mem :: Base.RefValue{Bool}       # stopped by the memory watch
    error      :: Union{Nothing, String}
    created    :: Float64
    started    :: Union{Nothing, Float64}
    finished   :: Union{Nothing, Float64}
end

SolveJob(id::String, session_id::String, yaml::String, log_path::String) =
    SolveJob(id, session_id, yaml, :queued, Dict{String, Any}[], Threads.Condition(),
             Ref(false), nothing, log_path, "", Ref(false), Ref(false), nothing, time(), nothing, nothing)

const JOBS      = Dict{String, SolveJob}()
const JOBS_LOCK = ReentrantLock()

# Per-process directory for job logs (and staged model files); made by `run`.
const JOBS_DIR = Ref("")

# A job id is all that the Monitor's log link and a job's routes need, so it is
# drawn from the system's random source, which cannot be predicted from other
# ids. Windows, where Helix serves only its own
# user's computer, keeps Julia's generator.
_new_job_id() = string(Sys.iswindows() ? rand(UInt64) :
                       only(reinterpret(UInt64, read("/dev/urandom", 8))), base = 16, pad = 16)

function get_job(job_id::String)
    lock(() -> get(JOBS, job_id, nothing), JOBS_LOCK)
end

"Create a job, register it, and enqueue it for the runner. Returns the job."
function submit_job!(yaml::String, session_id::String)
    id  = _new_job_id()
    job = SolveJob(id, session_id, yaml, joinpath(JOBS_DIR[], "job-$id.log"))
    touch(job.log_path)
    n_ahead = lock(JOBS_LOCK) do
        JOBS[job.id] = job
        count(j -> j.status in (:queued, :running) && j.id != job.id, values(JOBS))
    end
    push_event!(job, "status", Dict("status" => "queued", "queue_position" => n_ahead))
    put!(JOB_QUEUE[], job)
    return job
end

_terminal(job::SolveJob) = job.status in (:done, :failed, :cancelled)
# The job's last event, `done`, is in its buffer (call with job.cond held).
_done_pushed(job::SolveJob) = !isempty(job.events) && job.events[end]["type"] == "done"

"Jobs queued or running ahead of `job` (0 for the one in flight)."
function queue_position(job::SolveJob)
    lock(JOBS_LOCK) do
        count(j -> j.id != job.id && j.status in (:queued, :running) && j.created < job.created,
              values(JOBS))
    end
end

"""
    stop_job!(job) -> :cancelled | :stopping | <terminal status>

Ask a job to stop. Queued: retired immediately (terminal `cancelled`, the
runner skips it). Running: the cancel flag is raised and the solve stops at
its next check — the caller sees `:stopping`; the job's own events carry the
terminal status when it lands. Already finished: its status, unchanged.
"""
function stop_job!(job::SolveJob)
    outcome = lock(JOBS_LOCK) do
        if job.status === :queued
            job.status = :cancelled     # claimed here so the runner passes it by
            :cancelled
        elseif job.status === :running
            job.cancel[] = true
            :stopping
        else
            job.status
        end
    end
    outcome === :cancelled && _finish_job!(job, :cancelled)
    return outcome
end

"Append one event (assigning its seq) and wake every waiting subscriber."
function push_event!(job::SolveJob, type::String, data::Dict)
    ev = Dict{String, Any}(data)
    ev["type"] = type
    lock(job.cond) do
        ev["seq"] = length(job.events) + 1
        push!(job.events, ev)
        notify(job.cond; all = true)
    end
    return nothing
end

"""
    wait_events(job, after; timeout_s) -> (events, terminal)

Events with seq > `after`, blocking until at least one exists, the job reaches
a terminal state, or the timeout passes (for SSE keepalives). `terminal` is
true once the job's `done` event is in the buffer AND everything through the
end of the buffer has been returned.

Not the job's status: `_finish_job!` (and Stop on a queued job) sets the status
before it pushes the last events, and a reader that went by the status ended
the stream just before `done`, which then came only on the reconnect
(found 2026-11-05).
"""
function wait_events(job::SolveJob, after::Int; timeout_s::Real = 15.0)
    deadline = time() + timeout_s
    lock(job.cond) do
        while length(job.events) <= after && !_done_pushed(job)
            remaining = deadline - time()
            remaining <= 0 && break
            # Threads.Condition has no timed wait; a helper task re-notifies at
            # the deadline so keepalives flow even when the solve is quiet.
            waiter = Timer(_ -> lock(() -> notify(job.cond; all = true), job.cond), remaining)
            try
                wait(job.cond)
            finally
                close(waiter)
            end
        end
        evs = job.events[(after + 1):end]
        terminal = _done_pushed(job) && length(job.events) == after + length(evs)
        return (evs, terminal)
    end
end

# ── The runner: one task, strictly serial ────────────────────────────────────

# Made by `run` (a channel made while Helix precompiles would be stored in
# the package image).
const JOB_QUEUE = Ref{Channel{SolveJob}}()

function start_job_runner!()
    Threads.@spawn for job in JOB_QUEUE[]
        # Claim it: a job stopped while queued was retired by stop_job! and
        # must not run.
        claimed = lock(() -> job.status === :queued && (job.status = :running; true), JOBS_LOCK)
        claimed || continue
        try
            run_job!(job)
        catch err
            # run_job! handles its own errors; this catches runner-level bugs.
            @error "Job runner error" exception = (err, catch_backtrace()) job_id = job.id
            job.error  = sprint(showerror, err)
            _finish_job!(job, :failed)
        end
        return_memory!()
    end
end

"""
After a solve, hand back what the C allocator kept from its compile peak: a
full collection, then `malloc_trim` (Linux) or the macOS equivalent. Measured
2026-10-18 on Linux: about half of what a solve added (one-asset HANK
1.16 → 0.56 GB, labor search 2.59 → 1.12 GB) in 0.1 s, with compiled code
still reused. The results are already sent.
"""
function return_memory!()
    GC.gc(true)
    if Sys.islinux()
        ccall(:malloc_trim, Cint, (Csize_t,), 0)
    elseif Sys.isapple()
        ccall(:malloc_zone_pressure_relief, Csize_t, (Ptr{Cvoid}, Csize_t), C_NULL, 0)
    end
    return nothing
end

"Is a job queued or running?"
runner_busy() = lock(() -> any(j -> j.status in (:queued, :running), values(JOBS)), JOBS_LOCK)

function _finish_job!(job::SolveJob, status::Symbol)
    job.status   = status
    job.finished = time()
    push_event!(job, "status", Dict("status" => string(status)))
    push_event!(job, "done", Dict())
    return nothing
end

"Translate a SolveFlow event (NamedTuple) into a job event."
function _on_flow_event(job::SolveJob, ev::NamedTuple)
    if ev.kind === :stage_begin
        job.stage = ev.title
        push_event!(job, "stage", Dict("stage" => string(ev.stage), "title" => ev.title))
    elseif ev.kind === :stage_end
        push_event!(job, "stage_done",
            Dict("stage" => string(ev.stage), "seconds" => round(ev.seconds, digits = 2)))
    elseif ev.kind === :stage_resume
        # Model setup continues into solve_model's per-model compile: the stage
        # runs again (no new feed separator) and closes with the total.
        job.stage = ev.title
        push_event!(job, "stage_resume",
            Dict("stage" => string(ev.stage), "title" => ev.title,
                 "seconds" => round(ev.seconds, digits = 2)))
    elseif ev.kind === :message
        # The curated Monitor feed: the registry's `surface`
        # curation, shared with the REPL screen by construction.
        elapsed = job.started === nothing ? 0.0 : time() - job.started
        push_event!(job, "message", Dict(
            "class"  => string(ev.class),
            "text"   => ev.text,
            "sub"    => ev.sub,
            "id"     => ev.id,
            "indent" => ev.indent,
            "level"  => get(ev, :level, 0),
            "t"      => round(elapsed, digits = 1),
            # Pre-line protocol (TTY replace-in-place parity): `pre` flags an
            # open pre-line row; class `preline_clear` retires it client-side.
            "pre"    => get(ev, :pre, false),
        ))
    elseif ev.kind === :search
        # A search's live state (2026-11-21): the Monitor draws its live line
        # from these, as the REPL draws its own.
        elapsed = job.started === nothing ? 0.0 : time() - job.started
        push_event!(job, "search", Dict(
            "state"   => string(ev.state),
            "mode"    => string(ev.mode),
            "iter"    => ev.iter,
            "alpha"   => ev.alpha,
            "seconds" => round(ev.seconds, digits = 1),
            "t"       => round(elapsed, digits = 1),
        ))
    elseif ev.kind === :summary
        # The solve summary's two figures (HX-RUN-SUMMARY), for the Monitor.
        push_event!(job, "summary", Dict("seconds" => round(ev.seconds, digits = 1),
                                         "compile" => round(ev.compile, digits = 1)))
    end
    return nothing
end

"The machine's available memory in MB, or `nothing` where the watch does not run."
function available_memory_mb()
    settings().memory_floor_mb > 0 || return nothing
    if Sys.islinux()
        # In a container with a memory limit (cgroup v2), the container's own
        # figure: /proc/meminfo there describes the whole machine.
        cg = _cgroup_available_mb()
        cg === nothing || return cg
        for line in eachline("/proc/meminfo")
            startswith(line, "MemAvailable:") && return parse(Int, split(line)[2]) ÷ 1024
        end
    end
    # Elsewhere only when the floor was set by hand (tests): macOS keeps most
    # memory in caches, so its free figure would stop ordinary solves.
    return settings().memory_floor_set ? round(Int, Sys.free_memory() / 2^20) : nothing
end

"""
The memory left under the container's limit in MB: the limit less the memory
in use, not counting the file cache the kernel can drop (`inactive_file`), as
the kernel counts toward that limit. `nothing` without a cgroup v2 limit.
"""
function _cgroup_available_mb()
    dir = "/sys/fs/cgroup"
    try
        lim = strip(read(joinpath(dir, "memory.max"), String))
        lim == "max" && return nothing
        cur = parse(Int, strip(read(joinpath(dir, "memory.current"), String)))
        inactive = 0
        for line in eachline(joinpath(dir, "memory.stat"))
            startswith(line, "inactive_file ") && (inactive = parse(Int, split(line)[2]); break)
        end
        return (parse(Int, lim) - (cur - inactive)) ÷ 2^20
    catch
        return nothing
    end
end

"""
    _watch_job(job, running)

While `running[]`, once a second:

- **compiling.** Sample Julia's compile counter and tell the Monitor when the
  solve starts or stops compiling (`activity {compiling}`): on when at least a
  quarter of the last second went to compiling, off after five seconds below
  that (a solve alternates short compiles with work; three seconds made the
  Monitor flicker, 2026-10-31). The counter adds up every thread's compiling, so a background warm-up
  counts too. (While Helix used Enzyme, until 2026-11-01, no task ran at all
  during its compile — SolveFlow.jl, "No compile heartbeat, by design" — so the
  last sample before it, already "compiling", stood until it ended.)
- **the time limit** (hosted). When the solve has run for longer than
  `HELIX_JOB_TIME_LIMIT`, stop it the way Stop solve does, at its next check;
  it ends with HX-SITE-TIME-LIMIT. The watch runs on the interactive threads,
  so it keeps time while the solve's thread computes without yielding.
- **memory** (hosted). When the machine's available memory falls below
  `HELIX_MEMORY_FLOOR_MB`, stop the solve the way Stop solve does, at its next check;
  it ends with HX-SITE-OUT-OF-MEMORY. A solve inside a compile reaches no
  check, and an overrun there ends the machine: the front then ends the job
  with HX-SITE-WORKER-LOST.
"""
function _watch_job(job::SolveJob, running::Base.RefValue{Bool})
    compiling = false
    quiet = 0
    c0, w0 = Helix._compile_seconds_now(), time()
    while running[]
        sleep(1.0)
        running[] || break
        limit = settings().job_time_limit
        if limit > 0 && time() - job.started > limit && !job.timed_out[]
            job.timed_out[] = true
            job.cancel[] = true
        end
        mb = available_memory_mb()
        if mb !== nothing && mb < settings().memory_floor_mb && !job.out_of_mem[]
            @warn "Memory watch: $(mb) MB available, below $(settings().memory_floor_mb) MB; stopping the solve" job_id = job.id
            job.out_of_mem[] = true
            job.cancel[] = true
        end
        c1, w1 = Helix._compile_seconds_now(), time()
        busy = (c1 - c0) >= 0.25 * (w1 - w0)
        c0, w0 = c1, w1
        quiet = busy ? 0 : quiet + 1
        now = busy || (compiling && quiet < 5)
        if now != compiling
            compiling = now
            push_event!(job, "activity", Dict("compiling" => compiling))
        end
    end
    compiling && push_event!(job, "activity", Dict("compiling" => false))
    return nothing
end

function run_job!(job::SolveJob)
    job.status  = :running
    job.started = time()
    push_event!(job, "status", Dict("status" => "running"))

    local solved
    ok = false
    cancelled = false
    try
        tmp_yaml = _stage_model_files(job)

        # Tee the solve's stdout AND stderr: verbatim to the job's log file,
        # line-parsed into log/converged events. stderr matters because the
        # registry's info/warning blocks go through Julia's logger, which
        # writes there — without it the Monitor's full log lacked every
        # `┌ Info:` / `┌ Warning:` box the feed showed (found 2026-09-20 on
        # HX-SS-TALL-DROP). Julia 1.12's redirect only accepts Pipe/IOStream,
        # so route both through one real Pipe with a reader task.
        # (redirect_stdio is process-global — safe here only because jobs are
        # strictly serial and background tasks run under FLOW_QUIET.)
        stdout_pipe = Pipe()
        Base.link_pipe!(stdout_pipe; reader_supports_async = true, writer_supports_async = true)
        reader_task = Threads.@spawn _pump_job_output(job, stdout_pipe.out)
        # The hosted time limit is kept by the watch (`_watch_job`), on the
        # interactive threads, not by a `Timer` made here: a Timer's callback
        # runs in a task tied to the thread that made it, which is the thread
        # that then runs the solve.
        watching = Ref(true)
        watch_task = Threads.@spawn :interactive _watch_job(job, watching)
        try
            # HOSTED_SOLVE: on our servers the parser itself refuses a function
            # file and `use:` (the second wall behind /api/solve's check).
            with(Helix.FLOW_EVENT_SINK => ev -> _on_flow_event(job, ev),
                 Helix.SOLVE_CANCEL     => job.cancel,
                 Helix.HOSTED_SOLVE     => !settings().is_local) do
                redirect_stdio(; stdout = stdout_pipe, stderr = stdout_pipe) do
                    try
                        spec   = build_model(tmp_yaml)
                        solved = solve_model(spec)
                    catch e
                        Helix._is_cancelled(e) || rethrow()
                        # Stopped from the Monitor or by the time limit: the
                        # closer goes through the registry so the feed, the raw
                        # log and the model's own .helix.log all carry it, like
                        # every other closer.
                        cancelled = true
                        if job.out_of_mem[]
                            Helix.helix_print(:HX_SITE_OUT_OF_MEMORY)
                        elseif job.timed_out[]
                            Helix.helix_print(:HX_SITE_TIME_LIMIT; limit = time_limit_text())
                        else
                            Helix.helix_print(:HX_RUN_STOPPED)
                        end
                    end
                end
            end
        finally
            watching[] = false
            wait(watch_task)
            close(stdout_pipe.in)
            wait(reader_task)
        end
        if cancelled && job.out_of_mem[]
            job.error = Helix.helix_msg(:HX_SITE_OUT_OF_MEMORY)
            push_event!(job, "error", Dict("message" => job.error,
                                           "id" => "HX-SITE-OUT-OF-MEMORY"))
            return _finish_job!(job, :failed)
        end
        if cancelled && job.timed_out[]
            job.error = Helix.helix_msg(:HX_SITE_TIME_LIMIT; limit = time_limit_text())
            push_event!(job, "error", Dict("message" => job.error,
                                           "id" => "HX-SITE-TIME-LIMIT"))
            return _finish_job!(job, :failed)
        end
        cancelled && return _finish_job!(job, :cancelled)
        ok = true
    catch e
        job.error = sprint(showerror, e)
        if job.session_id == "warmup"
            # The boot warm-up submits a deliberately invalid model to compile
            # the submit → fail → events chain; its failure is the plan, not
            # an incident (2026-08-16 live pass: the stacktrace read as one).
            @debug "Warm-up job failed as designed" job_id = job.id
        else
            @error "Solve job failed" exception = (e, catch_backtrace()) job_id = job.id
        end
        push_event!(job, "error", Dict("message" => job.error))
    end

    ok || return _finish_job!(job, :failed)

    # Stop-on-SS-failure (HX-SS-SOLVE-STOPPED, settled 2026-08-13): the solve
    # returned the diagnostic SteadyStateResult instead of a SolvedModel — no
    # transition results exist. The raw log carries the warning blocks; the
    # results payload records the non-convergence, and the stored object lets
    # a later steady-state explorer inspect the floored point.
    if solved isa Helix.SteadyStateResult
        set_session_value!(job.session_id, :solved, solved)
        yaml_meta = try YAML.load(job.yaml) catch; Dict{Any, Any}() end
        push_event!(job, "results", Dict(
            "session_id"              => job.session_id,
            "solve_stopped"           => true,
            "model_name"              => get(yaml_meta, "name", "Model"),
            "converged"               => false,
            "distributions_available" => false,
            "n_iterations"            => nothing,
            "final_residual"          => nothing,
        ))
        return _finish_job!(job, :failed)
    end

    # Results assembly is the server-side Results stage: serialize, store for
    # the session (downloads + the plotting data layer), and emit the payload.
    push_event!(job, "stage", Dict("stage" => "results",
        "title" => String(Helix.SOLVE_STAGE_TITLES.results)))
    t0 = time()
    try
        set_session_value!(job.session_id, :solved, solved)
        push_event!(job, "ss_values", ss_to_dict(solved.steady_states.initial))
        # The diagnostics NamedTuple is method-shaped: perfect foresight carries
        # (converged, n_iterations, final_residual) from the NR loop;
        # perturbation is a direct linear solve and carries residual norms only.
        d = solved.diagnostics
        # Model identity for the Results header (name · method): read off the
        # job's own YAML — SequenceModel carries neither.
        yaml_meta = try YAML.load(job.yaml) catch; Dict{Any, Any}() end
        push_event!(job, "results", Dict(
            "session_id"              => job.session_id,
            "sequences"               => sequences_to_dict(solved),
            "variables"               => variables_meta(solved),
            "model_name"              => get(yaml_meta, "name", "Model"),
            "method"                  => get(get(yaml_meta, "solution", Dict()), "method", "perturbation"),
            "distributions_available" => true,
            "converged"               => hasproperty(d, :converged) ? d.converged : true,
            "n_iterations"            => hasproperty(d, :n_iterations) ? d.n_iterations : nothing,
            # Perfect foresight only: under perturbation there is no final
            # residual (‖ΔF₀‖ was sent here until 0.1.1; download_route.jl).
            "final_residual"          => hasproperty(d, :final_residual) ? d.final_residual : nothing,
        ))
        push_event!(job, "stage_done", Dict("stage" => "results",
            "seconds" => round(time() - t0, digits = 2)))
    catch e
        job.error = sprint(showerror, e)
        @error "Results serialization failed" exception = (e, catch_backtrace()) job_id = job.id
        push_event!(job, "error", Dict("message" => job.error))
        return _finish_job!(job, :failed)
    end
    return _finish_job!(job, :done)
end

# ── Model-file staging (moved from the old solve route) ──────────────────────

"""
Write the job's YAML (and, on a local server, any referenced function file) to
a folder of the job's own; return the YAML path. On our servers a function
file is refused here as well (hosting.jl), and in both modes its name must be
a bare `.jl` file name: it is joined onto the job's folder.
"""
function _stage_model_files(job::SolveJob)
    tmp_dir  = mktempdir(JOBS_DIR[]; prefix = "job-$(job.id)-")
    job.stage_dir = tmp_dir
    return _stage_files!(tmp_dir, job.yaml, job.session_id; log_path = job.log_path)
end

"""
The same for any folder: a solve's job (above) and the check of the Build page
(routes/build_route.jl) read the model from files staged in one way, so the
check sees the function file and the saved steady states that the solve will.
"""
function _stage_files!(tmp_dir::AbstractString, yaml::AbstractString, session_id;
                       log_path = nothing)
    tmp_yaml = joinpath(tmp_dir, "model.yaml")
    write(tmp_yaml, yaml)

    # A file that is not valid YAML is left to the build, which reports it
    # with its line (HX-PARSE-YAML-SYNTAX) on the Monitor and in the job's log.
    yaml_dict = try YAML.load(yaml) catch; nothing end
    yaml_dict isa AbstractDict || return tmp_yaml   # the build reports it
    # Top level, the only place the parser reads it (ModelParser.jl). (The
    # nested `file: {function_file: …}` form of an old builder was read here
    # until 2026-10-02 and staged a file the parser never included.)
    func_file_name = get(yaml_dict, "function_file", nothing)
    if !isnothing(func_file_name)
        settings().is_local ||
            Helix.helix_error(:HX_SITE_FUNCTION_FILE; file = string(func_file_name))
        function_file_name_ok(func_file_name) ||
            Helix.helix_error(:HX_SITE_FUNCTION_FILE_NAME; file = string(func_file_name))
        # The file chosen in the workspace under this name (store_route.jl).
        chosen = get_session_value(session_id, :function_files)
        func_content = chosen === nothing ? nothing : get(chosen, string(func_file_name), nothing)
        if !isnothing(func_content)
            write(joinpath(tmp_dir, func_file_name), func_content)
        else
            # Fallback: the tutorials that come with Helix.
            src = _find_function_file(func_file_name, yaml)
            if isnothing(src)
                @warn "Function file '$func_file_name' was not chosen in the workspace and is not one of the tutorials' files — the model may fail to load."
            else
                log_path === nothing ||
                    open(io -> println(io, "Function file: using $(relpath(src, pkgdir(Helix)))"),
                         log_path, "a")
                cp(src, joinpath(tmp_dir, func_file_name))
            end
        end
    end
    stage_session_stores!(tmp_dir, yaml_dict, session_id)   # store_route.jl
    return tmp_yaml
end

"""
Find a model's function file by name among the tutorials that come with Helix
(`tutorials/`). Several files can share a name, so the copy that sits
beside a YAML identical to the job's wins; otherwise the first match.
"""
function _find_function_file(name::AbstractString, yaml::AbstractString)
    candidates = String[]
    for (root, _, files) in walkdir(joinpath(pkgdir(Helix), "tutorials"))
        name in files && push!(candidates, joinpath(root, name))
    end
    isempty(candidates) && return nothing
    for c in candidates
        dir = dirname(c)
        for f in readdir(dir)
            endswith(lowercase(f), ".yaml") || continue
            read(joinpath(dir, f), String) == yaml && return c
        end
    end
    return first(candidates)
end

# ── stdout pump: log file + line events ──────────────────────────────────────

function _pump_job_output(job::SolveJob, from::IO)
    buffer = ""
    open(job.log_path, "a") do logf
        try
            while isopen(from) || bytesavailable(from) > 0
                chunk = String(readavailable(from))
                isempty(chunk) && (isopen(from) ? continue : break)
                write(logf, chunk)
                flush(logf)
                buffer *= chunk
                while (nl = findfirst('\n', buffer)) !== nothing
                    # nl-1 can land inside a multi-byte char (stage headers end
                    # in '─') — use prevind; nl+1 is safe ('\n' is one byte).
                    line   = nl == 1 ? "" : buffer[1:prevind(buffer, nl)]
                    buffer = buffer[(nl + 1):end]
                    # rstrip only: a sub-line's indent is its place in its
                    # group, and the full log keeps it (2026-11-21).
                    _emit_line_events(job, String(rstrip(line)))
                end
            end
            if !isempty(buffer)
                write(logf, buffer)
                flush(logf)
                _emit_line_events(job, String(rstrip(buffer)))
            end
        catch err
            # A dead pump silently loses the raw log — always surface it.
            @warn "Job output pump died — raw log truncated" exception = (err, catch_backtrace()) job_id = job.id
        end
    end
    return nothing
end

"""
Every non-empty line becomes a `log` event (the Monitor's "full log"). The
transition closers additionally become a `converged` event. (Until 2026-11-21
the heartbeat lines were scraped here into `ss_iterate` / `nr_iterate`
events; a search now reports its live state as `search` flow events, and its
rows reach the feed as `message` events.)
"""
function _emit_line_events(job::SolveJob, line::String)
    isempty(line) && return nothing
    push_event!(job, "log", Dict("line" => line))

    # Case-insensitive: Helix prints "✓ Converged" / "✗ Did not converge"
    # (the lowercase patterns of 2026-08 never matched).
    m = match(r"✓ converged\s+‖f‖\s*=\s*([\d.eE+\-]+)\s+\((\d+) iterations?, total search time:\s*([\d.]+)\s*s\)"i, line)
    if m !== nothing
        push_event!(job, "converged", Dict(
            "converged"      => true,
            "n_iterations"   => parse(Int, m[2]),
            "final_residual" => parse(Float64, m[1]),
        ))
        return nothing
    end

    m = match(r"✗ did not converge after (\d+) iterations? \(time elapsed:\s*([\d.]+)\s*s\)"i, line)
    if m !== nothing
        push_event!(job, "converged", Dict(
            "converged"      => false,
            "n_iterations"   => parse(Int, m[1]),
        ))
    end
    return nothing
end

# ── Result serialization (moved from the old solve route) ────────────────────

"""
    session_solved(session_id) -> (solved, nothing) | (nothing, response)

The session's solved model for the Results routes (figures, downloads), or the
response to send without one: the results have gone (HX-SITE-EXPIRED), or the
solve stopped at a steady state that did not converge. In that case the
session holds the diagnostic `SteadyStateResult`, which has no paths, and the
`results` event already said `converged: false`.
"""
function session_solved(session_id)
    solved = get_session_value(session_id, :solved)
    isnothing(solved) && return nothing, refusal_response(404, :HX_SITE_EXPIRED)
    solved isa SolvedModel ||
        return nothing, error_response(409, "This solve has no results: it stopped at a steady state that did not converge.")
    return solved, nothing
end

"Convert a SolvedModel's sequences NamedTuple to a plain Dict for JSON."
function sequences_to_dict(solved::SolvedModel)
    d = Dict{String, Vector{Float64}}()
    for (k, v) in pairs(solved.sequences)
        d[string(k)] = collect(Float64, v)
    end
    return d
end

"""
Σ-defined aggregate names: endogenous variables whose defining equation reads
`NAME = …Σ(…)…` — both user-written sigma equations (`C = Σ(c)`) and the
synthesized `Ls = Σ(_hh_agg_Ls)` form. These are THE distributional aggregates
in the model's own vocabulary (user ruling 2026-08-18).
"""
function sigma_defined_vars(solved::SolvedModel)
    out = Set{Symbol}()
    for eq in solved.model.equations
        parts = split(eq.text, "="; limit = 2)
        length(parts) == 2 || continue
        occursin("Σ(", parts[2]) || continue
        lhs = strip(parts[1])
        Base.isidentifier(lhs) && push!(out, Symbol(lhs))
    end
    return out
end

"""
Variable metadata for the Results rail: name, description, and
the AGGREGATES vs DISTRIBUTIONAL AGGREGATES split. The rail offers
aggregate-level series only (user ruling 2026-08-18): het-block variables
(`c`, `b`, … — `var_type` `:heterogeneous`/`:heterogeneous_policy`) never
enter it, and neither do underscore-internal names (internal names are
never listed). DISTRIBUTIONAL = the Σ-defined aggregates (`C = Σ(c)`,
`Ls = Σ(_hh_agg_Ls)`, …) — the uppercase names the YAML itself defines from
the distribution. Declaration order; any sequence key the variables tuple
does not know (defensive) is appended as an undescribed aggregate.
"""
function variables_meta(solved::SolvedModel)
    seq_keys = Set(keys(solved.sequences))
    sigma    = sigma_defined_vars(solved)
    seen     = Set{Symbol}()
    out      = Vector{Dict{String, Any}}()
    for v in solved.model.variables
        v.name in seq_keys || continue
        v.name in seen && continue
        push!(seen, v.name)   # het/internal names are seen-but-skipped, so the
                              # defensive loop below cannot re-add them
        startswith(String(v.name), "_") && continue
        v.var_type in (:heterogeneous, :heterogeneous_policy) && continue
        push!(out, Dict("name" => string(v.name),
                        "description" => v.description,
                        "distributional" => v.name in sigma))
    end
    for k in keys(solved.sequences)
        k in seen && continue
        startswith(String(k), "_") && continue
        push!(out, Dict("name" => string(k), "description" => "",
                        "distributional" => k in sigma))
    end
    return out
end

"Convert steady-state NamedTuples to a plain Dict for JSON."
function ss_to_dict(ss_nt)
    d = Dict{String, Float64}()
    for (k, v) in pairs(ss_nt.vars)
        d[string(k)] = Float64(v)
    end
    return d
end
