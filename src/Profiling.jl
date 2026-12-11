# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# Profiling.jl
#
# Reusable cost-model machinery for Helix steady-state solves.
#
# WHY THIS EXISTS
# ───────────────
# `get_steady_state` on the two-asset model ran >95 min without converging. Three
# quite different costs were being conflated under "the solve is slow":
#
#   1. build_model            — one-time symbolic codegen (~91% `:egm_compile`)
#   2. per residual eval      — one full household VFI (the real hot loop)
#   3. Julia TTFX             — package load + JIT
#
# Only a measured decomposition tells you which lever to pull, so this module
# produces a `CostModel` whose levels COMPOSE:
#
#     wall(find_ss) ≈ build + Σ_steps [ (n+1)·t_resid + t_solve ]
#     t_resid       ≈ fixed_overhead + vfi_iters · t_per_sweep
#
# `t_per_sweep` and `fixed_overhead` are recovered by regressing residual wall
# time on VFI sweep count across an ε_vfi sweep — no separate micro-benchmark of
# `value_fn` is needed, and none can be trusted anyway (the VFI carries warm-start
# state across calls, so an isolated `value_fn` call is not representative).
#
# TWO-ASSET NEVER RUNS TO CONVERGENCE HERE. `profile_ss_costmodel` reconstructs
# exactly ONE outer Newton step (n+1 residual evals + one linear solve) from
# `_ss_probe_setup` — the same closure `find_ss` uses — rather than calling
# `find_ss`, whose `iterations=300` has no knob.
#
# USAGE
#     using Helix
#     cm = profile_ss_costmodel("test/models/one-asset-hank/OneAsset_compiled.yaml")
#     save_baseline(cm, "baseline_OneAsset_<sha>_<host>.json")
#     compare_baselines(load_baseline(old), cm)
#
# GUARDRAILS
#   • Call `BLAS.set_num_threads(1)` before profiling. Default is 8, and OpenBLAS
#     threading of tiny per-cell ops is the source of the observed 798% CPU.
#   • A run at `nthreads > 1` compiles a DIFFERENT MODEL (the symbolic-solve
#     timeout becomes live — case F-2, see L1b below). `nthreads` is recorded in the artifact;
#     `compare_baselines` warns when the thread counts differ.
#   • Redirect long runs to a file. Never `| tail` — tail buffers to EOF.

using Printf
using LinearAlgebra
using Dates
import JSON3

const COSTMODEL_SCHEMA = "helix-ss-costmodel/v1"


# ─────────────────────────────────────────────────────────────────────────────
# The artifact
# ─────────────────────────────────────────────────────────────────────────────

"""
    CostModel

A measured decomposition of one model's steady-state solve cost. Field groups map
onto the measured levels L1–L6 named beside each field. Serialize with
[`save_baseline`](@ref); diff two of them with [`compare_baselines`](@ref).

`meta` records the machine and code state the numbers were taken on. Timings from
different `julia_num_threads` are NOT comparable (they may come from different
compiled models).
"""
struct CostModel
    meta       :: Dict{String,Any}   # git sha/branch/dirty, host, julia, threads, BLAS
    build      :: Dict{String,Any}   # L1  per-phase build seconds + total
    strategies :: Dict{String,Any}   # L1b per-branch Stage-1/3 solve_strategy
    vfi        :: Dict{String,Any}   # L3  iters(ε_vfi) sweep, contraction λ, per-sweep cost
    resid      :: Dict{String,Any}   # L4  cold vs warm residual eval
    jacobian   :: Dict{String,Any}   # L5  FD Jacobian, per-column, order-dependence probe
    newton     :: Dict{String,Any}   # L6  one outer Newton step
    notes      :: Vector{String}
end


# ─────────────────────────────────────────────────────────────────────────────
# Environment capture
# ─────────────────────────────────────────────────────────────────────────────

function _git(args::Cmd)
    try
        return strip(read(`git $args`, String))
    catch
        return "unknown"
    end
end

function _env_meta(yaml_path::AbstractString, label::AbstractString)
    dirty = try
        !isempty(strip(read(`git status --porcelain`, String)))
    catch
        true
    end
    return Dict{String,Any}(
        "schema"             => COSTMODEL_SCHEMA,
        "timestamp_utc"      => string(Dates.now(Dates.UTC)),
        "label"              => String(label),
        "yaml"               => String(yaml_path),
        "git_sha"            => _git(`rev-parse --short HEAD`),
        "git_branch"         => _git(`rev-parse --abbrev-ref HEAD`),
        "git_dirty"          => dirty,
        "hostname"           => gethostname(),
        "julia_version"      => string(VERSION),
        "sys_cpu_threads"    => Sys.CPU_THREADS,
        "julia_num_threads"  => Threads.nthreads(),
        "blas_num_threads"   => BLAS.get_num_threads(),
        "blas_vendor"        => string(BLAS.get_config()),
    )
end


# ─────────────────────────────────────────────────────────────────────────────
# L1b — compiled Stage-1/3 strategy per branch
#
# This is the F-2 regression gate: enabling `JULIA_NUM_THREADS > 1` makes the
# symbolic-solve timeout live, which can silently downgrade `:analytic_joint` to
# `:triangular`. Recording the strategy per branch turns "did the model change?"
# into a mechanical diff.
# ─────────────────────────────────────────────────────────────────────────────

