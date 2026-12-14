# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# SolveFlow.jl — the staged solve-pipeline spine.
#
# One stage list shared by the REPL printer, the per-solve log and the web
# Monitor's stage list. The STRUCTURE (which stage prints what, in what order)
# is the settled part; the wording of headers and completion lines may still
# change.
#
# Stage 0 (:prechecks) is declared but not yet wired: the pre-check suite runs
# web-only today and its checks predate the canon schema; it joins the pipeline
# when the suite is brought up to date and promoted into core.

using Base.ScopedValues: ScopedValue, with
using Logging: NullLogger, with_logger

# Task-scoped quiet mode: background work (the prefetch worker, Helix.prewarm)
# runs the same code paths as a foreground solve but must not write to the
# user's terminal or touch the user's stage-event log. Set via
# `with(FLOW_QUIET => true) do ... end`; inherited by child tasks.
const FLOW_QUIET = ScopedValue(false)
_flow_quiet() = FLOW_QUIET[]

# Task-scoped structured-event sink.
# When set, stage boundaries are ALSO published as NamedTuples to this callback
# — the web backend's job runner sets it to feed the Monitor's stage list. The
# print view stays authoritative for the REPL; the sink is a parallel channel,
# not a replacement. Quiet background tasks (prefetch worker, prewarm) inherit
# the sink but never emit: their stages are not the user's solve.
const FLOW_EVENT_SINK = ScopedValue{Union{Nothing, Function}}(nothing)

function _flow_emit(event::NamedTuple)
    sink = FLOW_EVENT_SINK[]
    (sink === nothing || _flow_quiet()) && return nothing
    try
        sink(event)
    catch err
        # A broken sink (e.g. a disconnected job consumer) must never kill the
        # solve; the print view and log are unaffected.
        @debug "FLOW_EVENT_SINK callback failed" exception = err
    end
    return nothing
end

# ── Cooperative cancellation ("Stop solve", 2026-08-28) ──────────────────────
# A running solve can be asked to stop by whoever launched it (the web job
# runner; a REPL user has Ctrl-C). The flag is task-scoped, so a REPL solve
# never pays for it, and child tasks (threaded sweeps, the prefetch worker)
# inherit it. It is POLLED, not enforced: the check runs at every stage
# boundary and at the heartbeat poke points the working thread already
# passes through (household sweeps, FD-Jacobian columns, ordered-pass slices,
# GMRES iterations, line-search trials, Richardson iterations) — the same
# granularity at which the Monitor's clock is kept honest. A compile stretch
# is not interruptible; the stop lands at the first check after it.
#
# `SolveCancelled` is a plain exception: swallow-all `catch` blocks in the
# search (the residual-eval fallbacks that turn a throw into 1e6) must let it
# through — see `_is_cancelled`, which also unwraps the task/composite
# wrappers a throw inside a threaded region arrives in.
struct SolveCancelled <: Exception end
Base.showerror(io::IO, ::SolveCancelled) = print(io, "SolveCancelled: the solve was stopped")

const SOLVE_CANCEL = ScopedValue{Union{Nothing, Base.RefValue{Bool}}}(nothing)

# Ctrl+C that landed in another task. Julia throws the InterruptException into
# whichever task runs on the main thread when the signal arrives. While the
# solve's own task waits (for the lock of the transition reduction, which a
# background worker builds during the steady-state search), that is the worker
# or the ticker of the live line; their `catch` took the exception and the
# solve went on to its end (found 2026-12-12 on a student's model). Such a task
# now notes the interrupt here, and the solve's task throws it at its next stop
# point. `_stop_on_interrupt` clears the note when a call begins.
const _USER_INTERRUPT = Threads.Atomic{Bool}(false)

"In a background task's `catch`: note a Ctrl+C for the solve's own task. True if `e` was one."
function _note_interrupt!(e)
    _is_interrupt(e) || return false
    _USER_INTERRUPT[] = true
    return true
end

"Throw `SolveCancelled` if the current solve has been asked to stop, or `InterruptException` if a Ctrl+C was noted by a background task; otherwise a no-op."
@inline function _cancel_check!()
    c = SOLVE_CANCEL[]
    (c !== nothing && c[]) && throw(SolveCancelled())
    if _USER_INTERRUPT[]
        _USER_INTERRUPT[] = false
        throw(InterruptException())
    end
    return nothing
end

# Ctrl+C in the REPL counts as a stop too (2026-12-12). Until then an
# `InterruptException` that arrived inside a residual evaluation was taken for
# a bad trial point: the point got the 1e6 penalty, Newton reported a singular
# Jacobian, the search went on with Levenberg–Marquardt and the solve returned
# "not converged" in place of stopping.
"Is `e` a `SolveCancelled` or an `InterruptException`, possibly wrapped by a task or composite exception?"
_is_cancelled(e) = e isa SolveCancelled || e isa InterruptException ||
    (e isa TaskFailedException && _is_cancelled(e.task.result)) ||
    (e isa CompositeException && any(_is_cancelled, e.exceptions)) ||
    (e isa LoadError && _is_cancelled(e.error))

# Ctrl+C at the entry functions (`build_model`, `solve_model`, and the three
# steps `get_steady_state`, `get_jacobian`, `solve_transition`): the call ends
# with the one line of HX-RUN-STOPPED and returns `nothing`, in place of
# Julia's `InterruptException` with its stack trace (Vasudeva, 2026-12-12). A
# stop asked by the server (`SolveCancelled`) is not caught here: the runner
# of the job takes it.
# For a `catch` that turns any exception into a fallback: a stop goes through.
# The stop may not be the exception caught. SymbolicUtils catches every error
# inside a rewrite rule and throws its own `RuleRewriteError` in its place, so
# a Ctrl+C during `Symbolics.symbolic_solve` arrived here as a failed rule and
# was read as "no closed form" (found 2026-12-12 on a student's model, with a
# stack taken while Ctrl+C was ignored). The exception it replaced is still in
# the task's chain of exceptions, which is searched too. Call it only from
# inside a `catch`.
function _pass_stop(e)
    _is_cancelled(e) && throw(e)
    for c in current_exceptions(; backtrace = false)
        _is_cancelled(c.exception) && throw(c.exception)
    end
    return nothing
end

_is_interrupt(e) = e isa InterruptException ||
    (e isa TaskFailedException && _is_interrupt(e.task.result)) ||
    (e isa CompositeException && any(_is_interrupt, e.exceptions)) ||
    (e isa LoadError && _is_interrupt(e.error))

function _stop_on_interrupt(f)
    _USER_INTERRUPT[] = false
    try
        return f()
    catch e
        _is_interrupt(e) || rethrow()
        _USER_INTERRUPT[] = false
        _flow_quiet() || println()      # off the line the search was writing
        helix_print(:HX_RUN_STOPPED)
        return nothing
    end
end

# ── Hosted solves (2026-10-02) ───────────────────────────────────────────────
# A server that solves model files sent to it from outside (the hosted site)
# runs each build with HOSTED_SOLVE set. The model file must then stand alone:
# a `function_file:` (Julia code) and a `use:` entry (a path on the server's
# disk) are refused before the build reads either (`hosted_refusal`,
# ModelParser.jl). The web server sets it unless started with `--local`; a
# REPL or script build never sees it.
const HOSTED_SOLVE = ScopedValue(false)

# Where `helix_error` leaves the id and the values of the message it throws,
# when a check of the model file is listening (`check_model`, CheckModel.jl).
const _CHECK_SINK = ScopedValue{Union{Nothing, Base.RefValue{Any}}}(nothing)

# ── The per-solve log file (location settled 2026-08-12) ─────────────────────
# One stable log file per model, next to its YAML: `<yaml-name>.helix.log`,
# OVERWRITTEN at each top-level run of that model (the log is a diagnostic of
# the latest run, not an archive — saved runs are the archive). A `build_model
# → first solve` pipeline is one run and shares the file; the step-by-step
# continuation calls (get_jacobian, solve_transition) append to the current
# log. `ENV["HELIX_LOG_DIR"]` overrides the directory (tests, the web server —
# whose staged YAMLs live under its job dir anyway); hand-built specs with no
# YAML fall back to `helix_logs/<name>.helix.log` under the working directory.
#
# Every registry message is teed here regardless of its `surface` —
# `surface = "log"` entries exist ONLY here. The Monitor's raw-log view and
# the REPL user's log file are the same artifact. Quiet background tasks
# (prefetch worker, prewarm) never touch the log: it records the user's
# solve, in the user's order.
#
# A log failure must never kill a solve: any I/O error disables the log for
# the run (@debug) and the solve continues.
const _FLOW_LOG_PATH = Ref{Union{Nothing, String}}(nothing)
const _FLOW_LOG_LOCK = ReentrantLock()

# The log LIFECYCLE: the log is open while a run is live
# and closes when the run ends — post-run emissions (plot errors, explorers,
# save/load) never log. _FLOW_LOG_PATH is the LIVE ref that gates writes;
# _FLOW_LOG_LAST remembers the most recent log file so `solve_log_path()`
# still locates it for reading after the run.
const _FLOW_LOG_LAST = Ref{Union{Nothing, String}}(nothing)

