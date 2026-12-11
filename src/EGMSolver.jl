# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ─────────────────────────────────────────────────────────────────────────────
# EGMSolver.jl — model-agnostic EGM Newton loop + interpolation
#
# Implements the generic computational machinery for the Endogenous Grid Method
# (EGM) backward iteration step. Contains no model-specific code; all algebraic
# knowledge comes from compiled functions produced by ModelCompilation.jl.
#
# Public functions:
#   vectorized_newton!   — Newton solver on Vector{Matrix} unknowns.
#                          Uses Cramer's rule for k≤3 (all .*/.+/.^ so
#                          ForwardDiff Duals propagate); stops for k>3.
#   _egm_interpolate!    — Column-by-column linear interpolation of ALL policy
#                          outputs (including the savings choice) from the EGM
#                          grid back to the original asset grid.
#
# The MTK compiler in `HeterogeneousBlockCompiler.jl` builds the EGM
# backward-iteration closure that drives this machinery; it dispatches into
# `_sequential_egm_solve!`, `_block_egm_solve!`, `_anderson_egm_solve!`, and
# `_egm_interpolate!` per branch.
# ─────────────────────────────────────────────────────────────────────────────

using Interpolations

# ─────────────────────────────────────────────────────────────────────────────
# 1. Newton solver — vectorized over the (n_a × n_e) grid
# ─────────────────────────────────────────────────────────────────────────────

"""
    _cramer_step_2x2!(Δx, J, R)

Solve J * Δx = -R for a 2×2 system via Cramer's rule.
J and R are `Matrix{Matrix}` / `Vector{Matrix}` where each element is an
n_a × n_e matrix; all arithmetic is elementwise so ForwardDiff Duals propagate.
"""
function _cramer_step_2x2!(Δx, J, R)
    det = J[1,1] .* J[2,2] .- J[1,2] .* J[2,1]
    # b = -R; Δx[1] = (b1*J22 - J12*b2)/det = (-R1*J22 + J12*R2)/det
    Δx[1] = (.-R[1] .* J[2,2] .+ J[1,2] .* R[2]) ./ det
    # Δx[2] = (J11*b2 - b1*J21)/det = (-J11*R2 + R1*J21)/det
    Δx[2] = (.-J[1,1] .* R[2] .+ R[1] .* J[2,1]) ./ det
end


"""
    _cramer_step_3x3!(Δx, J, R)

Solve J * Δx = -R for a 3×3 system via Cramer's rule.
All operations are elementwise (.*/.+/etc.) for ForwardDiff compatibility.
"""
function _cramer_step_3x3!(Δx, J, R)
    # Pre-compute 2×2 minors of J
    m11 = J[2,2] .* J[3,3] .- J[2,3] .* J[3,2]
    m12 = J[2,1] .* J[3,3] .- J[2,3] .* J[3,1]
    m13 = J[2,1] .* J[3,2] .- J[2,2] .* J[3,1]
    det = J[1,1] .* m11 .- J[1,2] .* m12 .+ J[1,3] .* m13

    # b = -R
    b1 = .-R[1]; b2 = .-R[2]; b3 = .-R[3]

    # Numerator for Δx[1]: replace col 1 of J with b
    n1 = b1 .* m11 .-
         J[1,2] .* (b2 .* J[3,3] .- J[2,3] .* b3) .+
         J[1,3] .* (b2 .* J[3,2] .- J[2,2] .* b3)

    # Numerator for Δx[2]: replace col 2 of J with b
    n2 = J[1,1] .* (b2 .* J[3,3] .- J[2,3] .* b3) .-
         b1 .* m12 .+
         J[1,3] .* (J[2,1] .* b3 .- b2 .* J[3,1])

    # Numerator for Δx[3]: replace col 3 of J with b
    n3 = J[1,1] .* (J[2,2] .* b3 .- b2 .* J[3,2]) .-
         J[1,2] .* (J[2,1] .* b3 .- b2 .* J[3,1]) .+
         b1 .* m13

    Δx[1] = n1 ./ det
    Δx[2] = n2 ./ det
    Δx[3] = n3 ./ det
end


