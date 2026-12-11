# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# MessageRegistry.jl — runtime for the message registry.
#
# Every user-visible message lives in src/message_registry.toml, keyed by a
# stable id. Call sites name the id and pass values — no prose:
#
#     helix_warn(:HX_SS_NOCONV; label, norm = fn, n = iters, tol = ε_ss)
#     helix_error(:HX_SS_UNDERDET; n, a, b, m)
#
# The helpers look up the template, interpolate `{braced}` placeholders,
# prefix the id, and emit. The id in brackets is the user's handle: quotable
# from the REPL, linked by the Monitor, anchored on the Errors page.
#
# Emission mechanisms (chosen at the call site to match the event):
#   helix_error — throws ErrorException              (severity stops_solve)
#   helix_warn  — @warn                              (result_not_usable, advisory)
#   helix_info  — @info                              (advisory)
#   helix_print — println to stdout, FLOW_QUIET-gated (severity progress)
#   helix_msg   — the rendered string, for sites that attach structured logger
#                 kwargs themselves (e.g. `@warn helix_msg(...) err`; such
#                 sites tee to the log with an explicit `_log_line`)
#
# Surface routing: every emission is teed to the per-solve log
# file (SolveFlow's `_log_line`) with the id prefix. The entry's `surface`
# field governs the DISPLAY only: `print` entries also reach the REPL / the
# Monitor's curated feed; `log` entries exist only in the file. helix_print
# additionally takes `display = false` for call-site throttling — the log
# records every occurrence, the screen a curated subset. Progress lines print
# WITHOUT the [HX-ID] prefix (they are liveness, not diagnosis — the contract's
# id-prefix rule applies to warnings and errors); the log always carries the id.
#
# Rendering is deliberately lenient at runtime: a missing kwarg leaves the
# `{placeholder}` visible rather than throwing — a message must never fail
# while reporting a failure. The registry test asserts template health.

import TOML

const _REGISTRY_PATH = joinpath(@__DIR__, "message_registry.toml")
# The registry is read when Helix starts (`__init__` → `_load_registry!`), not
# when it is precompiled, so the wording is not part of any compiled image: an
# edit to the TOML takes effect at the next start, and a hosted image's
# sysimage (2026-10-24) is not rebuilt for it. A
# missing file is an error, not an empty registry.
const MESSAGE_REGISTRY = Dict{String, Any}()

function _load_registry!()
    merge!(empty!(MESSAGE_REGISTRY), TOML.parsefile(_REGISTRY_PATH))
    return nothing
end

_registry_id(id::Symbol) = replace(String(id), "_" => "-")

"Registry entry for a call-site id (`:HX_SS_NOCONV` → `\"HX-SS-NOCONV\"`), or `nothing`."
registry_entry(id::Symbol) = get(MESSAGE_REGISTRY, _registry_id(id), nothing)

# Values render compactly: floats at 6 significant digits (residual norms,
# tolerances), everything else via string().
_fmt_value(x::AbstractFloat) = string(round(x, sigdigits = 6))
_fmt_value(x) = string(x)

function _interpolate(template::String, vals::Dict{String, Any})
    # Up to 2 passes so a substituted variant phrase can carry its own
    # placeholders (e.g. {reason} → "… {w} evaluations").
    msg = template
    for _ in 1:2
        occursin('{', msg) || break
        msg = replace(msg, r"\{(\w+)\}" => function (m)
            key = String(m)[2:(end - 1)]
            haskey(vals, key) ? _fmt_value(vals[key]) : m
        end)
    end
    return msg
end