# spec → its log path, set at build_model from the YAML location. "The spec
# carries its log" without a ModelSpec field (the struct is immutable and
# constructed in many places). IdDict holds strong refs: entries live for the
# session — same lifetime class as the plan cache.
const _SPEC_LOG_PATHS = IdDict{Any, String}()

"Filesystem-safe slug for a model name used in a fallback log filename."
function _log_slug(label::AbstractString)
    slug = strip(replace(lowercase(strip(label)), r"[^a-z0-9._-]+" => "-"), '-')
    return isempty(slug) ? "model" : String(slug)
end

"""
    solve_log_path() -> Union{String, Nothing}

Path of the most recent run's log file (the last `build_model` /
`get_steady_state` / `solve_model` run), or `nothing` if no log has been
started in this session. The file lives next to the model's YAML as
`<yaml-name>.helix.log` and is overwritten at each run of that model
(`ENV["HELIX_LOG_DIR"]` overrides the directory).

The log records the RUN only: it closes when the run ends, so post-run
emissions (plot errors, explorers, save/load) are not appended. This
function keeps returning the file's path after the run for reading.
"""
solve_log_path() = _FLOW_LOG_LAST[]

"The live log path — non-`nothing` only while a run is in flight (writes and the `full trace:` line key off this)."
_live_log_path() = _FLOW_LOG_PATH[]

"Open `path` as the current log (truncating — a new run) and write the header."
function _log_open!(path::AbstractString, label::AbstractString)
    _flow_quiet() && return nothing
    lock(_FLOW_LOG_LOCK) do
        try
            mkpath(dirname(path))
            open(path, "w") do io
                println(io, "# Helix solve log — $(label) — $(Dates.now())")
            end
            _FLOW_LOG_PATH[] = String(path)
            _FLOW_LOG_LAST[] = String(path)
        catch err
            @debug "Could not start the solve log" exception = err
            _FLOW_LOG_PATH[] = nothing
        end
    end
    return nothing
end

"The log path a spec's runs use: HELIX_LOG_DIR override → registered YAML-adjacent path → cwd fallback."
function _log_path_for(spec, label::AbstractString)
    dir = get(ENV, "HELIX_LOG_DIR", nothing)
    dir !== nothing && return joinpath(dir, _log_slug(label) * ".helix.log")
    path = get(_SPEC_LOG_PATHS, spec, nothing)
    path !== nothing && return path
    return joinpath(pwd(), "helix_logs", _log_slug(label) * ".helix.log")
end

"Start the log for a YAML build: `<yaml-name>.helix.log` next to the YAML."
function _log_start_for_yaml!(yaml_path::AbstractString)
    _flow_quiet() && return nothing
    base = splitext(basename(yaml_path))[1]
    dir  = get(ENV, "HELIX_LOG_DIR", dirname(abspath(yaml_path)))
    _log_open!(joinpath(dir, base * ".helix.log"), base)
    return nothing
end

"Start a log in the fallback location (hand-built specs, direct helpers)."
function _log_start!(label::AbstractString)
    _flow_quiet() && return nothing
    dir = get(ENV, "HELIX_LOG_DIR", joinpath(pwd(), "helix_logs"))
    _log_open!(joinpath(dir, _log_slug(label) * ".helix.log"), label)
    return nothing
end

"Append one timestamped line (multi-line strings become one log line each) to the current solve log."
function _log_line(line::AbstractString)
    _flow_quiet() && return nothing
    path = _FLOW_LOG_PATH[]
    path === nothing && return nothing
    lock(_FLOW_LOG_LOCK) do
        try
            open(path, "a") do io
                stamp = Dates.format(Dates.now(), "HH:MM:SS.sss")
                for l in eachsplit(line, '\n')
                    println(io, stamp, " │ ", l)
                end
            end
        catch err
            @debug "Solve-log write failed" exception = err
        end
    end
    return nothing
end

# ── Line levels (2026-11-21, the grouped Monitor) ────────────────────────────
# Every printed line of a solve is a header (level 0) or a sub-line of the
# header above it (level 1). The level is decided HERE, where the line is
# printed, and travels with the line: the REPL indents a sub-line by `_SUB`,
# the feed event carries `level`, and the Monitor groups by it (a header
# carries the time stamp; its sub-lines do not). Neither side infers the
# structure from the text.
const _SUB = "      "

"The screen form of a line at `level`: a header as given, a sub-line indented by `_SUB`."
_leveled(line::AbstractString, level::Int) = level == 0 ? String(line) : _SUB * lstrip(line)

"""
    _flow_println(line; level = 0, class = :print)

println + tee to the solve log + one feed line — for stage-owned prose lines
not (yet) in the registry. `level = 1` prints `line` as a sub-line of the
header above it. `class = :banner` marks the model-name banner, which the
Monitor leaves out (the page header names the model).
"""
function _flow_println(line::AbstractString; level::Int = 0, class::Symbol = :print)
    _flow_quiet() && return nothing
    shown = isempty(line) ? String(line) : _leveled(line, level)
    println(shown)
    _log_line(shown)
    _emit_feed!(class, shown; level = level)
    return nothing
end

"""
    _emit_feed!(class, text; sub = nothing, id = nothing, indent = 0, level = 0, pre = false)

One curated Monitor-feed line through `FLOW_EVENT_SINK`, as a
`kind = :message` event. Emitted exactly where the REPL screen prints — the
feed and the screen share the registry's `surface` curation by construction.
`level` is the line's place in its group (0 header, 1 sub-line). Ephemeral
rendering (the live search line) stays out: a search announces itself with
`kind = :search` events instead (`_search_event`). Quiet tasks never emit.
"""
function _emit_feed!(class::Symbol, text::AbstractString;
                     sub::Union{Nothing, AbstractString} = nothing,
                     id::Union{Nothing, String} = nothing, indent::Int = 0,
                     level::Int = 0, pre::Bool = false)
    _flow_quiet() && return nothing
    _flow_emit((kind = :message, class = class, text = String(text),
                sub = sub === nothing ? nothing : String(sub),
                id = id, indent = indent, level = level, pre = pre))
    return nothing
end

"""
    _search_event(state; mode = :iter, iter = 0, alpha = 1.0, seconds = 0.0)

The live state of a search, for the Monitor (`kind = :search`). `state` is
`:running` or `:done`. A running search is either iterating (`mode = :iter`,
`iter` = the iteration under way, `alpha` < 1 while its line search has
halved the step) or reporting timed checks (`mode = :check`, for solvers
that do not report their iterations). `seconds` is the time already spent in
the running unit (the iteration, or the whole search for `:check`), so the
Monitor's clock starts at the right value. The REPL draws the same state as
its live line. Emitted from the working thread only.
"""
function _search_event(state::Symbol; mode::Symbol = :iter, iter::Int = 0,
                       alpha::Float64 = 1.0, seconds::Float64 = 0.0)
    _flow_quiet() && return nothing
    _flow_emit((kind = :search, state = state, mode = mode, iter = iter,
                alpha = alpha, seconds = seconds))
    return nothing
end

# ── Pipeline log continuity ──────────────────────────────────────────────────
# `build_model` marks the spec it produced and registers its YAML-adjacent
# log path; the FIRST solve of that same spec appends to the build's log — a
# build+solve pipeline is one run, one file. The mark is consumed by that
# solve; a later run of the same spec TRUNCATES the same file (overwrite-per-
# run semantics).
const _LOG_PENDING_BUILD = Ref{Any}(nothing)

"Mark `spec` as just-built: register its log path; its first solve continues the current log."
function _log_mark_build!(spec)
    _flow_quiet() && return nothing
    _LOG_PENDING_BUILD[] = spec
    _FLOW_LOG_PATH[] === nothing || (_SPEC_LOG_PATHS[spec] = _FLOW_LOG_PATH[])
    return nothing
end

"Continue the just-built spec's log, or start the spec's log over (a new run)."
function _log_continue_or_start!(spec, label::AbstractString)
    _flow_quiet() && return nothing
    if _LOG_PENDING_BUILD[] === spec
        # Consumed — same run. The build's log may be live (legacy path) or
        # suspended at the build boundary (lifecycle rule) — resume in append
        # mode from the spec's registered path either way.
        _LOG_PENDING_BUILD[] = nothing
        path = _FLOW_LOG_PATH[] !== nothing ? _FLOW_LOG_PATH[] :
               get(_SPEC_LOG_PATHS, spec, nothing)
        if path !== nothing
            _FLOW_LOG_PATH[] = path
            _FLOW_LOG_LAST[] = path
            return nothing
        end
    end
    _log_open!(_log_path_for(spec, label), label)
    return nothing
end

# ── The log lifecycle (settled 2026-08-16) ───────────────────────────────────
# The log records a RUN. Between the steps of one step-API run
# (get_steady_state → get_jacobian → solve_transition) it is SUSPENDED —
# closed to post-run emissions, resumable in append mode by the next step of
# the SAME run. When the run truly ends (solve_model / solve_transition
# return, or any entry point throws) it CLOSES: nothing to resume, and
# everything the user does afterwards is not the log's business.
const _LOG_SUSPENDED = Ref{Any}(nothing)    # (key, path) — single slot, one active run