"""
    vectorized_newton!(x_mats, resid_fn, jac_fn, θ; ftol, max_iter,
                       max_backtracks, bounds_per_var)

Newton solver for a system of k equations in k matrix unknowns (n_a × n_e).
k must be at most 3; a larger k stops with `HX_BUILD_EGM_CRAMER`.

- `x_mats`: `Vector{Matrix}` of length k; modified in place.
- `resid_fn(x, θ) -> Vector{Matrix}`: residual function.
- `jac_fn(x, θ)  -> Matrix{Matrix}`: Jacobian function (k×k of n_a×n_e blocks).
- `θ`: NamedTuple of known parameters and aggregate variables.
- `max_backtracks`: most step halvings in the Float64 Armijo line search (default 25).
- `bounds_per_var`: `nothing` (default) or one `(lb, ub)` per unknown; Float64
  trial iterates are clamped element-wise to it.

Returns `(iters, last_max_r, status)` where `last_max_r` is the max absolute
residual on the final iteration and `status ∈ {:converged, :diverged, :max_iter}`.
Convergence criterion: max absolute residual < `ftol` across all equations and
all grid points. ForwardDiff-compatible: no typed history array.
"""
function vectorized_newton!(x_mats::Vector{<:AbstractMatrix},
                             resid_fn, jac_fn, θ;
                             ftol::Float64       = 1e-10,
                             max_iter::Int       = 30,
                             max_backtracks::Int = 25,
                             bounds_per_var::Union{Nothing, Vector{<:NTuple{2}}} = nothing)
    k     = length(x_mats)
    Δx    = [similar(x_mats[i]) for i in 1:k]
    max_r = typemax(Float64)
    # For non-Float64 element types (e.g. ForwardDiff Duals), skip the convergence
    # check on iter 1. When warm-started from the Float64 SS cache (zero-partial Duals),
    # the primal residual is ≈ 0 immediately — but we must run ≥1 Newton step so the
    # implicit-function-theorem partials propagate correctly.
    TF_x  = eltype(first(x_mats))

    @assert (bounds_per_var === nothing || length(bounds_per_var) == k) "vectorized_newton!: bounds_per_var must have one (lb, ub) per unknown"
    # Element-wise box clamp for unknown `i` (identity when no bounds were given).
    _clampx(m, i) = bounds_per_var === nothing ? m : clamp.(m, bounds_per_var[i]...)

    # Stop if we would use the LU fallback — it is not ForwardDiff-compatible,
    # so the Jacobian-by-Interpolation (JBI) step in getSteadyStateJacobian would
    # silently produce wrong results for any variable solved through this path.
    if k > 3
        # This used to warn and continue on the LU fallback; Jacobian-consuming
        # results downstream would be silently incorrect, so the solve stops
        # instead.
        helix_error(:HX_BUILD_EGM_CRAMER; k)
    end

    for iter in 1:max_iter
        R     = resid_fn(x_mats, θ)

        # Warn once on the first iteration if the residual vector is longer than
        # the number of unknowns.  This means the compiled resid_fn has more
        # equations than x_mats has unknowns.  Cramer's rule
        # only uses the first k rows of R and J, so the extra equations are silently
        # ignored — which can produce incorrect or NaN results (e.g. det = 0 when
        # the dropped row is the only one that depends on a particular unknown).
        if iter == 1 && length(R) > k
            helix_warn(:HX_SS_EGM_OVERDET; m = length(R), k)
        end

        max_r = maximum(maximum(abs, r) for r in R)

        (TF_x === Float64 || iter > 1) && max_r < ftol && return (iter, max_r, :converged)
        # TEMP DIAGNOSTIC — per-iteration trace once things head bad.
        # String-interpolated so the small vectors aren't display-truncated.
        if TF_x === Float64 && (isnan(max_r) || isinf(max_r) || max_r > 1.0)
            _xext = [(isempty(filter(isfinite, vec(x))) ? "(none)" : extrema(filter(isfinite, vec(x)))) for x in x_mats]
            _xnf  = [count(!isfinite, x) for x in x_mats]
            _dext = iter > 1 ? [(isempty(filter(isfinite, vec(d))) ? "(none)" : extrema(filter(isfinite, vec(d)))) for d in Δx] : "(iter 1)"
            helix_warn(:HX_SS_EGM_ITER_DIAG; maxlog = 24, iter, k, max_r,
                       x_extrema = _xext, n_nonfinite = _xnf, dx_extrema = _dext)
        end
        if isnan(max_r) || isinf(max_r)
            return (iter, max_r, :diverged)
        end

        J = jac_fn(x_mats, θ)

        if k == 1
            Δx[1] = .-R[1] ./ J[1,1]
        elseif k == 2
            _cramer_step_2x2!(Δx, J, R)
        else                      # k == 3: a larger k stopped above
            _cramer_step_3x3!(Δx, J, R)
        end

        # Degenerate-Jacobian guard (see _sequential_egm_solve!): a `0/0` (residual
        # zero AND Jacobian/det zero — a kink in the χ-adjustment-cost FOC) yields
        # `NaN` steps; that cell is already at a solution, so leave it put.
        for i in 1:k
            @. Δx[i] = ifelse(isnan(Δx[i]), zero(Δx[i]), Δx[i])
        end

        # Classical Armijo (Float64 only). Largest α ∈ {1, ½, ¼, …} whose box-
        # clamped iterate is finite AND strictly decreases the max residual; if
        # no α improves over `max_r`, we are at a local min along this Newton
        # direction — stop iterating and return the current (finite) state with
        # status `:max_iter`. **Never** accept a residual-increasing step:
        # doing so lets the iterate drift to a worse position from which the
        # next Newton step is also bad, compounding to ±Inf within a few iters
        # (the "bad-aggs cold-start" failure mode). The outer VFI / LM / Stage-4
        # KKT selection sorts out non-converged stage-1 outputs, and `:max_iter`
        # (vs `:diverged`) makes `_run_branch_runtime!` proceed without throwing.
        # try/catch on resid_fn: a bad trial (e.g. negative `c`/`n` to a
        # non-integer power) can DomainError; treat that as a bad α.
        # AD mode (ForwardDiff Duals): one full Newton step is exactly the IFT
        # result, so no line search and no box-clamp (a `clamp` on a Dual is
        # one-sided at a boundary cell — corrupts the partial; the Float64 SS
        # solve uses finite differences, and the AD path is only hit at the
        # converged fixed point where every iterate is interior).
        if TF_x !== Float64
            for i in 1:k
                x_mats[i] = x_mats[i] .+ Δx[i]
            end
        else
            α        = 1.0
            accepted = false
            for _ in 1:max_backtracks
                trial = [_clampx(x_mats[i] .+ α .* Δx[i], i) for i in 1:k]
                if all(t -> all(isfinite, t), trial)
                    r_trial = try
                        maximum(maximum(abs, r) for r in resid_fn(trial, θ))
                    catch
                        Inf
                    end
                    if isfinite(r_trial) && r_trial < max_r       # strict decrease
                        for i in 1:k
                            x_mats[i] = trial[i]
                        end
                        accepted = true
                        break
                    end
                end
                α /= 2
            end
            if !accepted
                return (iter, max_r, :max_iter)        # no improving step — exit finite
            end
        end
    end
    return (max_iter, max_r, :max_iter)