function _branch_strategies()
    dbg = _debug_compiled_het[]
    dbg === nothing && return Dict{String,Any}("available" => false)

    branches = if dbg isa EGMBranch
        [dbg]                                   # N=1 fast path: single branch
    elseif dbg isa NamedTuple && haskey(dbg, :branches)
        collect(dbg.branches)                   # branching path
    else
        return Dict{String,Any}("available" => false)
    end

    # The per-stage `solve_strategy` symbol is a COARSE canary. Two-asset already
    # compiles every branch's Stage 1 to `:triangular`, so an F-2 thread-induced
    # downgrade would not show up there — it would show up one level down, as
    # individual equations inside the triangular chain falling back from a
    # closed-form `eval_fn` to a Newton `scalar_fn` when `_try_symbolic_solve`
    # times out. `_egm_strategy_log` records exactly that, as
    # "EGM (stage1): triangular  (N analytic, M Newton)".
    #
    # `build_model` drains this log in `_print_model_summary`; `time_build` calls
    # `build_model_from_yaml` directly and therefore does NOT, so it is still
    # populated when we read it here.
    return Dict{String,Any}(
        "available"   => true,
        "n_branches"  => length(branches),
        "branches"    => [Dict{String,Any}(
                              "binding_pattern" => string(Int.(b.binding_pattern)),
                              "stage1"          => string(b.stage1.solve_strategy),
                              "stage3"          => string(b.stage3.solve_strategy),
                          ) for b in branches],
        "egm_strategy_log" => copy(_egm_strategy_log[]),
    )
end


# ─────────────────────────────────────────────────────────────────────────────
# Warm-start control — delegates to SteadyState.jl so the profiler and `find_ss`
# share one definition of "cold". Two caches gate a residual eval: the VFI's
# `asm.value_cache[]` and the per-branch EGM stage1/stage3 caches.
# ─────────────────────────────────────────────────────────────────────────────

_cold!(spec, asm) = _warmstart_restore!(spec, asm, nothing)


"""
    _timed_resid(resid, p) -> (secs, F, vfi_iters, vfi_tol, hit_cap)

One residual eval with the VFI probe on. `vfi_iters` is the sweep count of the
household VFI performed inside this eval.
"""
function _timed_resid(resid, p)
    _VFI_PROBE_ON[] = true
    t = time()
    F = resid(p)
    secs = time() - t
    return (secs, F, _VFI_ITERS[], _VFI_TOL[], _VFI_HIT_CAP[])
end


# ─────────────────────────────────────────────────────────────────────────────
# L3 — ε_vfi sweep ⇒ contraction modulus λ and the per-sweep cost
#
# The VFI is a contraction: error_k ≈ λ^k. So iters(ε) ≈ log(ε)/log(λ), i.e.
# `iters` is linear in `log10(ε)` with slope `1/log10(λ)`. Fitting that line
# recovers λ WITHOUT instrumenting the contraction directly.
#
# Regressing wall time on iters recovers `t_per_sweep` (slope) and the fixed
# non-VFI overhead of a residual eval (intercept): transition matrix build,
# ss_distribution, aggregation, the residual equations themselves.
#
# NOTE this sweep is DIAGNOSTIC ONLY. Production ε_vfi stays at ε/10⁴. ε_vfi
# must never be loosened without raising the FD step δ.
# ─────────────────────────────────────────────────────────────────────────────

function _linfit(x::Vector{Float64}, y::Vector{Float64})
    n = length(x)
    n < 2 && return (NaN, NaN)
    x̄, ȳ = sum(x)/n, sum(y)/n
    sxx = sum((xi - x̄)^2 for xi in x)
    sxx == 0 && return (NaN, NaN)
    slope = sum((x[i]-x̄)*(y[i]-ȳ) for i in 1:n) / sxx
    return (slope, ȳ - slope*x̄)     # (slope, intercept)
end

function _eps_vfi_sweep(spec, asm, resid, p0, eps_list::Vector{Float64}; verbose=true)
    rows = NamedTuple[]
    verbose && println("\n── L3: ε_vfi sweep (cold VFI each time) ─────────────────────────────")
    verbose && println("     ε_vfi   │  iters │  resid (s) │  s/sweep │ hit cap")
    verbose && println("  ──────────┼────────┼────────────┼──────────┼────────")
    for ε in eps_list
        _cold!(spec, asm)
        _VFI_EPS_OVERRIDE[] = ε
        secs, F, iters, tol, cap = try
            _timed_resid(resid, p0)
        catch e
            _VFI_EPS_OVERRIDE[] = nothing
            @warn "ε_vfi sweep threw; recording as failed" ε exception=(e, catch_backtrace())
            (NaN, Float64[], 0, NaN, false)
        end
        _VFI_EPS_OVERRIDE[] = nothing
        push!(rows, (; eps=ε, iters, secs, tol, hit_cap=cap,
                       Fnorm = isempty(F) ? NaN : norm(F)))
        verbose && @printf("   %.1e │ %6d │ %10.3f │ %8.4f │ %s\n",
                           ε, iters, secs, iters > 0 ? secs/iters : NaN, cap ? "YES" : "no")
    end
    _VFI_EPS_OVERRIDE[] = nothing

    good = [r for r in rows if r.iters > 1 && isfinite(r.secs) && !r.hit_cap]

    # λ from iters ~ log10(ε):  iters = log10(ε)/log10(λ)  ⇒  slope = 1/log10(λ)
    λ = NaN
    if length(good) >= 2
        s, _ = _linfit([log10(r.eps) for r in good], [Float64(r.iters) for r in good])
        isfinite(s) && s != 0 && (λ = 10.0^(1/s))
    end

    # t_resid = intercept + slope·iters
    t_sweep, t_fixed = length(good) >= 2 ?
        _linfit([Float64(r.iters) for r in good], [r.secs for r in good]) : (NaN, NaN)

    if verbose && isfinite(λ)
        @printf("\n  contraction λ ≈ %.4f   ⇒ %.1f sweeps per decade of accuracy\n",
                λ, -1/log10(λ))
        @printf("  per-sweep cost ≈ %.1f ms   fixed overhead per resid ≈ %.3f s\n",
                1000*t_sweep, t_fixed)
    end

    return Dict{String,Any}(
        "sweep"            => [Dict("eps"=>r.eps, "iters"=>r.iters, "secs"=>r.secs,
                                    "tol"=>r.tol, "hit_cap"=>r.hit_cap, "Fnorm"=>r.Fnorm)
                               for r in rows],
        "contraction_lambda" => λ,
        "sweeps_per_decade"  => isfinite(λ) ? -1/log10(λ) : NaN,
        "t_per_sweep_s"      => t_sweep,
        "t_fixed_overhead_s" => t_fixed,
    )
