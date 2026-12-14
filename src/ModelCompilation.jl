# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ─────────────────────────────────────────────────────────────────────────────
# ModelCompilation.jl — equation compilation and EGM compilation
#
# Translates parsed model equations and household block descriptions into
# compiled Julia functions (RuntimeGeneratedFunctions / closures).
#
# Public entry points:
#   compile_residuals    — string aggregate equations → compiled residuals fn
#   parse_heterogeneous_block — YAML dict → ParsedHetBlock (defined in
#                               ModelParser.jl; `ParsedHetBlock` is defined here)
#
# AST-level EGM helpers in this file (`_normalize_egm_ast`,
# `_normalize_envelope_ast`, `_detect_strategy`, `_compile_residual_fn`,
# `_compile_jacobian_fn`, `_compile_scalar_resid_jac_fn`,
# `_build_*_incidence_matrix`, `_try_power_inversion`, `_try_symbolic_solve`,
# `_try_substitution_chain`, `_transform_egm_expr`, `_simplify_expr`,
# `_diff_expr`) are consumed by the MTK compiler in
# `HeterogeneousBlockCompiler.jl`.
# ─────────────────────────────────────────────────────────────────────────────

using RuntimeGeneratedFunctions
using Logging
using Base.ScopedValues: ScopedValue, @with
RuntimeGeneratedFunctions.init(@__MODULE__)

# Accumulates EGM strategy descriptions written by `_detect_strategy` while
# the MTK compiler runs. Drained to the solve log at the compile ✓ point in
# `ModelParser.jl` (internal nomenclature stays off the screen).
# Also read (not cleared) by `Profiling.jl`, which reaches the compiler
# through `time_build` → `build_model_from_yaml` and so bypasses the drain.
const _egm_strategy_log = Ref{Vector{String}}(String[])

# Per-task redirect for the log above. `_compile_het_block_branching` compiles
# the 2^M binding patterns concurrently, and `_detect_strategy` runs once per
# branch — so the branches would interleave their `push!`es into one shared
# Vector. That is a data race, but the subtler damage is to ORDER:
# `compare_baselines` diffs this log line-by-line as the gate that catches
# an analytic→Newton downgrade (the per-stage `solve_strategy` symbol is blind
# to it). A lock would make the log race-free and still nondeterministic, which
# would turn the gate into a coin flip — spurious failures, or a real downgrade
# hidden behind reordering noise.
#
# Instead each branch binds its own sink and the caller splices the buffers back
# in pattern order, so the threaded log is bit-identical to the serial one.
# A ScopedValue (not a task_local_storage key) because `_compile_branch` spawns
# further tasks internally (`_try_symbolic_solve`), and scopes are inherited.
const _EGM_LOG_SINK = ScopedValue{Union{Nothing,Vector{String}}}(nothing)

"""Append one EGM strategy line to the active sink, or to the global log."""
@inline function _egm_log!(msg::AbstractString)
    sink = _EGM_LOG_SINK[]
    push!(sink === nothing ? _egm_strategy_log[] : sink, String(msg))
    return nothing
end


# ─────────────────────────────────────────────────────────────────────────────
# Symbolic-failure diagnostics.
#
# `_try_symbolic_solve` and `_try_substitution_chain` wrap their Symbolics calls
# in bare `catch`es that turn ANY exception into `nothing` — which
# `_detect_strategy` cannot distinguish from the legitimate "this system has no
# closed form". That is a silent downgrade from an analytic EGM step to an
# iterative one, and it is invisible: only the strategy that WON is logged.
#
# It bit us for real: threading the branch-compile loop made branch [1,1]'s
# Stage-1 joint solve fail at `nthreads=4` and succeed at `nthreads=1`, changing
# the compiled model. Off by default (zero cost); `_symbolic_failures()` reads it.
# ─────────────────────────────────────────────────────────────────────────────

const _SYMBOLIC_DEBUG    = Ref(false)
const _SYMBOLIC_FAILURES = Vector{NamedTuple}()
const _SYMBOLIC_FAIL_LK  = ReentrantLock()


# ─────────────────────────────────────────────────────────────────────────────
# The symbolic lock. Necessary, NOT sufficient — see `_MTK_LOCK` in SSAnalyzer.jl.
#
# Symbolics is not safe to enter concurrently. Under a threaded branch compile,
# `symbolic_solve` returns `nothing` where the serial build returns a
# closed form, and `_detect_strategy` cannot tell that apart from "no closed form
# exists". The result is a silent downgrade: `analytic_joint` → `triangular`, or
# `1 analytic, 1 Newton` → `0 analytic, 2 Newton`.
#
# ⚠ **This is invisible to every residual check.** Newton converges to the same
# root as the closed form, so `‖F₀‖ = 8.959031` to full precision while every
# later solve runs an iteration where it used to run arithmetic. Only
# `_egm_strategy_log` witnesses it. Measured: MTK locked, Symbolics free ⇒ ‖F₀‖
# exact, two branches downgraded.
#
# It is concurrent ENTRY, not thread COUNT. Control: at `nthreads=4` with the
# branch loop forced serial, the build reproduces the `nthreads=1` strategy log
# exactly, with an identical list of swallowed symbolic failures.
#
# `_compile_branch` also enters MTK, indirectly, via `_mtk_compile_stage` →
# `_mtk_structural_analysis`. Holding ONLY this lock around the EGM solves is
# worse than holding neither: it re-phases the branches, releasing all of them
# into the unprotected MTK phase together (‖F₀‖ 17.18 vs 8.96). Both locks, or
# neither. `set_parallel_branch_compile!` enforces that.
#
# Correctness over speed: a build that is 1.41x faster and compiles a different
# model is worth nothing.
#
# ── Where the lock is taken (2026-09-25) ─────────────────────────────────────
# EVERY Helix entry into Symbolics takes it, not only the EGM compile:
#   • `_try_symbolic_solve` / `_try_substitution_chain` — the spawned bodies below;
#   • `_try_extract_rhs_sym` (SSAnalyzer) — the per-equation isolation oracle of
#     the steady-state reduction, the EGM stage reduction and the transition
#     reducer's fallback;
#   • `_qr_linear_isolate` (QuotientReductionIntegration) — the transition
#     reducer's linear isolation;
#   • `_mtk_structural_analysis` — outside `_MTK_LOCK`: MTK's analysis runs
#     Symbolics too. Lock order is always this lock, THEN `_MTK_LOCK`;
#   • `_register_opaque` / `_register_user_fn` (SSAnalyzer) — the proxy
#     registries and their `@register_symbolic` definitions (the parser
#     registers user functions outside the analysis).
# The EGM compile was never the only concurrent caller. `get_SteadyStates`'s
# prefetch worker runs the transition reducer beside the ending-steady-state
# structural pass and the main thread's own Jacobian stage, and the background
# prewarm runs a whole build + solve beside the user's first model. Unlocked,
# they raced on SymbolicUtils' process-wide PolyForm tables (`PVAR2SYM` /
# `SYM2TERM`, filled by `expand`, `simplify` and `iszero(::Num)`): two tasks
# both find a symbol missing and both insert it, and the second insert throws
# `inserting λ => λ would break bijectiveness` (the website's Jacobian-stage
# failure, 2026-09-25). Under a stress test the same race also corrupts Dicts
# and returns `nothing` or a different closed form where the serial call
# succeeds, and `_try_extract_rhs` memoizes that answer for the rest of the
# session. Serial calls do NOT depend on what the tables already hold (fresh,
# held and reverse-order tables give identical results on 138 isolations), so
# the lock alone restores determinism; nothing needs clearing between models.
# ─────────────────────────────────────────────────────────────────────────────

const _SYMBOLIC_LOCK = ReentrantLock()

"""Run `f()` holding `_SYMBOLIC_LOCK` (unless the attribution switch `_LOCK_SYMBOLIC` is off)."""
_with_symbolic_lock(f::Function) = _maybe_lock(f, _SYMBOLIC_LOCK, _LOCK_SYMBOLIC)

"""
    _assert_symbolic_lock_free(what)

The EGM solves run on a SPAWNED task that takes `_SYMBOLIC_LOCK` while the
caller waits for it (unbounded by default). A caller that already holds the
lock would therefore wait forever, a silent hang. Fail loudly instead.
"""
function _assert_symbolic_lock_free(what::AbstractString)
    _SYMBOLIC_LOCK.locked_by === current_task() &&
        error("internal: $what was called while holding _SYMBOLIC_LOCK; its spawned " *
              "Symbolics task would wait on the caller forever")
    return nothing
end


# ─────────────────────────────────────────────────────────────────────────────
# Guards — skip symbolic-solve attempts that provably return `nothing`.
# Individually toggleable so the corpus A/B
# gate (test/perf_invariants.jl) can diff guards-off vs guards-on: the
# acceptance bar is `_plans_equal` + bit-identical `_egm_strategy_log` on every
# corpus model. Guards are deterministic pure functions of the expression, so
# the thread-count objection to timeouts (see the wall-clock bound note below)
# does not apply.
#
# G1 — multi-equation `symbolic_solve` without a Groebner backend. Verified in
#   the pinned Symbolics (6.58): the n≥2 path either (a) finds a non-polynomial
#   equation and returns `nothing` after a syntactic scan, or (b) reaches
#   `solve_multivar`, which THROWS "Groebner bases engine is required" when the
#   extension is absent — laundered by our catch into `nothing`. Either way
#   `solutions` stays `nothing`; the attempt only burns time (measured: the
#   non-poly scan alone cost 6.8 s on a two-asset stage-1 block). Gate on the
#   extension, not a version pin, so adding Groebner re-enables the attempt.
#
# G3 — single-equation solve where the unknown occurs inside an `abs(·)` or
#   `sign(·)` argument. Measured on two-asset (search-cost trace): every such call grinds
#   `ia_solve` through polynomial normalization and FAILS (85.7 s on
#   `_egm_a_prev`, whose χ-adjustment-cost term nests it under both). `ia_solve`
#   has no isolation rule through `abs`/`sign` (piecewise, non-invertible
#   without a branch choice), and the `roots_of` placeholder it degrades to is
#   rejected downstream (`_has_roots_of`). Empirical class, NOT a general
#   theorem — which is exactly why it ships behind the corpus A/B gate: any
#   model where such a solve would have succeeded flips the strategy log, and
#   the gate refuses the guard.
# ─────────────────────────────────────────────────────────────────────────────

const _G1_SKIP_GROEBNERLESS_SYSTEM = Ref(true)
const _G3_SKIP_ABS_SIGN_UNKNOWN    = Ref(true)

_groebner_available() = Base.get_extension(Symbolics, :SymbolicsGroebnerExt) !== nothing

# True if `sym` occurs anywhere inside the ARGUMENTS of an `abs(...)` or
# `sign(...)` call in `expr` (post-normalizer AST, raw symbols).
function _sym_under_abs_sign(sym::Symbol, expr)
    expr isa Expr || return false
    if expr.head == :call && !isempty(expr.args) &&
       (expr.args[1] === :abs || expr.args[1] === :sign)
        any(a -> _sym_in_ast(sym, a), expr.args[2:end]) && return true
    end
    return any(a -> _sym_under_abs_sign(sym, a), expr.args)
end

"""Record one swallowed symbolic-solve failure. Thread-safe; no-op unless debugging."""
function _record_symbolic_failure!(site::AbstractString, what::AbstractString, e)
    # A stop (Ctrl+C, or the server's) is not a symbolic failure. The catches
    # that call this turn any exception into "no closed form" and go on, so a
    # Ctrl+C during a long symbolic solve was ignored (found 2026-12-12).
    _pass_stop(e)
    _SYMBOLIC_DEBUG[] || return nothing
    entry = (site  = String(site),
             what  = String(what),
             extype = string(typeof(e)),
             msg   = sprint(showerror, e),
             tid   = Threads.threadid(),
             nthreads = Threads.nthreads())
    @lock _SYMBOLIC_FAIL_LK push!(_SYMBOLIC_FAILURES, entry)
    return nothing
end

"""Enable/disable capture of swallowed symbolic-solve failures; clears the log."""
function set_symbolic_debug!(on::Bool)
    _SYMBOLIC_DEBUG[] = on
    @lock _SYMBOLIC_FAIL_LK empty!(_SYMBOLIC_FAILURES)
    return on
end

_symbolic_failures() = @lock _SYMBOLIC_FAIL_LK copy(_SYMBOLIC_FAILURES)


# ─────────────────────────────────────────────────────────────────────────────
# Search-cost trace.
#
# The build spends its time in symbolic SEARCH — `solve_for` / `symbolic_solve`
# attempts that mostly fail — and the strategy log only records the winner, so
# the cost of the losers is invisible. This trace records every attempt with
# wall-clock and outcome, so one instrumented build attributes the whole
# `egm_compile` + `mtk_reduction` cost. Off by default: `_search_log!` is a
# single Ref-load when off, and NO call site changes control flow — the trace
# must never be able to change what gets compiled (see the wall-clock bound
# note below).
#
# `_SEARCH_CTX` carries (branch, stage) identity down into ModelCompilation
# helpers that don't know which branch they serve. A ScopedValue, not a global,
# for the same reason as `_EGM_LOG_SINK`: `_try_symbolic_solve` spawns tasks and
# the parallel branch compile interleaves branches — scopes are inherited.
# ─────────────────────────────────────────────────────────────────────────────

const _SEARCH_LOG_ON = Ref(false)
const _SEARCH_LOG    = Vector{NamedTuple}()
const _SEARCH_LOG_LK = ReentrantLock()
const _SEARCH_CTX    = ScopedValue{NamedTuple{(:branch, :stage), Tuple{String, String}}}(
                           (branch = "", stage = ""))

"""Record one symbolic-search attempt. Thread-safe; a single Ref-load when off."""
@inline function _search_log!(site::Symbol, path::Symbol, n_eqs::Int, n_unknowns::Int,
                              seconds::Float64, success::Bool;
                              what::AbstractString = "")
    _SEARCH_LOG_ON[] || return nothing
    ctx = _SEARCH_CTX[]
    entry = (site = site, path = path, branch = ctx.branch, stage = ctx.stage,
             n_eqs = n_eqs, n_unknowns = n_unknowns,
             seconds = seconds, success = success, what = String(what))
    @lock _SEARCH_LOG_LK push!(_SEARCH_LOG, entry)
    return nothing
end

"""Enable/disable the search-cost trace; clears the log on either flip."""
function set_search_log!(on::Bool)
    _SEARCH_LOG_ON[] = on
    @lock _SEARCH_LOG_LK empty!(_SEARCH_LOG)
    return on
end

_search_log() = @lock _SEARCH_LOG_LK copy(_SEARCH_LOG)

"""
    search_report(; io = stdout, top = 10) -> Nothing

Aggregate the search-cost trace: per (site, path) — calls, total seconds,
success rate; then the `top` slowest individual calls with their context; then
any duplicate plan-cache digests (evidence for the session-level derive memo).
Run a build with `set_search_log!(true)` first.
"""
function search_report(; io::IO = stdout, top::Int = 10)
    log = _search_log()
    if isempty(log)
        println(io, "search_report: trace is empty (enable with set_search_log!(true))")
        return nothing
    end

    agg = Dict{Tuple{Symbol,Symbol}, Vector{Float64}}()   # (site,path) → [n, Σs, n_success]
    for e in log
        a = get!(agg, (e.site, e.path)) do; zeros(3) end
        a[1] += 1; a[2] += e.seconds; a[3] += e.success ? 1 : 0
    end
    rows = sort!(collect(agg); by = kv -> -kv.second[2])
    total_s = sum(a[2] for (_, a) in rows)

    println(io, "\n", "═"^72)
    println(io, "  search-cost trace — ", length(log), " records, ",
            round(total_s; digits = 1), " s attributed")
    println(io, "═"^72)
    println(io, rpad("site.path", 38), lpad("calls", 6), lpad("secs", 9),
            lpad("ok", 5), lpad("share", 7))
    for ((site, path), a) in rows
        println(io, rpad(string(site, ".", path), 38),
                lpad(string(Int(a[1])), 6),
                lpad(string(round(a[2]; digits = 2)), 9),
                lpad(string(Int(a[3])), 5),
                lpad(string(round(100a[2] / max(total_s, eps()); digits = 1), "%"), 7))
    end

    println(io, "─"^72)
    println(io, "  top ", top, " slowest calls")
    slow = sort(log; by = e -> -e.seconds)
    for e in first(slow, min(top, length(slow)))
        println(io, "  ", round(e.seconds; digits = 2), "s  ",
                e.site, ".", e.path,
                "  [", isempty(e.branch) ? "-" : e.branch, "/",
                isempty(e.stage) ? "-" : e.stage, "]  ",
                e.n_eqs, "eq/", e.n_unknowns, "unk  ",
                e.success ? "ok" : "FAIL", "  ",
                first(e.what, 70))
    end

    digests = Dict{String, Int}()
    for e in log
        e.site === :plan_key || continue
        digests[e.what] = get(digests, e.what, 0) + 1
    end
    dups = [(d, n) for (d, n) in digests if n > 1]
    if !isempty(dups)
        println(io, "─"^72)
        println(io, "  duplicate stage-plan keys (same derive input seen n times):")
        for (d, n) in sort!(dups; by = last, rev = true)
            println(io, "  ", n, "×  ", first(d, 16), "…")
        end
    elseif !isempty(digests)
        println(io, "─"^72)
        println(io, "  stage-plan keys: ", length(digests), ", all distinct (no dedup available)")
    end
    println(io, "═"^72)
    return nothing
end