end


"""
    _anderson_egm_solve!(x_mats, resid_fn, θ; m, ftol, max_iter)
        → (iters, max_r, status)

Anderson Acceleration (type-II) fixed-point solver for the EGM system.
Default solver for `:joint` (no-bounds) EGM systems: replaces Newton+Jacobian
with a Jacobian-free acceleration scheme.

Algorithm:
  G(x) = x − F(x)   (plain fixed-point step; F = EGM residual)
  History of up to m consecutive differences (ΔF, Δx) is maintained.
  At each step the mixing coefficients c are found by solving the (m×m)
  normal equations  (ΔFᵀΔF)c = −ΔFᵀF,  then
     x_{k+1} = G(x_k) + (Δx − ΔF)·c

All grid operations are element-wise matrix arithmetic on Vector{Matrix} —
no LAPACK on the n_a×n_e grids.  The only `\\` call is on the m×m (≤5×5)
normal-equations system (float arithmetic, no loops over grid points).
"""
function _anderson_egm_solve!(x_mats::Vector{<:AbstractMatrix},
                               resid_fn, θ;
                               m        :: Int     = 5,
                               ftol     :: Float64 = 1e-10,
                               max_iter :: Int     = 50)
    k = length(x_mats)

    # Dot product of two Vector{Matrix}: sum over all matrices and all elements
    _vmdot(v1, v2) = mapreduce((a, b) -> sum(a .* b), +, v1, v2)

    # History stored oldest-to-newest; trimmed to ≤ m entries
    ΔF_hist = Vector{Vector}()
    Δx_hist = Vector{Vector}()
    sizehint!(ΔF_hist, m + 1)
    sizehint!(Δx_hist, m + 1)

    F_prev = nothing
    x_prev = nothing
    max_r  = typemax(Float64)
    TF_x   = eltype(first(x_mats))

    for iter in 1:max_iter
        F_k   = resid_fn(x_mats, θ)
        max_r = maximum(maximum(abs, f) for f in F_k)

        (TF_x === Float64 || iter > 1) && max_r < ftol && return (iter, max_r, :converged)
        (isnan(max_r) || isinf(max_r)) && return (iter, max_r, :diverged)

        # G(x_k) = x_k − F_k
        G_k = [x_mats[i] .- F_k[i] for i in 1:k]

        # Append newest differences to history (requires previous state)
        if !isnothing(F_prev)
            push!(ΔF_hist, [F_k[i] .- F_prev[i]    for i in 1:k])
            push!(Δx_hist, [x_mats[i] .- x_prev[i] for i in 1:k])
            if length(ΔF_hist) > m
                popfirst!(ΔF_hist)
                popfirst!(Δx_hist)
            end
        end

        # Anderson mixing
        m_k = length(ΔF_hist)
        x_new = if m_k == 0
            G_k    # first step: plain fixed-point iterate
        else
            # Normal equations: (ΔFᵀ ΔF) c = −ΔFᵀ F_k  (m×m, m ≤ 5)
            M   = [_vmdot(ΔF_hist[i], ΔF_hist[j]) for i in 1:m_k, j in 1:m_k]
            rhs = [-_vmdot(ΔF_hist[i], F_k)        for i in 1:m_k]
            c   = M \ rhs

            # x_{k+1} = G_k + (Δx − ΔF) · c
            x_aa = [copy(G_k[var]) for var in 1:k]
            for i in 1:m_k, var in 1:k
                x_aa[var] = x_aa[var] .+ c[i] .* (Δx_hist[i][var] .- ΔF_hist[i][var])
            end
            x_aa
        end

        # Save state before update (used for next iteration's differences)
        F_prev = F_k
        x_prev = [copy(x_mats[i]) for i in 1:k]

        # Write x_new into x_mats
        for i in 1:k
            x_mats[i] = x_new[i]
        end
    end

    return (max_iter, max_r, :max_iter)
