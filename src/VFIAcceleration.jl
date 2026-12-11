# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# VFIAcceleration.jl — safeguarded Anderson acceleration for the household VFI.
#
# WHY THIS EXISTS
# ───────────────
# The SS residual eval is 97.8–99.7% household VFI (measured per guess):
# a Picard fixed-point iteration V ← G(V) on marginal values with contraction
# modulus λ = 0.9773, i.e. ~100 sweeps per decade of accuracy. Threads shorten
# sweeps; only a better algorithm shortens their COUNT.
#
# Bare Anderson was tried (2026-07-09) and REVERTED: on the two-asset model it
# extrapolated out of the good basin into a GENUINE but wrong fixed point (the
# a′=b′=0 absorbing corner) with ‖G(V)−V‖∞ = 1.1e-13. This module implements
# the required globalization:
#
#   • delayed start   — accelerate only after Picard has settled into a basin
#                       (doubles as an online estimate of λ);
#   • trust region    — the LS correction is capped at κ·‖f‖∞ (κ ≈ 1/(1−λ)),
#                       so near a fixed point the allowed step shrinks with the
#                       residual and cannot leap basins. THIS is the load-
#                       bearing wrong-fixed-point protection;
#   • non-monotone acceptance — a candidate is accepted if its residual beats
#                       the WORST of the last `m` accepted residuals. (A
#                       monotone test rejected ⅓ of steps and collapsed the
#                       measured payoff from 2.88× to 1.33×.)
#   • Tikhonov-regularized least squares — ΔF goes ill-conditioned as its
#                       columns align near the fixed point; the measured tell
#                       was a LARGER depth performing WORSE.
#   • dual exit gate  — the production policy criterion AND the true residual
#                       ‖G(V)−V‖∞. A step-size stopping rule is unsound under
#                       ANY accelerator.
#   • guaranteed fallback — rejection storms / NaN ⇒ pure Picard from the best
#                       iterate seen. Worst case is plain Picard, never worse.
#
# The returned iterate is always a GENUINE output of `value_fn` (the last
# accepted evaluation), never an extrapolated point, so downstream consumers
# (Young's lottery, Σ-aggregation, value_cache) always see an internally
# consistent sweep.
#
# The accelerator treats G as a black box `gcall(value::NamedTuple) -> result_nt`
# where `result_nt` contains the env vars (marginal values) AND the endogenous
# policy matrices. It knows nothing about models, branches, or EGM.
#
# WIRING. `get_xVals(::SSAssembler)` and `_full_point_residuals` (SteadyState.jl)
# are the production callers. The off path there is the verbatim historical Picard
# loop — bit identity is structural. Not YAML-tunable beyond on/off (no
# user-loosenable inner-loop knobs).

using LinearAlgebra

# ─────────────────────────────────────────────────────────────────────────────
# Parameters and toggles
# ─────────────────────────────────────────────────────────────────────────────

"""
    VFIAccelParams(; kwargs...)

Tuning of the safeguarded Anderson accelerator. Defaults follow the measured
evidence. Not exposed via YAML — change via
[`set_vfi_accel_params!`](@ref) (diagnostics/benchmarks only).
"""
Base.@kwdef struct VFIAccelParams
    m                :: Int     = 16      # AA depth. Measured on one-asset: m=8
                                          # rejects into fallback (1.02×); m=16
                                          # gives 2.78× with 1 rejection — and
                                          # matches the 2026-07-09 depth-16 run.
    N0_min           :: Int     = 20      # earliest sweep to consider accelerating
    N0_max           :: Int     = 50      # unconditional acceleration start
    ρ_stab           :: Float64 = 0.02    # |ρ_k − ρ_{k−1}| threshold for "settled"
    ρ_runs           :: Int     = 3       # consecutive settled sweeps required
    κ_max            :: Float64 = 100.0   # trust-region cap on κ = 1/(1−λ̂)
    β                :: Float64 = 1.0     # mixing (halved transiently on rejection)
    τ_reg            :: Float64 = 1e-8    # relative Tikhonov regularization
    R_max            :: Int     = 3       # rejection streak → restart
    restarts_max     :: Int     = 3       # restarts → permanent Picard fallback
    n_picard_restart :: Int     = 5       # plain sweeps after a restart
    ε_fp_factor      :: Float64 = 1.0     # residual exit gate = factor · ε_vfi
end