"Suspend the live log at a step boundary; `key`'s next pipeline step resumes it."
function _log_suspend!(key = nothing)
    _flow_quiet() && return nothing
    p = _FLOW_LOG_PATH[]
    _LOG_SUSPENDED[] = (key === nothing || p === nothing) ? nothing : (key, p)
    _FLOW_LOG_PATH[] = nothing
    return nothing
end

"Resume `key`'s suspended log (append mode) for the next step of the same run."
function _log_resume!(key)
    _flow_quiet() && return nothing
    s = _LOG_SUSPENDED[]
    if s isa Tuple && s[1] === key
        _FLOW_LOG_PATH[] = s[2]
        _FLOW_LOG_LAST[] = s[2]
        _LOG_SUSPENDED[] = nothing
    end
    return nothing
end

"Close the run's log for good (run end, or an entry point threw)."
function _log_close!()
    _flow_quiet() && return nothing
    _FLOW_LOG_PATH[] = nothing
    _LOG_SUSPENDED[] = nothing
    return nothing
end

# ── The search heartbeat (2026-08-12; rebuilt 2026-11-21) ───────────────────
# A search is one group on the screen: its `Solver:` header, then sub-lines
# that show how it is going. Steady-state searches and the perfect-foresight
# search look the same; what the rows are depends on what the solver reports:
#   - solvers that report their iterations print one durable row per
#     iteration, `iter k   ‖F‖ = …   (t s)`, from `iter 0` (the starting
#     point): the perfect-foresight Newton loop, with any `solver:`, and the
#     steady-state `newton` and `lm` (one Jacobian per iteration);
#   - the steady-state `broyden` and `anderson` run inside NLsolve, which
#     reports residual evaluations only (several per iteration, line-search
#     probes included), so they print a durable check row every
#     _CHECK_SECONDS instead, with the best ‖F‖ so far.
# A long LM search thins its rows (Vasudeva, 2026-11-21): a row for each of
# its first _THIN_AFTER iterations, then one every _CHECK_SECONDS; the row of
# its last iteration always prints (a grinding LM runs up to 300 iterations).
# Under the rows, one live line names what is running and keeps its clock:
# `iter 3   (2 s)` or `searching   (14 s)`, redrawn every second in place on
# a TTY. Off a TTY (the web backend's pipe, CI, files) the live line does not
# print; the Monitor draws the same line from `kind = :search` events. A
# background ticker keeps the TTY clock moving (threaded sessions); the
# working thread's pokes and the solver's callbacks are the fallback, and the
# only place rows are printed. The raw per-evaluation trace stays in the log
# (HX-RUN-SS-EVAL / -LM-ITER).
const _HEARTBEAT_SECONDS = 1.0   # live-line redraw period (TTY)
const _CHECK_SECONDS     = 5.0   # check-row period (`:check` mode; thinned rows)
const _THIN_AFTER        = 20    # `thin` searches: a row per iteration up to this one

"""
    _fmt_norm(x) -> String

Compact ‖F‖ display (settled 2026-08-13): one decimal digit
everywhere — fixed inside `[0.1, 1000)` (`12.7`, `212.0`), one-decimal
scientific outside (`4.1e-10`, `1.2e6`). Display only: the log's per-eval
trace lines (HX-RUN-SS-EVAL / -LM-ITER) keep full precision.
"""
function _fmt_norm(x::Real)
    isfinite(x) || return string(x)
    x == 0 && return "0.0"
    ax = abs(x)
    0.1 <= ax < 1000 && return string(round(x; digits = 1))
    e = floor(Int, log10(ax))
    m = round(x / exp10(e); digits = 1)
    abs(m) >= 10.0 && (m /= 10.0; e += 1)   # 9.96 rounds up to 10.0
    return string(m, "e", e)
end

"The plural ending of a count's noun in a printed line: `\"\"` for 1, `\"s\"` otherwise."
_pl(n::Integer) = n == 1 ? "" : "s"

mutable struct SearchHeartbeat
    t0        :: Float64       # search start (the closers' "total search time" anchor)
    lastdraw  :: Float64       # last live-line redraw (TTY)
    latest    :: Float64       # most recent ‖F‖ from the solver's callback
    best      :: Float64       # best ‖F‖ of this phase (the check rows' figure)
    live      :: Bool          # an in-place line is currently on the terminal
    started   :: Bool          # this phase's first callback happened
    gen       :: Int           # bumped at close; orphans the phase's ticker task
    lock      :: ReentrantLock
    label     :: String        # non-empty → labeled mode: "<label>   (t s)"
    mode      :: Symbol        # :iter (a row per iteration) or :check (timed rows)
    iter      :: Int           # :iter — the iteration under way (0 = none yet)
    iter_t0   :: Float64       # :iter — when it started
    evals     :: Int           # residual evaluations since it started
    lastcheck :: Float64       # :check — when the last check row printed
    thin      :: Bool          # :iter — rows thin after _THIN_AFTER (LM)
    lastrow   :: Float64       # :iter — when the last row printed
    held      :: Union{Nothing, Tuple{Int, Float64, Float64}}   # a thinned row (k, ‖F‖, t)
end
SearchHeartbeat() = SearchHeartbeat(time(), 0.0, NaN, Inf, false, false, 0, ReentrantLock(),
                                    "", :check, 0, time(), 0, time(), false, 0.0, nothing)

"The live line: what is running, and its clock."
function _hb_live_line(hb::SearchHeartbeat)
    now = time()
    isempty(hb.label) || return _SUB * "$(hb.label)   ($(floor(Int, now - hb.t0)) s)"
    hb.mode === :iter && hb.iter >= 1 &&
        return _SUB * "iter $(hb.iter)   ($(floor(Int, now - hb.iter_t0)) s)"
    return _SUB * "searching   ($(floor(Int, now - hb.t0)) s)"
end

# Draw the live line, with hb.lock held. On a TTY only: elsewhere the live
# line does not print (the Monitor draws it from the `:search` events).
function _hb_draw!(hb::SearchHeartbeat)
    hb.lastdraw = time()
    stdout isa Base.TTY || return nothing
    print("\r\e[2K", _hb_live_line(hb))
    hb.live = true
    flush(stdout)
    return nothing
end

# Clear the live line so a durable row can take its place; with hb.lock held.
function _hb_clear!(hb::SearchHeartbeat)
    if hb.live
        print("\r\e[2K")
        flush(stdout)
        hb.live = false
    end
    return nothing
end

# Print one durable row (`f` prints it) above the live line; with hb.lock held.
function _hb_row!(f::Function, hb::SearchHeartbeat)
    _hb_clear!(hb)
    f()
    hb.started && _hb_draw!(hb)
    return nothing
end

# The ticker: redraws the TTY live line every second; exits when the phase
# closes (generation bump). It prints no rows and emits no events.
function _hb_ticker(hb::SearchHeartbeat, mygen::Int)
    try
        while true
            sleep(_HEARTBEAT_SECONDS)
            done = lock(hb.lock) do
                hb.gen == mygen || return true
                _hb_draw!(hb)
                false
            end
            done && return nothing
        end
    catch e
        _note_interrupt!(e) || rethrow()   # a Ctrl+C that landed here is the solve's
    end
    return nothing
end

# A check row when one is due (`:check` mode); with hb.lock held.
function _hb_check_due!(hb::SearchHeartbeat)
    (hb.mode === :check && isempty(hb.label) && isfinite(hb.best)) || return nothing
    time() - hb.lastcheck >= _CHECK_SECONDS || return nothing
    hb.lastcheck = time()
    _hb_row!(hb) do
        helix_print(:HX_RUN_SS_CHECK; level = 1, norm = _fmt_norm(hb.best),
                    t = round(time() - hb.t0, digits = 1))
    end
    return nothing
end

"""
    _heartbeat!(hb, nF)

Feed one residual evaluation's ‖F‖. The first call starts the phase (the live
line, its ticker, the Monitor's `:search` event); later calls print a check
row when one is due (`:check` mode).
"""
function _heartbeat!(hb::SearchHeartbeat, nF::Float64)
    _flow_quiet() && return nothing
    lock(hb.lock) do
        hb.latest = nF
        hb.evals += 1
        isfinite(nF) && nF < hb.best && (hb.best = nF)
        if !hb.started
            hb.started   = true
            hb.lastcheck = time()
            _SS_HB_ACTIVE[] = hb
            _search_event(:running; mode = hb.mode, seconds = time() - hb.t0)
            _hb_draw!(hb)
            Threads.nthreads() > 1 && stdout isa Base.TTY && Threads.@spawn _hb_ticker(hb, hb.gen)
        else
            _hb_check_due!(hb)
            Threads.nthreads() <= 1 && time() - hb.lastdraw >= _HEARTBEAT_SECONDS && _hb_draw!(hb)
        end
    end
    return nothing