end


# ─────────────────────────────────────────────────────────────────────────────
# 2. EGM interpolation — column-by-column back to original asset grid
# ─────────────────────────────────────────────────────────────────────────────

"""
    _egm_interpolate!(out_mats, in_mats, a_endog, a_grid; skip_indices = Set{Int}())

Interpolate all EGM policy outputs from the endogenous grid back to the
original (original) asset grid, column by column (one per exogenous state).

- `out_mats`: pre-allocated `Vector{Matrix}` of length k; filled with interpolated values.
- `in_mats`:  `Vector{Matrix}` of length k; values at the EGM grid points.
  - `in_mats[1..n_shared]`: solved Newton unknowns (c, λ, …).
  - `in_mats[k]`: endog_policy_var values on EGM grid (= `a_grid`), yielding `a_prime_unc`.
- `a_endog`:  n_a × n_e matrix of endogenous asset positions (the EGM x-axis).
- `a_grid`:   length-n_a Vector of original asset grid points (the query points).
- `skip_indices`: indices `k` of `in_mats` that are not interpolated; their
  `out_mats[k]` is left as it was.

Uses linear interpolation with flat extrapolation (`Flat()`).
Requires `a_endog[:, j]` to be sorted for each column j; the caller is
responsible for checking and throwing `NaNInValueFunction` if not.
"""
function _egm_interpolate!(out_mats::Vector{<:AbstractMatrix},
                             in_mats::Vector{<:AbstractMatrix},
                             a_endog::AbstractMatrix,
                             a_grid::AbstractVector;
                             skip_indices::Set{Int} = Set{Int}())
    n_e = size(a_endog, 2)
    for k in eachindex(in_mats)
        k in skip_indices && continue
        for j in 1:n_e
            col_endog = a_endog[:, j]            # slicing copies — safe to mutate
            col_in    = in_mats[k][:, j]
            # The free-ESV endogenous gridpoint can have runs of identical knots
            # (cells clamped to the economic floor `grid_min`, or piled up at the
            # divergence cap `grid_max + 1000·span`). `Gridded(Linear())` handles
            # that fine — it just emits a "Duplicated knots were deduplicated"
            # warning *per call*, which floods the log when many cells clamp on a
            # cold start. Nudge the knots strictly increasing ourselves (the same
            # thing Interpolations does internally); the perturbation is ~eps and
            # far below any `a_grid` query spacing. Such cells are in a fictitious
            # branch anyway — Stage 4's KKT selection discards them.
            Interpolations.deduplicate_knots!(col_endog; move_knots = true)
            itp = extrapolate(
                interpolate((col_endog,), col_in, Gridded(Linear())),
                Flat())
            out_mats[k][:, j] .= itp.(a_grid)
        end
    end
end


# ─────────────────────────────────────────────────────────────────────────────
# 3a. Sequential and block EGM solvers
# ─────────────────────────────────────────────────────────────────────────────

# ── Frozen-primal AD helpers ─────────────────────────────────────────────────
# `_strip_dual` recursively strips ForwardDiff Duals (arbitrary nesting) from
# scalars, arrays, NamedTuples/Tuples, and RuntimeScope — producing the Float64
# shadow of a Dual-typed (x_mats, θ). `_force_primal` rebuilds a Dual whose
# primal is EXACTLY (bitwise) the Float64 root while keeping the partials of
# the one-step Newton update — `root + (xn - value(xn))` would be off by an
# ulp, and downstream `issorted`/KKT decisions must see the identical bits a
# pure Float64 call produces.
_strip_dual(x) = x
_strip_dual(x::ForwardDiff.Dual) = _strip_dual(ForwardDiff.value(x))
_strip_dual(A::AbstractArray{<:ForwardDiff.Dual}) = map(_strip_dual, A)
_strip_dual(nt::NamedTuple) = map(_strip_dual, nt)
_strip_dual(t::Tuple) = map(_strip_dual, t)
_strip_dual(s::RuntimeScope) = RuntimeScope(_strip_dual(s.params), s.heterogeneity, s.ufns)

_force_primal(root::Real, xn::Real) = root
_force_primal(root::Real, xn::ForwardDiff.Dual{T}) where {T} =
    ForwardDiff.Dual{T}(_force_primal(root, ForwardDiff.value(xn)),
                        ForwardDiff.partials(xn))