"""
    helix_msg(id::Symbol; kwargs...) -> String

Render a registry message: `[HX-ID]` + the template with `kwargs`
interpolated. An entry with a `headline` renders as `[HX-ID] headline — body`.
A kwarg whose value is a `Symbol` and whose name has a
`variants` table in the entry is substituted by its variant phrase first.
Unregistered ids render as `[HX-ID] (unregistered message) key = value, …` —
the coverage test, not the runtime, is the enforcement point.
"""
function helix_msg(id::Symbol; kwargs...)
    entry = registry_entry(id)
    idstr = _registry_id(id)
    body  = _render_body(entry; kwargs...)
    # Entries with a templated `headline` carry context (e.g. the woven
    # initial/ending label) that no longer appears in the body — the log line
    # keeps it as "headline — body". Title-fallback headlines add nothing the
    # id doesn't already say, so those log the body alone.
    h = entry === nothing ? nothing : get(entry, "headline", nothing)
    h === nothing && return "[$idstr] " * body
    head = _interpolate(h, _template_values(entry; kwargs...))
    return "[$idstr] " * head * " — " * body
end

"The rendered template body, without the `[HX-ID]` prefix."
function _render_body(entry; kwargs...)
    if entry === nothing
        parts = join(("$(k) = $(_fmt_value(v))" for (k, v) in kwargs), ", ")
        return "(unregistered message) $parts"
    end
    return _interpolate(entry["message"], _template_values(entry; kwargs...))
end

# The values a template is filled with: the kwargs by name, where a `Symbol`
# whose name has a `variants` table in the entry is replaced by its phrase.
# The body and the headline are both filled from these.
function _template_values(entry; kwargs...)
    vals = Dict{String, Any}(String(k) => v for (k, v) in kwargs)
    variants = get(entry, "variants", nothing)
    if variants !== nothing
        for (key, table) in variants
            v = get(vals, key, nothing)
            v isa Symbol && haskey(table, String(v)) && (vals[key] = table[String(v)])
        end
    end
    return vals
end

"The entry's display surface: `\"print\"` (REPL/Monitor + log) or `\"log\"` (file only). Unregistered ids display."
function _surface(id::Symbol)
    entry = registry_entry(id)
    return entry === nothing ? "print" : get(entry, "surface", "print")
end

# The display headline: the entry's templated `headline` field, falling back
# to its Errors-page `title` as written. Casing ruling 2026-09-20: headlines
# start with a capital like every other message (the earlier lower-case
# fragment convention is retired), so the title needs no adjustment.
function _render_headline(entry; kwargs...)
    entry === nothing && return nothing
    h = get(entry, "headline", nothing)
    if h !== nothing
        r = _interpolate(h, _template_values(entry; kwargs...))
        # A template that opens with a placeholder ("{label} steady state not
        # found") renders lower-case when the value is a plain word
        # ("initial"); give it the sentence capital. A code token in that
        # position (split_by, save_steady_state, a symbol) keeps its case.
        startswith(h, "{") && occursin(r"^[a-z]+(\s|$)", r) && return uppercasefirst(r)
        return r
    end
    return get(entry, "title", nothing)
end

"""
    _display_text(id, kind; wrap = true, kwargs...) -> String

The multi-line display block for `helix_info`/`helix_warn`/`helix_error`:
headline · body · `<kind> code: HX-…` · `full trace: <log>` (the trace line
only for `result_not_usable`/`stops_solve` severities, when a log exists).
The log file gets the compact `[HX-ID]`-prefixed form instead (`helix_msg`) —
it IS the trace, and the id prefix is its grep anchor.
"""
function _display_text(id::Symbol, kind::String; wrap::Bool = true, kwargs...)
    entry = registry_entry(id)
    head  = _render_headline(entry; kwargs...)
    body  = _render_body(entry; kwargs...)
    lines = head === nothing ? String[body] : String[head, body]
    push!(lines, "$(kind) code: $(_registry_id(id))")
    sev = entry === nothing ? "" : get(entry, "severity", "")
    if sev == "result_not_usable" || sev == "stops_solve"
        # Live log only (lifecycle rule): post-run errors carry no
        # trace line — the log closed with the run and recorded nothing.
        lp = _live_log_path()
        lp === nothing || push!(lines, "full trace: $(lp)")
    end
    # `wrap` serves the logger's ┌ │ └ box; exception text (helix_error) stays
    # unwrapped — Julia prints it without a box, and callers match its phrases.
    wrap || return join(lines, "\n")
    return join(_wrap_display_line.(lines, _display_width()), "\n")