end

"""
    _ss_iter!(hb, nF)

An iterating steady-state solver (`newton`, `lm`; `hb.mode === :iter`) starts
an iteration at a point with ‖F‖ = `nF` (its Jacobian call): print the row of
the iteration that just ended (`iter 0` for the starting point), then start
the new iteration's clock.
"""
function _ss_iter!(hb::SearchHeartbeat, nF::Float64)
    _flow_quiet() && return nothing
    hb.mode === :iter || return nothing
    lock(hb.lock) do
        k = hb.iter
        t = round(time() - hb.iter_t0, digits = 1)
        if hb.thin && k > _THIN_AFTER && time() - hb.lastrow < _CHECK_SECONDS
            hb.held = (k, nF, t)   # thinned; printed at the end if it is the last
        else
            hb.held = nothing
            _hb_row!(hb) do
                if k == 0
                    helix_print(:HX_RUN_SS_ITER0; level = 1, norm = _fmt_norm(nF))
                else
                    helix_print(:HX_RUN_SS_ITER; level = 1, i = k, norm = _fmt_norm(nF), t = t)
                end
            end
            hb.lastrow = time()
        end
        hb.iter    = k + 1
        hb.iter_t0 = time()
        hb.evals   = 0
        _search_event(:running; mode = :iter, iter = hb.iter)
    end
    return nothing
end

"""
    _ss_search_end!(hb, nF)

Before the ✓/✗ closer of an iterating search: the row of its last iteration,
with the search's final ‖F‖, if the search `moved` after its last Jacobian
call (the caller compares the points). A search that stopped where it last
asked for a Jacobian (converged there, or LM's rejected trial steps) printed
its last row there, and prints none here. A search that never asked for a
Jacobian prints its `iter 0` row here, as the perfect-foresight search does
(2026-11-21). A last row that thinning held back (LM) prints here.
"""
function _ss_search_end!(hb::SearchHeartbeat, nF::Float64; moved::Bool = true)
    _flow_quiet() && return nothing
    hb.mode === :iter || return nothing
    lock(hb.lock) do
        (hb.started && hb.iter >= 0) || return nothing
        _hb_clear!(hb)
        if hb.iter == 0
            helix_print(:HX_RUN_SS_ITER0; level = 1, norm = _fmt_norm(nF))
        elseif moved
            helix_print(:HX_RUN_SS_ITER; level = 1, i = hb.iter, norm = _fmt_norm(nF),
                        t = round(time() - hb.iter_t0, digits = 1))
        elseif hb.held !== nothing
            # The last iteration's row was thinned: it prints now.
            k, f, t = hb.held
            helix_print(:HX_RUN_SS_ITER; level = 1, i = k, norm = _fmt_norm(f), t = t)
        end
        hb.held = nothing
        hb.iter = -1   # printed: a second call (an error path) prints nothing
    end
    return nothing
end

"""
Start a labeled heartbeat phase (no norm feed — the live line is `<label>
(t s)`). Unused since the Enzyme removal (2026-11-01); kept for a phase that
has only a clock to show. `_heartbeat_close!` ends it.
"""
function _heartbeat_start!(hb::SearchHeartbeat, label::String)
    _flow_quiet() && return nothing
    lock(hb.lock) do
        hb.label = label
        hb.t0    = time()
        if !hb.started
            hb.started = true
            _SS_HB_ACTIVE[] = hb
            _search_event(:running; mode = :check)
            _hb_draw!(hb)
            Threads.nthreads() > 1 && stdout isa Base.TTY && Threads.@spawn _hb_ticker(hb, hb.gen)
        end
    end
    return nothing
end

# ── No compile heartbeat, by design (settled 2026-08-14) ────────────────────
#
# (Written while Helix used Enzyme, until 2026-11-01.) There is deliberately
# NO live elapsed line during the Enzyme compile: while
# any thread is inside Enzyme codegen, the runtime keeps the world stopped or
# GC-pending for most of the stretch, so no in-process ticker can tick.
# Measured, all three designs: (1) an ordinary task (sleep + println) freezes
# for the whole stretch; (2) a raw ccall-only loop that skips safepoints DOES
# tick — and deadlocks the process (main parked forever in
# jl_gc_wait_for_the_world while the loop span on); (3) the same loop with an
# explicit jl_gc_safepoint poll is safe but freezes exactly like (1). A live
# tick would need a CHILD PROCESS (immune to the parent's world-stop) —
# deferred; the HX-JAC-ENZCOMP info block states the expected 2-3 minutes,
# and the ✓ compile line reports the real cost afterwards. The web Monitor is
# unaffected (the browser's own clock keeps its elapsed display live).

"""
End the current search phase: stop its ticker, clear the live line, and tell
the Monitor the search is done. Idempotent (the error paths call it again).
The next phase (e.g. the LM fallback) restarts cleanly.
"""
function _heartbeat_close!(hb::SearchHeartbeat)
    _flow_quiet() && return nothing
    was_running = lock(hb.lock) do
        running    = hb.started
        hb.gen    += 1        # ticker sees a new generation and exits
        hb.started = false
        hb.iter    = 0
        hb.evals   = 0
        hb.best    = Inf
        hb.lastrow = 0.0
        hb.held    = nothing
        _hb_clear!(hb)
        running
    end
    _SS_HB_ACTIVE[] === hb && (_SS_HB_ACTIVE[] = nothing)
    was_running && _search_event(:done)
    return nothing
end

# The active search heartbeat, poked from inside the compute path (household
# sweeps, ordered-pass slices, FD Jacobian columns). The ticker task cannot
# tick while every thread is busy — the threaded KKT sweeps of a large model
# occupy all of them for the whole FD Jacobian (11 full household solves,
# 15+ min on a 25,200-cell model: the line froze while the solve was healthy)
# — and it cannot exist at all on `-t 1`. The WORKING thread can always print
# between its own steps, so these pokes are the callback-granularity fallback
# (the transition heartbeat's `_tr_hb_poke!` precedent). Solves are strictly
# serial, so one Ref suffices.
const _SS_HB_ACTIVE = Ref{Union{Nothing, SearchHeartbeat}}(nothing)

"From the compute path: print a check row if one is due, and redraw a stale live line."
function _ss_hb_poke!()
    _cancel_check!()   # the poke points are also the stop points
    hb = _SS_HB_ACTIVE[]
    hb === nothing && return nothing
    _flow_quiet() && return nothing
    now = time()
    (now - hb.lastdraw < _HEARTBEAT_SECONDS && now - hb.lastcheck < _CHECK_SECONDS) && return nothing
    lock(hb.lock) do
        hb.started || return nothing
        _hb_check_due!(hb)
        time() - hb.lastdraw >= _HEARTBEAT_SECONDS && _hb_draw!(hb)
    end
    return nothing
end

"Display name of a steady-state solver, for the `solver:` line."
_solver_display(s::Symbol) = s === :lm ? "LM" :
                             s === :newton ? "Newton" :
                             s === :broyden ? "Broyden" :
                             s === :anderson ? "Anderson" : String(s)

const SOLVE_STAGE_TITLES = (
    prechecks        = "Pre-checks",
    model_setup      = "Model setup",
    ss_initial       = "Initial steady state",
    ss_ending        = "Ending steady state",
    jacobian         = "Jacobian",
    transition_solve = "Transition solve",
    results          = "Results",
)

# Per-run stage timings, reset at each top-level entry point (build_model,
# get_steady_state, solve_model). Later consumers: SolvedModel diagnostics,
# the per-solve log file, the Monitor's per-stage times.
const _STAGE_EVENTS = Vector{@NamedTuple{stage::Symbol, seconds::Float64}}()
const _STAGE_LOCK   = ReentrantLock()

# Quiet runs touch neither: the maxlog reset used to run for them too, so the
# prewarm cleared a visible run's counts mid-run and a capped message repeated.
_stage_reset!() = (_flow_quiet() ||
                   (lock(() -> empty!(_STAGE_EVENTS), _STAGE_LOCK); _feed_maxlog_reset!());
                   nothing)

# ── The solve summary's times ────────────────────────────────────────────────
# Wall and compile seconds of the run, added up stage by stage. The compile
# figure is Julia's own counter, read at each stage's start and end, with two
# corrections, measured on Krusell–Smith on 2026-10-29 (cold 116–165 s, warm
# repeat 4.6 s):
#   • the counter adds up every thread's compiling (the background warm-up
#     included), so within a stage it can exceed the wall clock: each stage's
#     share is capped at its wall seconds;
#   • it missed part of Enzyme's compiling (Helix used Enzyme until
#     2026-11-01): the Jacobian stage counts at least Helix's own timer
#     (`_JAC_COMPILE_SECONDS`, now only the wait for the warm-up), and the
#     solver preparation (`_entry_preline!`) counts whole.
# The result came within 5–7% of the true compile time (wall minus the warm
# repeat), hence "about" on screen. A computing figure is NOT printed: the
# remainder overstated it 2.5–3× (compiling is spread through the stages).
# The build's model setup is held apart until the solve that follows takes it
# (as `_LAST_MODEL_SETUP_SECONDS` is).
_compile_seconds_now() = Base.cumulative_compile_time_ns()[1] / 1e9
const _STAGE_COMPILE_T0 = Ref(0.0)
const _SETUP_TIMES      = Ref((seconds = 0.0, compile = 0.0))
const _RUN_TIMES        = Ref((seconds = 0.0, compile = 0.0))