# Partials sanity for the one-step IFT: non-finite partials (kink cells with
# J = 0, upstream NaN) and astronomically amplified ones (|R| passed the
# residual gate but |J| ≈ 0, so ∂R/J is 1/J-amplified noise — measured
# compounding to ‖JBI col‖ ~ 1e24 over 299 backward steps) are both replaced
# by zero sensitivity. The 1e12 cap is far above any real policy derivative
# (two-asset maxima are O(10³)) while catching the 1/J spikes.
_partials_ok(x::Real) = true
_partials_ok(d::ForwardDiff.Dual) =
    all(p -> isfinite(p) && abs(p) < 1e12, ForwardDiff.partials(d))

# Stage warm-start cache writes: Float64 passes store the solved vector as-is
# (existing behavior, including the aliasing); Dual passes store the stripped
# primal — which the frozen-primal contract makes bitwise-identical to what a
# Float64 call would have cached. Cache EVOLUTION (and therefore every later
# warm seed along a backward pass) is then type-independent: a Dual sweep and
# a Float64 sweep leave the caches in the same state, instead of the old
# Float64-only gate silently freezing the cache during AD passes (which handed
# each later backward step a STALE seed and made the AD primal trajectory
# drift from the Float64 one). Only Float64 data is ever stored — the original
# Dual-safety concern (type poisoning) does not apply to stripped primals.
_cache_primal(x_mats::Vector{<:AbstractMatrix{Float64}}) = x_mats
_cache_primal(x_mats::Vector{<:AbstractMatrix}) =
    AbstractMatrix{Float64}[map(_strip_dual, m) for m in x_mats]

"""
    _store_stage3_cache!(cache, x_stage3)

Keep the Stage 3 solution as the next call's starting point, but only when every
entry is finite. The Stage 3 solve's status is not checked by its callers, so
until 2026-11-29 a solution with a NaN or an Inf was stored like any other and
became the starting point of every later evaluation until the next reset.
A solution that is not finite leaves the cache as it was.
"""
function _store_stage3_cache!(cache::Base.RefValue, x_stage3)
    c = _cache_primal(x_stage3)
    all(m -> all(isfinite, m), c) && (cache[] = c)
    return nothing
end