end


# ─────────────────────────────────────────────────────────────────────────────
# L5 — FD Jacobian, and the order-dependence probe for bug F-4
#
# Bug F-4: `find_ss` calls `reset_egm_warmstart!` exactly ONCE per solve, so with
# no other restore the n columns of its FD Jacobian were assembled across
# DRIFTING warm starts: column j was evaluated from whatever state column j-1
# left behind.
#
# Re-running the whole Jacobian twice does NOT expose this — the same cold start
# replays the same sequence and yields a bit-identical J. What the drift actually
# breaks is ORDER INVARIANCE. So the probe builds J both ways:
#
#   production  `_fd_jacobian_columns!` (what find_ss does today; the S4 fix):
#               the whole warm start (value_cache and the per-branch EGM
#               caches) is snapshotted after the base eval and restored before
#               each column, so columns 1..n and n..1 must agree exactly
#   drifting    `_fd_jacobian` below, columns 1..n (:forward) and n..1
#               (:reverse) with no restore — the loop before S4
#
# For the drifting loop, ‖J_forward − J_reverse‖ > 0 IS the bug.
# ─────────────────────────────────────────────────────────────────────────────

function _fd_jacobian(spec, asm, resid, p0, δ, F0; order::Symbol)
    n = length(p0)
    J = zeros(length(F0), n)
    col_secs = zeros(n)
    cols = order === :reverse ? reverse(1:n) : (1:n)
    for j in cols                     # NOTE: no warm-start restore — this is the DRIFTING loop
        p = copy(p0); p[j] += δ
        t = time()
        Fj = resid(p)
        col_secs[j] = time() - t
        J[:, j] = (Fj .- F0) ./ δ
    end
    return J, col_secs
end


function _jacobian_probe(spec, asm, resid, p0, δ; verbose=true)
    verbose && println("\n── L5: FD Jacobian (n+1 evals) + order-dependence probe ─────────────")
    n = length(p0)

    # ── Production path: `_fd_jacobian_columns!`, exactly what `find_ss`'s `g!`
    #    and `g_lm!` now call. Built twice, forward and reverse, and the two MUST
    #    be bit-identical — that is the S4 regression gate.
    _cold!(spec, asm)
    t0 = time(); F0 = resid(p0); t_base = time() - t0
    verbose && @printf("  base eval (cold): %.2f s   ‖F₀‖ = %.6g\n", t_base, norm(F0))

    # `_fd_jacobian_columns!` is specialized on BOTH the residual's closure type and
    # the `order` iterator's type, and each specialization costs ~2 s to codegen.
    # Timing its first call therefore measures Julia's compiler, not the solver —
    # it made a free change look like a 4x regression. Warm up, then time.
    #
    # The warm-up doubles as a correctness check: the function restores the warm
    # start on exit, so calling it twice from the same state must give the same J.
    Jp   = zeros(length(F0), n)
    Jp2  = zeros(length(F0), n)
    _fd_jacobian_columns!(Jp, resid, F0, p0, δ, spec, asm; order = 1:n)      # JIT
    tp0 = time()
    _fd_jacobian_columns!(Jp2, resid, F0, p0, δ, spec, asm; order = 1:n)
    t_prod = time() - tp0
    d_idem = maximum(abs, Jp .- Jp2)

    Jp_rev = zeros(length(F0), n)
    _fd_jacobian_columns!(Jp_rev, resid, F0, p0, δ, spec, asm; order = n:-1:1)  # JIT'd again (StepRange)
    _fd_jacobian_columns!(Jp_rev, resid, F0, p0, δ, spec, asm; order = n:-1:1)
    d_prod = maximum(abs, Jp2 .- Jp_rev)

    # ── Historical drifting loop, kept as a DIAGNOSTIC: it is what `g!` did before
    #    S4, and it is how the bug's magnitude on this model is measured. Both runs
    #    start from the same cold base, so the ONLY difference is column order.
    _cold!(spec, asm); F0b = resid(p0)
    Jf, secs_f = _fd_jacobian(spec, asm, resid, p0, δ, F0b; order=:forward)
    _cold!(spec, asm); F0c = resid(p0)
    Jr, _      = _fd_jacobian(spec, asm, resid, p0, δ, F0c; order=:reverse)

    d_drift = maximum(abs, Jf .- Jr)
    scale   = max(maximum(abs, Jf), eps())

    if verbose
        @printf("  production cols (order-invariant, JIT excluded): total %.2f s\n", t_prod)
        @printf("  drifting   cols (pre-S4 loop)                  : %s  (total %.2f s)\n",
                join((@sprintf("%.2f", s) for s in secs_f), " "), sum(secs_f))
        println()
        @printf("  drifting    ‖J_fwd − J_rev‖∞ = %.6g  (rel %.3g)  %s\n",
                d_drift, d_drift/scale,
                d_drift > 0 ? "← the F-4 bug, measured" : "(not detectable on this model)")
        @printf("  production  ‖J_fwd − J_rev‖∞ = %.6g  %s\n", d_prod,
                d_prod == 0 ? "← ✓ S4: order-invariant" : "← ⛔ STILL ORDER-DEPENDENT")
        @printf("  production  idempotent (J twice) Δ = %.6g\n", d_idem)
        @printf("  cond(J) = %.4g\n", cond(Jp2))
    end

    return Dict{String,Any}(
        "n_unknowns"                 => n,
        "n_evals"                    => n + 1,
        "t_base_cold_s"              => t_base,
        "F0_norm"                    => norm(F0),
        "col_secs_forward"           => secs_f,
        "total_forward_s"            => sum(secs_f),
        "total_production_s"         => t_prod,
        # The S4 gate. Must be exactly 0.
        "production_order_dependence" => d_prod,
        "production_idempotence"      => d_idem,
        # What the pre-S4 loop did, retained so the fix's value stays visible.
        "drift_order_dependence_absmax" => d_drift,
        "drift_order_dependence_rel"    => d_drift/scale,
        "cond_J"                     => cond(Jp2),
        "J_forward"                  => [Jp2[i,:] for i in 1:size(Jp2,1)],
    ), Jp2, F0