_capped_compile(c0::Float64, dt::Float64) = clamp(_compile_seconds_now() - c0, 0.0, dt)
_run_times_add!(dt::Float64, dc::Float64) =
    (_RUN_TIMES[] = (seconds = _RUN_TIMES[].seconds + dt, compile = _RUN_TIMES[].compile + dc))

"""
`3.4 s`, `42 s`, `1 min 05 s`: a duration for the solve summary.
"""
function _fmt_duration(s::Float64)
    s < 10 && return "$(round(s, digits = 1)) s"
    s < 60 && return "$(round(Int, s)) s"
    m, r = divrem(round(Int, s), 60)
    return "$m min $(lpad(r, 2, '0')) s"
end

"The solve summary (HX-RUN-SUMMARY, -SUMMARY-COMPILE): two sub-lines of `Model solved.`."
function _print_solve_summary()
    _flow_quiet() && return nothing
    t = _RUN_TIMES[]
    helix_print(:HX_RUN_SUMMARY; level = 1, total = _fmt_duration(t.seconds))
    helix_print(:HX_RUN_SUMMARY_COMPILE; level = 1,
                compile = t.compile >= 1.0 ? _fmt_duration(t.compile) : "0 s")
    # The same two figures for the site's Monitor, which shows them apart.
    _flow_emit((kind = :summary, seconds = t.seconds, compile = t.compile))
    return nothing
end

"Record and print the stage header; returns the stage's start time."
function _stage_begin(stage::Symbol)::Float64
    _cancel_check!()   # a stop lands at the latest at the next stage boundary
    _flow_quiet() && return time()
    _STAGE_COMPILE_T0[] = _compile_seconds_now()
    title = getproperty(SOLVE_STAGE_TITLES, stage)
    header = string("── ", title, " ", "─"^max(0, 44 - length(title)))
    println(header)
    flush(stdout)
    _log_line(header)
    _flow_emit((kind = :stage_begin, stage = stage, title = String(title)))
    return time()
end

"Record the stage's elapsed seconds; optionally print the closing `done` line."
function _stage_end(stage::Symbol, t0::Float64; print_done::Bool = false)
    dt = time() - t0
    _flow_quiet() && return dt
    stage === :model_setup && (_LAST_MODEL_SETUP_SECONDS[] = dt)
    dc = _capped_compile(_STAGE_COMPILE_T0[], dt)
    stage === :jacobian && (dc = max(dc, min(_JAC_COMPILE_SECONDS[], dt)))
    stage === :model_setup ? (_SETUP_TIMES[] = (seconds = dt, compile = dc)) :
                             _run_times_add!(dt, dc)
    lock(() -> push!(_STAGE_EVENTS, (stage = stage, seconds = dt)), _STAGE_LOCK)
    if print_done
        println("done ($(round(dt, digits=1)) s)")
    end
    # The log always records the stage end, even when the screen shows no
    # closing line (the next stage header implies it there).
    _log_line("── $(getproperty(SOLVE_STAGE_TITLES, stage)) done ($(round(dt, digits=1)) s)")
    flush(stdout)
    _flow_emit((kind = :stage_end, stage = stage, seconds = dt))
    return dt
end

"Copy of the current run's stage timings, in completion order."
stage_events() = lock(() -> copy(_STAGE_EVENTS), _STAGE_LOCK)

# ── Stage-owned reduction summaries ──────────────────────────────────────────
# These lines used to live in the build_model banner; each now prints in the
# stage that makes the object.

"""
Truncate an on-screen variable list (a display rule shared by every stage):
at most `limit` names, then `… (+N more, see log)`. Call sites log the
full list when truncation happens.
"""
function _fmt_var_list(vars; limit::Int = 6)
    v = collect(vars)
    length(v) <= limit && return join(v, ", ")
    return join(v[1:limit], ", ") * " … (+$(length(v) - limit) more, see log)"
end

# ── The build banner (settled 2026-08-16: banner-first) ──────────────────────
# Printed at the PRE-COMPILE point inside build_model_from_yaml, from raw
# parse data (no ModelSpec exists yet) — the user sees the model census
# instantly, then the compile pre-line/✓. Flow-owned
# furniture: no HX ids; _flow_println mirrors every line to the log.
# Internal nomenclature (EGM strategies, stage numbers) is banned from the
# screen — the per-branch detail lives in the log (HX-RUN-BUILD-BRANCH).

# Branch count of the most recent het-block compile, for the ✓ closer.
# ModelParser resets to 1 pre-compile; the branching compiler overwrites.
const _LAST_HET_BRANCHES = Ref(1)

function _print_build_banner(; name::AbstractString,
                             n_endog::Int, n_exog::Int, n_eq::Int,
                             block_name::AbstractString,
                             het,                    # NamedTuple of dims (empty = RA)
                             policies::Vector{Symbol},
                             aggregates::Vector{Symbol},
                             method::AbstractString, T::Int,
                             exog_names::AbstractVector = String[])
    _flow_quiet() && return nothing
    bar = "─"^62
    lab(s) = "  " * (length(s) >= 20 ? s * "  " : rpad(s, 20))
    # Sub-lines (level 1) are indented under their header by _flow_println.
    sub(s) = _flow_println(s; level = 1)
    # The banner itself is REPL furniture: the Monitor's page header names
    # the model, so the feed marks these lines `:banner` and leaves them out.
    _flow_println(bar; class = :banner)
    _flow_println("  Helix Model: $name"; class = :banner)
    _flow_println(bar; class = :banner)
    _flow_println(lab("Aggregate block:") * "$(n_endog + n_exog) variables, $n_eq equations")
    sub("Endogenous vars: $n_endog")
    sub("Exogenous vars: $n_exog" *
        (isempty(exog_names) ? "" : " ($(_fmt_var_list(exog_names)))"))
    if isempty(het)
        _flow_println(lab("$block_name block:") * "(no heterogeneity)")
    else
        nd     = length(het)
        states = prod(d.n for d in values(het))
        dimstr = join(["$(k) (n=$(d.n))" for (k, d) in pairs(het)], ", ")
        _flow_println(lab("$block_name block:") *
                      "$nd het. dimension$(nd == 1 ? "" : "s"), $states possible states")
        sub("Dimensions: $dimstr")
        isempty(policies)   || sub("Policies: $(_fmt_var_list(policies))")
        isempty(aggregates) || sub("Aggregates: $(_fmt_var_list(aggregates))")
    end
    _flow_println(lab("Solution:") * "$(replace(method, "_" => " ")), T = $T")
    _flow_println("")
    return nothing
end

"SS-stage header block: original vs reduced system."
function _print_ss_reduction_summary(s, spec)
    _flow_quiet() && return nothing
    n_seq   = length(s.sequential_steps)
    n_lm    = length(s.lm_endog_vars) + length(s.steady_param_keys)
    # The square reduced system: an over-pinned model's set-aside equations
    # (HX-SS-TALL-DROP) are checked after the search, not part of this count.
    n_lm_r  = length(s.lm_eq_indices) - length(s.tall_dropped)
    lm_vars = vcat(s.lm_endog_vars, s.steady_param_keys)
    lm_str  = n_lm > 0 ? _fmt_var_list(lm_vars) : "—"
    # "Original" = the model's endogenous system, before `fixed:` substitutions
    # and sequential reduction (the build summary carries the finer breakdown).
    n_orig_eq  = length(spec.equations)
    n_orig_unk = length(vars_of_type(spec, :endogenous))
    # Sub-lines of the `✓ Steady-state reduction complete` header above.
    _flow_println("Original system: $(n_orig_eq) equations, $(n_orig_unk) unknowns"; level = 1)
    _flow_println("Reduced system: $(n_lm_r) equation$(n_lm_r == 1 ? "" : "s"), $(n_lm) unknown$(n_lm == 1 ? "" : "s")"; level = 1)
    _flow_println("Remaining unknowns: $(lm_str)"; level = 1)
    length(lm_vars) > 6 && _log_line("(remaining unknowns, full list: $(join(lm_vars, ", ")))")
    # The sequential-substitution detail is log-only.
    n_seq > 0 && _log_line("(reduction: $(n_seq) solved in sequence: " *
                           join([st.var for st in s.sequential_steps], ", ") * ")")
    return nothing
end

"SS-stage header block when `ss_reduction = false`: same layout, no reduction."
function _print_ss_noreduction_block(spec)
    _flow_quiet() && return nothing
    n_orig_eq  = length(spec.equations)
    n_orig_unk = length(vars_of_type(spec, :endogenous))
    # No reduction closer prints here, so `Original system` is the header.
    _flow_println("  Original system: $(n_orig_eq) equations, $(n_orig_unk) unknowns")
    # Wording superseded 2026-08-17 (Vasudeva; was the
    # 2026-08-13 "No model reduction performed…" text).
    _flow_println("Reduced system: steady-state reduction skipped (ss_reduction = false)"; level = 1)
    return nothing