const _VFI_ACCEL_PARAMS = Ref{VFIAccelParams}(VFIAccelParams())

"""
    set_vfi_accel_params!(; kwargs...)

Override accelerator tuning (see [`VFIAccelParams`](@ref)) for this session.
Call with no arguments to restore defaults.
"""
function set_vfi_accel_params!(; kwargs...)
    _VFI_ACCEL_PARAMS[] = VFIAccelParams(; kwargs...)
    return _VFI_ACCEL_PARAMS[]
end

# Session override: `nothing` ⇒ defer to the model's compspec. `true`/`false`
# force it either way.
const _VFI_ACCEL_OVERRIDE = Ref{Union{Nothing,Bool}}(nothing)

"""
    set_vfi_accel!(v::Union{Bool,Nothing})

Force the VFI accelerator on (`true`) / off (`false`) for this session, or
clear the override (`nothing`) to fall back to the model's setting.
Precedence: this setter > `HELIX_VFI_ACCEL` env var (read at load) > YAML.
"""
set_vfi_accel!(v::Union{Bool,Nothing}) = (_VFI_ACCEL_OVERRIDE[] = v)

# One Ref read + one compspec field read, evaluated ONCE per residual eval,
# before the loop — zero per-sweep cost. Precedence: session override
# (setter/env var) > the model's YAML `solution.vfi_acceleration`.
@inline function _vfi_accel_enabled(asm)
    o = _VFI_ACCEL_OVERRIDE[]
    return o === nothing ? asm.spec.compspec.vfi_accel : o
end

# Telemetry from the most recent accelerated VFI solve. Honors the rule
# "report ‖G(V)−V‖∞ at exit, always". Read it after any accel-on run.
const _VFI_ACCEL_STATS = Ref{Any}(nothing)

# ─────────────────────────────────────────────────────────────────────────────
# Small zero-allocation helpers
# ─────────────────────────────────────────────────────────────────────────────

"‖A − B‖∞ over two same-shaped arrays, no temporary."
function _maxabsdiff(A::AbstractArray, B::AbstractArray)
    d = 0.0
    @inbounds for i in eachindex(A, B)
        δ = abs(A[i] - B[i])
        # NaN-poisoning: max(NaN, x) is NaN in Julia only via isless-based max?
        # `max(0.0, NaN)` returns NaN, which is what we want (tol stays NaN).
        δ > d ? (d = δ) : (isnan(δ) && return NaN)
    end
    return d
end

"Max over endogenous-policy pairs — the production `tol_vfi`."
function _policy_tol(pol_new, pol_prev)
    t = 0.0
    for (pn, pp) in zip(pol_new, pol_prev)
        d = _maxabsdiff(pn, pp)
        isnan(d) && return NaN
        d > t && (t = d)
    end
    return t
end

"‖env(result_nt) − value‖∞ — the true fixed-point residual of one G call."
function _env_resid(result_nt, value::NamedTuple, env_keys)
    r = 0.0
    for k in env_keys
        d = _maxabsdiff(result_nt[k], value[k])
        isnan(d) && return NaN
        d > r && (r = d)
    end
    return r
end

"Flatten the env-var NamedTuple into `x` (canonical `env_keys` order)."
function _flatten_value!(x::Vector{Float64}, nt, env_keys)
    o = 0
    for k in env_keys
        m = nt[k]
        copyto!(x, o + 1, vec(m), 1, length(m))
        o += length(m)
    end
    @assert o == length(x)
    return x
end

"Write `x` back into the preallocated matrices of `mats` (same order)."
function _unflatten_value!(mats::NamedTuple, x::Vector{Float64}, env_keys)
    o = 0
    for k in env_keys
        m = mats[k]
        copyto!(vec(m), 1, x, o + 1, length(m))
        o += length(m)
    end
    @assert o == length(x)
    return mats
end

function _median_small(v::AbstractVector{Float64})
    isempty(v) && return NaN
    s = sort(v)
    n = length(s)
    return isodd(n) ? s[(n + 1) ÷ 2] : 0.5 * (s[n ÷ 2] + s[n ÷ 2 + 1])
end

# ─────────────────────────────────────────────────────────────────────────────
# Accelerator state — all buffers preallocated and concrete
# ─────────────────────────────────────────────────────────────────────────────