# ─────────────────────────────────────────────────────────────────────────────
# Symbolic-solve wall-clock bound.
#
# `_try_symbolic_solve` / `_try_substitution_chain` run Symbolics on a spawned
# task and abandon the result if it overruns `timeout_s`. That bound interacts
# badly with thread count, and the interaction is NOT obvious:
#
#   `timedwait` does not interrupt anything — it POLLS `istaskdone` and sleeps
#   between polls. Sleeping yields to the scheduler. At `nthreads == 1` the
#   scheduler has exactly one runnable task to hand the thread to: the spawned
#   Symbolics computation. That computation is a tight allocation-heavy loop
#   with no `yield()`, so it never returns the thread until it FINISHES. By the
#   time the poll runs again, `istaskdone` is already true.
#
#   Measured (spawn a non-yielding loop; 1 s bound):
#       nthreads=1  timedwait -> :ok         after 1.86 s   ← bound never fired
#       nthreads=2  timedwait -> :timed_out  after 1.04 s   ← bound fired
#
# So the historical 30 s default has NEVER taken effect: Helix has always run
# single-threaded, and every symbolic solve has been allowed to run to
# completion. Merely setting `JULIA_NUM_THREADS > 1` would therefore start
# abandoning long solves and silently downgrade closed-form EGM steps to Newton
# steps — changing the compiled model, not just its speed.
#
# Default is `Inf`: preserve today's behaviour at ANY thread count, so that
# enabling threads is semantics-preserving. A doomed solve already hangs the
# build at one thread, so `Inf` is not a regression. Callers that genuinely want
# a bound (a web request, say) can set one; the timeout path now warns loudly
# instead of failing silently.
# ─────────────────────────────────────────────────────────────────────────────

const _SYMBOLIC_SOLVE_TIMEOUT_S = Ref{Float64}(Inf)

"""
    set_symbolic_solve_timeout!(secs) -> Float64

Bound the wall-clock time any single Symbolics solve may take during model
compilation. `Inf` (the default) means "no bound", which reproduces Helix's
historical single-threaded behaviour at every thread count.

A finite bound only has any effect when `Threads.nthreads() > 1` — see the note
above. Setting one means accepting that some EGM steps may compile to an
iterative Newton solve rather than a closed form.
"""
function set_symbolic_solve_timeout!(secs::Real)
    secs > 0 || helix_error(:HX_BUILD_SYMSOLVE_TIMEOUT_ARG; got = secs)
    _SYMBOLIC_SOLVE_TIMEOUT_S[] = Float64(secs)
    return _SYMBOLIC_SOLVE_TIMEOUT_S[]
end

"""
    _await_symbolic(task, timeout_s, what) -> result or nothing

Wait for a spawned Symbolics task. Unbounded when `timeout_s` is infinite (the
default) — the only way to make thread count irrelevant to what gets compiled.
Returns `nothing` on overrun, with a loud warning: abandoning an analytic solve
is a real, silent performance cliff, and it used to be invisible.
"""
function _await_symbolic(task, timeout_s::Float64, what::AbstractString)
    if !isfinite(timeout_s)
        return fetch(task)
    end
    if timedwait(() -> istaskdone(task), timeout_s) !== :ok
        helix_warn(:HX_BUILD_SYMSOLVE_ABANDONED; t = timeout_s)
        return nothing
    end
    return fetch(task)
end


# ─────────────────────────────────────────────────────────────────────────────
# AST-level helpers for analytic EGM inversion
# ─────────────────────────────────────────────────────────────────────────────

# True if `sym` appears anywhere in `expr` (post-normalizer AST, raw symbols).
function _sym_in_ast(sym::Symbol, expr)
    expr isa Symbol && return expr == sym
    expr isa Expr   || return false
    return any(a -> _sym_in_ast(sym, a), expr.args)
end

# Evaluate an expression that should be a numeric constant (numbers + arithmetic
# on numbers only).  Returns a Float64 or nothing if the expression contains any
# non-numeric symbol.
function _eval_const(expr)
    expr isa Real && return Float64(expr)
    if expr isa Expr && expr.head == :call
        if length(expr.args) == 2 && expr.args[1] === :-   # unary minus
            inner = _eval_const(expr.args[2])
            isnothing(inner) && return nothing
            return -inner
        end
        if length(expr.args) == 3 && expr.args[1] in (:+, :-, :*, :/)
            a = _eval_const(expr.args[2])
            b = _eval_const(expr.args[3])
            (isnothing(a) || isnothing(b)) && return nothing
            op = expr.args[1]
            op === :+ && return a + b
            op === :- && return a - b
            op === :* && return a * b
            op === :/ && b != 0.0 && return a / b
        end
    end
    return nothing
end

# Substitute symbols from `param_vals` with their concrete values in an AST.
function _subst_params(expr, param_vals::Dict{Symbol,Any})
    expr isa Symbol && return get(param_vals, expr, expr)
    expr isa Expr   || return expr
    return Expr(expr.head, [_subst_params(a, param_vals) for a in expr.args]...)
end

# Full post-substitution pipeline: fold concrete params, then rewrite
# `sign(u)·abs(u)^n` / `abs(u)^n` patterns with literal integer `n`, then
# constant-fold (collapses `^1`, `^0`, `0·x`, `1·x`, …). Run at the same
# sites where `_subst_params` was previously called alone (see
# `_try_power_inversion` and `_mtk_compile_stage` Step 4½). Defined *after*
# `_simplify_sign_abs_int_pow` and `_simplify_expr` are declared below.
function _full_param_simplify(expr, param_vals::Dict{Symbol,Any})
    return _simplify_expr(_simplify_sign_abs_int_pow(_subst_params(expr, param_vals)))
end

# Given an AST `side` that contains `unk` in a power-law form (coeff * unk^p
# or unk^p), and `other_side` which does NOT contain `unk`, return the
# inverted expression for `unk`.  Returns nothing if the pattern is not matched.
function _try_extract_power_form(side, unk::Symbol, other_side; label::AbstractString = "")
    side isa Expr && side.head == :call || return nothing
    # `x^p = y` with p = 1/n (n a whole number other than ±1) holds only where
    # y ≥ 0, since `x^p` is not negative: `y^n` at a negative `y` is a root the
    # inversion invented. The formula carries the switch of `_pow_checked`.
    inverse(base, p_val) = (inv_p = 1.0 / p_val;
        (!isinteger(p_val) && isinteger(inv_p)) ?
            Expr(:call, :_pow_checked, base, inv_p, :__hetstrict__, String(label)) :
            :(($base) ^ $inv_p))

    # Case 1: bare unk^p
    if side.args[1] === :^ && length(side.args) == 3 &&
       side.args[2] === unk && !_sym_in_ast(unk, side.args[3])
        p_val = _eval_const(side.args[3])
        (isnothing(p_val) || p_val == 0.0) && return nothing
        return inverse(other_side, p_val)
    end

    # Case 2: product where exactly one factor is unk^p, rest are coeff
    if side.args[1] === :* && length(side.args) >= 3
        factors   = side.args[2:end]
        unk_idxs  = findall(f -> _sym_in_ast(unk, f), factors)
        length(unk_idxs) == 1 || return nothing
        ui        = only(unk_idxs)
        uf        = factors[ui]
        coeff_fac = [factors[i] for i in eachindex(factors) if i != ui]

        uf isa Expr && uf.head == :call && uf.args[1] === :^ &&
            length(uf.args) == 3 && uf.args[2] === unk &&
            !_sym_in_ast(unk, uf.args[3]) || return nothing

        p_val = _eval_const(uf.args[3])
        (isnothing(p_val) || p_val == 0.0) && return nothing
        coeff_expr = length(coeff_fac) == 1 ? coeff_fac[1] :
                     Expr(:call, :*, coeff_fac...)
        return inverse(:($other_side / $coeff_expr), p_val)
    end

    return nothing
end

# ── An equation left to Newton that has more than one real root ──────────────
# `λ = (c - τ*h^ω)^(-2)` holds for `c = τ*h^ω + λ^(-1/2)` and for
# `c = τ*h^ω - λ^(-1/2)`. Both satisfy the equation, so Helix has no ground to
# prefer one; Newton converges to the one nearer its start, cell by cell
# (students' final projects, 2026-12-10: negative consumption on part of the
# grid, "Converged"). The two roots lie on the two sides of the point where the
# term under the even power is zero. The same form is in every model with CRRA
# utility, an even γ and a labor choice, where the term is consumption and is
# positive everywhere; a warning at the build would be printed for all of them
# (it was, on 12 of the 17 tutorial files, 2026-12-12). So the compile only
# notes the term, in its log, which the plan cache keeps; the build hands the
# notes to the steady state (`even_power_terms`), and the accepted steady state
# is looked at: Helix says so when households sit where the term is negative
# (HX-SS-AGENT-ROOTS, `_ss_even_power_notice`).
const _TWO_ROOTS_TAG = "TWO-ROOTS "
const _TWO_ROOTS_SEP = " ⟂ "

# The bases of the even whole-number powers that hold `unk`.
function _even_power_bases!(out::Vector{Any}, ex, unk::Symbol)
    ex isa Expr || return out
    if ex.head === :call && ex.args[1] === :^ && length(ex.args) == 3 &&
            _sym_in_ast(unk, ex.args[2])
        p = _eval_const(ex.args[3])
        p !== nothing && isinteger(p) && p != 0 && iseven(Int(p)) && push!(out, ex.args[2])
    end
    foreach(a -> _even_power_bases!(out, a, unk), ex.args)
    return out
end
_in_even_power(ex, unk::Symbol) = !isempty(_even_power_bases!(Any[], ex, unk))

# Does `unk` appear in `ex` only inside copies of `base`? Only then does the
# equation depend on `unk` through `base^even` alone, and only then is the
# point with the sign of `base` reversed a second root. The two-asset
# adjustment cost, `(a - (1+ra)*a(-1))^2 / ((1+ra)*a(-1) + χ0)` beside
# `sign(a - (1+ra)*a(-1))`, holds the unknown outside the square as well: a
# withdrawal (a negative base) is then a different point of the model, not a
# second root, and no note is written (it was, on 73% of the households of the
# two-asset model, 2026-12-12).
function _sym_only_inside(ex, unk::Symbol, base)
    ex == base && return true
    ex === unk && return false
    ex isa Expr || return true
    return all(a -> _sym_only_inside(a, unk, base), ex.args)
end

function _note_two_roots!(eqs, unks, param_vals, normalizer, endog_state, env_var)
    for eq in eqs
        parts = split(eq, "="; limit = 2)
        length(parts) == 2 || continue
        sides = try
            [_full_param_simplify(normalizer(Meta.parse(strip(String(p))), endog_state, env_var),
                                  param_vals) for p in parts]
        catch
            continue
        end
        for u in unks, sd in sides, base in _even_power_bases!(Any[], sd, u)
            all(x -> _sym_only_inside(x, u, base), sides) || continue
            _egm_log!(_TWO_ROOTS_TAG * string(base) * _TWO_ROOTS_SEP *
                      _checked_inverse_label([eq], u))
        end
    end
    return nothing
end

# The agent block's own names, back in the model file's notation.
_pretty_egm_names(s) = replace(String(s),
    r"_egm_E(\w+)"        => s"\1(+1)",
    r"_egm_(\w+?)_next"   => s"\1",
    r"_egm_(\w+?)_prev"   => s"\1(-1)")

# What the strict pass reports for a one-sided inverse: the equation as the
# agent's block solves it (the other equations already substituted), with the
# block's own names put back into the model file's notation, and the unknown.
function _checked_inverse_label(eq_strs, unknown)
    return "`" * join((_pretty_egm_names(e) for e in eq_strs), "`, `") * "`, solved for `" *
           _pretty_egm_names(unknown) * "`"
end

# ── Plan dump (debug) ────────────────────────────────────────────────────────
# With ENV["HELIX_DEBUG_EGM_PLAN"] set to a file path, the household compile
# appends one line per symbolic decision: each residual it hands to Symbolics,
# every root a solve returns and the one kept, and the triangular plan's
# (equation → unknown, method) steps. Unset (the default): no effect.
const _PLAN_DUMP_LOCK = ReentrantLock()
function _plan_dump(parts...)
    path = get(ENV, "HELIX_DEBUG_EGM_PLAN", "")
    isempty(path) && return nothing
    lock(_PLAN_DUMP_LOCK) do
        open(io -> println(io, parts...), path, "a")
    end
    return nothing
end

"""
    _try_power_inversion(eq_str, unknown_sym, x_syms, θ_fields, endog_state,
                         env_var, param_vals; normalizer) -> Expr or nothing

Fast, allocation-free analytic inversion for power-law FOC equations of the form

    coeff(θ) * x^p = rhs(x_other, θ)

where `p` is a concrete numeric exponent (after substituting `param_vals`).
Returns the `Expr` of a function `(x, θ) -> [solution]` (checked to compile as a
`RuntimeGeneratedFunction`; `_materialize_stage` compiles it later), or
`nothing` if the pattern is not recognised.

Called before `_try_symbolic_solve` in Steps 1 and 2 of `_detect_strategy`.
"""
function _try_power_inversion(eq_str::String, unknown_sym::Symbol, args...; kwargs...)
    # Search-cost trace wrapper — identical result, records wall + outcome when the
    # search log is on. Zero-overhead single Ref-load when off.
    _SEARCH_LOG_ON[] ||
        return _try_power_inversion_impl(eq_str, unknown_sym, args...; kwargs...)
    t0 = time()
    r  = _try_power_inversion_impl(eq_str, unknown_sym, args...; kwargs...)
    _search_log!(:power_inversion, :total, 1, 1, time() - t0, r !== nothing;
                 what = "invert $(unknown_sym)")
    return r
end

function _try_power_inversion_impl(eq_str::String,
                               unknown_sym::Symbol,
                               x_syms::Dict{Symbol,Int},
                               θ_fields::Dict{Symbol,Symbol},
                               endog_state::Union{Symbol, Vector{Symbol}},
                               env_var::Union{Symbol, Vector{Symbol}},
                               param_vals::Dict{Symbol,Any};
                               normalizer = _normalize_egm_ast)
    parts = split(eq_str, "="; limit = 2)
    length(parts) == 2 || return nothing

    lhs_raw = Meta.parse(strip(String(parts[1])))
    rhs_raw = Meta.parse(strip(String(parts[2])))

    lhs = normalizer(lhs_raw, endog_state, env_var)
    rhs = normalizer(rhs_raw, endog_state, env_var)

    lhs_sub = _full_param_simplify(lhs, param_vals)
    rhs_sub = _full_param_simplify(rhs, param_vals)

    lhs_has = _sym_in_ast(unknown_sym, lhs_sub)
    rhs_has = _sym_in_ast(unknown_sym, rhs_sub)

    label = _checked_inverse_label([eq_str], unknown_sym)
    if lhs_has && !rhs_has
        inv_expr = _try_extract_power_form(lhs_sub, unknown_sym, rhs_sub; label)
    elseif rhs_has && !lhs_has
        inv_expr = _try_extract_power_form(rhs_sub, unknown_sym, lhs_sub; label)
    else
        return nothing
    end

    isnothing(inv_expr) && return nothing

    sol_code = _transform_egm_expr(inv_expr, x_syms, θ_fields)
    fn_body  = :(function(x, θ)
        TF    = eltype(x[1])
        _sol1 = $sol_code
        return [_sol1]
    end)

    # Return the `Expr` recipe, not a live function — `_materialize_stage` cooks
    # it later. We still `@RuntimeGeneratedFunction` here to VALIDATE the recipe
    # compiles: an un-cookable body must map to `nothing` (⇒ strategy falls back
    # to Newton), exactly as before. RGF caches bodies by content id, so the
    # re-cook in materialize is free and yields the identical closure.
    try
        @RuntimeGeneratedFunction(fn_body)
        return fn_body
    catch
        return nothing
    end
end


# ─────────────────────────────────────────────────────────────────────────────
# Symbolics-based compile-time analytic EGM solve
# ─────────────────────────────────────────────────────────────────────────────

"""
    _julia_ast_to_symbolics(expr, sym_map) -> Symbolics.Num

Recursively converts a normalized Julia AST (from `_normalize_egm_ast` or
`_normalize_envelope_ast`) to a Symbolics expression.

- Numbers pass through unchanged.
- Symbols are looked up in `sym_map`; unrecognised symbols become fresh
  Symbolics variables (so unknown symbols don't silently disappear).
- Standard operators (+, -, *, /, ^) and elementary functions (exp, log, ln,
  sqrt, abs, sign, sin, cos, tan) dispatch to their Symbolics equivalents.
"""
function _julia_ast_to_symbolics(expr, sym_map::Dict{Symbol,Any})
    expr isa Number && return expr
    if expr isa Symbol
        return get(sym_map, expr) do
            Symbolics.variable(expr)
        end
    end
    (expr isa Expr && expr.head == :call) ||
        error("_julia_ast_to_symbolics: unsupported node $(typeof(expr)): $expr")

    func = expr.args[1]
    args = [_julia_ast_to_symbolics(a, sym_map) for a in expr.args[2:end]]

    func === :+    && return foldl(+, args)
    func === :-    && return (length(args) == 1 ? -args[1] : args[1] - args[2])
    func === :*    && return foldl(*, args)
    func === :/    && return args[1] / args[2]
    func === :^    && return args[1] ^ args[2]
    func === :exp  && return exp(args[1])
    func === :log  && return log(args[1])
    func === :ln   && return log(args[1])
    func === :sqrt && return sqrt(args[1])
    func === :abs  && return abs(args[1])
    func === :sign && return sign(args[1])
    func === :sin  && return sin(args[1])
    func === :cos  && return cos(args[1])
    func === :tan  && return tan(args[1])
    error("_julia_ast_to_symbolics: unsupported function :$func in $expr")
end