end

# ── Jacobian stage ───────────────────────────────────────────────────────────
#
# The transition reduction is derived AND consumed in the Jacobian stage
# (build_transition_reduction + the reduced Jacobian), so its summary prints
# here — the old `Reduction: …` block at the Transition solve stage's top
# described work one stage late and is gone. Jacobian sizes live here only.

"""
Jacobian-stage system block: original/reduced systems with their Jacobian
sizes. Three shapes — normal reduction (zero reduction included: the reduced
numbers print even when they equal the original), the
`transition_reduction = false` opt-out (SS-matched wording), and the
non-square skip (HX-JAC-NOREDUCE fired at derivation; HX-JAC-NONSQUARE stops
the stage right after this block).
"""
function _print_jacobian_stage_block(tr, spec)
    _flow_quiet() && return nothing
    T1   = spec.compspec.T - 1
    n_e  = spec.compspec.n_endog
    full = n_e * T1
    # One group: `Original system` is the header, the rest its sub-lines.
    _flow_println("  Original system: $(n_e) unknown$(n_e == 1 ? "" : "s") × $(T1) periods")
    _flow_println("Jacobian size: $(full)×$(full)"; level = 1)
    if !spec.compspec.reduce_transition
        _flow_println("Reduced system: No model reduction performed (transition_reduction = false chosen). Solving full system."; level = 1)
    elseif length(spec.equations) != n_e
        _flow_println("Reduced system: skipped — aggregate system not square ($(length(spec.equations)) equations, $(n_e) endogenous); using the full system"; level = 1)
    else
        n_g = length(tr.genuine_var_keys)
        red = n_g * T1
        _flow_println("Reduced system: $(n_g) unknown$(n_g == 1 ? "" : "s") × $(T1) periods"; level = 1)
        _flow_println("Remaining unknowns: $(_fmt_var_list(tr.genuine_var_keys))"; level = 1)
        length(tr.genuine_var_keys) > 6 &&
            _log_line("(remaining unknowns, full list: $(join(tr.genuine_var_keys, ", ")))")
        _flow_println("Jacobian size: $(red)×$(red)"; level = 1)
        # The sequential-substitution detail is log-only (the SS precedent).
        isempty(tr.sequential_steps) ||
            _log_line("(transition reduction: $(length(tr.sequential_steps)) solved in sequence: " *
                      join([st.var for st in tr.sequential_steps], ", ") * ")")
    end
    _flow_quiet() || println()   # gap before the compile/info lines
    return nothing
end

# Seconds of the current Jacobian stage spent waiting for the background
# warm-up (`_join_prewarm!`). Reset at stage entry, subtracted by the stage
# closer so that the `✓ Jacobian generated` figure is the stage's own work.
# (Until 2026-11-01 it also held the first Enzyme VJP, i.e. Enzyme's compile,
# and the HX-JAC-ENZCOMP notice was gated on two session flags.)
const _JAC_COMPILE_SECONDS = Ref(0.0)

"Is the background warm-up currently in flight (not ours, not done)?"
_prewarm_inflight() = begin
    t = _PREWARM_TASK[]
    t !== nothing && t !== current_task() && !istaskdone(t)
end

"""
Static compile pre-line: the working thread prints it BEFORE entering codegen
(immune to the freeze — it needs no updates); on a TTY it carries no newline
so `_compile_preline_done` can clear it and the ✓ line takes its place.
Non-TTY consumers keep it as an ordinary line.
"""
function _compile_preline(label::String; level::Int = 0)
    _flow_quiet() && return nothing
    line = _leveled("  $(label)...", level)
    _OPEN_PRELINE[] = line
    _log_line(line)
    stdout isa Base.TTY ? print(line) : println(line)
    flush(stdout)
    # The Monitor feed row is flagged `pre` so `_compile_preline_done`'s clear
    # event can retire it — the feed mirrors the TTY's replace-in-place
    # (2026-08-17). The log keeps both lines (non-TTY
    # semantics), matching the REPL's log file.
    _emit_feed!(:print, line; pre = true, level = level)
    return nothing
end

"Clear a TTY compile pre-line so the ✓ line replaces it in place."
function _compile_preline_done()
    _flow_quiet() && return nothing
    _OPEN_PRELINE[] = ""
    if stdout isa Base.TTY
        print("\r\e[2K")
        flush(stdout)
    end
    # Feed counterpart of the TTY clear: retire the open pre-line row; the
    # caller's ✓ line then lands where it stood.
    _emit_feed!(:preline_clear, "")
    return nothing
end

# The currently open compile pre-line's text ("" = none): a TTY pre-line
# leaves the cursor mid-line, so any out-of-band println would land on the
# same line ("setting up steady-state solver...nilpotent dimension …" —
# Vasudeva, 2026-08-20 language pass).
const _OPEN_PRELINE = Ref{String}("")

"""
    _preline_interject(f)

Run the printing closure `f` on its own line while a TTY compile pre-line is
open: clear the pre-line, print, then re-open the pre-line so
`_compile_preline_done`'s replace-in-place ✓ still lands on it. A no-op
wrapper when no pre-line is open or stdout is not a TTY.
"""
function _preline_interject(f::Function)
    line = _OPEN_PRELINE[]
    if !isempty(line) && stdout isa Base.TTY
        print("\r\e[2K")
        f()
        print(line)
        flush(stdout)
    else
        f()
    end
    return nothing
end

# ── Announce-before-acting pre-line pairs (2026-08-17) ───────────────────────
# Each silent phase gets a `_compile_preline` open and a ✓ close with the real
# elapsed time. The Refs make the closers idempotent no-ops when nothing is
# open (e.g. the RANK Jacobian path never opens the FD pre-line).

"Entry-barrier pre-line: opened by the thin `solve_model`/`get_steady_state`
shells BEFORE the dynamic dispatch into the impl (whose first call in a
process pays inference + codegen of the solve chain; per model until
2026-11-02, when ModelSpec lost its type parameters). Closed by
`_entry_preline_done!` as the impl's first act, so the ✓ elapsed time IS that
compile (≈0 s once compiled, or with the package image)."
const _ENTRY_PRELINE_T0 = Ref{Float64}(NaN)
# The per-model solve compile is part of MODEL SETUP for accounting (user
# ruling 2026-08-28: no extra stage row). build_model closes the stage with
# the build's seconds; solve_model's entry RESUMES it (Monitor: running
# again, elapsed continuing) and closes it once more with the TOTAL, so the
# panel's stage seconds add up to the wall clock. The REPL screen keeps its
# pre-line/✓ pair; no second stage header prints.
const _LAST_MODEL_SETUP_SECONDS = Ref(0.0)

function _entry_preline!()
    _flow_quiet() && return nothing
    _ENTRY_PRELINE_T0[] = time()
    _STAGE_COMPILE_T0[] = _compile_seconds_now()
    _flow_emit((kind = :stage_resume, stage = :model_setup,
                title = String(SOLVE_STAGE_TITLES.model_setup),
                seconds = _LAST_MODEL_SETUP_SECONDS[]))
    _compile_preline("Preparing solver for this model (first run compiles)")
    return nothing
end
function _entry_preline_done!()
    (_flow_quiet() || isnan(_ENTRY_PRELINE_T0[])) && return nothing
    dt = time() - _ENTRY_PRELINE_T0[]
    _ENTRY_PRELINE_T0[] = NaN
    _compile_preline_done()
    _flow_println("  ✓ Solver ready  ($(round(dt, digits = 1)) s)")
    total = _LAST_MODEL_SETUP_SECONDS[] + dt
    _LAST_MODEL_SETUP_SECONDS[] = 0.0   # consumed: a repeat solve's compile is its own (≈0 s)
    # The run's times start here: the build's setup plus this compile.
    setup = _SETUP_TIMES[]
    _SETUP_TIMES[] = (seconds = 0.0, compile = 0.0)
    _RUN_TIMES[] = (seconds = setup.seconds + dt, compile = setup.compile + dt)
    _log_line("── $(SOLVE_STAGE_TITLES.model_setup) incl. solver compile ($(round(total, digits=1)) s)")
    _flow_emit((kind = :stage_end, stage = :model_setup, seconds = total))
    return nothing
end

"Differentiation pre-line: covers the household block's part of the Jacobian
(the backward-iteration ForwardDiff pass, JBI, and the forward-iteration sweep,
JFI). Opened at `getIntdJacobians` entry (het-only — RANK never reaches it),
closed when JFI is done. (Until 2026-11-01 it closed before Enzyme's compile
pre-line opened.)"
const _FD_PRELINE_T0 = Ref{Float64}(NaN)
function _fd_preline!()
    _flow_quiet() && return nothing
    _FD_PRELINE_T0[] = time()
    _compile_preline("Differentiating heterogeneous agent")
    return nothing