mutable struct AndersonVFIState
    # current accepted iterate
    x      :: Vector{Float64}   # input to the last accepted G call
    gx     :: Vector{Float64}   # its output, flattened env vars
    f      :: Vector{Float64}   # gx − x
    # candidate workspace
    x_cand :: Vector{Float64}
    f_cand :: Vector{Float64}
    corr   :: Vector{Float64}   # AA correction −(ΔX + βΔF)γ before trust region
    # history, columns 1..mk oldest→newest
    ΔX     :: Matrix{Float64}
    ΔF     :: Matrix{Float64}
    mk     :: Int
    # preallocated NamedTuple of matrices fed to G (shapes of the env vars)
    mats   :: NamedTuple
end

function AndersonVFIState(value0::NamedTuple, env_keys, m::Int)
    n    = sum(length(value0[k]) for k in env_keys)
    mats = NamedTuple{env_keys}(Tuple(similar(value0[k], Float64) for k in env_keys))
    return AndersonVFIState(zeros(n), zeros(n), zeros(n),
                            zeros(n), zeros(n), zeros(n),
                            zeros(n, m), zeros(n, m), 0, mats)
end

function _push_history!(st::AndersonVFIState, m::Int,
                        x_new::Vector{Float64}, f_new::Vector{Float64})
    if st.mk == m                       # shift left (drop oldest); n·m copy ≈ µs
        for j in 1:m-1
            copyto!(view(st.ΔX, :, j), view(st.ΔX, :, j + 1))
            copyto!(view(st.ΔF, :, j), view(st.ΔF, :, j + 1))
        end
        st.mk = m - 1
    end
    j = st.mk + 1
    @inbounds for i in eachindex(x_new)
        st.ΔX[i, j] = x_new[i] - st.x[i]
        st.ΔF[i, j] = f_new[i] - st.f[i]
    end
    st.mk = j
    return nothing
end

function _drop_oldest!(st::AndersonVFIState)
    st.mk == 0 && return nothing
    for j in 1:st.mk-1
        copyto!(view(st.ΔX, :, j), view(st.ΔX, :, j + 1))
        copyto!(view(st.ΔF, :, j), view(st.ΔF, :, j + 1))
    end
    st.mk -= 1
    return nothing
end

"""
Type-II Anderson candidate with Tikhonov-regularized normal equations and the
trust-region cap. Writes `st.x_cand`; returns the applied correction scale `s`
(`s < 1` ⇒ the trust region was active).

    x⁺ = x + β f − (ΔX + β ΔF) γ,   (ΔFᵀΔF + τI) γ = ΔFᵀ f,
    correction scaled so ‖(ΔX + βΔF)γ‖∞ ≤ κ ‖f‖∞.
"""
function _aa_candidate!(st::AndersonVFIState, β::Float64, κ::Float64,
                        params::VFIAccelParams)
    while true
        mk = st.mk
        if mk == 0                                   # no history: damped Picard
            @inbounds for i in eachindex(st.x)
                st.x_cand[i] = st.x[i] + β * st.f[i]
            end
            return 1.0
        end
        M   = Matrix{Float64}(undef, mk, mk)
        rhs = Vector{Float64}(undef, mk)
        for i in 1:mk
            ci = view(st.ΔF, :, i)
            rhs[i] = dot(ci, st.f)
            for j in i:mk
                M[i, j] = M[j, i] = dot(ci, view(st.ΔF, :, j))
            end
        end
        τ = params.τ_reg * (tr(M) / mk + eps())
        for i in 1:mk
            M[i, i] += τ
        end
        γ = try
            cholesky!(Symmetric(M)) \ rhs
        catch err
            err isa LinearAlgebra.PosDefException || rethrow()
            _drop_oldest!(st)                        # degenerate even with τ
            continue
        end
        fill!(st.corr, 0.0)
        for j in 1:mk
            γj  = γ[j]
            cx  = view(st.ΔX, :, j)
            cf  = view(st.ΔF, :, j)
            @inbounds for i in eachindex(st.corr)
                st.corr[i] -= γj * (cx[i] + β * cf[i])
            end
        end
        cn   = maximum(abs, st.corr)
        fmax = maximum(abs, st.f)
        s    = (isfinite(cn) && cn > κ * fmax) ? κ * fmax / cn : 1.0
        @inbounds for i in eachindex(st.x)
            st.x_cand[i] = st.x[i] + β * st.f[i] + s * st.corr[i]
        end
        return s
    end
end

# ─────────────────────────────────────────────────────────────────────────────
# The driver
# ─────────────────────────────────────────────────────────────────────────────