"""
    _try_symbolic_solve(eq_strs, unknown_syms, x_syms, θ_fields,
                        endog_state, env_var; normalizer, param_vals, timeout_s)
        → Union{Expr, Nothing}

Attempt to solve `eq_strs` analytically for `unknown_syms` using Symbolics.jl.
Runs on a spawned task. `param_vals` are concrete parameter values substituted
before the solve. `timeout_s` defaults to `_SYMBOLIC_SOLVE_TIMEOUT_S[]`,
which is `Inf` — i.e. **unbounded**, so that what gets compiled does not depend on
`Threads.nthreads()`. See the note beside `_SYMBOLIC_SOLVE_TIMEOUT_S` for why a
finite bound is thread-count-sensitive.

Returns the `Expr` of a function `eval_fn(x::Vector{Matrix}, θ) → Vector{Matrix{TF}}`
on success (one output matrix per unknown, in the same order as `unknown_syms`;
checked to compile as a `RuntimeGeneratedFunction`, and compiled later by
`_materialize_stage`), or `nothing` on failure (timeout, Symbolics exception, or
partial solution).

The returned function uses the same broadcasting infrastructure as the rest of
the EGM compiled functions and is ForwardDiff-transparent.

This function is called at compile time only; it never runs on the hot path.

Notes:
- `Symbolics.solve_for` handles linear systems.  For nonlinear equations
  (e.g. CRRA Euler equations with symbolic σ) it will typically fail; the
  function then tries `symbolic_solve` (on one equation unless the G3 guard
  skips it; on a system only when the Groebner extension is loaded, see the
  G1 guard) and returns `nothing` if that fails too,
  falling back to Newton.  Linear sub-equations such as
  budget constraints are reliably solved analytically.
- The Symbolics computation is isolated on a spawned task; any exception returns
  `nothing` with no side effects on the main compilation. A timeout (only
  reachable when a finite bound is set AND nthreads>1) also returns `nothing`,
  now with a loud warning.
"""
function _try_symbolic_solve(eq_strs::Vector{String},
                              unknown_syms::Vector{Symbol},
                              x_syms::Dict{Symbol,Int},
                              θ_fields::Dict{Symbol,Symbol},
                              endog_state::Union{Symbol, Vector{Symbol}},
                              env_var::Union{Symbol, Vector{Symbol}};
                              normalizer  = _normalize_egm_ast,
                              param_vals  :: Dict{Symbol,Any} = Dict{Symbol,Any}(),
                              timeout_s::Float64 = _SYMBOLIC_SOLVE_TIMEOUT_S[])
    (isempty(eq_strs) || isempty(unknown_syms)) && return nothing

    # All symbolic variable names: unknowns (from x_syms) + θ knowns
    all_sym_names = union(Set(keys(x_syms)), Set(keys(θ_fields)))

    # Capture module-level functions so the spawned task can call them
    local_normalizer        = normalizer
    local_transform         = _transform_egm_expr
    local_julia_to_sym      = _julia_ast_to_symbolics
    local_param_vals        = param_vals
    _dbg_what               = "symbolic_solve for " * join(unknown_syms, ", ") *
                              " ⟨" * first(join(eq_strs, " ∥ "), 110) * "⟩"

    # G3 pre-classification (see the guard block above `_G3_SKIP_ABS_SIGN_UNKNOWN`):
    # single equation, single unknown, and the unknown occurs inside an abs/sign
    # argument on the normalized raw AST. Computed here (cheap, param-independent)
    # so the skip decision is a pure function of the call's inputs.
    _g3_hit = false
    if _G3_SKIP_ABS_SIGN_UNKNOWN[] && length(eq_strs) == 1 && length(unknown_syms) == 1
        _g3_hit = try
            parts = split(eq_strs[1], "="; limit = 2)
            if length(parts) == 2
                l = normalizer(Meta.parse(strip(String(parts[1]))), endog_state, env_var)
                r = normalizer(Meta.parse(strip(String(parts[2]))), endog_state, env_var)
                _sym_under_abs_sign(unknown_syms[1], l) ||
                    _sym_under_abs_sign(unknown_syms[1], r)
            else
                false
            end
        catch
            false
        end
    end
    local_g3_hit = _g3_hit

    # Spawn the Symbolics computation. NOTE at nthreads=1 this is a task, not a
    # thread: it runs on the main thread and to completion. See `_await_symbolic`.
    # `_SYMBOLIC_LOCK` serializes entry into Symbolics: it is not concurrency-safe,
    # and a concurrent `symbolic_solve` silently returns `nothing` (⇒ a compiled
    # model that differs from the serial one). See the lock's comment block.
    _assert_symbolic_lock_free("_try_symbolic_solve")
    task = Threads.@spawn _maybe_lock(_SYMBOLIC_LOCK, _LOCK_SYMBOLIC) do
        local fn_expr = nothing
        local _t_setup = time()
        try
            # Build sym_map: Symbol → concrete value (if known) or Symbolics variable.
            # Substituting concrete parameter values (e.g. γ=2.0, ν=2.0) lets
            # Symbolics.solve_for invert power-law FOCs like c^(-γ) → c = λ^(-1/γ)
            # that it cannot handle when the exponent is a symbolic unknown.
            sym_map = Dict{Symbol,Any}(
                s => (haskey(local_param_vals, s) ? local_param_vals[s] : Symbolics.variable(s))
                for s in all_sym_names
            )

            # Parse equations → Symbolics residual expressions (LHS − RHS)
            sym_resids = Any[]
            for eq_str in eq_strs
                parts = split(eq_str, "="; limit = 2)
                length(parts) == 2 ||
                    error("equation needs '=': $eq_str")
                lhs_norm = local_normalizer(Meta.parse(strip(String(parts[1]))),
                                            endog_state, env_var)
                rhs_norm = local_normalizer(Meta.parse(strip(String(parts[2]))),
                                            endog_state, env_var)
                push!(sym_resids,
                      local_julia_to_sym(lhs_norm, sym_map) -
                      local_julia_to_sym(rhs_norm, sym_map))
            end

            sym_unknowns = [sym_map[u] for u in unknown_syms]
            _plan_dump("SOLVE  for ", join(unknown_syms, ","), "  resid: ",
                       join(string.(sym_resids), "  ∥  "))
            _search_log!(:symbolic_solve, :setup, length(sym_resids), length(sym_unknowns),
                         time() - _t_setup, true; what = _dbg_what)

            # Primary: solve_for — fast, reliable for linear systems.
            # Fallback: symbolic_solve — handles nonlinear algebraic equations
            # (power laws, rational FOCs) for the single-equation case.
            # symbolic_solve returns Vector{Num} for one unknown; we take first().
            solutions = nothing
            _t_att = time()
            try
                s = Symbolics.solve_for(sym_resids, sym_unknowns; simplify = true)
                length(s) == length(unknown_syms) && (solutions = s)
                _plan_dump("  solve_for → ", solutions === nothing ? "none" : join(string.(solutions), "  ∥  "))
            catch e
                _record_symbolic_failure!("solve_for", _dbg_what, e)
            end
            _search_log!(:symbolic_solve, :solve_for, length(sym_resids), length(sym_unknowns),
                         time() - _t_att, solutions !== nothing; what = _dbg_what)

            if isnothing(solutions) && length(sym_resids) == 1 && length(sym_unknowns) == 1
                # G3: the unknown sits inside an abs/sign argument — measured to
                # grind ia_solve to a rejected `roots_of` every time (85.7 s on
                # two-asset `_egm_a_prev`). Skip; the corpus A/B gate enforces
                # that this changes no plan and no strategy-log line.
                if local_g3_hit
                    _search_log!(:symbolic_solve, :solve_1eq_skipped, 1, 1, 0.0, false;
                                 what = _dbg_what)
                else
                    _t_att = time()
                    # try/finally (no catch): the trace must record the time even when
                    # symbolic_solve throws, WITHOUT changing what propagates to the
                    # outer catch (which launders exceptions into "no closed form" —
                    # see the comment below).
                    try
                        s = Logging.with_logger(Logging.NullLogger()) do
                            Symbolics.symbolic_solve(sym_resids[1], sym_unknowns[1])
                        end
                        # `symbolic_solve` returns `nothing` (not an empty vector) when it
                        # gives up. `isempty(nothing)` throws MethodError, which the outer
                        # catch then launders into "no closed form exists" — the same
                        # answer, but it buries every real error underneath it.
                        _plan_dump("  symbolic_solve (1 eq) → ",
                                   s === nothing ? "nothing" : "$(length(s)) root(s): " * join(string.(s), "  ∥  "),
                                   s === nothing || isempty(s) ? "" : "   KEPT first")
                        if s !== nothing && !isempty(s)
                            solutions = [first(s)]
                        end
                    finally
                        _search_log!(:symbolic_solve, :solve_1eq, 1, 1,
                                     time() - _t_att, solutions !== nothing; what = _dbg_what)
                    end
                end
            end

            # Multi-equation nonlinear: try symbolic_solve on the full system.
            # Symbolics handles substitution/elimination internally (e.g. quadratic
            # arising from CRRA + labour FOC + budget constraint after param substitution).
            if isnothing(solutions) && length(sym_resids) > 1
                # G1: without the Groebner extension the n≥2 path has NO success
                # route — non-polynomial systems return `nothing` after a scan
                # (which itself cost 6.8 s on a two-asset block), polynomial ones
                # throw "Groebner bases engine is required" (laundered to
                # `nothing` by the catch). Provably identical outcome, skipped.
                if _G1_SKIP_GROEBNERLESS_SYSTEM[] && !_groebner_available()
                    _search_log!(:symbolic_solve, :solve_system_skipped,
                                 length(sym_resids), length(sym_unknowns), 0.0, false;
                                 what = _dbg_what)
                else
                    _t_att = time()
                    try
                        s = Logging.with_logger(Logging.NullLogger()) do
                            Symbolics.symbolic_solve(sym_resids, sym_unknowns)
                        end
                        _plan_dump("  symbolic_solve (system) → ",
                                   s === nothing ? "nothing" : "$(length(s)) solution(s): " * join(string.(s), "  ∥  "))
                        if s !== nothing && !isempty(s)
                            sol_cand = first(s)
                            if sol_cand isa AbstractVector &&
                                    length(sol_cand) == length(sym_unknowns)
                                solutions = collect(sol_cand)
                            end
                        end
                    catch e
                        _record_symbolic_failure!("symbolic_solve/system", _dbg_what, e)
                    end
                    _search_log!(:symbolic_solve, :solve_system, length(sym_resids), length(sym_unknowns),
                                 time() - _t_att, solutions !== nothing; what = _dbg_what)
                end
            end

            isnothing(solutions) &&
                error("no solution found for unknowns $(unknown_syms)")
            _t_att = time()

            # Convert each solution back to a broadcasting Julia AST.
            # Guard against symbolic_solve returning a RootsOf placeholder (emitted
            # when Nemo is absent and no closed form is found).
            _has_roots_of(e::Expr) = (e.head == :call && !isempty(e.args) &&
                                       e.args[1] === :roots_of) ||
                                      any(_has_roots_of, e.args)
            _has_roots_of(_)       = false

            n_unk       = length(unknown_syms)
            result_syms = [Symbol("_sol", i) for i in 1:n_unk]
            body_exprs  = Expr[]

            for (i, sol) in enumerate(solutions)
                sol_ast  = Symbolics.toexpr(sol)
                _has_roots_of(sol_ast) &&
                    error("symbolic_solve returned RootsOf placeholder")
                sol_ast  = _plain_symbolics_answer(sol_ast; square = :checked,
                               label = _checked_inverse_label(eq_strs, unknown_syms[i]))
                sol_ast === nothing &&
                    error("symbolic_solve returned an answer outside the real numbers")
                sol_code = local_transform(sol_ast, x_syms, θ_fields)
                push!(body_exprs, :($(result_syms[i]) = $(sol_code)))
            end

            push!(body_exprs, :(return [$(result_syms...)]))
            fn_body = Expr(:block, body_exprs...)
            fn_expr = :(function(x, θ)
                TF = eltype(x[1])
                $fn_body
            end)
            _search_log!(:symbolic_solve, :emit, length(sym_resids), length(sym_unknowns),
                         time() - _t_att, true; what = _dbg_what)
        catch e
            _record_symbolic_failure!("outer", _dbg_what, e)
            fn_expr = nothing
        end
        fn_expr
    end

    what = _dbg_what
    raw  = _await_symbolic(task, timeout_s, what)
    isnothing(raw) && return nothing

    # Return the `Expr` recipe; `_materialize_stage` cooks it. Validate-cook here
    # (world-age safe, on the main thread) so an un-cookable body maps to
    # `nothing` — the same "no closed form ⇒ fall back to Newton" contract as
    # before. RGF caches bodies by content id ⇒ the re-cook in materialize is free.
    try
        @RuntimeGeneratedFunction(raw)
        return raw
    catch
        return nothing
    end
end


"""
    _try_substitution_chain(eq_strs, unknowns, x_syms, θ_fields, endog_state, env_var;
                             normalizer, param_vals, timeout_s) → Expr or nothing

For a coupled block of k ≥ 2 equations that could not be triangulated by the
standard graph peel, attempts symbolic substitution-elimination:

1. For each candidate root variable r, try to express k−1 other variables
   symbolically in terms of r (using solve_for / symbolic_solve one variable at a
   time), substituting each result into the remaining equations as we go.
2. The surviving equation is then a 1D equation in r — solved with symbolic_solve.
3. Each chain variable's expression is further simplified by substituting the root
   solution, so every output is a pure closed-form function of θ only.
4. The `Expr` of a composite function that evaluates all k unknowns without any
   Newton iteration is returned (checked to compile as a RuntimeGeneratedFunction;
   `_materialize_stage` compiles it later).

Returns nothing if no root candidate succeeds (either the chain cannot be built
or the final 1D equation has no closed-form solution).
"""
function _try_substitution_chain(eq_strs::Vector{String},
                                  unknowns::Vector{Symbol},
                                  x_syms::Dict{Symbol,Int},
                                  θ_fields::Dict{Symbol,Symbol},
                                  endog_state::Union{Symbol, Vector{Symbol}},
                                  env_var::Union{Symbol, Vector{Symbol}};
                                  normalizer  = _normalize_egm_ast,
                                  param_vals  :: Dict{Symbol,Any} = Dict{Symbol,Any}(),
                                  timeout_s   :: Float64 = _SYMBOLIC_SOLVE_TIMEOUT_S[])
    length(unknowns) >= 2 || return nothing

    local_normalizer   = normalizer
    local_transform    = _transform_egm_expr
    local_julia_to_sym = _julia_ast_to_symbolics
    local_param_vals   = param_vals
    all_sym_names      = union(Set(keys(x_syms)), Set(keys(θ_fields)))

    _assert_symbolic_lock_free("_try_substitution_chain")
    task = Threads.@spawn _maybe_lock(_SYMBOLIC_LOCK, _LOCK_SYMBOLIC) do
        local fn_expr = nothing
        local _t_body = time()
        try
            sym_map = Dict{Symbol,Any}(
                s => (haskey(local_param_vals, s) ? local_param_vals[s]
                                                   : Symbolics.variable(s))
                for s in all_sym_names
            )

            _hro(e::Expr) = (e.head == :call && !isempty(e.args) &&
                              e.args[1] === :roots_of) || any(_hro, e.args)
            _hro(_)        = false
            hro_sym(x)     = try _hro(Symbolics.toexpr(x)) catch e; _pass_stop(e); false end

            # 1D solve helper: try solve_for then symbolic_solve for a single unknown
            function sym_solve_1d(res, svar)
                sol = nothing
                _t1d = time()
                try
                    s = Symbolics.solve_for([res], [svar]; simplify = true)
                    length(s) == 1 && !hro_sym(first(s)) && (sol = first(s))
                catch e; _pass_stop(e); end
                _search_log!(:subst_chain, :chain_solve_for, 1, 1,
                             time() - _t1d, sol !== nothing; what = string(svar))
                if isnothing(sol)
                    _t1d = time()
                    try
                        s = Logging.with_logger(Logging.NullLogger()) do
                            Symbolics.symbolic_solve(res, svar)
                        end
                        !isempty(s) && !hro_sym(first(s)) && (sol = first(s))
                    catch e; _pass_stop(e); end
                    _search_log!(:subst_chain, :chain_solve_1eq, 1, 1,
                                 time() - _t1d, sol !== nothing; what = string(svar))
                end
                sol
            end

            k = length(unknowns)

            # Parse all equations as Symbolics residuals (LHS − RHS)
            sym_resids_base = map(eq_strs) do eq_str
                parts = split(eq_str, "="; limit = 2)
                lhs = local_normalizer(Meta.parse(strip(String(parts[1]))),
                                       endog_state, env_var)
                rhs = local_normalizer(Meta.parse(strip(String(parts[2]))),
                                       endog_state, env_var)
                local_julia_to_sym(lhs, sym_map) - local_julia_to_sym(rhs, sym_map)
            end

            # Try each unknown as the "root" (solved last from the final 1D equation)
            for root_idx in 1:k
                root_sym  = unknowns[root_idx]
                root_svar = sym_map[root_sym]
                isa(root_svar, Number) && continue

                sym_resids  = copy(sym_resids_base)
                used_eq_idx = Set{Int}()
                chain       = []   # (var_idx::Int, sol_sym_in_terms_of_root_and_θ)
                solved_syms = Set{Symbol}([root_sym])  # vars whose sym expr we know

                # Greedily build the k−1 substitution steps
                progress = true
                while progress && length(chain) < k - 1
                    progress = false
                    for (ei, res) in enumerate(sym_resids)
                        ei in used_eq_idx && continue
                        # Free unknowns in this equation (not yet expressed in terms of root)
                        free = filter(unknowns) do v
                            v ∈ solved_syms && return false
                            sv = sym_map[v]
                            isa(sv, Number) && return false
                            any(rv -> isequal(rv, sv), Symbolics.get_variables(res))
                        end
                        length(free) == 1 || continue
                        target      = only(free)
                        target_svar = sym_map[target]
                        target_idx  = findfirst(==(target), unknowns)

                        sol = sym_solve_1d(res, target_svar)
                        isnothing(sol) && continue

                        push!(used_eq_idx, ei)
                        push!(solved_syms, target)
                        push!(chain, (target_idx, sol))
                        # Substitute this expression into all remaining equations
                        for j in 1:length(sym_resids)
                            j in used_eq_idx && continue
                            sym_resids[j] = Symbolics.substitute(
                                sym_resids[j], Dict(target_svar => sol))
                        end
                        progress = true
                        break
                    end
                end

                # TODO: partial reduction — if chain < k-1 but > 0, we have reduced the
                # block from k-D to (k - length(chain))-D. Currently we discard this and
                # fall through to full-k Newton. Instead we could: (a) pass the reduced
                # equation set + remaining unknowns to a smaller Newton solve, or (b) try
                # a different root candidate that might complete the chain. The block_fns
                # interface would need to support "partial analytic + reduced Newton" to
                # take advantage of this. Worth revisiting when adding multi-asset support.
                length(chain) == k - 1 || continue

                # Remaining equation: 1D in root_svar
                rem_idx  = first(setdiff(1:k, used_eq_idx))
                root_sol = sym_solve_1d(sym_resids[rem_idx], root_svar)
                isnothing(root_sol) && continue

                # Substitute root_sol into chain expressions so everything is in θ only
                chain_final = map(chain) do (vi, chain_sol)
                    (vi, Symbolics.substitute(chain_sol, Dict(root_svar => root_sol)))
                end

                # Compile composite function
                res_syms   = [Symbol("_sol", i) for i in 1:k]
                body_exprs = Expr[]
                root_ast   = _plain_symbolics_answer(Symbolics.toexpr(root_sol); square = :checked,
                                 label = _checked_inverse_label(eq_strs, unknowns[root_idx]))
                root_ast === nothing &&
                    error("the chain's root is an answer outside the real numbers")
                push!(body_exprs, :($(res_syms[root_idx]) =
                                    $(local_transform(root_ast, x_syms, θ_fields))))
                for (vi, csol) in chain_final
                    cast = _plain_symbolics_answer(Symbolics.toexpr(csol); square = :checked,
                               label = _checked_inverse_label(eq_strs, unknowns[vi]))
                    cast === nothing &&
                        error("a step of the chain is an answer outside the real numbers")
                    push!(body_exprs, :($(res_syms[vi]) =
                                        $(local_transform(cast, x_syms, θ_fields))))
                end
                push!(body_exprs, :(return [$(res_syms...)]))
                fn_expr = :(function(x, θ)
                    TF = eltype(x[1])
                    $(Expr(:block, body_exprs...))
                end)
                break
            end
        catch e
            _pass_stop(e)   # a stop asked during the symbolic work is passed on, not read as "no closed form"
            fn_expr = nothing
        end
        _search_log!(:subst_chain, :chain_body, length(eq_strs), length(unknowns),
                     time() - _t_body, fn_expr !== nothing;
                     what = "chain for " * join(unknowns, ","))
        fn_expr
    end

    raw = _await_symbolic(task, timeout_s, "substitution_chain for " * join(unknowns, ", "))
    isnothing(raw) && return nothing
    # Return the `Expr` recipe; validate-cook so an un-cookable body ⇒ `nothing`
    # (fall back to Newton), exactly as before. Cooked for real in materialize.
    try
        @RuntimeGeneratedFunction(raw)
        return raw
    catch e
        _pass_stop(e)
        return nothing
    end