end
function _fd_preline_done!()
    (_flow_quiet() || isnan(_FD_PRELINE_T0[])) && return nothing
    dt = time() - _FD_PRELINE_T0[]
    _FD_PRELINE_T0[] = NaN
    _compile_preline_done()
    _flow_println("  ✓ Heterogeneous agent differentiated  ($(round(dt, digits = 1)) s)")
    return nothing
end

"""
    _jacgen_preline(f)

Run `f` (the Jacobian's assembly) under a `Generating Jacobian...` pre-line
(Vasudeva, 2026-11-07). After the household block is differentiated,
combining its responses across periods is the stage's longest silent stretch
(two-asset: ~78 s on the Mac, ~240 s on staging, mostly `_assemble_indirect`).
Cleared when `f` returns or throws, so the stage closer's ✓ line takes its
place, and a caller without a closer (PostProcess) leaves nothing open.
"""
function _jacgen_preline(f::Function)
    _flow_quiet() && return f()
    _compile_preline("Generating Jacobian")
    try
        return f()
    finally
        _compile_preline_done()
    end
end

"Jacobian stage closer: `✓ Jacobian generated`, net of the compile share; replaces the bare `done`."
function _print_jacobian_closer(dt::Float64)
    _flow_quiet() && return nothing
    gen = max(dt - _JAC_COMPILE_SECONDS[], 0.0)
    _flow_println("  ✓ Jacobian generated  (total time: $(round(gen, digits = 1)) s)")
    println()   # gap before the next stage header (SS closer convention)
    return nothing
end

# ── Transition stage ─────────────────────────────────────────────────────────

"Display name of a transition inner solver, for the `solver:` line."
_tr_solver_display(s::Symbol) = s in (:richardson, :adaptive_richardson) ? "Adaptive Richardson" :
                                s === :gmres      ? "GMRES" :
                                s === :chord      ? "Chord (direct)" :
                                s === :lm         ? "LM (damped least-squares)" :
                                String(s)

"""
Transition-stage header block (grouped 2026-11-21): the `Method:`
header and, for perfect foresight, its `Solver:` sub-line; the search's rows
follow as further sub-lines (the perturbation path's shock line likewise, in
PerturbationSolver). The system's size repeats the Jacobian stage's `Reduced
system` line, so it goes to the log only.
"""
function _print_transition_stage_block(spec, n_unknowns::Int, reduced::Bool)
    _flow_quiet() && return nothing
    T1 = spec.compspec.T - 1
    _log_line("System: $(n_unknowns) unknown$(n_unknowns == 1 ? "" : "s") × $(T1) periods ($(reduced ? "reduced" : "full"))")
    _flow_println("  Method: $(spec.method === :perturbation ? "perturbation" : "perfect foresight")")
    if spec.method !== :perturbation
        _flow_println("Solver: $(_tr_solver_display(spec.solver)), until ‖f‖ ≤ $(spec.compspec.ε)"; level = 1)
    end
    return nothing
end

"""
    _tr_iter_tail(alpha, inner) -> String

The tail of an iteration row (HX-RUN-TR-ITER `{tail}`): what is particular to
the solver — the inner solve's iterations — and the step the line search
accepted, when it is not the full step. Empty when neither has anything to say.
`inner` is the Newton step's last inner solve, `(solver's display name, its
iterations, whether it converged)`, which the Newton loop holds for the step
(no global: run isolation); `nothing` for the direct solvers (chord, LM), which
have nothing to add.
"""
function _tr_iter_tail(alpha::Float64, inner::Union{Nothing, Tuple{String, Int, Bool}})
    parts = String[]
    if inner !== nothing
        name, n, ok = inner
        push!(parts, "$name: $n iteration$(n == 1 ? "" : "s")" * (ok ? "" : " (limit reached)"))
    end
    alpha < 1.0 && push!(parts, "step α = $(alpha)")
    return isempty(parts) ? "" : "   " * join(parts, " · ")
end

# The perfect-foresight search's live line (2026-08-14; rebuilt
# 2026-11-21 with the steady-state heartbeat, so that the two searches look
# the same): `iter k   (t s)` under the durable rows, with `step α = …` while
# the line search has halved the step; redrawn every second in place on a TTY
# and replaced by the iteration's durable row (HX-RUN-TR-ITER) when it ends.
# Off a TTY it does not print: the Monitor draws it from `kind = :search`
# events. The durable record of the line search and of the inner solves stays
# in the log (HX-RUN-TR-BACKTRACK / -INNER-*); the row's tail summarises them.
mutable struct TransitionHeartbeat
    t0        :: Float64          # search start (the closers' time anchor)
    iter      :: Int              # iteration under way; 0 = no live line
    iter_t0   :: Float64          # when it started
    nrm       :: Float64          # ‖f‖ at its start
    alpha     :: Float64          # the line search's current step (1.0 = full)
    live      :: Bool             # the live line is on the TTY
    gen       :: Int
    ticker_on :: Bool
    lastdraw  :: Float64
    lock      :: ReentrantLock
end
TransitionHeartbeat() = TransitionHeartbeat(time(), 0, time(), NaN, 1.0, false, 0,
                                            false, 0.0, ReentrantLock())

"The live line: the iteration under way, its step if halved, and its clock."
function _tr_hb_line(hb::TransitionHeartbeat)
    step = hb.alpha < 1.0 ? "   step α = $(hb.alpha)" : ""
    return _SUB * "iter $(hb.iter)$(step)   ($(floor(Int, time() - hb.iter_t0)) s)"
end

# Draw with hb.lock held; on a TTY only.
function _tr_hb_draw!(hb::TransitionHeartbeat)
    hb.lastdraw = time()
    (stdout isa Base.TTY && hb.iter > 0) || return nothing
    print("\r\e[2K", _tr_hb_line(hb))
    hb.live = true
    flush(stdout)
    return nothing
end

function _tr_hb_ticker(hb::TransitionHeartbeat, mygen::Int)
    try
        while true
            sleep(_HEARTBEAT_SECONDS)
            done = lock(hb.lock) do
                hb.gen == mygen || return true
                hb.iter > 0 && _tr_hb_draw!(hb)
                false
            end
            done && return nothing
        end
    catch e
        _note_interrupt!(e) || rethrow()   # a Ctrl+C that landed here is the solve's
    end
    return nothing
end

"New outer iteration `i`, starting at ‖f‖ = `nrm`: start its live line and clock."
function _tr_hb_iter!(hb::TransitionHeartbeat, i::Int, nrm::Float64)
    _flow_quiet() && return nothing
    lock(hb.lock) do
        hb.iter    = i
        hb.iter_t0 = time()
        hb.nrm     = nrm
        hb.alpha   = 1.0
        _tr_hb_draw!(hb)
        if !hb.ticker_on && Threads.nthreads() > 1 && stdout isa Base.TTY
            hb.ticker_on = true
            Threads.@spawn _tr_hb_ticker(hb, hb.gen)
        end
    end
    _search_event(:running; mode = :iter, iter = i)
    return nothing
end

"Armijo halving: the live line shows the new step."
function _tr_hb_armijo!(hb::TransitionHeartbeat, alpha)
    _flow_quiet() && return nothing
    i, secs = lock(hb.lock) do
        hb.alpha = Float64(alpha)
        _tr_hb_draw!(hb)
        (hb.iter, time() - hb.iter_t0)
    end
    _search_event(:running; mode = :iter, iter = i, alpha = Float64(alpha), seconds = secs)
    return nothing
end

"Clear the live line (TTY) so the iteration's durable row can print in its place."
function _tr_hb_hide!(hb::TransitionHeartbeat)
    _flow_quiet() && return nothing
    lock(hb.lock) do
        if hb.live
            print("\r\e[2K")
            flush(stdout)
            hb.live = false
        end
        hb.iter = 0
    end
    return nothing
end

"End the search: stop the ticker, clear the live line, and tell the Monitor."
function _tr_hb_close!(hb::TransitionHeartbeat)
    lock(hb.lock) do
        hb.gen += 1
        hb.ticker_on = false
    end
    _tr_hb_hide!(hb)
    _TR_HB_ACTIVE[] === hb && (_TR_HB_ACTIVE[] = nothing)
    _search_event(:done)
    return nothing
end

# The active transition heartbeat, poked from inside the compute path
# (JVP applications, inner iterations, line-search trials). The ticker task
# freezes whenever any thread is compiling (the world is
# stopped/GC-pending through a codegen stretch), and it cannot exist at all on
# `-t 1` — but the WORKING thread can always print between its own steps, so
# these pokes are the callback-granularity fallback (the SS heartbeat
# precedent). Solves are strictly serial (one pipeline), so one Ref suffices.
const _TR_HB_ACTIVE = Ref{Union{Nothing, TransitionHeartbeat}}(nothing)

"Redraw the active searching block if it has gone stale (≥ the heartbeat period)."
function _tr_hb_poke!()
    _cancel_check!()   # the poke points are also the stop points
    hb = _TR_HB_ACTIVE[]
    hb === nothing && return nothing
    _flow_quiet() && return nothing
    time() - hb.lastdraw < _HEARTBEAT_SECONDS && return nothing
    lock(hb.lock) do
        hb.iter > 0 && time() - hb.lastdraw >= _HEARTBEAT_SECONDS && _tr_hb_draw!(hb)
    end
    return nothing