"""
    _vfi_accelerated!(gcall, value0, env_keys, endog_dim_keys, ε_vfi, vfi_cap;
                      params = _VFI_ACCEL_PARAMS[], snapshot_state, restore_state!,
                      stall_window = 0, stall_out = nothing)
        -> (result_nt, n_iters, tol_vfi)

Drop-in replacement for the Picard loop in `get_xVals(::SSAssembler)`:
`gcall(value::NamedTuple) -> result_nt` is one household sweep (`value_fn`).
`snapshot_state()` and `restore_state!(snap)` save and restore G's hidden state
(the EGM stage caches) around each accelerated candidate, so a rejected candidate
leaves no trace; the defaults do nothing.

Semantics preserved from the production loop: `n_iters` counts G calls after
the initial one (so the `vfi_cap` budget is identical); `tol_vfi` is the max
abs change of the endogenous policies between consecutive ACCEPTED G outputs;
the returned `result_nt` is always the last accepted genuine G output.

Exit requires the DUAL gate — `tol_vfi < ε_vfi` (production criterion, never
loosened) AND `‖G(V)−V‖∞ < ε_fp_factor·ε_vfi` — except during the pure-Picard
warm-up, where the production criterion alone is sound and keeps the warm
1-sweep path byte-equivalent. One escape hatch (the mirror livelock guard):
when the residual gate is met but the policy step is limit-cycling at machine
granularity (amplitude quantized in ulps of the policy magnitude, which can
exceed an absolute ε_vfi — measured on the two-asset model, 2026-07-13),
the solve exits as converged after `2m` accepted sweeps without residual
improvement, reporting `tol_vfi = resid_inf` so the cache writes. If the cap
is hit without any gate, `tol_vfi` is returned as `Inf` so the caller's
cache-write test fails — a wrong fixed point can never poison the warm-start
cache.

`stall_window > 0` adds one more exit, for a caller that has something better to
do with a solve that has stopped converging (the steady state's cold retry): after
`stall_window` accepted sweeps in which the best residual has not improved by 10%,
while it is still above `100·ε_vfi` (the livelock guards own the region below),
the solve stops as NOT converged (`tol_vfi = Inf`, `stats.stalled_far = true`).
A limit cycle never improves on its best residual; a genuine contraction, even at
λ = 0.999, gains 10% in about 100 sweeps. `0` (the default): no such exit.
`stall_out` (a `Ref{Tuple{Bool,Float64}}`, optional) receives `(stalled, best
residual)` — the caller's own copy, unlike the process-wide telemetry below.

Telemetry (always written): `_VFI_ACCEL_STATS[]`.
"""
function _vfi_accelerated!(gcall::FG, value0::NamedTuple, env_keys, endog_dim_keys,
                           ε_vfi::Float64, vfi_cap::Int;
                           params::VFIAccelParams = _VFI_ACCEL_PARAMS[],
                           snapshot_state::SS = () -> nothing,
                           restore_state!::RS = s -> nothing,
                           stall_window::Int = 0,
                           stall_out::Union{Nothing, Ref{Tuple{Bool,Float64}}} = nothing
                           ) where {FG, SS, RS}
    # ── WARMUP: production Picard semantics + ρ tracking; no accel state ─────
    value       = value0
    result_nt   = gcall(value)
    policy_prev = map(k -> result_nt[k], endog_dim_keys)
    tol_vfi     = Inf
    n_iters     = 0
    resid_inf   = NaN
    resid_prev  = NaN
    ρ_prev      = NaN
    stable_runs = 0
    ρ_buf       = Float64[]
    entered     = false

    while n_iters < vfi_cap
        n_iters  += 1
        value     = NamedTuple{env_keys}(Tuple(result_nt[k] for k in env_keys))
        result_nt = gcall(value)
        policy_new  = map(k -> result_nt[k], endog_dim_keys)
        tol_vfi     = _policy_tol(policy_new, policy_prev)
        policy_prev = policy_new
        resid_inf   = _env_resid(result_nt, value, env_keys)
        tol_vfi < ε_vfi && break                     # Picard: step-size test is sound
        if resid_inf < params.ε_fp_factor * ε_vfi
            # Residual-certified warm exit (companion to the mirror livelock
            # guard below): ‖G(V)−V‖∞ below the gate certifies the fixed point
            # even when the policy step is ulp-cycling above ε_vfi. Without
            # this, a warm re-eval from a mirror-exit-written cache pays the
            # full warmup + accel + plateau ride (~100–130 sweeps) instead of
            # exiting on sweep 1 the way a policy-gate-written cache does.
            # Report the certifying gate so the caller's cache-write passes.
            tol_vfi = resid_inf
            break
        end

        ρ = resid_inf / resid_prev
        if isfinite(ρ) && isfinite(ρ_prev) && abs(ρ - ρ_prev) < params.ρ_stab && ρ < 1
            stable_runs += 1
        else
            stable_runs = 0
        end
        isfinite(ρ) && (push!(ρ_buf, ρ); length(ρ_buf) > 5 && popfirst!(ρ_buf))
        ρ_prev     = ρ
        resid_prev = resid_inf

        if n_iters >= params.N0_min &&
           (stable_runs >= params.ρ_runs || n_iters >= params.N0_max)
            entered = true
            break
        end
    end

    if !entered
        _VFI_ACCEL_STATS[] = (; resid_inf, n_calls = n_iters, n_accept = 0,
                                n_reject = 0, n_restarts = 0, fell_back = false,
                                resid_stalled = false, stalled_far = false, λ̂ = NaN,
                                entered_accel = false, converged = tol_vfi < ε_vfi)
        return result_nt, n_iters, tol_vfi
    end

    # ── ACCEL setup ──────────────────────────────────────────────────────────
    λ̂ = _median_small(ρ_buf)
    κ = (isfinite(λ̂) && λ̂ < 1.0) ? clamp(1 / (1 - λ̂), 1.0, params.κ_max) : params.κ_max
    st = AndersonVFIState(value, env_keys, params.m)
    _flatten_value!(st.x, value, env_keys)
    _flatten_value!(st.gx, result_nt, env_keys)
    @inbounds for i in eachindex(st.f)
        st.f[i] = st.gx[i] - st.x[i]
    end

    window        = Float64[resid_inf]               # last ≤ m ACCEPTED residuals
    best_resid    = resid_inf
    best_result   = result_nt
    since_improve = 0
    β_eff         = params.β
    picard_left   = 0
    n_accept = 0; n_reject = 0; n_restarts = 0; streak = 0; n_tr_active = 0
    use_aa   = true
    fell_back = false; stalled = false; converged = false
    prog_best = resid_inf; since_progress = 0; stalled_far = false   # stall_window exit

    while n_iters < vfi_cap
        do_aa = use_aa && picard_left == 0 && st.mk >= 1
        if do_aa
            s = _aa_candidate!(st, β_eff, κ, params)
            s < 1.0 && (n_tr_active += 1)
        else
            copyto!(st.x_cand, st.gx)                # plain Picard step
        end
        _unflatten_value!(st.mats, st.x_cand, env_keys)

        # ★ G is NOT pure: value_fn warm-starts its per-cell inner Newtons from
        # per-branch EGM stage caches, and EVALUATING a bad candidate mutates
        # them O(1) — measured on two-asset (2026-07-11): with no rollback, one
        # rejected candidate dragged the caches into the a′=b′=0 corner's
        # basin and the SUBSEQUENT honest Picard steps converged to the wrong
        # fixed point with n_accept = 0. Rejection must roll the hidden state
        # back, so a rejected candidate leaves no trace of any kind.
        cand_snap = do_aa ? snapshot_state() : nothing

        threw = false
        local result_new
        try
            result_new = gcall(st.mats)
        catch err
            # A CANDIDATE that throws is simply infeasible — an extrapolated
            # iterate can leave the domain where G is evaluable at all (e.g.
            # negative marginal utility ⇒ c^(−σ) DomainError on two-asset).
            # Production-trajectory (Picard) evals still propagate everything.
            (do_aa && (err isa NaNInValueFunction || err isa DomainError)) || rethrow()
            threw = true                             # candidate stepped somewhere bad
        end
        n_iters += 1

        r_new = NaN
        if !threw
            _flatten_value!(st.f_cand, result_new, env_keys)   # f_cand ← G(x_cand)…
            @inbounds for i in eachindex(st.f_cand)            # …then − x_cand
                st.f_cand[i] -= st.x_cand[i]
            end
            r_new = maximum(abs, st.f_cand)
        end

        if do_aa && !(isfinite(r_new) && r_new <= maximum(window))
            # ── REJECT: discard candidate; the eval is the (measured) price ──
            restore_state!(cand_snap)                # rollback G's hidden state
            n_reject += 1
            streak   += 1
            β_eff    /= 2
            _drop_oldest!(st)
            if streak >= params.R_max
                n_restarts += 1
                streak      = 0
                st.mk       = 0
                β_eff       = params.β
                picard_left = params.n_picard_restart
                if n_restarts >= params.restarts_max
                    # ── FALLBACK: pure Picard from the best iterate seen ─────
                    fell_back = true
                    use_aa    = false
                    result_nt = best_result
                    _flatten_value!(st.gx, result_nt, env_keys)
                    policy_prev = map(k -> result_nt[k], endog_dim_keys)
                end
            end
            continue
        end

        # ── ACCEPT (AA candidate that passed, or any Picard step) ────────────
        if isfinite(r_new) && use_aa      # history is dead weight after fallback
            _push_history!(st, params.m, st.x_cand, st.f_cand)
        end
        copyto!(st.x, st.x_cand)
        copyto!(st.f, st.f_cand)
        _flatten_value!(st.gx, result_new, env_keys)
        result_nt   = result_new
        policy_new  = map(k -> result_nt[k], endog_dim_keys)
        tol_vfi     = _policy_tol(policy_new, policy_prev)
        policy_prev = policy_new
        resid_inf   = r_new
        if do_aa
            n_accept += 1
            streak    = 0
            β_eff     = params.β
        end
        picard_left > 0 && (picard_left -= 1)
        push!(window, r_new)
        length(window) > params.m && popfirst!(window)
        if isfinite(r_new) && r_new < best_resid
            best_resid    = r_new
            best_result   = result_nt
            since_improve = 0
        else
            since_improve += 1
        end

        if tol_vfi < ε_vfi
            if resid_inf < params.ε_fp_factor * ε_vfi
                converged = true
                break
            elseif since_improve >= 2 * params.m && resid_inf < 100 * ε_vfi
                # Livelock guard against the EGM inner-Newton noise floor
                # (~1e-11): policies converged, residual plateaued just above
                # the gate. Exit honestly and flag it.
                stalled = true
                break
            end
        elseif resid_inf < params.ε_fp_factor * ε_vfi && since_improve >= 2 * params.m
            # Mirror livelock guard: the residual gate ‖G(V)−V‖∞ — the SOUND
            # fixed-point criterion — is met, but the policy gate is
            # unreachable because the terminal limit cycle is quantized in
            # ulps of the policy magnitude and its amplitude exceeds ε_vfi.
            # Measured (two-asset, 2026-07-13): top-of-grid cells cycle by
            # 2–3·eps(a_max=4000); a 3-ulp cycle pins tol_vfi at 1.364e-12 >
            # ε_vfi = 1e-12 FOREVER while the residual sits converged at
            # 4.3e-13 — without this exit the loop burns the full vfi_cap
            # (9,540 bit-identical sweeps = 175 s) and, worse, whether a given
            # eval traps is a path-dependent 2-vs-3-ulp coin flip. Report the
            # residual as tol_vfi so the caller's cache-write test passes:
            # the value function IS converged; only the policy step is stuck
            # at machine granularity.
            converged = true
            tol_vfi   = resid_inf
            break
        end

        # Stopped converging, far from the gate (see `stall_window` above). Measured
        # (two-asset calibration, 2026-09-28): a warm start from the previous
        # evaluation's stage caches locks the iteration into an exact period-3
        # cycle at ‖G(V)−V‖∞ ≈ 1e-3 that ran all 10,000 sweeps; the same point
        # converges from a cold start in ~340.
        if stall_window > 0
            if isfinite(r_new) && r_new < 0.9 * prog_best
                prog_best, since_progress = r_new, 0
            else
                since_progress += 1
            end
            if since_progress >= stall_window && prog_best > 100 * ε_vfi
                stalled_far = true
                break
            end
        end
    end

    if (!converged && !stalled && n_iters >= vfi_cap) || stalled_far
        tol_vfi = Inf     # no gate met: block the cache write
    end
    stall_out === nothing || (stall_out[] = (stalled_far, prog_best))

    _VFI_ACCEL_STATS[] = (; resid_inf, n_calls = n_iters, n_accept, n_reject,
                            n_restarts, n_tr_active, fell_back,
                            resid_stalled = stalled, stalled_far, λ̂,
                            entered_accel = true, converged)
    return result_nt, n_iters, tol_vfi
end