end


# ─────────────────────────────────────────────────────────────────────────────
# Top level
# ─────────────────────────────────────────────────────────────────────────────

"""
    profile_ss_costmodel(yaml_path; kwargs...) -> CostModel

Profile the steady-state solve cost of the model at `yaml_path`, from a build
through exactly ONE outer Newton step. **Never runs the model to convergence** —
safe to point at models that do not converge (e.g. the two-asset HANK).

Keyword arguments:
- `label`            — name recorded in the artifact (default: YAML basename).
- `ss_reduction`     — passed through to `_ss_probe_setup`; `nothing` (default)
                       reads the spec's YAML `solution.ss_reduction` setting.
- `eps_vfi_sweep`    — ε_vfi values for the L3 sweep. Empty to skip. The default
                       spans 4 decades, enough to fit the contraction modulus λ.
                       Diagnostic only; production ε_vfi is untouched.
- `newton_step`      — also take the `J \\ F` step and report its size (default `true`).
- `verbose`          — print the human table as it goes (default `true`).

Composed cost model, printed at the end:
    t_resid ≈ t_fixed + iters · t_per_sweep
    t_step  ≈ (n+1) · t_resid
"""
function profile_ss_costmodel(yaml_path::AbstractString;
                              label::AbstractString = basename(String(yaml_path)),
                              ss_reduction::Union{Nothing,Bool} = nothing,
                              eps_vfi_sweep::Vector{Float64} = [1e-6, 1e-7, 1e-8, 1e-9, 1e-10],
                              newton_step::Bool = true,
                              verbose::Bool = true)
    notes = String[]
    meta  = _env_meta(yaml_path, label)

    if BLAS.get_num_threads() != 1
        push!(notes, "BLAS threads = $(BLAS.get_num_threads()) (≠1): per-sweep timings " *
                     "are contaminated by OpenBLAS threading of tiny ops. Set BLAS.set_num_threads(1).")
        @warn notes[end]
    end
    if Threads.nthreads() > 1
        push!(notes, "julia_num_threads = $(Threads.nthreads()) > 1: the symbolic-solve " *
                     "timeout is LIVE, so this may be a DIFFERENT compiled model than an " *
                     "nthreads=1 baseline (plan F-2). Check the `strategies` block.")
        @warn notes[end]
    end

    verbose && println("\n", "="^76,
                       "\n  Helix SS cost model — ", label,
                       "\n", "="^76)
    verbose && @printf("  host=%s  julia=%s  nthreads=%d  BLAS=%d  cpu_threads=%d\n",
                       meta["hostname"], meta["julia_version"],
                       meta["julia_num_threads"], meta["blas_num_threads"],
                       meta["sys_cpu_threads"])
    verbose && @printf("  git %s @ %s%s\n", meta["git_sha"], meta["git_branch"],
                       meta["git_dirty"] ? " (dirty)" : "")

    # ── L1: build ────────────────────────────────────────────────────────────
    _egm_strategy_log[] = String[]      # so the log we read back is this build's
    tb   = time_build(yaml_path; model_name=label)
    spec = tb.spec
    build = Dict{String,Any}("total_s" => tb.total)
    for (k, v) in tb.phases
        build[string(k)] = v
    end

    # ── L1b: compiled strategies (F-2 gate) ──────────────────────────────────
    strategies = _branch_strategies()
    if verbose && get(strategies, "available", false)
        println("\n── L1b: compiled solve strategies (F-2 no-downgrade gate) ───────────")
        for b in strategies["branches"]
            @printf("  branch %-10s  stage1=%-16s stage3=%s\n",
                    b["binding_pattern"], b["stage1"], b["stage3"])
        end
        slog = get(strategies, "egm_strategy_log", String[])
        if !isempty(slog)
            println("  per-stage symbolic-solve outcomes (the fine-grained F-2 canary):")
            for line in slog; println("    ", line); end
        end
    end

    # ── Setup: the SAME residual closure find_ss uses ────────────────────────
    ss_spec = spec.ss_initial
    setup   = _ss_probe_setup(spec, ss_spec, label;
                              ss_reduction = something(ss_reduction, spec.compspec.reduce_ss))
    asm, resid, p0, δ = setup.asm, setup.resid, setup.p0, setup.δ
    meta["n_unknowns"]  = length(p0)
    meta["n_lm_resid"]  = setup.n_lm_resid
    meta["fd_step_δ"]   = δ
    meta["eps_ss"]      = setup.ε_ss
    meta["eps_vfi_production"] = spec.compspec.ε_vfi
    meta["grid_cells"]  = asm.n_endog * asm.n_exog

    verbose && @printf("\n  unknowns n=%d  residuals=%d  cells=%d  ε=%.1e  ε_vfi=%.1e  δ=%.3e\n",
                       length(p0), setup.n_lm_resid, asm.n_endog*asm.n_exog,
                       setup.ε_ss, spec.compspec.ε_vfi, δ)

    prev_probe = _VFI_PROBE_ON[]
    _VFI_PROBE_ON[] = true
    local vfi, residd, jac, newt
    try
        # ── L4: residual, cold vs warm ───────────────────────────────────────
        # The FIRST residual eval in a process JIT-compiles `value_fn`, which on
        # one-asset costs ~5 s — four times the actual numerical work. Measuring
        # "cold" on that call conflates cost centers 2 and 3. So: run once to
        # force codegen, THEN measure a second, genuinely cold eval. The discarded
        # first call's wall time is itself reported (`cold_first_s`) because it is
        # the honest TTFX number for a fresh process.
        verbose && println("\n── L4: residual eval — JIT vs cold vs warm ──────────────────────────")
        _cold!(spec, asm)
        s_jit, _, it_jit, _, _ = _timed_resid(resid, p0)          # JIT + work; discarded

        _cold!(spec, asm)
        s_cold, F_cold, it_cold, tol_cold, cap_cold = _timed_resid(resid, p0)
        s_warm, _,      it_warm, tol_warm, cap_warm = _timed_resid(resid, p0)   # cache now populated
        if verbose
            @printf("  1st (JIT+work): %8.2f s   %5d sweeps\n", s_jit, it_jit)
            @printf("  cold:           %8.2f s   %5d sweeps   tol=%.2e %s\n",
                    s_cold, it_cold, tol_cold, cap_cold ? "  ⚠ HIT 10_000 CAP" : "")
            @printf("  warm:           %8.2f s   %5d sweeps   tol=%.2e %s\n",
                    s_warm, it_warm, tol_warm, cap_warm ? "  ⚠ HIT 10_000 CAP" : "")
            @printf("  ⇒ JIT overhead ≈ %.2f s (one-time per process; a sysimage target)\n",
                    max(s_jit - s_cold, 0.0))
            @printf("  ‖F₀‖ = %.6g\n", norm(F_cold))
        end
        cap_cold && push!(notes, "cold VFI hit the 10_000-iteration cap: value_cache is NOT " *
                                 "written, so the next eval is cold too.")
        residd = Dict{String,Any}(
            "cold_first_s"=>s_jit, "jit_overhead_s"=>max(s_jit - s_cold, 0.0),
            "cold_s"=>s_cold, "cold_iters"=>it_cold, "cold_tol"=>tol_cold, "cold_hit_cap"=>cap_cold,
            "warm_s"=>s_warm, "warm_iters"=>it_warm, "warm_tol"=>tol_warm, "warm_hit_cap"=>cap_warm,
            "F0_norm"=>norm(F_cold))

        # ── L3: ε_vfi sweep ──────────────────────────────────────────────────
        vfi = isempty(eps_vfi_sweep) ? Dict{String,Any}("skipped"=>true) :
              _eps_vfi_sweep(spec, asm, resid, p0, eps_vfi_sweep; verbose=verbose)

        # ── L5/L6: FD Jacobian + one Newton step ─────────────────────────────
        jac, Jf, F0 = _jacobian_probe(spec, asm, resid, p0, δ; verbose=verbose)
        if jac["production_order_dependence"] != 0
            push!(notes, "⛔ the production FD Jacobian is STILL order-dependent " *
                         "(‖ΔJ‖∞ = $(jac["production_order_dependence"])) — S4 regressed.")
            @warn notes[end]
        end

        newt = Dict{String,Any}("skipped" => !newton_step)
        if newton_step
            t = time()
            step = try
                -(Jf \ F0)
            catch e
                @warn "Newton step solve failed" exception=e
                fill(NaN, length(p0))
            end
            t_solve = time() - t
            # The PRODUCTION path is what `find_ss` runs, so that is the honest
            # per-step cost. (`total_forward_s` times the pre-S4 drifting loop,
            # which is retained only as a diagnostic.)
            t_step  = jac["t_base_cold_s"] + jac["total_production_s"] + t_solve
            newt = Dict{String,Any}(
                "skipped"        => false,
                "t_linsolve_s"   => t_solve,
                "t_full_step_s"  => t_step,
                "step_norm"      => norm(step),
                "step"           => step)
            if verbose
                println("\n── L6: one outer Newton step ────────────────────────────────────────")
                @printf("  linear solve %.4f s   ‖Δp‖ = %.4g\n", t_solve, norm(step))
                @printf("  FULL STEP (n+1 evals + solve) = %.1f s  (%.2f min)\n", t_step, t_step/60)
            end
        end
    finally
        _VFI_PROBE_ON[]     = prev_probe
        _VFI_EPS_OVERRIDE[] = nothing
    end

    cm = CostModel(meta, build, strategies, vfi, residd, jac, newt, notes)
    verbose && _print_costmodel_summary(cm)
    return cm