end


# ─────────────────────────────────────────────────────────────────────────────
# Equation compilation: string equations → compiled residuals function
# ─────────────────────────────────────────────────────────────────────────────

# Arithmetic operators that should be broadcast for element-wise operations
const BROADCAST_OPS = Set([:+, :-, :*, :/, :^])

# Standard math functions that are natively allowed in model equations.
# When any of these appear as a function call, transform_expr rewrites them to
# use broadcast-dot syntax (e.g. exp(x) → exp.(x)) so they operate element-wise
# over the time dimension.  `ln` is mapped to Julia's `log` (natural log).
const NATIVE_MATH_FNS = Dict{Symbol, Symbol}(
    :exp    => :exp,
    :log    => :log,
    :ln     => :log,    # alias: ln(x) → log.(x)
    :log10  => :log10,
    :log2   => :log2,
    :sqrt   => :sqrt,
    :cbrt   => :cbrt,
    :sin    => :sin,
    :cos    => :cos,
    :tan    => :tan,
    :asin   => :asin,
    :acos   => :acos,
    :atan   => :atan,
    :sinh   => :sinh,
    :cosh   => :cosh,
    :tanh   => :tanh,
    :abs    => :abs,
    :sign   => :sign,
)


"""
    transform_expr(expr, var_indices::Dict{Symbol,Int}, param_names::Set{Symbol})

Recursively walks a Julia AST and transforms it for vectorized evaluation
over the time dimension. The transformation rules are:

- **Variables** (symbols in `var_indices`): `KS` → `xMat[2, :]` (row slice)
- **Lag notation**: `KS(-1)` → `shift_lag(xMat[2, :], 1)` (Julia parses
  `KS(-1)` as `Expr(:call, :KS, -1)`, which we intercept)
- **Lead notation**: `KS(+1)` → `shift_lead(xMat[2, :], 1)`
- **Parameters** (symbols in `param_names`): `α` → `params.α`
- **Arithmetic ops** (`+`, `-`, `*`, `/`, `^`): converted to broadcasting
  versions (`.+`, `.-`, etc.) so they operate element-wise over time
- **User runtime functions** (names in `user_fns`): an inline user-declared
  function (a `:user_runtime` OpaqueBlock) is emitted as a *broadcast* call with
  the [`RuntimeScope`](@ref) injected as the leading argument, through
  `Base.invokelatest` and the captured NamedTuple `__ufns__`:
  `f(K, K(-1))` → `Base.invokelatest(Base.broadcast, __ufns__.f,
  Ref(RuntimeScope(params, __het__)), xMat[k,:], shift_lag(xMat[k,:],1))`.
  The user writes a scalar-per-period function; broadcasting applies it
  element-wise over the time path (and over AD `Dual`s), with lag/lead arguments
  aligned per period.
- **Native math functions** (`NATIVE_MATH_FNS`, e.g. `log`, `exp`): emitted with
  broadcast-dot syntax (`exp.(…)`); `ln` becomes `log`
- **Other functions**: must pass `_assert_model_callable`; arguments are
  transformed but the function call itself is left unchanged
- **Numbers and built-in symbols** (`_BUILTIN_SYMS`, e.g. `π`, `Inf`): passed
  through unchanged; any other unknown symbol raises HX-BUILD-UNKNOWN-SYMBOL

`user_fns` (keyword) is the set of user-runtime-function names detected by
`detect_user_functions`; it propagates through every recursive call so a user
function nested inside a built-in (e.g. `1 + myfn(x)`) is still scope-injected.
When empty, the emitted code is identical to before (no `__het__` argument, no
`RuntimeScope`).
"""
function transform_expr(expr, var_indices::Dict{Symbol,Int}, param_names::Set{Symbol};
                        user_fns::Set{Symbol} = Set{Symbol}())
    # Numbers pass through unchanged
    if expr isa Number
        return expr

    # Symbols: variable references, parameter references, or Julia built-ins
    elseif expr isa Symbol
        if haskey(var_indices, expr)
            idx = var_indices[expr]
            return :(xMat[$idx, :])
        elseif expr in param_names
            return :(params.$expr)
        elseif expr in _BUILTIN_SYMS
            return expr   # Julia constant or operator (e.g. π, Inf, true)
        else
            helix_error(:HX_BUILD_UNKNOWN_SYMBOL; where = :aggregate, advice = :aggregate, sym = expr)
        end

    # Expressions: function calls, operators, etc.
    elseif expr isa Expr
        if expr.head == :call
            func = expr.args[1]

            # Check for VAR(±i) lag/lead notation:
            # Julia parses KS(-1) as Expr(:call, :KS, -1)
            if func isa Symbol && haskey(var_indices, func) && length(expr.args) == 2
                lag_val = expr.args[2]
                if lag_val isa Integer
                    idx = var_indices[func]
                    if lag_val < 0
                        return :(shift_lag(xMat[$idx, :], $(abs(lag_val))))
                    elseif lag_val > 0
                        return :(shift_lead(xMat[$idx, :], $lag_val))
                    else
                        return :(xMat[$idx, :])
                    end
                end
            end

            # User runtime function: broadcast with the RuntimeScope injected as
            # the leading argument (built fresh from the live `params` and the
            # captured `__het__`). Broadcasting vectorizes the scalar-per-period
            # function over the time path; `Ref` keeps the scope a broadcast scalar.
            #
            # The function is invoked through the captured object `__ufns__.<name>`
            # (a NamedTuple of the model's own resolved callables, passed into the
            # compiled function), NOT by resolving the bare name `<name>` as a global:
            # the function file lives in a module of the model's own, and a name
            # alone would not say whose body to run. A NamedTuple, not the model's
            # `Dict` table: Enzyme differentiated this function until 2026-11-01,
            # and a `Dict` lookup of a `Function` needed its runtime-activity mode
            # (EnzymeRuntimeActivityError on OneAssetUserFn, 2026-09-28).
            # The latter triggers Julia 1.12's "access to binding in a world prior
            # to its definition" malfunction once enough builds have advanced the
            # world age; calling a captured value sidesteps the binding lookup.
            #
            # The dispatch of the call itself is ALSO world-age bound: this code is
            # emitted into a RuntimeGeneratedFunction whose body executes in the
            # frozen world in which it was generated. If the user function's method
            # was defined in a NEWER world (which happens once enough preceding
            # builds advance the world age), a direct broadcast `__ufns__.<name>.(…)`
            # throws `MethodError: … method too new`. We therefore route the call
            # through `Base.invokelatest`, which resolves it in the CURRENT world —
            # the same world-age escape the sequential-step evaluators already use.
            # `invokelatest(broadcast, …)` wraps the whole vectorized call so the
            # world hop costs one dynamic dispatch per residual eval, not one per
            # period. `Ref` keeps the scope (and function) broadcast scalars.
            if func isa Symbol && func in user_fns
                t_args = [transform_expr(a, var_indices, param_names; user_fns = user_fns)
                          for a in expr.args[2:end]]
                scope_expr = :(RuntimeScope(params, __het__))
                fn_ref     = Expr(:., :__ufns__, QuoteNode(func))   # __ufns__.<name>
                return :(Base.invokelatest(Base.broadcast, $fn_ref,
                                           Ref($scope_expr), $(t_args...)))
            end

            # Broadcast arithmetic operators
            if func isa Symbol && func in BROADCAST_OPS
                broadcast_func = Symbol(".", func)
                transformed_args = [transform_expr(a, var_indices, param_names; user_fns = user_fns) for a in expr.args[2:end]]
                # Fold n-ary operators into nested binary calls
                if length(transformed_args) == 1
                    # Unary (e.g., negation)
                    return Expr(:call, broadcast_func, transformed_args[1])
                else
                    result = Expr(:call, broadcast_func, transformed_args[1], transformed_args[2])
                    for i in 3:length(transformed_args)
                        result = Expr(:call, broadcast_func, result, transformed_args[i])
                    end
                    return result
                end
            end

            # Native math functions: map ln→log and use broadcast-dot syntax
            # so they operate element-wise over the time dimension.
            if func isa Symbol && haskey(NATIVE_MATH_FNS, func)
                julia_fn   = NATIVE_MATH_FNS[func]
                t_args     = [transform_expr(a, var_indices, param_names; user_fns = user_fns) for a in expr.args[2:end]]
                return Expr(:., julia_fn, Expr(:tuple, t_args...))
            end

            # Other function calls (`min`, `max`, …): transform arguments, leave
            # the function name alone — only a function Helix allows may reach
            # the compiled code (src/ModelExpressions.jl).
            _assert_model_callable(func, "In an aggregate equation")
            transformed_args = [func; [transform_expr(a, var_indices, param_names; user_fns = user_fns) for a in expr.args[2:end]]]
            return Expr(:call, transformed_args...)
        else
            # Other expression types (blocks, parens, etc.): recurse into args
            new_args = [transform_expr(a, var_indices, param_names; user_fns = user_fns) for a in expr.args]
            return Expr(expr.head, new_args...)
        end
    else
        return expr
    end
end


"""
    detect_max_lag_lead(equations::Vector{String},
                        var_syms) -> (max_lag::Int, max_lead::Int)

Walks the ASTs of all `equations` and returns the maximum lag depth and the
maximum lead depth found across every variable reference.

For example, given `"Y = Z * KS(-1)^α"` the function returns `(1, 0)` since
the deepest lag is 1 and there are no leads. For `"C(+2) = r(-3) * Y"` it
would return `(3, 2)`.

These values determine how many boundary-condition columns must be prepended
(initial SS, depth `max_lag`) and appended (ending SS, depth `max_lead`) to
the padded xMat passed to the compiled residuals function.
"""
function detect_max_lag_lead(equations::Vector{String}, var_syms)
    var_set  = Set(var_syms)
    max_lag  = Ref(0)
    max_lead = Ref(0)

    function walk(expr)
        expr isa Expr || return
        if expr.head == :call
            func = expr.args[1]
            # VAR(±i) pattern: Expr(:call, :VAR, lag_integer)
            if func isa Symbol && func in var_set &&
               length(expr.args) == 2 && expr.args[2] isa Integer
                lag_val = expr.args[2]
                if lag_val < 0
                    max_lag[]  = max(max_lag[],  abs(lag_val))
                elseif lag_val > 0
                    max_lead[] = max(max_lead[], lag_val)
                end
                return  # no need to recurse into a terminal lag/lead node
            end
        end
        for a in expr.args
            walk(a)
        end
    end

    for eq_str in equations
        parts = split(eq_str, "="; limit=2)
        length(parts) == 2 || continue
        for part in parts
            walk(Meta.parse(strip(String(part))))
        end
    end

    return max_lag[], max_lead[]
end