"""
    _sequential_egm_solve!(x_mats, block_order, scalar_fns, θ; ftol, max_iter,
                           max_backtracks)
        → (iters_used, max_r, status)

Sequential (triangular) EGM solve. For each `(eq_idx, unk_idx)` in
`block_order`, runs a 1D element-wise Newton loop on `x_mats[unk_idx]` using
the pre-compiled scalar residual/Jacobian from `scalar_fns[step]`. Earlier-
solved entries of `x_mats` are immediately visible to later steps, exploiting
the lower-triangular structure without any coupling overhead.

## AD mode — frozen-primal IFT (2026-07-14)

When `eltype(x_mats)` is a ForwardDiff Dual, the primal trajectory is computed
EXCLUSIVELY by the plain Float64 path on a shadow copy — identical Armijo,
identical bad-column handling, identical decisions — and each Newton unknown
then receives its partials from a SINGLE Dual Newton step evaluated at the
Float64 root (= the implicit-function-theorem derivative), with the output
primal forced bitwise to that root. This guarantees `value.(x_mats)` ≡ the
Float64 trajectory, so every downstream primal-driven decision (column
validity scan, KKT selection, min-violation fallback) matches a Float64 call
exactly, and results cannot depend on hidden warm-cache history.

The previous design iterated the full Newton on Duals (Armijo bypassed — an
α < 1 step corrupts the IFT chain in the partials, and the accept test is
noise at a fixed point). That is only valid where the warm seed already sits
at THIS branch's root; at constrained cells it diverged, discarded different
columns than Float64, flipped KKT selection at ~600 cells, and corrupted the
two-asset JBI in bulk (fallback cells 92 → 692).
"""
function _sequential_egm_solve!(x_mats::Vector{<:AbstractMatrix},
                                  block_order::Vector{Tuple{Int,Int}},
                                  scalar_fns,
                                  θ;
                                  ftol::Float64       = 1e-10,
                                  max_iter::Int       = 30,
                                  max_backtracks::Int = 10)
    max_iters_used = 0
    overall_max_r  = zero(float(eltype(x_mats[1])))

    TF_x    = eltype(x_mats[1])
    ad_mode = TF_x !== Float64
    # AD mode: Float64 shadow carries the primal trajectory (see docstring).
    x_shadow = ad_mode ? AbstractMatrix{Float64}[_strip_dual(m) for m in x_mats] :
                         x_mats
    θ_shadow = ad_mode ? _strip_dual(θ) : θ

    for (step, (_, unk_idx)) in enumerate(block_order)
        sf = scalar_fns[step]

        # ── Analytic short-circuit: eval_fn gives the solution directly ────
        if !isnothing(sf.eval_fn)
            result = try
                sf.eval_fn(x_mats, θ)
            catch err
                # A DomainError here is the runtime cousin of the non-finite
                # analytic result documented below: garbage upstream input
                # (e.g. c < 0 fed to c^(-σ)) on a KKT branch with no solution.
                # Poison this unknown and keep solving — the per-column
                # validity scan in `_run_branch_runtime!` discards the
                # affected columns exactly as it does for ∞/NaN. Reached in
                # AD mode (no Armijo, raw full Newton steps upstream can hand
                # this step garbage); the Float64 path never accepts a
                # throwing iterate in the first place.
                err isa DomainError || rethrow()
                (fill!(similar(x_mats[unk_idx]), NaN),)
            end
            x_mats[unk_idx] = result[1]
            # A non-finite analytic result on SOME exog column must NOT abort the
            # whole triangular solve. The canonical case is a leaky/OLG terminal
            # age, where c = (s·β·E[Va'])^(-1/σ) = ∞ because the sub-stochastic
            # transition makes E[Va']=0 there. The LATER block-order steps (e.g.
            # n, then the endogenous-asset budget inversion `_egm_a_prev`) still
            # have to run for the FINITE (working-age) columns. Returning here left
            # every later unknown at its INITIAL guess on ALL columns — for OLG
            # that froze the working-age endogenous grid at the identity
            # (a_prev = a_next), collapsing the saving policy to a' = a and giving
            # Σ(a) = 0 (the SS-stall bug). The per-column validity scan in
            # `_run_branch_runtime!` marks the non-finite columns bad and the KKT
            # selector falls back to the binding (a'=a_min) branch there, so it is
            # safe — and necessary — to keep solving the remaining steps. ∞/NaN
            # propagates harmlessly through the later analytic evals on the bad
            # column; only the finite columns' results are ever consumed.
            # (AD mode: analytic evaluation on Duals reproduces the Float64
            # primal bit-for-bit given bit-identical inputs; stripping keeps
            # the shadow ≡ value.(x_mats) invariant explicit.)
            ad_mode && (x_shadow[unk_idx] = _strip_dual(x_mats[unk_idx]))
            continue
        end

        # ── Newton step: primal solve on the (shadow) Float64 path ─────────
        iter_used, max_r, status =
            _sequential_newton_step!(x_shadow, unk_idx, step,
                                     sf.resid_fn, sf.jac_fn, θ_shadow;
                                     ftol, max_iter, max_backtracks)
        if status === :diverged
            # A Float64 call leaves the MUTATED failing iterate in x_mats
            # when it bails mid-step; the Dual array must carry the same
            # bits (zero partials — a diverged iterate has no meaningful
            # derivative) or downstream validity scans see different values
            # than a Float64 call and KKT selection drifts.
            ad_mode && (x_mats[unk_idx] = convert.(TF_x, x_shadow[unk_idx]))
            return (iter_used, typemax(Float64), :diverged)
        end

        if ad_mode
            # ── One Dual Newton step at the Float64 root = exact IFT ────────
            # Seed the unknown at the root with zero partials; R and J then
            # carry partials from θ and from earlier unknowns' IFT outputs
            # (the triangular chain rule). rf/jf cannot throw here at cells
            # the shadow solved: the primal point is identical to one the
            # Float64 path already evaluated. Kink cells (0/0) and shadow-
            # failed cells keep the root with zero partials — the same cells
            # the Float64 path leaves at a non-root, to be caught by the
            # per-column validity scan.
            root = x_shadow[unk_idx]
            x_mats[unk_idx] = convert.(TF_x, root)
            R = try
                sf.resid_fn(x_mats, θ)
            catch err
                err isa DomainError || rethrow()
                fill!(similar(x_mats[unk_idx]), NaN)
            end
            J = try
                sf.jac_fn(x_mats, θ)
            catch err
                err isa DomainError || rethrow()
                fill!(similar(x_mats[unk_idx]), NaN)
            end
            # IFT validity mask: the one-step derivative is meaningful ONLY
            # where the shadow actually converged (primal |R| ≈ 0). At
            # Armijo-abandoned / plateau cells the root is NOT a root and
            # R/J is unbounded garbage that would compound geometrically
            # over the backward recursion (measured: ‖JBI col‖∞ 49 → 3e24).
            # Zero the partials there — those cells' VALUES are junk by the
            # same token and are handled by the validity scan / KKT layers;
            # zero sensitivity is the only honest local statement. The same
            # mask kills non-finite partials (kink cells J≈0, upstream NaN
            # partials) before they cascade.
            Δx    = R ./ J
            Rv    = ForwardDiff.value.(R)
            κ_ift = max(1e4 * ftol, 1e-9)
            @. Δx = ifelse(isfinite(Δx) & (abs(Rv) < κ_ift) & _partials_ok(Δx),
                           Δx, zero(Δx))
            x_mats[unk_idx] = _force_primal.(root, x_mats[unk_idx] .- Δx)
        end
        overall_max_r  = max(overall_max_r, max_r)
        max_iters_used = max(max_iters_used, iter_used)
    end
    return (max_iters_used, overall_max_r, :converged)
end