end


function _print_costmodel_summary(cm::CostModel)
    println("\n", "="^76)
    println("  COST MODEL — ", cm.meta["label"])
    println("="^76)

    t_sweep = get(cm.vfi, "t_per_sweep_s", NaN)
    t_fixed = get(cm.vfi, "t_fixed_overhead_s", NaN)
    λ       = get(cm.vfi, "contraction_lambda", NaN)
    n       = cm.meta["n_unknowns"]

    # Without the ε_vfi sweep there is no regression to separate per-sweep cost
    # from fixed overhead. Fall back to the crude quotient rather than print NaN:
    # it overstates t_sweep by the (small) fixed part.
    if !isfinite(t_sweep) && cm.resid["cold_iters"] > 0
        t_sweep = cm.resid["cold_s"] / cm.resid["cold_iters"]
        t_fixed = 0.0
    end

    @printf("  build (one-time)        %8.1f s\n", cm.build["total_s"])
    @printf("    of which egm_compile  %8.1f s  (%.0f%%)\n",
            get(cm.build,"egm_compile",0.0),
            100*get(cm.build,"egm_compile",0.0)/max(cm.build["total_s"],eps()))
    @printf("  JIT of value_fn         %8.1f s  (one-time per process)\n",
            get(cm.resid,"jit_overhead_s",NaN))
    @printf("  residual eval (cold)    %8.1f s  = %d sweeps × %.1f ms + %.2f s fixed\n",
            cm.resid["cold_s"], cm.resid["cold_iters"], 1000*t_sweep, t_fixed)
    @printf("  residual eval (warm)    %8.1f s  (%d sweeps)\n",
            cm.resid["warm_s"], cm.resid["warm_iters"])
    if !get(cm.newton,"skipped",true)
        @printf("  ONE Newton step         %8.1f s  = %d evals + linsolve\n",
                cm.newton["t_full_step_s"], n+1)
        @printf("  ⇒ 20 Newton steps      ≈%8.1f min  (extrapolated)\n",
                20*cm.newton["t_full_step_s"]/60)
    end
    isfinite(λ) && @printf("  contraction λ           %8.4f  (%.0f sweeps/decade)\n",
                           λ, get(cm.vfi,"sweeps_per_decade",NaN))
    if haskey(cm.jacobian, "production_order_dependence")
        @printf("  FD Jacobian order-dep   %8.3g  %s\n",
                cm.jacobian["production_order_dependence"],
                cm.jacobian["production_order_dependence"] == 0 ?
                    "✓ order-invariant (S4)" : "← ⛔ S4 REGRESSED")
        @printf("    (drifting pre-S4 loop %8.3g  — the bug this fixed)\n",
                get(cm.jacobian, "drift_order_dependence_absmax", NaN))
    end
    if !isempty(cm.notes)
        println("\n  notes:")
        for nt in cm.notes; println("    ⚠ ", nt); end
    end
    println("="^76, "\n")
    return nothing