end

"""
The ✓/✗ transition closers: ✓ carries the final norm and counts; ✗ is one
line, with the diagnosis (‖f‖, tolerance, trace) in the HX-TR-NOCONV warning
that follows — the settled ✗-vs-NOCONV division of labor.
"""
function _emit_transition_closers(result, elapsed, tol)
    if result.converged
        helix_print(:HX_RUN_TR_DONE; level = 1, norm = _fmt_norm(result.final_residual),
                    n = result.n_iterations, pl = _pl(result.n_iterations), t = elapsed)
    else
        helix_print(:HX_RUN_TR_FAIL; level = 1, n = result.n_iterations,
                    pl = _pl(result.n_iterations), t = elapsed)
        helix_warn(:HX_TR_NOCONV; norm = _fmt_norm(result.final_residual),
                   n = result.n_iterations, pl = _pl(result.n_iterations), tol = tol)
    end
    _flow_quiet() || println()   # gap after the closer (SS convention)
    return nothing
end

# ─────────────────────────────────────────────────────────────────────────────
# Warm-up (settled 2026-08-11).
#
# `prewarm()` runs a tiny synthetic model through a whole solve, quietly, so
# that the code every solve shares is compiled before the first real one; the
# per-model residue is paid by the first real solve, whose Jacobian — per the
# join-don't-race rule — WAITS for an in-flight warm-up instead of compiling the
# same code in parallel with it. It was built for Enzyme's AD rules (~2 minutes
# on a laptop, ~67% shared across models, no precompilation route); Helix no
# longer uses Enzyme (2026-11-01). What the warm-up still saves is measured
# in the comment on `_auto_prewarm_wanted`.
#
# Kick-off points: `using Helix` and the prefetch worker's queue (both iff
# `_auto_prewarm_wanted()`: an interactive session, Threads.nthreads() > 1 and
# ENV["HELIX_PREWARM"] != "0"), `helix serve` / server boot, or an explicit
# `Helix.prewarm()`.
# ─────────────────────────────────────────────────────────────────────────────

const _PREWARM_LOCK = ReentrantLock()
const _PREWARM_TASK = Ref{Union{Task,Nothing}}(nothing)
const _PREWARM_ERR  = Ref{Any}(nothing)

# Tiny Krusell-Smith variant: smallest het model that exercises the full
# Jacobian path (EGM compile, JBI ForwardDiff, the JFI sweep, invariant_dist).
# Grids/horizon shrunk; economics irrelevant.
const _PREWARM_YAML = """
name: "helix-prewarm (synthetic)"

parameters:
  - param: "β"
    value: 0.993
  - param: "γ"
    value: 1.0
  - param: "α"
    value: 0.33
  - param: "δ"
    value: 0.08

aggregate_block:
  endogenous_vars:
    - variable: "K̃"
    - variable: "Ld"
    - variable: "w"
    - variable: "rk"
    - variable: "r"
    - variable: "K"
    - variable: "C"
    - variable: "Ls"
  exogenous_vars:
    - variable: "Z"
      path: "ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)"
  equations:
    - expression: "rk = α * Z * K̃^(α-1) * Ld^(1-α)"
    - expression: "w = (1-α) * Z * K̃^α * Ld^(-α)"
    - expression: "Ld = Ls"
    - expression: "K̃ = K(-1)"
    - expression: "r = rk - δ"

heterogeneous_blocks:
  - agent_name: "Household"
    state_spec:
      - state: "a(-1)"
        type: "endogenous"
        grid: "double_exponential(n = 30, grid_min = 0.0, grid_max = 150.0)"
        envelope_var: "Va"
        envelope_condition: "Va = λ * (1 + r)"
      - state: "e"
        type: "exogenous"
        process: "rouwenhorst_discretization(n = 3, ρ = 0.966, σ = 0.283)"
    definitions:
      - defined_var: "n"
        expression: "n = 1"
    policies:
      - policy: "c"
        expression: "λ = c^(-γ)"
      - policy: "a"
        expression: "β * Va(+1) + μ = λ"
    constraints:
      - multiplier: "λ"
        expression: "c + a = (1 + r)*a(-1) + (w*e*n)"
      - multiplier: "μ"
        expression: "a >= 0"
    aggregates:
      - aggregate_var: "K"
        expression: "K = Σ(a)"
      - aggregate_var: "C"
        expression: "C = Σ(c)"
      - aggregate_var: "Ls"
        expression: "Ls = Σ(n*e)"

steady_states:
  initial:
    fixed:
      Z: 1.0
    guesses:
      w: 1.3, (0.0, Inf)
      K̃: 7.5, (0.0, Inf)
      rk: 0.085, (0.0, 1.0)

solution:
  method: "perturbation"
  solver: "gmres"
  computational_params:
    - param: "T"
      value: 30
    - param: "ε"
      value: 1.0e-8
"""

function _prewarm_body()
    # _EGM_LOG_SINK: the synthetic build's EGM strategy lines go to a discarded
    # buffer — otherwise they land in the global _egm_strategy_log and print
    # inside the USER's next build_model banner.
    with(FLOW_QUIET => true, _EGM_LOG_SINK => String[]) do
        with_logger(NullLogger()) do
            try
                path = joinpath(mktempdir(), "helix_prewarm.yaml")
                write(path, _PREWARM_YAML)
                # The embedded model is written in the parser's internal form.
                spec = build_model_from_yaml(path; internal_layout = true)
                ss   = get_steady_state(spec; prefetch = false)
                get_jacobian(ss)
            catch err
                # Harmless: the first real get_jacobian pays the compile instead.
                _PREWARM_ERR[] = err
            end
        end
    end
    return nothing
end

"""
    prewarm(; background = false)

Compile the code that every solve shares ahead of the first real solve, by
running a tiny synthetic model through the steady state and the Jacobian,
silently. A warmed session pays only the model-specific compile at its first
real solve.

Idempotent and race-free: the warm-up runs at most once per session, and a
`get_jacobian` that arrives while it is in flight waits for it rather than
compiling in parallel. `background = true` returns immediately (needs a
threaded session to be useful: start Julia with `-t auto`).

Runs automatically in the background at `using Helix` in an interactive
session (the REPL, VS Code, Jupyter) that has threads, unless Helix's package
image already holds the tutorials (the preference `precompile_tutorials`), and
prints a notice when it starts; set `ENV["HELIX_PREWARM"] = "0"` before loading to disable all
automatic prewarms. A script does not start it automatically, because its first
solve follows at once and the two would compete; call `prewarm()` in a script
only where the session waits before its first Jacobian.
"""
function prewarm(; background::Bool = false)
    t = lock(_PREWARM_LOCK) do
        if _PREWARM_TASK[] === nothing
            _PREWARM_TASK[] = Threads.@spawn _prewarm_body()
        end
        _PREWARM_TASK[]
    end
    background || t === current_task() || wait(t)
    return nothing
end

"Wait for an in-flight prewarm (the join-don't-race rule); no-op otherwise."
function _join_prewarm!()
    t = _PREWARM_TASK[]
    (t === nothing || t === current_task() || istaskdone(t)) && return nothing
    if _flow_quiet()
        wait(t)
        return nothing
    end
    # The join is a compile wait the user is paying. A static pre-line
    # marks the wait's start (TTY: replaced in place when the wait ends). The
    # wait counts toward the stage's compile share.
    _compile_preline("Waiting for the background warm-up")
    t0 = time()
    try
        wait(t)
    finally
        _compile_preline_done()
        _JAC_COMPILE_SECONDS[] += time() - t0
    end
    return nothing
end

_auto_prewarm_enabled() = get(ENV, "HELIX_PREWARM", "1") != "0"

# The automatic warm-up (at `using Helix`, and the prefetch worker's kick)
# runs only in an interactive session with threads (Vasudeva, 2026-10-31). A
# REPL, VS Code or Jupyter session usually sits idle before its first
# Jacobian, so the warm-up is often done by then. A script's first solve
# follows `using Helix` at once and only competes with it: Krusell–Smith run
# as a script took 163 s with it and 145 s without. On one
# thread a "background" compile would block the REPL.
#
# Nor does it run when Helix's package image holds tutorials (the preference
# `precompile_tutorials`; "all" by default on a computer with 12 GB of
# memory or more; Vasudeva, 2026-12-07): the code
# the warm-up compiles is then in the image already. Measured 2026-12-06 on
# the Mac: the warm-up takes 71 s without tutorials in the image and shortens
# the first Krusell–Smith solve from 81 s to 19 s; with them it takes 7 s and
# shortens it from 4.0 s to 3.1 s.
_auto_prewarm_wanted(; interactive::Bool = isinteractive(),
                       nthreads::Int = Threads.nthreads(),
                       workload::Bool = _workload_in_image()) =
    interactive && nthreads > 1 && !workload && _auto_prewarm_enabled()