"""
    _sequential_newton_step!(x_mats, unk_idx, step, rf, jf, θ; ftol, max_iter,
                             max_backtracks) → (iter, max_r, status)

One unknown's element-wise Newton loop on `x_mats[unk_idx]` — the Float64
primal path of `_sequential_egm_solve!` (Armijo backtracking, per-column
bad-column masking, DomainError→NaN degradation). Always called with Float64
matrices: in AD mode the caller runs this on the stripped shadow and injects
partials afterwards via the one-step IFT (see `_sequential_egm_solve!`).
"""
function _sequential_newton_step!(x_mats::Vector{<:AbstractMatrix},
                                  unk_idx::Int, step::Int, rf, jf, θ;
                                  ftol::Float64, max_iter::Int,
                                  max_backtracks::Int)
    max_r = typemax(Float64)
    iter  = 0
    # Per-exog-column tolerance for NEWTON steps (completes the analytic-
        # short-circuit fix above). An upstream analytic step may lawfully leave
        # ∞/NaN on SOME exog columns — canonically the leaky/OLG terminal age,
        # where c = (s·β·E[Va'])^(-1/σ) = ∞ because E[Va'] = 0 there — so THIS
        # step's residual is non-finite on exactly those columns. That must NOT
        # abort the whole triangular solve: the old wholesale `:diverged` return
        # skipped every later step on ALL columns, freezing the working-age
        # policies at their initial guesses (⇒ a' ≡ guess, Σ(a) ≈ 0 — the
        # OLG SS-collapse bug; same failure mode the analytic branch above
        # documents). Mask the bad columns out of the Newton update and the
        # convergence test; `_run_branch_runtime!`'s per-column validity scan
        # marks them bad and the KKT selector falls back to the binding branch
        # there. Only when EVERY column is non-finite is the step genuinely
        # diverged.
        bad_cols = falses(size(x_mats[1], 2))
        for it in 1:max_iter
            iter = it        # the count this function returns
            # DomainError → all-NaN residual: falls into the bad_cols/:diverged
            # machinery below instead of killing the whole value_fn. Guards the
            # FIRST evaluation of a step (Armijo protects only trials): far-from-
            # SS inputs can hand this step domain-violating upstream garbage
            # (e.g. c < 0 into c^(-σ) — a failure mode seen in transitions).
            R = try
                rf(x_mats, θ)
            catch err
                err isa DomainError || rethrow()
                fill!(similar(x_mats[unk_idx]), NaN)
            end
            bad_cols = vec(.!all(isfinite, R; dims = 1))
            if any(bad_cols)
                if all(bad_cols)
                    helix_warn(:HX_SS_EGM_ALLCOL_NONFINITE; maxlog = 8,
                               detail = "step $step, unknown $unk_idx, iter $iter, NaN $(count(isnan, R)), Inf $(count(isinf, R))")
                    return (iter, typemax(Float64), :diverged)
                end
                max_r = maximum(abs, @view R[:, .!bad_cols])
            else
                max_r = maximum(abs, R)
            end
            max_r < ftol && break
            # Same contract as rf above; a Jacobian that throws is garbage
            # everywhere this step touches, so bail wholesale like the
            # all-columns-bad residual path.
            J = try
                jf(x_mats, θ)
            catch err
                err isa DomainError || rethrow()
                return (iter, typemax(Float64), :diverged)
            end
            Δx     = R ./ J
            any(bad_cols) && (Δx[:, bad_cols] .= zero(eltype(Δx)))  # leave bad columns untouched
            # Degenerate-Jacobian guard: at a kink in the χ-adjustment-cost FOC (the
            # "no-adjustment" point `a' = (1+ra)·a_endog`, e.g. the `a' = 0` grid
            # cell), the symbolically-differentiated `sign(d)·g(d)` term has Jacobian
            # 0 — and the residual is 0 there too, so `Δx = 0/0 = NaN`. That cell is
            # already at a solution; don't move it. (A nonzero `R` with `J = 0` gives
            # `±Inf`, which we leave to Armijo / `:diverged` — genuinely stuck.)
            @. Δx = ifelse(isnan(Δx), zero(Δx), Δx)

            # Armijo backtracking: halve step until finite and residual decreases.
            # Temporarily mutates x_mats[unk_idx] for the trial residual evaluation,
            # then restores it if the step is rejected. Largest α with a strictly-
            # decreasing trial; if no α improves over `max_r`, restore `x_old`
            # (still finite) and break out of this step's iter loop — the caller's
            # step loop continues to the next SCC. **Never** accept a residual-
            # increasing step: doing so lets the iterate drift to overflow
            # (the "bad-aggs cold-start" failure mode). The runtime treats
            # not-`:diverged` as finite-OK, so `_run_branch_runtime!` proceeds
            # without throwing. try/catch on rf: a bad trial (e.g. negative
            # `c`/`n` to a non-integer power) can DomainError.
            x_old    = x_mats[unk_idx]
            α        = one(eltype(Δx))
            accepted = false
            for _ in 1:max_backtracks
                x_mats[unk_idx] = x_old .- α .* Δx
                # Trial residual / finiteness restricted to the GOOD columns —
                # the masked (leaky-terminal) columns are structurally non-finite
                # and would otherwise veto every α.
                r_trial = try
                    Rt = rf(x_mats, θ)
                    any(bad_cols) ? maximum(abs, @view Rt[:, .!bad_cols]) :
                                    maximum(abs, Rt)
                catch
                    Inf
                end
                x_ok = any(bad_cols) ? all(isfinite, @view x_mats[unk_idx][:, .!bad_cols]) :
                                       all(isfinite, x_mats[unk_idx])
                if isfinite(r_trial) && x_ok && r_trial < max_r
                    accepted = true       # x_mats[unk_idx] already set to trial
                    break
                end
                α /= 2
            end
            if !accepted
                x_mats[unk_idx] = x_old     # restore — no improving step from here
                break                       # exit this step's iter loop
            end
        end
    return (iter, max_r, :converged)