end


# ─────────────────────────────────────────────────────────────────────────────
# S0b — per-sweep breakdown, and the two numbers it exists to produce:
#
#   • the S7 payoff  — what fraction of a sweep is the redundant extrapolation-mask
#                      traversal, i.e. the most fusing it could ever recover
#   • the S5 cap     — Amdahl for threading the branch loop:
#                          1 / ( s + (1−s)·max_b t_b / Σ_b t_b )
#                      with `s` the serial fraction. With B branches on ≥B threads
#                      the parallel portion speeds up by Σt_b/max t_b, NOT by B.
# ─────────────────────────────────────────────────────────────────────────────

"""
    profile_sweep(spec, asm, resid, p0; verbose=true) -> Dict

Run one cold residual eval with the per-sweep probe armed, and attribute the VFI
sweep cost across Stage 1 / Stage 2 / Stage 3, the ENGINE interpolation vs. the
extrapolation-mask pass, and each KKT branch.

Returns the breakdown plus the derived `s7_max_speedup` and `s5_amdahl_cap`.
"""
function profile_sweep(spec, asm, resid, p0; verbose = true)
    _cold!(spec, asm)
    resid(p0)                                  # JIT: never time a first call (F-4 lesson)

    _cold!(spec, asm)
    reset_sweep_timings!()
    _SWEEP_PROBE_ON[] = true
    _VFI_PROBE_ON[]   = true
    t_total = @elapsed resid(p0)
    _SWEEP_PROBE_ON[] = false
    sweeps  = _VFI_ITERS[]

    t = copy(_SWEEP_TIMINGS); c = copy(_SWEEP_COUNTS)
    branch_keys = sort([k for k in keys(t) if startswith(string(k), "branch_") &&
                                              k !== :branch_loop_total])
    t_branches  = [t[k] for k in branch_keys]

    t_serial = get(t, :serial_expectation_ctx, 0.0) + get(t, :serial_select_branch, 0.0)
    t_par    = get(t, :branch_loop_total, 0.0)
    # Anything unattributed (the VFI's own policy-diff test, allocation, GC) is
    # serial too — charge it there rather than quietly dropping it.
    t_other  = max(t_total - t_serial - t_par, 0.0)
    s        = (t_serial + t_other) / max(t_total, eps())

    spread   = isempty(t_branches) ? 1.0 : sum(t_branches) / max(maximum(t_branches), eps())
    s5_cap   = 1 / (s + (1 - s) / max(spread, 1.0))

    t_mask   = get(t, :stage2_engine_mask, 0.0)
    t_interp = get(t, :stage2_engine_interp, 0.0)
    # Fusing recovers the mask pass entirely, and the redundant SEARCH inside the
    # k_stage1 interpolation calls — but NOT their blending arithmetic, which is
    # genuinely per-f_grid work. So the mask time is a firm lower bound on the win
    # and (mask + interp·(k−1)/k) a loose upper bound.
    s7_lower = t_mask / max(t_total, eps())
    s7_max   = 1 / (1 - s7_lower)

    if verbose
        println("\n── S0b: where one VFI sweep goes ────────────────────────────────────")
        @printf("  residual eval: %.2f s over %d sweeps  (%.2f ms/sweep)\n",
                t_total, sweeps, 1000*t_total/max(sweeps,1))
        println("  ───────────────────────────────────────────────────────────────")
        for k in (:serial_expectation_ctx, :branch_loop_total, :serial_select_branch)
            haskey(t, k) && @printf("  %-24s %7.2f s  %5.1f%%  (n=%d)\n",
                                    k, t[k], 100t[k]/t_total, c[k])
        end
        @printf("  %-24s %7.2f s  %5.1f%%  (unattributed: policy diff, alloc, GC)\n",
                "other/serial", t_other, 100t_other/t_total)
        println("  ─── inside the branch loop ────────────────────────────────────")
        for k in (:stage1_solve, :stage2_total, :stage3_solve)
            haskey(t, k) && @printf("  %-24s %7.2f s  %5.1f%%  (n=%d)\n",
                                    k, t[k], 100t[k]/t_total, c[k])
        end
        println("  ─── inside Stage 2 (the S7 target) ────────────────────────────")
        @printf("  %-24s %7.2f s  %5.1f%%  (n=%d)\n",
                "engine interp (×k)", t_interp, 100t_interp/t_total, get(c,:stage2_engine_interp,0))
        @printf("  %-24s %7.2f s  %5.1f%%  (n=%d)  ← redundant 5th traversal\n",
                "engine extrap mask", t_mask, 100t_mask/t_total, get(c,:stage2_engine_mask,0))
        println("  ─── per branch (the S5 spread) ────────────────────────────────")
        for (k, tb) in zip(branch_keys, t_branches)
            @printf("  %-24s %7.2f s  %5.1f%%\n", k, tb, 100tb/t_total)
        end
        println("  ═══════════════════════════════════════════════════════════════")
        @printf("  serial fraction s        = %.3f\n", s)
        @printf("  branch spread Σt/max t   = %.3f   (B = %d ⇒ perfect would be %d)\n",
                spread, length(t_branches), length(t_branches))
        @printf("  S5 Amdahl cap            = %.2fx  ← threading the branch loop\n", s5_cap)
        @printf("  S7 ceiling (mask only)   = %.2fx  ← deleting the 5th traversal\n", s7_max)
    end

    return Dict{String,Any}(
        "t_total_s"        => t_total,
        "sweeps"           => sweeps,
        "ms_per_sweep"     => 1000*t_total/max(sweeps,1),
        "timings"          => Dict(string(k)=>v for (k,v) in t),
        "counts"           => Dict(string(k)=>v for (k,v) in c),
        "serial_fraction"  => s,
        "branch_spread"    => spread,
        "n_branches"       => length(t_branches),
        "s5_amdahl_cap"    => s5_cap,
        "s7_mask_fraction" => s7_lower,
        "s7_max_speedup"   => s7_max,
    )