"""
    compile_residuals(equations::Vector{String}, var_syms::Tuple{Vararg{Symbol}},
                      param_names::Set{Symbol}; max_lag_override = nothing,
                      max_lead_override = nothing, user_fns = Set{Symbol}(),
                      user_fn_objs = Dict{Symbol,Function}(),
                      heterogeneity = NamedTuple())

Compiles a vector of equation strings into a single Julia function
`(xMat::AbstractMatrix, params) -> Vector` that evaluates the residuals.

Each equation has the form `"LHS = RHS"`. The residual for each equation
is `LHS .- RHS`, evaluated element-wise over the time dimension (columns
of `xMat`).

## Padded-matrix convention

The compiled function expects `xMat` to have `T_pad = (T-1) + max_lag + max_lead`
columns, where the first `max_lag` columns are initial-SS boundary values and
the last `max_lead` columns are ending-SS boundary values. The function
computes residuals over all `T_pad` columns, then slices to the valid middle
range `(max_lag+1):(T_pad - max_lead)`, returning exactly `n_eq × (T-1)`
values. This ensures that `shift_lag` and `shift_lead` always read the correct
steady-state boundary rather than an arbitrary transition value.

`max_lag` and `max_lead` are detected automatically from the equation ASTs via
`detect_max_lag_lead` (unless `max_lag_override` / `max_lead_override` fix them)
and are baked into the compiled function as closure
constants — the caller only needs to pass a correctly sized padded `xMat`.

`user_fns` names the user runtime functions in the equations (see
`transform_expr`); `user_fn_objs` maps each name to its callable, and
`heterogeneity` is the model's static heterogeneity, passed to each
`RuntimeScope`.

## Compilation pipeline
1. Parse each equation string into a Julia AST via `Meta.parse`
2. Transform the AST via `transform_expr` (variable → row slice, params → field access, etc.)
3. Assemble all transformed equations + the valid-range slice into a single
   anonymous function body
4. Build the function as a `RuntimeGeneratedFunction` at construction time
   (with user runtime functions, wrapped in a closure that supplies `__het__`
   and `__ufns__`)

The resulting function is ordinary compiled Julia code (no runtime `eval`),
so it is fully compatible with ForwardDiff and Zygote for automatic differentiation.

Variables are identified by matching symbols against `var_syms` (pass `var_names(model)`
or `keys(model.variables)` to get the ordered symbol tuple from a built model).
Parameters are identified by matching against the explicitly provided `param_names`.

The output vector is ordered: all equations at t=1, all equations at t=2, ...
(column-major vectorization of a k × (T-1) residual matrix, after slicing).
"""
function compile_residuals(equations::Vector{String}, var_syms::Tuple{Vararg{Symbol}},
                           param_names::Set{Symbol};
                           max_lag_override::Union{Int,Nothing}  = nothing,
                           max_lead_override::Union{Int,Nothing} = nothing,
                           user_fns::Set{Symbol} = Set{Symbol}(),
                           user_fn_objs::AbstractDict{Symbol,<:Function} = Dict{Symbol,Function}(),
                           heterogeneity = NamedTuple())
    var_indices = Dict(sym => i for (i, sym) in enumerate(var_syms))

    # Detect lag/lead depths from these equations, then apply overrides.
    # Overrides let a caller fix the padded-xMat layout.
    max_lag_detected, max_lead_detected = detect_max_lag_lead(equations, var_syms)
    max_lag  = isnothing(max_lag_override)  ? max_lag_detected  : max_lag_override
    max_lead = isnothing(max_lead_override) ? max_lead_detected : max_lead_override
    slice_lo = max_lag + 1          # first valid column index (1-based)

    # Generate a unique symbol for each equation's residual
    residual_syms = [Symbol("_r_", i) for i in 1:length(equations)]

    # Build the function body: one assignment per equation
    body_exprs = Expr[]

    for (i, eq_str) in enumerate(equations)
        parts = split(eq_str, "="; limit=2)
        if length(parts) != 2
            helix_error(:HX_BUILD_EQ_MALFORMED; form = :aggregate, eq = eq_str)
        end

        lhs_parsed = Meta.parse(strip(String(parts[1])))
        rhs_parsed = Meta.parse(strip(String(parts[2])))

        lhs_transformed = transform_expr(lhs_parsed, var_indices, param_names; user_fns = user_fns)
        rhs_transformed = transform_expr(rhs_parsed, var_indices, param_names; user_fns = user_fns)

        # _r_i = LHS .- RHS  (over all T_pad columns)
        push!(body_exprs, :($(residual_syms[i]) = $(Expr(:call, :.-, lhs_transformed, rhs_transformed))))
    end

    # Slice each residual to the valid middle range, then stack column-major.
    # slice_lo and max_lead are closure constants baked in at compile time.
    trans_exprs = [:($(s)[$slice_lo:(size(xMat, 2) - $max_lead)]') for s in residual_syms]
    push!(body_exprs, :(return vec(reduce(vcat, [$(trans_exprs...)]))))

    fn_body = Expr(:block, body_exprs...)

    if isempty(user_fns)
        # No user runtime functions — bit-identical to the historical 2-arg form.
        fn_expr = :(function(xMat::AbstractMatrix, params)
            $fn_body
        end)
        return @RuntimeGeneratedFunction(fn_expr)
    end

    # User runtime functions present: the RGF body references `__het__` (the model's
    # static heterogeneity grids) when building each call's `RuntimeScope`, and
    # `__ufns__` (a NamedTuple of the model's own user callables) to invoke each user
    # function as a captured value rather than by name (see transform_expr). Both
    # are supplied as extra arguments; a thin
    # closure captures them and threads the *live* `params` arg into the scope, so
    # the public signature stays `(xMat, params)` and no call site changes.
    fn_expr = :(function(xMat::AbstractMatrix, params, __het__, __ufns__)
        $fn_body
    end)
    rgf = @RuntimeGeneratedFunction(fn_expr)
    het = heterogeneity
    ufns = NamedTuple{Tuple(keys(user_fn_objs))}(Tuple(values(user_fn_objs)))
    return (xMat, params) -> rgf(xMat, params, het, ufns)
end



"""
    _transform_het_aux_ast(expr, policy_syms, exog_syms, param_names;
                           agg_syms, state_syms, used_aggs, used_states) -> Expr

Recursively transforms an AST for a heterogeneous aux-var expression into
broadcasting Julia code suitable for a
`(result, model, TF, n_a, n_e, aggs, sgrid) -> Matrix` closure. Substitution rules:

- Symbol in `policy_syms`  → `result.<sym>`  (policy matrix from value_fn)
- Symbol in `exog_syms`    → `TF.(repeat(model.exog_grids[:<sym>]', n_a, 1))`
- Symbol in `param_names`  → `getfield(model.params, :<sym>)`  (scalar parameter)
- Symbol in `agg_syms`     → `aggs.<sym>` (the period's aggregate value, a scalar
                             of xVals' eltype — Dual under the backward-Jacobian
                             AD pass, so ∂target/∂aggregate rides the same pass
                             as every other target; recorded in `used_aggs`)
- Call `s(-1)`, `s` in `state_syms` → `sgrid.<s>` (the beginning-of-period
                             endogenous state grid broadcast to `n_a × n_e`, the
                             coordinate the distribution sits on; recorded in
                             `used_states`). `s` alone is the end-of-period choice.
- Any other shift `x(±k)` on a policy / aggregate / state / exogenous symbol
                            → HX-BUILD-HET-AUX-SHIFT (nothing on this path is
                             time-shifted)
- Symbol in `_BUILTIN_SYMS`→ passed through (Julia constants, e.g. π, Inf)
- Arithmetic `+,-,*,/,^`   → broadcast version `.(+), .(-), ...`
- Any other call `f(…)`    → broadcast `f.(…)` (per-cell: `abs`, `sign`, `exp`, …;
                             user functions get the RuntimeScope broadcast below)
- Any other symbol          → error (closed-world: must be declared)

Precedence when a name is in several sets: policy, exogenous attribute,
parameter, aggregate. A state name is also its driving policy's name, so
`a` is the choice and only `a(-1)` reaches the grid.
"""
function _transform_het_aux_ast(expr,
                                 policy_syms::Set{Symbol},
                                 exog_syms::Set{Symbol},
                                 param_names::Set{Symbol};
                                 agg_syms::Set{Symbol}    = Set{Symbol}(),
                                 state_syms::Set{Symbol}  = Set{Symbol}(),
                                 used_aggs::Set{Symbol}   = Set{Symbol}(),
                                 used_states::Set{Symbol} = Set{Symbol}())
    rec(a) = _transform_het_aux_ast(a, policy_syms, exog_syms, param_names;
                                    agg_syms, state_syms, used_aggs, used_states)
    if expr isa Symbol
        expr ∈ policy_syms  && return :(result.$expr)
        expr ∈ exog_syms    && return :(TF.(repeat(model.exog_grids[$(QuoteNode(expr))]', n_a, 1)))
        expr ∈ param_names  && return :(getfield(model.params, $(QuoteNode(expr))))
        if expr ∈ agg_syms
            push!(used_aggs, expr)
            return :(aggs.$expr)
        end
        expr ∈ _BUILTIN_SYMS && return expr
        helix_error(:HX_BUILD_UNKNOWN_SYMBOL; where = :het_aux, advice = :het_aux, sym = expr)
    elseif expr isa Number
        return expr
    elseif expr isa Expr && expr.head == :call
        func     = expr.args[1]
        if func isa Symbol && length(expr.args) == 2
            k = _try_parse_int_arg(expr.args[2])
            if k !== nothing && (func ∈ state_syms || func ∈ policy_syms ||
                                 func ∈ agg_syms   || func ∈ exog_syms)
                if func ∈ state_syms && k == -1
                    push!(used_states, func)
                    return :(sgrid.$func)
                end
                kind = func ∈ state_syms  ? :state :
                       func ∈ policy_syms ? :policy :
                       func ∈ agg_syms    ? :aggregate : :exog
                helix_error(:HX_BUILD_HET_AUX_SHIFT; sym = func, kind,
                            shift = k < 0 ? string(k) : "+" * string(k))
            end
        end
        new_args = [rec(a) for a in expr.args[2:end]]
        if func isa Symbol && _build_user_fn(func) !== nothing
            # Inline user function in an aux-var / aggregate-target expression
            # (aux/aggregate path). Broadcast it PER-CELL over the
            # (already-converged) policy matrices, with an injected RuntimeScope
            # (live params + heterogeneity) as the leading argument — same contract
            # as the aggregate-equation user fns; the body comes from the model's
            # own table. `invokelatest`: the fn was
            # `Base.include`d at a newer world than this generated code. This rides
            # ForwardDiff-THROUGH (the aux output is differentiated by the outer
            # value_fn AD pass); NO symbolic Jacobian is involved on this post-policy
            # path, so no `_diff_expr` handling is needed here.
            return :(let __s = RuntimeScope(model.params, model.heterogeneity,
                                            _model_user_fns(model))
                         Base.invokelatest(Base.broadcast, _ufn(__s, $(QuoteNode(func))),
                                           Base.Ref(__s), $(new_args...))
                     end)
        elseif func isa Symbol && func ∈ (:+, :-, :*, :/, :^)
            return Expr(:call, Symbol(".", func), new_args...)
        else
            # Every other call is per-cell too — `abs`, `sign`, `exp`, `log`,
            # `max`, … — so broadcast it (`abs.(x)`). Unbroadcast, `abs(::Matrix)`
            # has no method and `exp(::Matrix)` is the matrix exponential; the
            # two-asset adjustment cost `abs(a - (1+ra)·a(-1))^χ2` hit the first
            # (2026-09-18).
            _assert_model_callable(func, "In an aggregate of the household block")
            return Expr(:., func, Expr(:tuple, new_args...))
        end
    else
        return Expr(expr.head, [rec(a) for a in expr.args]...)
    end
end


"""
    _compile_het_aux_expr(expr_str, policy_syms, exog_syms, param_names;
                          agg_syms, state_syms)
        -> (fn, aggs::Set{Symbol}, states::Set{Symbol})

Compiles a heterogeneous aux-var RHS expression string into a closure:

    (result::NamedTuple, model, TF, n_a::Int, n_e::Int, aggs::NamedTuple,
     sgrid::NamedTuple) -> Matrix

`result` is the NamedTuple returned by the inner value_fn (keys = policy var names).
`model` exposes `model.exog_grids` for exogenous dimension grids and `model.params`
for scalar parameter values.
`TF` is the element type (Float64 or ForwardDiff.Dual).
`aggs` carries the period's aggregate values the expression references (keyed
by name, eltype = xVals'); `sgrid` carries the beginning-of-period endogenous
state grids (keyed by dimension name, `n_a × n_e` Float64 matrices). The caller
learns which of each the expression uses from the returned sets and binds only
those.

The expression is transformed via `_transform_het_aux_ast`: policy vars become
`result.<sym>` (already `n_a × n_e` matrices), exog vars become broadcast grids,
params become `model.params.<sym>`, aggregates become `aggs.<sym>`, `x(-1)` on
an endogenous dimension becomes `sgrid.<x>`, and arithmetic is promoted to
broadcasting.
"""
function _compile_het_aux_expr(expr_str::String,
                                policy_syms::Set{Symbol},
                                exog_syms::Set{Symbol},
                                param_names::Set{Symbol};
                                agg_syms::Set{Symbol}   = Set{Symbol}(),
                                state_syms::Set{Symbol} = Set{Symbol}())
    ast         = Meta.parse(String(strip(expr_str)))
    used_aggs   = Set{Symbol}()
    used_states = Set{Symbol}()
    transformed = _transform_het_aux_ast(ast, policy_syms, exog_syms, param_names;
                                         agg_syms, state_syms, used_aggs, used_states)
    fn_expr = :(function(result::NamedTuple, model, TF, n_a::Int, n_e::Int,
                         aggs::NamedTuple, sgrid::NamedTuple)
        return _het_aux_as_grid($transformed, n_a, n_e)
    end)
    return (fn = @RuntimeGeneratedFunction(fn_expr), aggs = used_aggs, states = used_states)
end

# A Σ target must be a grid-shaped matrix for ForwardIteration to weight by the
# distribution. A target with no grid-valued term — a bare aggregate `Σ(r)`, a
# bare parameter — evaluates to a scalar; broadcast it to the grid. The eltype
# is the scalar's own (a Dual under the backward-Jacobian AD pass).
_het_aux_as_grid(x::AbstractMatrix, n_a::Int, n_e::Int) = x
_het_aux_as_grid(x::Number, n_a::Int, n_e::Int) = fill(x, n_a, n_e)


"""
    _find_sigma_vars(eq_strings) -> Set{Symbol}

Scans aggregate equation strings for `Σ(varname)` patterns and returns the set
of variable names that appear as arguments to `Σ`. These variables are classified
as `:heterogeneous` (aggregated from the distribution into xMat); all other
heterogeneous variables are `:heterogeneous_policy` (policy-only, not in xMat).
"""
function _find_sigma_vars(eq_strings::Vector{String})
    found = Set{Symbol}()
    for eq_str in eq_strings
        for part in split(eq_str, r"[=<>]"; limit=10)
            ast = try Meta.parse(strip(String(part))) catch; continue end
            _walk_sigma(ast, found)
        end
    end
    return found
end

function _walk_sigma(expr, found::Set{Symbol})
    expr isa Expr || return
    if expr.head == :call && expr.args[1] == :Σ && length(expr.args) == 2
        arg = expr.args[2]
        arg isa Symbol && push!(found, arg)
        return
    end
    for a in expr.args
        _walk_sigma(a, found)
    end
end


# ══════════════════════════════════════════════════════════════════════════════
# EGM Block Compilation
#
# Translates the symbolic household problem (states, policies, constraints,
# envelope condition from the YAML) into compiled Julia functions that are
# used by EGMSolver.jl to run the backward EGM iteration.
#
# Public entry points (also exported from Helix.jl):
#   parse_heterogeneous_block  — YAML dict → ParsedHetBlock (in ModelParser.jl)
#
# AST/codegen helpers (consumed by the MTK compiler in
# `HeterogeneousBlockCompiler.jl`):
#   _parse_state_var_name      — "a(-1)" → :a (in Heterogeneity.jl)
#   _parse_bound               — "0" or "borrow_cons" → Float64 or Symbol (in ModelParser.jl)
#   _extract_aggregate_vars    — identifies agg vars referenced in equations
#   _normalize_egm_ast         — Dynare lag/lead → internal placeholder names
#   _diff_expr / _simplify_expr — AST symbolic differentiation + constant fold
#   _transform_egm_expr        — normalized AST → broadcasting Julia code
#   _compile_residual_fn       — builds @RuntimeGeneratedFunction for residuals
#   _compile_jacobian_fn       — builds @RuntimeGeneratedFunction for Jacobian
# ══════════════════════════════════════════════════════════════════════════════


# ─────────────────────────────────────────────────────────────────────────────
# ParsedHetBlock — parsed symbolic household problem
# ─────────────────────────────────────────────────────────────────────────────

"""
    ParsedHetBlock

Internal struct holding the parsed symbolic household problem from the YAML
the block dict (`state_spec` with its envelope pairs, `policies`, `constraints`).

Uses Dynare timing: choice variables carry no lag/lead; endogenous state
variables appear with a `(-1)` lag (e.g. `a(-1)` is last period's assets,
`a` is the current savings choice).

Fields:
- `env_var`          — Symbol for the envelope variable (e.g. `:Va`) [legacy, N=1 only]
- `endog_state`      — Symbol for the endogenous state base name (e.g. `:a`) [legacy, N=1 only]
- `exog_states`      — Symbols for exogenous state dimensions (e.g. `[:e]`)
- `policy_vars`      — Choice (control) variables from `policies`, in order
- `endog_policy_var` — Which policy var matches the endogenous state (e.g. `:a`) [legacy, N=1 only]
- `eq_constraints`   — Equality constraints as `(expr_str, lagrangian_sym)` pairs
- `comp_constraints` — Complementarity constraints as
                       `(expr_str, lagrangian_sym, bound_val)` tuples
- `focs`             — FOC equation strings (one per policy variable, in order)
- `env_cond`         — Envelope condition equation string [legacy, N=1 only]

MTK-path additions (single-element vectors when N=1):
- `endog_states`      — ESV base names, in canonical order
- `endog_policy_vars` — corresponding policy-variable names (one per ESV)
- `env_conds`         — `(envelope_var, envelope_condition)` per ESV, in state order

`definitions:` section:
- `definitions`       — `(defined_sym, expression_str)` pairs; empty when the
                        block declares none
"""
struct ParsedHetBlock
    env_var           :: Symbol
    endog_state       :: Symbol
    exog_states       :: Vector{Symbol}
    policy_vars       :: Vector{Symbol}
    endog_policy_var  :: Symbol
    eq_constraints    :: Vector{Tuple{String, Symbol}}
    comp_constraints  :: Vector{Tuple{String, Symbol, Any}}
    focs              :: Vector{String}
    env_cond          :: String
    # ── MTK-path additions (additive). Single-element vectors when N=1.
    endog_states      :: Vector{Symbol}
    endog_policy_vars :: Vector{Symbol}
    env_conds         :: Vector{Tuple{Symbol, String}}
    # ── `definitions:` block (additive). Each entry is (defines-sym, expression-str):
    # an in-system intermediate equation (e.g. `Ω = w·z·ℓ`) that enters the EGM
    # policy-solving system alongside FOCs/constraints — NOT the post-policy
    # `aux_vars` path. Contributes one unknown (`defines`) + one equation per entry,
    # so the system stays square. MTK tears them: separable defs become seq_steps
    # (substituted away, free); inseparable/coupled defs join the per-cell Newton
    # (k≤3 ceiling). Empty for blocks that declare none.
    definitions       :: Vector{Tuple{Symbol, String}}
end


# ─────────────────────────────────────────────────────────────────────────────
# Aggregate variable extraction
# ─────────────────────────────────────────────────────────────────────────────

"""
    _extract_aggregate_vars(eq_strings, policy_vars, endog_state, exog_states,
                             param_names, env_var, lagrangian_syms) -> Vector{Symbol}

Scans equation strings for symbols that are not policy variables, not the
endog/exog states, not parameters, and not constraint lagrangians. These are
aggregate variables extracted from `xVals` at runtime (e.g. `r`, `w`).
"""
function _extract_aggregate_vars(eq_strings::Vector{String},
                                  policy_vars::Vector{Symbol},
                                  endog_state::Union{Symbol, Vector{Symbol}},
                                  exog_states::Vector{Symbol},
                                  param_names::Set{Symbol},
                                  env_var::Union{Symbol, Vector{Symbol}},
                                  lagrangian_syms::Set{Symbol})
    # Accept either single Symbol (N=1) or Vector{Symbol} (N>1) for
    # endog_state / env_var; normalize to vector form so the marker-symbol
    # loop below covers every ESV / env_var.
    states   = endog_state isa Vector ? endog_state : [endog_state]
    env_vars = env_var     isa Vector ? env_var     : [env_var]

    known = Set{Symbol}(policy_vars)
    union!(known, states)
    union!(known, exog_states)
    union!(known, param_names)
    union!(known, env_vars)
    union!(known, lagrangian_syms)
    # EGM marker symbols — one set per ESV / env_var, matching what the
    # normalizers in _normalize_egm_ast / _normalize_envelope_ast emit.
    for s in states
        push!(known, Symbol("_egm_", s, "_next"))
        push!(known, Symbol("_egm_", s, "_prev"))
    end
    for v in env_vars
        push!(known, Symbol("_egm_E", v))
        push!(known, Symbol("_egm_", v, "_new"))
    end

    found    = Set{Symbol}()
    builtins = Set([:+, :-, :*, :/, :^,
                     :log, :exp, :sqrt, :abs, :sign, :min, :max])

    function walk(expr)
        expr isa Symbol && expr ∉ known && expr ∉ builtins && push!(found, expr)
        expr isa Expr   || return
        if expr.head == :call && expr.args[1] isa Symbol
            if length(expr.args) == 2 && expr.args[2] isa Integer
                # Lag/lead `var(±n)`: the head IS an aggregate variable reference.
                sym = expr.args[1]
                sym ∉ known && sym ∉ builtins && push!(found, sym)
            else
                # Function call `f(args…)` (user fn or native math): the head is a
                # FUNCTION, not a variable — walk only the arguments, never the head.
                # (Walking the head would mis-collect a user-fn name like
                # `marginal_utility` as a spurious aggregate variable.)
                for a in expr.args[2:end]; walk(a); end
            end
        else
            for a in expr.args; walk(a); end
        end
    end

    for eq_str in eq_strings
        for part in split(eq_str, r"[=<>]"; limit=10)
            try walk(Meta.parse(strip(String(part)))) catch; end
        end
    end
    return collect(found)
end


"""
    _extract_agg_vars_from_block(block::ParsedHetBlock, param_names::Set{Symbol}) -> Vector{Symbol}

Wrapper around `_extract_aggregate_vars` that derives the required arguments
from a `ParsedHetBlock`. Called from `ModelParser` to populate
`ModelSpec.hh_agg_inputs` for the compiled EGM path.
"""
function _extract_agg_vars_from_block(block::ParsedHetBlock, param_names::Set{Symbol}) :: Vector{Symbol}
    eq_lag_syms   = Set{Symbol}(s for (_, s) in block.eq_constraints)
    comp_lag_syms = Set{Symbol}(s for (_, s, _) in block.comp_constraints)
    # Definition vars are in-system unknowns, not aggregate inputs — exclude them.
    # But definition EXPRESSIONS must be scanned: an aggregate the household consumes
    # may appear only inside a definition (e.g. R̃ᵉ inside the composite-return def).
    def_vars      = hasfield(typeof(block), :definitions) ?
                    Set{Symbol}(d[1] for d in block.definitions) : Set{Symbol}()
    def_strs      = hasfield(typeof(block), :definitions) ?
                    String[d[2] for d in block.definitions] : String[]
    all_lag_syms  = eq_lag_syms ∪ comp_lag_syms ∪ def_vars
    all_eq_strs   = [block.focs..., [c[1] for c in block.eq_constraints]..., def_strs...]
    # Use the general-N plural fields. `block.env_var` / `block.endog_state`
    # are singular legacy fields (first env_var / first state only) and would
    # leak the other env_vars / states into `found` for N≥2. For N=1 these
    # collapse to the same singular value.
    env_vars      = Symbol[ec[1] for ec in block.env_conds]
    return _extract_aggregate_vars(all_eq_strs, block.policy_vars,
                                   block.endog_states, block.exog_states,
                                   param_names, env_vars, all_lag_syms)
end


# ─────────────────────────────────────────────────────────────────────────────
# AST normalization — Dynare lags → EGM placeholder symbols
# ─────────────────────────────────────────────────────────────────────────────

"""
    _normalize_egm_ast(expr, endog_states, env_vars) -> Expr/Symbol

Pre-transform pass. Converts Dynare lag/lead AST to internal placeholder names
before differentiation and code generation. Marker symbols are derived from
the variable names so per-ESV / per-env-var disambiguation drops out for free:
- `<state>(-1)` (or any lag of an ESV)  → `Symbol("_egm_", state, "_prev")`
- bare `<state>` (matches an ESV)       → `Symbol("_egm_", state, "_next")`
- `<env>(+1)` (lead of an env_var)      → `Symbol("_egm_E", env)`

`endog_states` and `env_vars` may each be either a single `Symbol` (single-ESV
case — back-compat for the N=1 fast path) or a `Vector{Symbol}` (multi-ESV
case used by the general-N branching path). For the canonical N=1 case
`endog_state = :a, env_var = :Va` the emitted symbols are `:_egm_a_prev`,
`:_egm_a_next`, `:_egm_EVa` — byte-identical to the literals previously used.

Timing convention: the envelope variable appears as `Va(+1)` in FOCs (making
the expectation explicit) and as bare `Va` in the envelope condition. This
normalizer handles the FOC side; bare `Va` and lags are normalized by
`_normalize_envelope_ast`.

All other symbols pass through unchanged.
"""
function _normalize_egm_ast(expr,
                             endog_states::Vector{Symbol},
                             env_vars::Vector{Symbol})
    if expr isa Symbol
        for s in endog_states
            expr == s && return Symbol("_egm_", s, "_next")
        end
        return expr
    elseif expr isa Expr && expr.head == :call &&
           length(expr.args) == 2 && expr.args[2] isa Integer
        arg1 = expr.args[1]
        lag  = expr.args[2]
        # <env>(+1) → :_egm_E<env>  (expected envelope value)
        for v in env_vars
            arg1 == v && lag == 1 && return Symbol("_egm_E", v)
        end
        for s in endog_states
            # <state>(-1), <state>(-2), etc. → :_egm_<state>_prev
            arg1 == s && lag <  0 && return Symbol("_egm_", s, "_prev")
            # <state>(0) → :_egm_<state>_next (bare state with explicit zero lag)
            arg1 == s && lag == 0 && return Symbol("_egm_", s, "_next")
        end
    end
    expr isa Expr || return expr
    return Expr(expr.head,
                [_normalize_egm_ast(a, endog_states, env_vars) for a in expr.args]...)
end

# Singular-Symbol back-compat. Wraps a Symbol arg into a length-1 Vector so
# existing N=1 callers (fast path + inner threading functions that pass
# Symbols through) emit the same markers as before. The `isa Vector` guards
# defend against the Mixed case (one Symbol, one Vector) which dispatch
# routes here when neither method matches both args concretely.
_normalize_egm_ast(expr,
                    endog_state::Union{Symbol, Vector{Symbol}},
                    env_var::Union{Symbol, Vector{Symbol}}) =
    _normalize_egm_ast(expr,
                        endog_state isa Vector ? endog_state : [endog_state],
                        env_var    isa Vector ? env_var    : [env_var])


# ─────────────────────────────────────────────────────────────────────────────
# Symbolic AST differentiation + constant folding
# ─────────────────────────────────────────────────────────────────────────────

"""
    _simplify_expr(expr) -> Expr or Number

Constant-folding simplifier. Rules:
- `0 * x → 0`, `1 * x → x`, `x * 0 → 0`, `x * 1 → x`
- `x + 0 → x`, `0 + x → x`
- `x - 0 → x`, `0 - x → -x`
- `x ^ 0 → 1`, `x ^ 1 → x`
- All-numeric subexpressions are evaluated.
"""
function _simplify_expr(expr)
    expr isa Number && return expr
    expr isa Symbol && return expr
    (expr isa Expr && expr.head == :call) || return expr

    f    = expr.args[1]
    args = expr.args[2:end]

    if f == :+
        s = [_simplify_expr(a) for a in args]
        s = filter(a -> !(a isa Number && iszero(a)), s)
        isempty(s)          && return 0
        length(s) == 1      && return s[1]
        all(a -> a isa Number, s) && return sum(s)
        return Expr(:call, :+, s...)

    elseif f == :-
        s = [_simplify_expr(a) for a in args]
        if length(s) == 1
            s[1] isa Number && return -s[1]
            return Expr(:call, :-, s[1])
        else
            s[2] isa Number && iszero(s[2]) && return s[1]
            if s[1] isa Number && iszero(s[1])
                s[2] isa Number && return -s[2]
                return Expr(:call, :-, s[2])
            end
            all(a -> a isa Number, s) && return s[1] - s[2]
            return Expr(:call, :-, s...)
        end

    elseif f == :*
        s = [_simplify_expr(a) for a in args]
        any(a -> a isa Number && iszero(a), s) && return 0
        s = filter(a -> !(a isa Number && isone(a)), s)
        isempty(s)          && return 1
        length(s) == 1      && return s[1]
        all(a -> a isa Number, s) && return prod(s)
        return Expr(:call, :*, s...)

    elseif f == :/
        s = [_simplify_expr(a) for a in args]
        s[1] isa Number && iszero(s[1]) && return 0
        all(a -> a isa Number, s) && !iszero(s[2]) && return s[1] / s[2]
        return Expr(:call, :/, s...)

    elseif f == :^
        s = [_simplify_expr(a) for a in args]
        s[2] isa Number && iszero(s[2]) && return 1
        s[2] isa Number && isone(s[2])  && return s[1]
        all(a -> a isa Number, s) && return s[1]^s[2]
        return Expr(:call, :^, s...)

    else
        new_args = [_simplify_expr(a) for a in args]
        return Expr(:call, f, new_args...)
    end
end


# ── sign(u)·abs(u)^q lifting (pre-pass for _diff_expr) ───────────────────────
# `sign(u)·abs(u)^q` is the *smooth* function `u·abs(u)^(q-1)` (using
# `sign(u)·abs(u) = u`), but differentiating it *syntactically* — via the product
# rule with `d/dx[sign(u)] = 0` — yields `sign(u)·d/dx[abs(u)^q]`, which carries a
# `sign(u)²` factor that evaluates to `0` at `u = 0` instead of the correct `1`.
# That makes the Auclert-style χ-portfolio-adjustment-cost FOC's symbolic Jacobian
# vanish on the no-adjustment cells (`d = a − (1+ra)·a₋₁ = 0`, e.g. the `a = 0`
# grid cell), so the EGM Newton sees a zero/near-singular Jacobian there and blows
# up. Rewriting `sign(u)·abs(u)^q → u·abs(u)^(q-1)` *before* differentiation makes
# `_diff_expr` produce the correct (nonzero, finite) derivative at the kink.
#
# No-op when no such pattern appears (e.g. one-asset CRRA models) — and it is only
# applied for differentiation, never to the compiled residual itself — so existing
# parity is unaffected.

# Build a `*` expr from a factor list, collapsing 0/1 factors.
function _mk_mul(factors)
    factors = filter(g -> !(g isa Number && isone(g)), factors)
    any(g -> g isa Number && iszero(g), factors) && return 0
    isempty(factors)        && return 1
    length(factors) == 1    && return factors[1]
    return Expr(:call, :*, factors...)
end

# If `g` is an `abs(u)`-bearing factor that partners a `sign(u)` factor, return
# the rewritten (smooth) replacement that `sign(u)` folds into; else `nothing`.
function _sign_abs_partner(g, u)
    (g isa Expr && g.head == :call) || return nothing
    absu = (b) -> b isa Expr && b.head == :call && b.args[1] == :abs &&
                   length(b.args) == 2 && b.args[2] == u
    if absu(g)
        return u                                                   # sign(u)·abs(u) → u
    elseif (g.args[1] == :/ || g.args[1] == :./) && length(g.args) == 3 && absu(g.args[2])
        # sign(u)·(abs(u)/D) → u/D   (the q=1 shape, after `^1` was simplified away)
        return Expr(:call, :/, u, g.args[3])
    elseif (g.args[1] == :^ || g.args[1] == :.^) && length(g.args) == 3
        base, q = g.args[2], g.args[3]
        qm1 = q isa Number ? q - 1 : Expr(:call, :-, q, 1)
        if absu(base)
            # sign(u)·abs(u)^q → u·abs(u)^(q-1)
            return Expr(:call, :*, u, Expr(:call, :^, Expr(:call, :abs, u), qm1))
        elseif base isa Expr && base.head == :call && (base.args[1] == :/ || base.args[1] == :./) &&
               length(base.args) == 3 && absu(base.args[2])
            # sign(u)·(abs(u)/D)^q → u·(abs(u)/D)^(q-1)/D
            D = base.args[3]
            return Expr(:call, :/, Expr(:call, :*, u, Expr(:call, :^, base, qm1)), D)
        end
    end
    return nothing
end

function _lift_sign_abs(expr)
    (expr isa Expr && expr.head == :call) || return expr
    f = expr.args[1]
    if f == :* || f == :.*
        # Recurse into factors, then flatten nested products into a flat list.
        factors = Any[]
        for a in expr.args[2:end]
            la = _lift_sign_abs(a)
            if la isa Expr && la.head == :call && (la.args[1] == :* || la.args[1] == :.*)
                append!(factors, la.args[2:end])
            else
                push!(factors, la)
            end
        end
        # Find a `sign(u)` factor with a matching `abs(u)`-bearing partner.
        si = findfirst(g -> g isa Expr && g.head == :call && g.args[1] == :sign &&
                            length(g.args) == 2, factors)
        if si !== nothing
            u = factors[si].args[2]
            for ai in eachindex(factors)
                ai == si && continue
                repl = _sign_abs_partner(factors[ai], u)
                repl === nothing && continue
                remaining = Any[factors[k] for k in eachindex(factors) if k != si && k != ai]
                push!(remaining, repl)
                # Re-run: the replacement (or remaining factors) may contain another pair.
                return _lift_sign_abs(_mk_mul(remaining))
            end
        end
        return _mk_mul(factors)
    else
        return Expr(expr.head, f, [_lift_sign_abs(a) for a in expr.args[2:end]]...)
    end
end


# ── sign(u)·abs(u)^n / abs(u)^n integer-exponent simplifier ───────────────────
# Unlike `_lift_sign_abs` (above) which is intentionally diff-only — running
# inside `_diff_expr` to repair the derivative at `u = 0` — this pass rewrites
# the *residual itself* so that downstream Symbolics / MTK structural analysis
# sees the simpler equivalent form. The two passes complement each other:
#
#   _lift_sign_abs:                  diff-time, generic `q` (may be symbolic)
#   _simplify_sign_abs_int_pow:      pre-Symbolics, requires concrete int `n`
#
# Rules (all no-op on non-int / non-positive / symbolic exponents):
#   sign(u)·abs(u)^n,  n odd  positive int → u^n
#   sign(u)·abs(u)^n,  n even positive int → u·abs(u)^(n-1)
#                                            (kept partial; `_lift_sign_abs`
#                                             finishes the rest at diff time)
#   abs(u)^n,          n even positive int → u^n
#   abs(u)^n,          n odd  positive int → unchanged
#
# Base `u` is matched syntactically via `isequal` on the AST (mirror of
# `_lift_sign_abs`). Walks recursively over all sub-expressions.

# Extract `n` as a positive `Int` if `expr` evaluates to a positive integer;
# else `nothing`. Built on `_eval_const`.
function _pos_int_exponent(expr)
    v = _eval_const(expr)
    isnothing(v)  && return nothing
    v > 0          || return nothing
    isinteger(v)   || return nothing
    return Int(v)
end

function _simplify_sign_abs_int_pow(expr)
    expr isa Number && return expr
    expr isa Symbol && return expr
    (expr isa Expr && expr.head == :call) || return expr

    f       = expr.args[1]
    raw_args = expr.args[2:end]

    # Product containing `sign(u) * abs(u)^n`: check on the RAW args before
    # recursing into children. Otherwise the bare-abs rule below would fire on
    # the `abs(u)^n` child first (rewriting it to `u^n` for even n), eating the
    # pair before this case can see it.
    if (f == :* || f == :.*) && length(raw_args) >= 2
        si = findfirst(g -> g isa Expr && g.head == :call &&
                            g.args[1] == :sign && length(g.args) == 2,
                       raw_args)
        if si !== nothing
            u = raw_args[si].args[2]
            for ai in eachindex(raw_args)
                ai == si && continue
                g = raw_args[ai]
                (g isa Expr && g.head == :call &&
                 (g.args[1] == :^ || g.args[1] == :.^) &&
                 length(g.args) == 3) || continue
                base, n_ast = g.args[2], g.args[3]
                (base isa Expr && base.head == :call && base.args[1] == :abs &&
                 length(base.args) == 2) || continue
                isequal(base.args[2], u) || continue
                n = _pos_int_exponent(n_ast)
                n === nothing && continue

                repl = isodd(n) ?
                    Expr(:call, :^, u, n) :
                    Expr(:call, :*, u, Expr(:call, :^, Expr(:call, :abs, u), n - 1))

                # Build the residual factor list. Flatten nested `*` calls in
                # both surviving factors and the replacement, so the result is
                # canonical n-ary form (matches Julia's parser; mirrors the
                # gather step in `_lift_sign_abs`).
                remaining = Any[]
                for k in eachindex(raw_args)
                    (k == si || k == ai) && continue
                    a = raw_args[k]
                    if a isa Expr && a.head == :call &&
                            (a.args[1] == :* || a.args[1] == :.*)
                        append!(remaining, a.args[2:end])
                    else
                        push!(remaining, a)
                    end
                end
                if repl isa Expr && repl.head == :call &&
                        (repl.args[1] == :* || repl.args[1] == :.*)
                    append!(remaining, repl.args[2:end])
                else
                    push!(remaining, repl)
                end
                # Re-walk: the residual product may contain another pair, and
                # the surviving factors still need bare-rule application.
                return _simplify_sign_abs_int_pow(_mk_mul(remaining))
            end
        end
    end

    # No pair handled (or non-product head). Recurse into children, then apply
    # the bare-abs rule.
    rec_args = [_simplify_sign_abs_int_pow(a) for a in raw_args]

    if (f == :^ || f == :.^) && length(rec_args) == 2
        base, n_ast = rec_args
        if base isa Expr && base.head == :call && base.args[1] == :abs &&
                length(base.args) == 2
            u = base.args[2]
            n = _pos_int_exponent(n_ast)
            if n !== nothing && iseven(n)
                return Expr(:call, :^, u, n)
            end
        end
    end

    return Expr(:call, f, rec_args...)
end


"""
    _diff_expr(expr, var::Symbol) -> Expr or Number

Symbolic AST differentiation of `expr` with respect to `var`.
Operates on normalized ASTs (after `_normalize_egm_ast`). Rules:
- Symbol == var → 1; Symbol ≠ var or Number → 0
- `f + g` → `f' + g'`; `f - g` → `f' - g'`; `-f` → `-f'`
- `f * g` → `f'*g + f*g'` (product rule)
- `f / g` → `(f'*g - f*g') / g^2`
- `f ^ n` → `n * f^(n-1) * f'`  (n may be a symbolic param)
- `exp(f)` → `exp(f) * f'`; `log(f)` → `f' / f`
- `abs(f)` → `sign(f) * f'`; `sign(f)` → 0
- An inline user function `u(g₁,…,gₙ)` → `Σᵢ _uf_partial(…, i, …) * gᵢ'`
  (chain rule with a runtime ForwardDiff partial per argument)
- Unknown function calls → 0 (conservative).

Before differentiating, `sign(u)·abs(u)^q` is rewritten to `u·abs(u)^(q-1)`
(`_lift_sign_abs`). Results are passed through `_simplify_expr` for constant folding.
"""
function _diff_expr(expr, var::Symbol)
    # Rewrite `sign(u)·abs(u)^q → u·abs(u)^(q-1)` first, so the derivative is
    # correct at the kink `u = 0` (see `_lift_sign_abs`). Idempotent, so the
    # recursive calls below re-walk an already-lifted subtree at negligible cost.
    expr = _lift_sign_abs(expr)
    expr isa Number && return 0
    expr isa Symbol && return expr == var ? 1 : 0
    (expr isa Expr && expr.head == :call) || return 0

    f    = expr.args[1]
    args = expr.args[2:end]

    if f == :+ || f == :.+
        diffs = [_diff_expr(a, var) for a in args]
        return _simplify_expr(Expr(:call, :+, diffs...))

    elseif f == :- || f == :.-
        if length(args) == 1
            return _simplify_expr(Expr(:call, :-, _diff_expr(args[1], var)))
        else
            return _simplify_expr(Expr(:call, :-,
                                       _diff_expr(args[1], var),
                                       _diff_expr(args[2], var)))
        end

    elseif f == :* || f == :.*
        if length(args) == 2
            f_, g_ = args
            df = _diff_expr(f_, var); dg = _diff_expr(g_, var)
            return _simplify_expr(Expr(:call, :+,
                Expr(:call, :*, df, g_),
                Expr(:call, :*, f_, dg)))
        else
            left  = args[1]
            right = length(args) == 2 ? args[2] : Expr(:call, :*, args[2:end]...)
            dl = _diff_expr(left, var); dr = _diff_expr(right, var)
            return _simplify_expr(Expr(:call, :+,
                Expr(:call, :*, dl, right),
                Expr(:call, :*, left, dr)))
        end

    elseif f == :/ || f == :./
        f_, g_ = args
        df = _diff_expr(f_, var); dg = _diff_expr(g_, var)
        num = Expr(:call, :-, Expr(:call, :*, df, g_), Expr(:call, :*, f_, dg))
        den = Expr(:call, :^, g_, 2)
        return _simplify_expr(Expr(:call, :/, num, den))

    elseif f == :^ || f == :.^
        f_, n_ = args
        df = _diff_expr(f_, var)
        df == 0 && return 0
        n_minus_1 = n_ isa Number ? n_ - 1 : Expr(:call, :-, n_, 1)
        base = _simplify_expr(Expr(:call, :^, f_, n_minus_1))
        return _simplify_expr(Expr(:call, :*, n_, base, df))

    elseif f == :exp
        df = _diff_expr(args[1], var)
        df == 0 && return 0
        return _simplify_expr(Expr(:call, :*, Expr(:call, :exp, args[1]), df))

    elseif f == :log
        df = _diff_expr(args[1], var)
        df == 0 && return 0
        return _simplify_expr(Expr(:call, :/, df, args[1]))

    elseif f == :abs
        # d/dx |g(x)| = sign(g(x)) · g'(x), valid almost everywhere
        # (undefined at g(x)=0; treated as 0 there by convention since
        # ForwardDiff handles the kink at runtime via its own abs(::Dual)).
        df = _diff_expr(args[1], var)
        df == 0 && return 0
        return _simplify_expr(Expr(:call, :*, Expr(:call, :sign, args[1]), df))

    elseif f == :sign
        # sign is locally constant a.e. (Dirac delta at zero); treat as 0
        # for symbolic differentiation. Critical for FOCs containing
        # sign(...) terms (e.g. Auclert two-asset HANK adjustment cost):
        # without this case sign() falls through to the default and the
        # symbolic Jacobian misses no terms (correct), but having it
        # explicit means downstream callers don't see :sign in derivatives.
        return 0

    elseif f isa Symbol && _build_user_fn(f) !== nothing
        # Inline user function. The call is OPAQUE
        # (no closed-form derivative), so apply the chain rule with a RUNTIME
        # element-wise ForwardDiff partial per argument:
        #   d/dvar f(g₁,…,gₙ) = Σᵢ (∂ᵢf)(g₁,…,gₙ) · gᵢ'(var)
        # `_uf_partial(scope, :f, i, g…)` broadcasts `ForwardDiff.derivative` over
        # the cell grid for the i-th argument; the `gᵢ'` chain factor stays symbolic.
        # The symbolic Jacobian keeps its shape — only the opaque entries get their
        # numeric value from AD, so the Cramer/LU Newton machinery is untouched.
        terms = Any[]
        for (i, gi) in enumerate(args)
            dgi = _diff_expr(gi, var)
            dgi == 0 && continue
            partial = Expr(:call, :_uf_partial, :__hetscope__, QuoteNode(f), i, args...)
            push!(terms, _simplify_expr(Expr(:call, :*, partial, dgi)))
        end
        isempty(terms) && return 0
        return length(terms) == 1 ? terms[1] :
               _simplify_expr(Expr(:call, :+, terms...))

    else
        return 0   # conservative: treat unknown functions as constant
    end
end

"""
    _uf_partial(scope, fname, i, args…) -> Matrix

Runtime element-wise i-th partial of an opaque inline user function.
Broadcasts `ForwardDiff.derivative` over the (n_a × n_e) cell grid: per cell,
differentiates `f(scope, …, z, …)` with respect to its i-th argument, holding the others at their cell values. `invokelatest` keeps the user
fn world-age-safe; nesting works when the cell values already carry outer Duals
(the het Jacobian's ForwardDiff pass) provided the user fn is ForwardDiff-clean.
"""
function _uf_partial(scope, fname::Symbol, i::Int, args::Vararg{Any,N}) where {N}
    fn = _ufn(scope, fname)
    inner = (cs::Vararg{Any,N}) -> ForwardDiff.derivative(
        z -> Base.invokelatest(fn, scope, ntuple(j -> j == i ? z : cs[j], N)...),
        cs[i])
    return Base.broadcast(inner, args...)
end


# ─────────────────────────────────────────────────────────────────────────────
# AST transformation — normalized symbols → broadcasting Julia code
# ─────────────────────────────────────────────────────────────────────────────

"""
    _transform_egm_expr(expr, x_syms, θ_fields) -> Expr

Maps a normalized EGM AST to broadcasting Julia code suitable for use inside
a compiled function body.

- `x_syms::Dict{Symbol,Int}`:   symbol → index in x vector (Newton unknowns or final vars)
- `θ_fields::Dict{Symbol,Symbol}`: symbol → field name in θ NamedTuple

Transformation rules:
- Symbol in `x_syms`   → `x[i]`
- Symbol in `θ_fields` → `θ.fieldname`
- `:__hetscope__`       → `θ.__scope__` (the injected RuntimeScope)
- Arithmetic operators  → broadcasting: `*` → `.*`, `+` → `.+`, etc.
- Math functions (`exp`, `log`, `sqrt`, `abs`, `sign`, …) → broadcast `f.(…)`
- Inline user function  → broadcast per cell through `Base.invokelatest`, with
                          `θ.__scope__` as the leading argument
- Unknown symbols       → passed through unchanged (Julia builtins)
"""
function _transform_egm_expr(expr, x_syms::Dict{Symbol,Int}, θ_fields::Dict{Symbol,Symbol})
    if expr isa Number
        return expr
    elseif expr isa Symbol
        # Marker for the injected RuntimeScope, threaded into θ as `__scope__`
        # (emitted by `_diff_expr`'s opaque-user-fn branch via `_uf_partial`).
        expr === :__hetscope__ && return :(θ.__scope__)
        # The switch of the one-sided inverses (`_pow_checked`, EquationAnalysis.jl).
        expr === :__hetstrict__ && return :(θ.__strict__)
        haskey(x_syms, expr)   && return :(x[$(x_syms[expr])])
        if haskey(θ_fields, expr)
            field = θ_fields[expr]
            return :(θ.$field)
        end
        return expr   # Julia builtin or unknown

    elseif expr isa Expr && expr.head == :call
        f        = expr.args[1]
        new_args = [_transform_egm_expr(a, x_syms, θ_fields) for a in expr.args[2:end]]

        # Symbolics.toexpr stores raw Function objects (e.g. Base.:+) as args[1]
        # rather than plain :+ symbols.  Normalise to a Symbol before the broadcast
        # check so that the generated code uses .+ / .* etc. as required.
        # Cases handled:
        #   :+                          — plain symbol (standard Julia AST)
        #   GlobalRef(Base, :+)         — qualified reference
        #   Expr(:., :Base, QN(:+))     — module-qualified expression :(Base.:+)
        #   Base.:+  (Function object)  — Symbolics.toexpr embeds the actual fn
        f_sym = f isa Symbol    ? f         :
                f isa GlobalRef ? f.name    :
                (f isa Expr && f.head == :. && f.args[2] isa QuoteNode) ? f.args[2].value :
                f isa Function  ? nameof(f) :
                nothing

        if !isnothing(f_sym) && _build_user_fn(f_sym) !== nothing
            # Inline user function in an EGM equation. Broadcast
            # it PER-CELL over the grid matrices with an injected RuntimeScope
            # (threaded into θ as `__scope__`, carrying the model's own table) as the
            # leading argument. `invokelatest` for world-age safety. The `_uf_partial` Jacobian helper
            # supplies the matching derivative so the symbolic Jacobian stays correct.
            return :(Base.invokelatest(Base.broadcast,
                                       _ufn(θ.__scope__, $(QuoteNode(f_sym))),
                                       Base.Ref(θ.__scope__), $(new_args...)))
        elseif !isnothing(f_sym) && f_sym in (:+, :-, :*, :/, :^)
            bf = Symbol(".", f_sym)
            if length(new_args) == 1
                return Expr(:call, bf, new_args[1])
            else
                result = Expr(:call, bf, new_args[1], new_args[2])
                for a in @view new_args[3:end]
                    result = Expr(:call, bf, result, a)
                end
                return result
            end
        # Element-wise broadcasting for math functions whose arguments may be
        # grid matrices.  f.(x) is Expr(:., f, Expr(:tuple, args...)) in Julia AST.
        elseif !isnothing(f_sym) && f_sym in (:sqrt, :cbrt, :exp, :log, :log2, :log10,
                                               :log1p, :expm1, :abs, :sign, :min, :max,
                                               :sin, :cos, :tan, :asin, :acos, :atan,
                                               :sinh, :cosh, :tanh, :asinh, :acosh, :atanh,
                                               :_pow_checked)
            return Expr(:., f_sym, Expr(:tuple, new_args...))
        else
            return Expr(:call, f, new_args...)
        end

    elseif expr isa Expr
        return Expr(expr.head,
                    [_transform_egm_expr(a, x_syms, θ_fields) for a in expr.args]...)
    else
        return expr
    end
end


# ─────────────────────────────────────────────────────────────────────────────
# Incidence-matrix analysis + sequential / block order detection
# ─────────────────────────────────────────────────────────────────────────────

"""
    _build_incidence_matrix(eq_strs, unknowns_norm, endog_state, env_var) → Matrix{Bool}

Build a (k_eq × k_unk) Boolean incidence matrix A where A[i,j] = true iff
equation i symbolically depends on unknown j (∂R_i/∂x_j ≠ 0 according to the
AST differentiator). Used to detect triangular or block-triangular structure.
"""
function _build_incidence_matrix(eq_strs::Vector{String},
                                  unknowns_norm::Vector{Symbol},
                                  endog_state::Union{Symbol, Vector{Symbol}},
                                  env_var::Union{Symbol, Vector{Symbol}})
    k_eq  = length(eq_strs)
    k_unk = length(unknowns_norm)
    A = Matrix{Bool}(undef, k_eq, k_unk)

    # Pre-compute normalized residual ASTs (one parse per equation)
    resid_norms = Vector{Any}(undef, k_eq)
    for (i, eq_str) in enumerate(eq_strs)
        parts = split(eq_str, "="; limit = 2)
        length(parts) == 2 ||
            helix_error(:HX_BUILD_EQ_MALFORMED; form = :het, eq = eq_str)
        lhs_norm = _normalize_egm_ast(Meta.parse(strip(String(parts[1]))),
                                       endog_state, env_var)
        rhs_norm = _normalize_egm_ast(Meta.parse(strip(String(parts[2]))),
                                       endog_state, env_var)
        resid_norms[i] = _simplify_expr(Expr(:call, :-, lhs_norm, rhs_norm))
    end

    for i in 1:k_eq, j in 1:k_unk
        d = _simplify_expr(_diff_expr(resid_norms[i], unknowns_norm[j]))
        A[i, j] = !(d isa Number && iszero(d))
    end
    return A
end


"""
    _build_step5_incidence_matrix(eq_strs, unknowns_norm, endog_state, env_var)

Like `_build_incidence_matrix` but uses `_normalize_envelope_ast` so that
`env_var(-1)` and bare `env_var` are mapped to `:_egm_Va_new` (an unknown)
rather than `:_egm_EVa` (a θ parameter). Used to analyse the step-5 system
[non-endog FOCs + envelope conditions] with unknowns [eq_lagrangians + Va_new].
"""
function _build_step5_incidence_matrix(eq_strs::Vector{String},
                                        unknowns_norm::Vector{Symbol},
                                        endog_state::Union{Symbol, Vector{Symbol}},
                                        env_var::Union{Symbol, Vector{Symbol}})
    k_eq  = length(eq_strs)
    k_unk = length(unknowns_norm)
    A = Matrix{Bool}(undef, k_eq, k_unk)

    resid_norms = Vector{Any}(undef, k_eq)
    for (i, eq_str) in enumerate(eq_strs)
        parts = split(eq_str, "="; limit = 2)
        length(parts) == 2 ||
            helix_error(:HX_BUILD_EQ_MALFORMED; form = :het, eq = eq_str)
        lhs_norm = _normalize_envelope_ast(Meta.parse(strip(String(parts[1]))),
                                            endog_state, env_var)
        rhs_norm = _normalize_envelope_ast(Meta.parse(strip(String(parts[2]))),
                                            endog_state, env_var)
        resid_norms[i] = _simplify_expr(Expr(:call, :-, lhs_norm, rhs_norm))
    end

    for i in 1:k_eq, j in 1:k_unk
        d = _simplify_expr(_diff_expr(resid_norms[i], unknowns_norm[j]))
        A[i, j] = !(d isa Number && iszero(d))
    end
    return A
end


"""
    _find_sequential_order(A::Matrix{Bool}) → Union{Vector{Tuple{Int,Int}}, Nothing}

Greedy triangular peel. Delegates to `find_sequential_order` (EquationAnalysis.jl).
"""
_find_sequential_order(A::Matrix{Bool}) = find_sequential_order(A)


"""
    _find_block_order(A::Matrix{Bool}) → Union{Vector{Vector{Tuple{Int,Int}}}, Nothing}

Find a block-lower-triangular solve order via bipartite matching + SCC.
Delegates to `find_block_order` (EquationAnalysis.jl).
"""
_find_block_order(A::Matrix{Bool}) = find_block_order(A)


# ─────────────────────────────────────────────────────────────────────────────
# Compiled function builders
# ─────────────────────────────────────────────────────────────────────────────

"""
    _compile_residual_fn(eq_strs, x_syms, θ_fields, endog_state, env_var;
                         normalizer = _normalize_egm_ast) -> Expr

Compile equation strings into the `Expr` of a residual function (compiled later
by `_materialize_stage`):
    `(x::Vector{Matrix}, θ::NamedTuple) -> Vector{Matrix}`
where `R[i] = lhs_i - rhs_i` for each equation, evaluated elementwise.
"""
function _compile_residual_fn(eq_strs::Vector{String}, args...; kwargs...)
    # Search-cost trace wrapper — see `_try_power_inversion`.
    _SEARCH_LOG_ON[] || return _compile_residual_fn_impl(eq_strs, args...; kwargs...)
    t0 = time()
    r  = _compile_residual_fn_impl(eq_strs, args...; kwargs...)
    _search_log!(:newton_codegen, :resid_fn, length(eq_strs), 0, time() - t0, true)
    return r
end

function _compile_residual_fn_impl(eq_strs::Vector{String},
                               x_syms::Dict{Symbol,Int},
                               θ_fields::Dict{Symbol,Symbol},
                               endog_state::Union{Symbol, Vector{Symbol}},
                               env_var::Union{Symbol, Vector{Symbol}};
                               normalizer = _normalize_egm_ast)
    k    = length(eq_strs)
    body = Expr[]
    push!(body, :(TF = eltype(x[1])))
    push!(body, :(R  = Vector{Matrix{TF}}(undef, $k)))

    for (i, eq_str) in enumerate(eq_strs)
        parts = split(eq_str, "="; limit=2)
        length(parts) == 2 || helix_error(:HX_BUILD_EQ_MALFORMED; form = :het, eq = eq_str)

        lhs_ast = Meta.parse(strip(String(parts[1])))
        rhs_ast = Meta.parse(strip(String(parts[2])))

        lhs_norm = normalizer(lhs_ast, endog_state, env_var)
        rhs_norm = normalizer(rhs_ast, endog_state, env_var)

        resid_norm = _simplify_expr(Expr(:call, :-, lhs_norm, rhs_norm))
        resid_code = _transform_egm_expr(resid_norm, x_syms, θ_fields)

        push!(body, :(R[$i] = $resid_code))
    end
    push!(body, :(return R))

    # Return the `Expr` recipe; `_materialize_stage` cooks it into an RGF.
    fn_expr = :(function(x, θ)
        $(Expr(:block, body...))
    end)
    return fn_expr
end


"""
    _compile_jacobian_fn(eq_strs, unknowns_norm, x_syms, θ_fields,
                          endog_state, env_var; normalizer = _normalize_egm_ast) -> Expr

Compile equation strings into the `Expr` of a Jacobian function (compiled later
by `_materialize_stage`):
    `(x::Vector{Matrix}, θ::NamedTuple) -> Matrix{Matrix{TF}}`
where `J[i,j]` = ∂R[i]/∂x[j], evaluated elementwise.

`unknowns_norm` is the ordered list of Newton unknown symbols (in normalized
form, e.g. `[:c, :λ, :_egm_a_prev]`). Each `J[i,j]` is multiplied by `_one`
(a ones matrix of type TF) to ensure Matrix output even for constant entries.
"""
function _compile_jacobian_fn(eq_strs::Vector{String}, unknowns_norm::Vector{Symbol},
                              args...; kwargs...)
    # Search-cost trace wrapper — see `_try_power_inversion`.
    _SEARCH_LOG_ON[] ||
        return _compile_jacobian_fn_impl(eq_strs, unknowns_norm, args...; kwargs...)
    t0 = time()
    r  = _compile_jacobian_fn_impl(eq_strs, unknowns_norm, args...; kwargs...)
    _search_log!(:newton_codegen, :jac_fn, length(eq_strs), length(unknowns_norm),
                 time() - t0, true)
    return r
end

function _compile_jacobian_fn_impl(eq_strs::Vector{String},
                               unknowns_norm::Vector{Symbol},
                               x_syms::Dict{Symbol,Int},
                               θ_fields::Dict{Symbol,Symbol},
                               endog_state::Union{Symbol, Vector{Symbol}},
                               env_var::Union{Symbol, Vector{Symbol}};
                               normalizer = _normalize_egm_ast)
    k_eq  = length(eq_strs)
    k_unk = length(unknowns_norm)
    body  = Expr[]
    push!(body, :(TF    = eltype(x[1])))
    push!(body, :(_one = ones(TF, size(x[1], 1), size(x[1], 2))))
    push!(body, :(J    = Matrix{Matrix{TF}}(undef, $k_eq, $k_unk)))

    for (i, eq_str) in enumerate(eq_strs)
        parts = split(eq_str, "="; limit=2)
        length(parts) == 2 || helix_error(:HX_BUILD_EQ_MALFORMED; form = :het, eq = eq_str)

        lhs_ast = Meta.parse(strip(String(parts[1])))
        rhs_ast = Meta.parse(strip(String(parts[2])))

        lhs_norm  = normalizer(lhs_ast, endog_state, env_var)
        rhs_norm  = normalizer(rhs_ast, endog_state, env_var)
        resid_norm = _simplify_expr(Expr(:call, :-, lhs_norm, rhs_norm))

        for (j, unk) in enumerate(unknowns_norm)
            d_norm = _diff_expr(resid_norm, unk)
            d_simp = _simplify_expr(d_norm)
            d_code = _transform_egm_expr(d_simp, x_syms, θ_fields)
            # .* _one broadcasts scalars to Matrix{TF} and is a no-op for matrices
            push!(body, :(J[$i, $j] = ($d_code) .* _one))
        end
    end
    push!(body, :(return J))

    # Return the `Expr` recipe; `_materialize_stage` cooks it into an RGF.
    fn_expr = :(function(x, θ)
        $(Expr(:block, body...))
    end)
    return fn_expr
end


"""
    _compile_scalar_resid_jac_fn(eq_str, unk_sym, x_syms, θ_fields,
                                   endog_state, env_var)
        → NamedTuple{(:resid_expr, :jac_expr)}  (Expr recipes; cooked in materialize)

Compile a single equation into a (residual, Jacobian) pair for one step of
the sequential 1D Newton loop (`_sequential_egm_solve!`). Both functions share
the same signature as the full-system versions:

    resid_fn(x::Vector{Matrix}, θ) → Matrix   (lhs − rhs for this equation)
    jac_fn(x::Vector{Matrix}, θ)  → Matrix   (∂R/∂unk_sym)

`x` is the full unknown vector; earlier-solved entries are already updated,
so the functions automatically read correct prerequisite values.
"""
function _compile_scalar_resid_jac_fn(eq_str::String, unk_sym::Symbol, args...; kwargs...)
    # Search-cost trace wrapper — see `_try_power_inversion`.
    _SEARCH_LOG_ON[] ||
        return _compile_scalar_resid_jac_fn_impl(eq_str, unk_sym, args...; kwargs...)
    t0 = time()
    r  = _compile_scalar_resid_jac_fn_impl(eq_str, unk_sym, args...; kwargs...)
    _search_log!(:newton_codegen, :scalar_fn, 1, 1, time() - t0, true;
                 what = "newton $(unk_sym)")
    return r
end

function _compile_scalar_resid_jac_fn_impl(eq_str::String,
                                        unk_sym::Symbol,
                                        x_syms::Dict{Symbol,Int},
                                        θ_fields::Dict{Symbol,Symbol},
                                        endog_state::Union{Symbol, Vector{Symbol}},
                                        env_var::Union{Symbol, Vector{Symbol}})
    parts = split(eq_str, "="; limit = 2)
    length(parts) == 2 ||
        helix_error(:HX_BUILD_EQ_MALFORMED; form = :het, eq = eq_str)

    lhs_norm   = _normalize_egm_ast(Meta.parse(strip(String(parts[1]))),
                                     endog_state, env_var)
    rhs_norm   = _normalize_egm_ast(Meta.parse(strip(String(parts[2]))),
                                     endog_state, env_var)
    resid_norm = _simplify_expr(Expr(:call, :-, lhs_norm, rhs_norm))

    # Residual: R = lhs - rhs
    resid_code = _transform_egm_expr(resid_norm, x_syms, θ_fields)
    resid_expr = :(function(x, θ)
        TF = eltype(x[1])
        return $(resid_code)
    end)

    # Jacobian: ∂R/∂x[unk_idx] (element-wise; multiplied by _one to get Matrix{TF})
    d_norm   = _simplify_expr(_diff_expr(resid_norm, unk_sym))
    d_code   = _transform_egm_expr(d_norm, x_syms, θ_fields)
    jac_expr = :(function(x, θ)
        TF   = eltype(x[1])
        _one = ones(TF, size(x[1], 1), size(x[1], 2))
        return ($(d_code)) .* _one
    end)

    # Return the `Expr` recipes; `_materialize_stage` cooks them into RGFs.
    return (resid_expr = resid_expr, jac_expr = jac_expr)
end


"""
    _normalize_envelope_ast(expr, endog_states, env_vars) -> Expr/Symbol

Like `_normalize_egm_ast` but maps env_var references (bare or any lag/lead
like `Va(-1)`) to `Symbol("_egm_", env_var, "_new")` — the Newton unknown
being solved for in the envelope step. Other substitutions match
`_normalize_egm_ast`:
- `<state>(-1)` (any lag) → `Symbol("_egm_", state, "_prev")`
- bare `<state>`          → `Symbol("_egm_", state, "_next")`

`endog_states` and `env_vars` may each be a single `Symbol` (back-compat,
N=1) or `Vector{Symbol}` (multi-ESV, general-N path). For canonical
`endog_state = :a, env_var = :Va`: emitted symbols are `:_egm_a_prev`,
`:_egm_a_next`, `:_egm_Va_new` — byte-identical to previous literals.
"""
function _normalize_envelope_ast(expr,
                                  endog_states::Vector{Symbol},
                                  env_vars::Vector{Symbol})
    if expr isa Symbol
        for v in env_vars
            expr == v && return Symbol("_egm_", v, "_new")
        end
        for s in endog_states
            expr == s && return Symbol("_egm_", s, "_next")
        end
        return expr
    elseif expr isa Expr && expr.head == :call && length(expr.args) == 2 &&
           expr.args[2] isa Integer
        for v in env_vars
            expr.args[1] == v && return Symbol("_egm_", v, "_new")
        end
        for s in endog_states
            expr.args[1] == s && return Symbol("_egm_", s, "_prev")
        end
    end
    expr isa Expr || return expr
    return Expr(expr.head,
                [_normalize_envelope_ast(a, endog_states, env_vars) for a in expr.args]...)
end

# Singular-Symbol back-compat (see _normalize_egm_ast comment).
_normalize_envelope_ast(expr,
                         endog_state::Union{Symbol, Vector{Symbol}},
                         env_var::Union{Symbol, Vector{Symbol}}) =
    _normalize_envelope_ast(expr,
                             endog_state isa Vector ? endog_state : [endog_state],
                             env_var    isa Vector ? env_var    : [env_var])


# ─────────────────────────────────────────────────────────────────────────────
# _detect_strategy — shared structure detection for all EGM Newton systems
# ─────────────────────────────────────────────────────────────────────────────

"""
    _detect_strategy(eq_strs, unknowns, x_syms, θ_fields, endog_state, env_var;
                     incidence_builder, scalar_fn_compiler, normalizer,
                     param_vals, label)
        → (strategy::Symbol, block_order, scalar_exprs, analytic_expr, block_exprs)

Shared structure-detection and compilation step used for all EGM Newton systems
(unconstrained branch, constrained branch, and envelope step D).

Decision tree (evaluated once at compile/parse time):

0. Try joint analytic solve via Symbolics (all equations, all unknowns).
   → `:analytic_joint` if successful (zero iterations at runtime).
1. Detect lower-triangular structure.  For each sequential step, try a
   per-step analytic solve (power inversion, then Symbolics); fall back to
   scalar Newton if both fail.
   → `:triangular` (mix of direct evals + Newton steps).
2. Detect block-lower-triangular structure via bipartite matching + SCC.
   For each block, try an analytic solve (singleton: power inversion, then
   Symbolics; coupled: Symbolics, then the substitution chain).
   → `:block` (analytic blocks evaluated directly, vectorized Newton for the rest).
3. Fully coupled — no structure found.
   → `:joint` (Anderson Acceleration at runtime; no Jacobian needed).

`param_vals` are concrete parameter values passed to the analytic solvers;
`label` tags the strategy-log line.

Returns a 5-tuple of `Expr` recipes (or `nothing`), compiled later by
`_materialize_stage`:
- `(:analytic_joint, nothing,       nothing,      analytic_expr, nothing)` — analytic solve.
- `(:triangular,     ordered_pairs, scalar_exprs, nothing,       nothing)` — scalar_exprs have
   `(resid_expr, jac_expr, eval_expr)` per step; `eval_expr` is non-nothing when that
   step was solved analytically (resid_expr/jac_expr are then `nothing`).
- `(:block,          block_order,   nothing,      nothing,       block_exprs)` — one
   analytic `Expr` per block, or `nothing` where the block needs Newton.
- `(:joint,          nothing,       nothing,      nothing,       nothing)` — AA at runtime.
"""
function _detect_strategy(eq_strs::Vector{String},
                           unknowns::Vector{Symbol},
                           x_syms::Dict{Symbol,Int},
                           θ_fields::Dict{Symbol,Symbol},
                           endog_state::Union{Symbol, Vector{Symbol}},
                           env_var::Union{Symbol, Vector{Symbol}};
                           incidence_builder  = _build_incidence_matrix,
                           scalar_fn_compiler = _compile_scalar_resid_jac_fn,
                           normalizer         = _normalize_egm_ast,
                           param_vals         :: Dict{Symbol,Any} = Dict{Symbol,Any}(),
                           label :: String    = "")
    A = incidence_builder(eq_strs, unknowns, endog_state, env_var)

    # Drop rows with no unknown dependencies (redundant / trivially satisfied)
    active_rows = [i for i in 1:size(A, 1) if any(@view A[i, :])]
    A_active    = isempty(active_rows) ? A[1:0, :] : A[active_rows, :]
    eq_active   = eq_strs[active_rows]

    # ── Step 0: joint analytic solve (Symbolics; unbounded by default) ───────
    # NOTE: every codegen helper below returns an `Expr` recipe (or `nothing`),
    # NOT a live function — `_materialize_stage` cooks them. The 5-tuple returned
    # here is `(strategy, block_order, scalar_exprs, analytic_expr, block_exprs)`.
    joint_expr = _try_symbolic_solve(
        eq_active, unknowns, x_syms, θ_fields, endog_state, env_var;
        normalizer = normalizer, param_vals = param_vals)
    lbl = isempty(label) ? "" : "($(rpad(label, 8)))"

    if !isnothing(joint_expr)
        _egm_log!("EGM $lbl: analytic  ($(length(unknowns)) unknowns)")
        return (:analytic_joint, nothing, nothing, joint_expr, nothing)
    end

    # ── Step 1: lower-triangular (sequential) structure ──────────────────────
    tri_order = _find_sequential_order(A_active)
    if !isnothing(tri_order)
        scalar_exprs = map(tri_order) do (eq_idx, unk_idx)
            # Try power inversion first (fast, no thread overhead), then Symbolics.
            eval_expr = _try_power_inversion(
                eq_active[eq_idx], unknowns[unk_idx],
                x_syms, θ_fields, endog_state, env_var, param_vals;
                normalizer = normalizer)
            _by_pinv = !isnothing(eval_expr)
            _by_pinv && _plan_dump("  power inversion → ", eval_expr)
            if isnothing(eval_expr)
                eval_expr = _try_symbolic_solve(
                    [eq_active[eq_idx]], [unknowns[unk_idx]],
                    x_syms, θ_fields, endog_state, env_var;
                    normalizer = normalizer, param_vals = param_vals)
            end
            _plan_dump("TRI [", label, "] eq: ", eq_active[eq_idx], "  →  unknown ", unknowns[unk_idx],
                       "  method: ", isnothing(eval_expr) ? "Newton" : _by_pinv ? "power inversion" : "symbolic")
            if !isnothing(eval_expr)
                (resid_expr = nothing, jac_expr = nothing, eval_expr = eval_expr)
            else
                _note_two_roots!([eq_active[eq_idx]], [unknowns[unk_idx]], param_vals,
                                 normalizer, endog_state, env_var)
                fn = scalar_fn_compiler(eq_active[eq_idx], unknowns[unk_idx],
                                        x_syms, θ_fields, endog_state, env_var)
                (resid_expr = fn.resid_expr, jac_expr = fn.jac_expr, eval_expr = nothing)
            end
        end
        n_analytic = count(sf -> !isnothing(sf.eval_expr), scalar_exprs)
        n_newton   = length(scalar_exprs) - n_analytic
        _egm_log!("EGM $lbl: triangular  ($n_analytic analytic, $n_newton Newton)")
        return (:triangular, tri_order, scalar_exprs, nothing, nothing)
    end

    # ── Step 2: block-lower-triangular structure ──────────────────────────────
    # For each block, attempt analytic solve (power inversion → Symbolics joint
    # solve → Newton fallback).  Singleton blocks also try power inversion.
    blk = _find_block_order(A_active)
    if !isnothing(blk)
        block_exprs = map(blk) do block
            eq_idxs  = [eq  for (eq,  _) in block]
            unk_idxs = [unk for (_, unk) in block]
            eqs      = [eq_active[ei] for ei in eq_idxs]
            unks     = [unknowns[ui]  for ui in unk_idxs]

            if length(block) == 1
                # Singleton: try power inversion first, then Symbolics
                fn = _try_power_inversion(
                    eqs[1], unks[1],
                    x_syms, θ_fields, endog_state, env_var, param_vals;
                    normalizer = normalizer)
                if isnothing(fn)
                    fn = _try_symbolic_solve(
                        eqs, unks, x_syms, θ_fields, endog_state, env_var;
                        normalizer = normalizer, param_vals = param_vals)
                end
                isnothing(fn) && _note_two_roots!(eqs, unks, param_vals, normalizer,
                                                  endog_state, env_var)
                fn
            else
                # Coupled block: joint Symbolics → substitution chain → Newton fallback
                fn = _try_symbolic_solve(
                    eqs, unks, x_syms, θ_fields, endog_state, env_var;
                    normalizer = normalizer, param_vals = param_vals)
                if isnothing(fn)
                    fn = _try_substitution_chain(
                        eqs, unks, x_syms, θ_fields, endog_state, env_var;
                        normalizer = normalizer, param_vals = param_vals)
                end
                isnothing(fn) && _note_two_roots!(eqs, unks, param_vals, normalizer,
                                                  endog_state, env_var)
                fn
            end
        end
        n_analytic = count(!isnothing, block_exprs)
        n_newton   = length(blk) - n_analytic
        _egm_log!("EGM $lbl: block  ($(length(blk)) blocks: $n_analytic analytic, $n_newton Newton)")
        return (:block, blk, nothing, nothing, block_exprs)
    end

    # ── Step 3: fully coupled — Anderson Acceleration at runtime ─────────────
    _egm_log!("EGM $lbl: joint → Anderson Acceleration  ($(length(unknowns)) unknowns)")
    return (:joint, nothing, nothing, nothing, nothing)
end