end

# ── Display wrapping (live pass 2026-08-28) ──────────────────────────────────
# Julia's ConsoleLogger draws the `┌ Warning: … │ … └` box one PHYSICAL line
# per logical line: a body sentence longer than the terminal wraps without
# its `│` prefix and the left rule looks broken. Wrap the text ourselves at
# the display width minus the prefix, at word boundaries, keeping existing
# line breaks. Non-TTY (the web backend's pipe, files) uses a fixed width so
# the Monitor's raw-log pane shows the same intact box.
const _DISPLAY_WIDTH_NONTTY = 96
_display_width() = (stdout isa Base.TTY ? max(40, displaysize(stdout)[2]) : _DISPLAY_WIDTH_NONTTY) - 2

function _wrap_display_line(line::AbstractString, width::Int)
    length(line) <= width && return String(line)
    # The trace line is a path: keep it whole (a wrapped path is not clickable).
    startswith(line, "full trace: ") && return String(line)
    out   = String[]
    cur   = IOBuffer()
    curlen = 0
    for w in split(line, ' ')
        wl = length(w)
        if curlen > 0 && curlen + 1 + wl > width
            push!(out, String(take!(cur)))
            curlen = 0
        end
        if curlen > 0
            print(cur, ' '); curlen += 1
        end
        print(cur, w); curlen += wl
    end
    curlen > 0 && push!(out, String(take!(cur)))
    return join(out, "\n")
end

"""
Feed a displayed registry emission to the Monitor's curated feed:
headline as the line, body as its sub-line (headline-less entries send the
body alone). Mirrors the screen; the raw log stays the durable record.
(`maxlog`-throttled repeats still reach the feed — the throttle lives in the
display logger.)
"""
function _feed_registry!(class::Symbol, id::Symbol; kwargs...)
    entry = registry_entry(id)
    head  = _render_headline(entry; kwargs...)
    body  = _render_body(entry; kwargs...)
    if head === nothing
        _emit_feed!(class, body; id = _registry_id(id))
    else
        _emit_feed!(class, head; sub = body, id = _registry_id(id))
    end
    return nothing
end

# An error that a caller swallows must not flood the Monitor: the steady-state
# search counts some errors thrown inside the residual as bad trial points
# (HX-SS-ENTRY-VALUE at a point outside the model's domain, for example) and
# evaluates the residual again, so the same error line reached the feed at every
# evaluation while the terminal showed nothing (audit of 2026-11-29). An error
# that stops the solve is thrown once; the feed takes at most this many lines of
# one id in one solve. The log records every occurrence.
const _ERROR_FEED_MAX = 3

"Throw an `ErrorException` carrying the display block (teed to the solve log first)."
function helix_error(id::Symbol; kwargs...)
    _log_line("ERROR " * helix_msg(id; kwargs...))
    (_flow_quiet() || _display_quota!(id, _ERROR_FEED_MAX) !== :hide) &&
        _feed_registry!(:error, id; kwargs...)
    # A check of the model file (`check_model`, CheckModel.jl) takes the id and
    # the values, to show the message in parts.
    sink = _CHECK_SINK[]
    sink === nothing || (sink[] = (id, kwargs))
    throw(ErrorException(_display_text(id, "error"; wrap = false, kwargs...)))
end