end


# ─────────────────────────────────────────────────────────────────────────────
# Persistence + comparison
# ─────────────────────────────────────────────────────────────────────────────

_as_dict(cm::CostModel) = Dict{String,Any}(
    "meta"=>cm.meta, "build"=>cm.build, "strategies"=>cm.strategies,
    "vfi"=>cm.vfi, "resid"=>cm.resid, "jacobian"=>cm.jacobian,
    "newton"=>cm.newton, "notes"=>cm.notes)

# The JSON spec has no Inf/-Inf/NaN, and JSON3 throws rather than inventing an
# encoding. These arise legitimately here: `_VFI_TOL[]` starts at Inf, and the
# λ / per-sweep regression yields NaN when the ε_vfi sweep is skipped. Map them
# to `null`, which round-trips back through `_fetch` as NaN and is skipped by
# `compare_baselines`.
_json_safe(x::AbstractFloat) = isfinite(x) ? x : nothing
_json_safe(d::AbstractDict)  = Dict{String,Any}(string(k) => _json_safe(v) for (k, v) in d)
_json_safe(v::AbstractVector) = [_json_safe(x) for x in v]
_json_safe(x) = x

"""
    save_baseline(cm::CostModel, path) -> path

Write `cm` as JSON. Overwrites. Creates the directory if needed. Non-finite
floats become `null` (see `_json_safe`).
"""
function save_baseline(cm::CostModel, path::AbstractString)
    mkpath(dirname(String(path)))
    open(String(path), "w") do io
        JSON3.pretty(io, _json_safe(_as_dict(cm)))
    end
    @info "baseline written" path
    return String(path)