end


"""
    _block_egm_solve!(x_mats, block_order, resid_fn, jac_fn, θ; block_fns,
                      bounds_per_var, ftol, max_iter)
        → (iters_used, max_r, status)

Block-lower-triangular EGM solve. Processes each SCC block in topological order.
For each block, extracts the sub-system (unknown sub-vector + equation sub-rows),
runs `vectorized_newton!` on the sub-system, then writes results back into
`x_mats`. Earlier-solved blocks are already reflected in `x_mats` when later
blocks are processed.

`block_fns` (default `nothing`) holds an optional analytic evaluator per block;
a block that has one is solved by evaluating it instead of by Newton.
`bounds_per_var` (default `nothing`) holds one `(lb, ub)` per unknown in
`x_mats`; each block's slice is passed to `vectorized_newton!`.
"""
function _block_egm_solve!(x_mats::Vector{<:AbstractMatrix},
                             block_order::Vector{Vector{Tuple{Int,Int}}},
                             resid_fn, jac_fn, θ;
                             block_fns      = nothing,
                             bounds_per_var = nothing,   # one (lb, ub) per unknown in x_mats; sliced per block
                             ftol::Float64  = 1e-10,
                             max_iter::Int   = 30)
    max_iters_used = 0
    overall_max_r  = zero(float(eltype(x_mats[1])))

    for (blk_i, block) in enumerate(block_order)
        eq_idxs  = [eq  for (eq,  _) in block]
        unk_idxs = [unk for (_, unk) in block]

        # ── Analytic short-circuit: eval_fn gives all unknowns in this block ──
        eval_fn = !isnothing(block_fns) ? block_fns[blk_i] : nothing
        if !isnothing(eval_fn)
            result = eval_fn(x_mats, θ)
            for (i, ui) in enumerate(unk_idxs); x_mats[ui] = result[i]; end
            if !all(ui -> all(isfinite, x_mats[ui]), unk_idxs)
                helix_warn(:HX_SS_EGM_ANALYTIC_NONFINITE; maxlog = 8,
                           detail = "block $blk_i, unknowns $unk_idxs, NaN $([count(isnan, x_mats[ui]) for ui in unk_idxs]), Inf $([count(isinf, x_mats[ui]) for ui in unk_idxs])")
                return (1, typemax(Float64), :diverged)
            end
            continue
        end

        # ── Newton fallback ───────────────────────────────────────────────────
        sub_x = [x_mats[unk_idx] for unk_idx in unk_idxs]

        function block_resid(sx, θ_)
            for (i, ui) in enumerate(unk_idxs); x_mats[ui] = sx[i]; end
            R_full = resid_fn(x_mats, θ_)
            return R_full[eq_idxs]
        end
        function block_jac(sx, θ_)
            for (i, ui) in enumerate(unk_idxs); x_mats[ui] = sx[i]; end
            J_full = jac_fn(x_mats, θ_)
            return J_full[eq_idxs, unk_idxs]
        end

        iters, max_r, status =
            vectorized_newton!(sub_x, block_resid, block_jac, θ;
                                ftol, max_iter,
                                bounds_per_var = bounds_per_var === nothing ? nothing :
                                                 bounds_per_var[unk_idxs])

        for (i, ui) in enumerate(unk_idxs); x_mats[ui] = sub_x[i]; end

        overall_max_r  = max(overall_max_r, max_r)
        max_iters_used = max(max_iters_used, iters)
        if status === :diverged
            # TEMP DIAGNOSTIC — string message so vectors aren't truncated.
            _se = [(isempty(filter(isfinite, vec(m))) ? "(none finite)" : extrema(filter(isfinite, vec(m)))) for m in sub_x]
            _nf = [count(!isfinite, m) for m in sub_x]
            helix_warn(:HX_SS_EGM_BLOCK_DIVERGED; maxlog = 8, blk = blk_i,
                       iters, max_r, eqs = eq_idxs,
                       unks = "$unk_idxs; non-finite $_nf; finite extrema $_se")
            return (max_iters_used, overall_max_r, :diverged)
        end
    end
    return (max_iters_used, overall_max_r, :converged)
end