# `maxlog`: how many times one message id is DISPLAYED in one solve, on the
# terminal and in the Monitor feed alike. Counted here, per id, and reset per
# solve (`_stage_reset!`), so a later solve in the same process gets its own
# quota. History: the feed was first throttled this way on 2026-08-28 (a warning
# firing per household solve flooded the Monitor while the REPL showed 8), while
# the terminal kept Julia's own `@warn maxlog`. That counter lives in the console
# logger, per `@warn` call site and per PROCESS — and every throttled message
# leaves through the one `@warn` below, so all throttled ids shared one pool that
# was never refilled: once it was spent, no throttled warning printed again in
# that process, in any later solve (found by reading, 2026-11-29). One counter
# now serves both displays. The display that uses up an id's quota is followed
# by HX-RUN-REPEATS, which says that later occurrences go to the log only.
const _FEED_MAXLOG_COUNTS = Dict{Symbol, Int}()
const _FEED_MAXLOG_LOCK   = ReentrantLock()
_feed_maxlog_reset!() = (@lock _FEED_MAXLOG_LOCK empty!(_FEED_MAXLOG_COUNTS); nothing)

# `:show`, `:last` (this display uses up the quota) or `:hide`. A quiet run (the
# prewarm, the prefetch worker) displays nothing, so it must not spend the
# visible run's quota either: its warnings used to count here, and a prewarm
# hitting a capped warning N times hid it from the user.
function _display_quota!(id::Symbol, maxlog::Union{Nothing, Int})
    _flow_quiet() && return :hide
    maxlog === nothing && return :show
    n = @lock _FEED_MAXLOG_LOCK (_FEED_MAXLOG_COUNTS[id] = get(_FEED_MAXLOG_COUNTS, id, 0) + 1)
    return n < maxlog ? :show : n == maxlog ? :last : :hide
end

"Emit via `@warn`, `surface`-routed. The log records every occurrence; `maxlog` caps how often one solve displays the id (terminal AND Monitor feed)."
function helix_warn(id::Symbol; maxlog::Union{Nothing, Int} = nothing, kwargs...)
    _log_line("WARN  " * helix_msg(id; kwargs...))
    if _surface(id) == "print"
        quota = _display_quota!(id, maxlog)
        quota === :hide && return nothing
        _feed_registry!(:warning, id; kwargs...)
        txt = _display_text(id, "warning"; kwargs...)
        # No `└ @ Helix …/MessageRegistry.jl:NNN` trailer: the source location
        # of the registry emitter is noise; the `warning code:` line is the anchor.
        @warn txt _module = nothing _file = nothing _line = nothing
        quota === :last &&
            helix_warn(:HX_RUN_REPEATS; code = _registry_id(id), n = maxlog, pl = maxlog == 1 ? "" : "s")
    end
    return nothing
end

"Emit via `@info`, `surface`-routed."
function helix_info(id::Symbol; kwargs...)
    _log_line("INFO  " * helix_msg(id; kwargs...))
    if _surface(id) == "print"
        _feed_registry!(:info, id; kwargs...)
        @info _display_text(id, "info"; kwargs...) _module = nothing _file = nothing _line = nothing
    end
    return nothing
end

"""
    helix_print(id::Symbol; display = true, indent = 0, level = 0, kwargs...)

Progress-line emitter, FLOW_QUIET-gated. The solve log records every call
(id-prefixed); the screen shows the body (no id prefix) only when
`display = true` AND the entry's surface is `print` — `display` is the call
site's throttle (e.g. every 25th evaluation). `level = 1` prints the line as
a sub-line of the header above it (indented by SolveFlow's `_SUB`, and
grouped under that header on the Monitor); a header is indented `indent`
spaces.
"""
function helix_print(id::Symbol; display::Bool = true, indent::Int = 0, level::Int = 0, kwargs...)
    _flow_quiet() && return nothing
    idstr = _registry_id(id)
    body  = _render_body(registry_entry(id); kwargs...)
    _log_line("[$idstr] " * body)
    if display && _surface(id) == "print"
        shown = level == 0 ? " "^indent * body : _leveled(body, level)
        # A message can fire while a compile pre-line holds the cursor
        # mid-line (e.g. HX-SS-ORDERED-ON during "setting up steady-state
        # solver...") — interject on its own line, pre-line preserved.
        _preline_interject(() -> println(shown))
        _emit_feed!(:progress, body; id = idstr, indent = indent, level = level)
    end
    return nothing
end