end

"""
    load_baseline(path) -> CostModel
"""
function load_baseline(path::AbstractString)
    d = JSON3.read(read(String(path), String), Dict{String,Any})
    g(k) = Dict{String,Any}(get(d, k, Dict{String,Any}()))
    return CostModel(g("meta"), g("build"), g("strategies"), g("vfi"),
                     g("resid"), g("jacobian"), g("newton"),
                     String[string(x) for x in get(d, "notes", String[])])
end


_fetch(d, k) = haskey(d, k) && (d[k] isa Number) ? Float64(d[k]) : NaN

"""
    compare_baselines(old::CostModel, new::CostModel)

Print a before/after table with speedup factors. Warns when the runs were taken at
different `julia_num_threads` — per F-2, those may be different compiled
models, so a "speedup" would be meaningless.
"""
function compare_baselines(old::CostModel, new::CostModel)
    ot, nt = old.meta["julia_num_threads"], new.meta["julia_num_threads"]
    if ot != nt
        @warn "thread counts differ ($ot vs $nt): these may be DIFFERENT compiled " *
              "models (plan F-2), not merely faster/slower. Compare `strategies` first."
    end

    println("\n", "="^76)
    @printf("  %s  →  %s\n", old.meta["git_sha"], new.meta["git_sha"])
    println("="^76)
    println("  metric                         old         new      speedup")
    println("  ─────────────────────────────────────────────────────────────")

    rows = [("build total",        old.build, new.build, "total_s"),
            ("  egm_compile",      old.build, new.build, "egm_compile"),
            ("resid cold",         old.resid, new.resid, "cold_s"),
            ("resid warm",         old.resid, new.resid, "warm_s"),
            ("FD jacobian (fwd)",  old.jacobian, new.jacobian, "total_forward_s"),
            ("one Newton step",    old.newton, new.newton, "t_full_step_s"),
            ("per-sweep (ms)",     old.vfi, new.vfi, "t_per_sweep_s")]

    for (name, od, nd, key) in rows
        o, n = _fetch(od, key), _fetch(nd, key)
        (isnan(o) || isnan(n)) && continue
        scale = endswith(name, "(ms)") ? 1000 : 1
        sp = n > 0 ? o/n : NaN
        @printf("  %-24s %9.2f   %9.2f   %8s\n", name, o*scale, n*scale,
                isfinite(sp) ? @sprintf("%.2fx", sp) : "—")
    end

    # Strategy downgrade check — the F-2 gate.
    #
    # Checked at TWO granularities, because the coarse one is not sufficient:
    # two-asset compiles every branch's Stage 1 to `:triangular` already, so a
    # thread-induced symbolic-solve timeout would leave the per-stage symbol
    # unchanged while silently converting closed-form steps into Newton steps
    # inside the triangular chain. `_egm_strategy_log` is what catches that.
    os, ns = old.strategies, new.strategies
    if get(os,"available",false) && get(ns,"available",false)
        ob = [(b["binding_pattern"], b["stage1"], b["stage3"]) for b in os["branches"]]
        nb = [(b["binding_pattern"], b["stage1"], b["stage3"]) for b in ns["branches"]]
        if ob != nb
            println("\n  ⛔ COMPILED STRATEGY CHANGED — this is not a pure speed change (F-2):")
            for (o, n) in zip(ob, nb)
                o == n || println("     branch $(o[1]): stage1 $(o[2])→$(n[2])  stage3 $(o[3])→$(n[3])")
            end
        else
            println("\n  ✓ per-stage solve strategies unchanged")
        end

        ol = String[string(x) for x in get(os, "egm_strategy_log", String[])]
        nl = String[string(x) for x in get(ns, "egm_strategy_log", String[])]
        if isempty(ol)
            # Baseline predates the strategy log — every line would read as "added".
            isempty(nl) || println("  · baseline has no EGM strategy log; F-2 fine-grained gate skipped")
        elseif ol != nl
            println("  ⛔ EGM STRATEGY LOG CHANGED — a symbolic solve was won or lost (F-2):")
            for line in setdiff(ol, nl); println("     − ", line); end
            for line in setdiff(nl, ol); println("     + ", line); end
        else
            println("  ✓ EGM per-equation analytic/Newton split unchanged (F-2 gate passed)")
        end
    end

    # Accept the pre-S4 key name so old baselines still diff.
    d_old = _fetch(old.jacobian, "production_order_dependence")
    isnan(d_old) && (d_old = _fetch(old.jacobian, "order_dependence_absmax"))
    d_new = _fetch(new.jacobian, "production_order_dependence")
    if isfinite(d_old) && isfinite(d_new)
        @printf("  FD Jacobian order-dependence: %.3g → %.3g  %s\n", d_old, d_new,
                d_new == 0 && d_old > 0 ? "✓ F-4 FIXED" : (d_new > 0 ? "← ⛔ F-4 present" : ""))
    end
    println("="^76, "\n")
    return nothing
end
