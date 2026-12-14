# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# Description: First-order sequence-space perturbation solver (Auclert "Option 2").
#
# For each exogenous variable whose generated path deviates from steady state,
# computes the linear impulse response by a single back-solve against the
# steady-state Jacobian J̅:
#
#     ΔF₀_i = F_Z · dZ_i                         # one forward-mode JVP
#     dX_i  = −J̅⁻¹ · ΔF₀_i                       # one LU back-solve
#
# and, in a reduced model, the sequentialized variables by a second JVP (see
# "Linearizing the shock" below). By linearity at first order, the joint
# response equals the sum of per-shock responses, so we factorize lu(J̅) once
# and reuse it for every shock.

# ── Factorization: partial pivoting, and a verified back-solve ────────────────
#
# UMFPACK's `UMFPACK_PIVOT_TOLERANCE` is a *pivot threshold*, not an error
# tolerance: a candidate pivot is admissible when its magnitude is at least
# `tol ×` the largest magnitude in its column. The default 0.1 therefore lets
# the factorization take a pivot up to ten times smaller than the column
# maximum whenever that preserves sparsity, trading stability for fill. 1.0
# admits only the column maximum — classical partial pivoting, the stable end
# of the dial.
#
# The relaxed default produces catastrophic element growth on some reduced
# transition Jacobians: the NK2 and two-asset cores under the agents-in-markets
# declaration order measured max|U| / max|J̅| ≈ 6e56 on a full-rank matrix with
# condition number 1.4e5, which annihilates every significant digit and returns
# a step that is finite, enormous, and meaningless (2026-09-11). Measured cost of 1.0 across the corpus: the
# step is bit-identical wherever the default already worked, factorization time
# is unchanged, and fill rises by 1.3-1.9× on the reduced systems.
#
# The threshold is the fix; `_checked_backsolve` is the guard. One sparse
# matrix-vector product per shock catches this failure mode and any other, and
# the sparse QR fallback is exact where the LU is not.
# `_lu_partial_pivot` and `_LU_BACKSOLVE_RTOL` live in NewtonRaphson.jl since
# 2026-09-17: the Newton driver factorizes and verifies the same way.
const _PERT_BACKSOLVE_RTOL = _LU_BACKSOLVE_RTOL

"""
    _pert_factorize(J) -> lu_fact or nothing

Factorize the steady-state Jacobian for the perturbation solve. A Jacobian with
an entry that is not finite has no solution to find, and stops the solve with
HX-TR-PERT-SINGULAR. A Jacobian that UMFPACK reports as singular returns
`nothing`: `_checked_backsolve` then goes to the sparse QR, which decides whether
the system can still be solved.
"""
function _pert_factorize(J::SparseMatrixCSC)
    n_bad = count(!isfinite, nonzeros(J))
    n_bad == 0 ||
        helix_error(:HX_TR_PERT_SINGULAR; issue = :nonfinite, n = n_bad,
                    total = length(nonzeros(J)))
    try
        return _lu_partial_pivot(J)
    catch e
        e isa LinearAlgebra.SingularException || rethrow()
        return nothing
    end
end

"Largest relative residual accepted from the QR fallback of the perturbation solve."
const _PERT_QR_RTOL = 1e-6

"""
    _checked_backsolve(lu_fact, J, ΔF0, qr_ref, z) -> dx

Solve `J·dx = −ΔF₀` and verify it. Returns the LU step when its relative
residual is within `_PERT_BACKSOLVE_RTOL`. Otherwise, or when there is no LU
(`lu_fact === nothing`: the factorization found `J` singular) or the LU solve
throws a `SingularException`, it factorizes `J` with a sparse QR (once, cached in
`qr_ref`), warns, and returns the QR step. A QR step whose relative residual is
above `_PERT_QR_RTOL` solves nothing, and stops the solve with
HX-TR-PERT-SINGULAR.
"""
function _checked_backsolve(lu_fact, J::SparseMatrixCSC, ΔF0::Vector{Float64},
                            qr_ref::Ref{Any}, z::Symbol;
                            relres::Union{Nothing, Base.RefValue{Float64}} = nothing)
    # `relres` keeps the largest relative residual of the steps returned, for
    # the diagnostics (`linear_solve_residual`).
    keep(r) = (relres !== nothing && isfinite(r) && (relres[] = max(relres[], r)); nothing)
    nF  = norm(ΔF0)
    rel = Inf
    if lu_fact !== nothing
        try
            dx  = -(lu_fact \ ΔF0)
            rel = _lu_backsolve_relres(lu_fact, J, ΔF0)
            (isfinite(rel) && rel <= _PERT_BACKSOLVE_RTOL) && (keep(rel); return dx)
        catch e
            e isa LinearAlgebra.SingularException || rethrow()
        end
    end

    qr_ref[] === nothing && (qr_ref[] = qr(J))
    dx_qr  = -(qr_ref[] \ ΔF0)
    rel_qr = nF == 0.0 ? 0.0 : norm(J * dx_qr + ΔF0) / nF
    (isfinite(rel_qr) && rel_qr <= _PERT_QR_RTOL) ||
        helix_error(:HX_TR_PERT_SINGULAR; issue = :unsolved, shock = z,
                    relres_qr = _fmt_norm(rel_qr))
    if isfinite(rel)
        helix_warn(:HX_TR_PERT_LU_FALLBACK; shock = z,
                   relres = _fmt_norm(rel), relres_qr = _fmt_norm(rel_qr))
    else
        helix_warn(:HX_TR_PERT_SINGULAR_QR; shock = z, relres_qr = _fmt_norm(rel_qr))
    end
    keep(rel_qr)
    return dx_qr
end


# ── Linearizing the shock (2026-09-11; JVPs since 2026-10-30) ───────────────
#
# A first-order impulse response is dX = −J̅⁻¹·(F_Z·dZ), and in a reduced model
# the sequentialized variables respond by dX_seq = M_U·dU + M_Z·dZ, where
# X_seq = M(U, Z) is the reduction's recovery (`expand_x_full`). Both are
# derivatives along one direction, so each is one forward-mode JVP:
# `_shock_jvp` differentiates the residual along (0, dZ), `_recovery_jvp`
# differentiates the recovery along (dU, dZ). Exact to rounding, linear in the
# shock by construction, no step size.
#
# History. Until 2026-09-11 ΔF₀ was the residual at the shocked path, F(X_ss, Z₁),
# and the recovery M(U_ss + dU, Z₁): both carry O(ΔZ²) terms, and in a reduced
# model those depend on which variables land in the core, so two declaration
# orders of one model gave different "first-order" paths (NK 2.9e-5, NK2
# 4.8e-4). The fix of 2026-09-11 mirrored the
# shock, ½[f(+ΔZ) − f(−ΔZ)], because a JVP was then unavailable (the exogenous
# transition ran at Float64 primals). That cancels the even orders only. The
# third and higher stayed, and a referee — the same model with
# `transition_reduction: false`, where the shock moves only its own linear
# equation — measured them on 2026-10-30: two-beta 6.2e-2 and one-asset HANK
# 1.0e-2 of a response's peak (the shock reaches the household through
# sequentialized prices, ε_m → i → r, with U held fixed), two-asset 3.3e-3
# (the recovery), the other tutorials 1e-5 to 6e-4. The labor-search fix of
# 2026-09-26 had already made the exogenous transition follow the path's
# element type; the last barrier was `expand_x_full` converting exogenous
# values to Float64. The test is `test/perturbation_linearity.jl`.
#
# The perturbation path differs from the Newton first step from a flat x0 at
# O(ΔZ²), as it should: a first-order response is linear in the shock, a
# Newton step is not. It remains the continuation's warm start.
"""
    _same_steady_state(mod, ss_initial, ss_ending; rtol = 1e-10) -> Bool

Do the two steady states agree on every endogenous variable? Decides whether
the perturbation solve carries a steady-state transition component and whether
a shock-free solve has anything to compute.
"""
function _same_steady_state(mod, ss_initial, ss_ending; rtol::Float64 = 1e-10)
    ss_initial === ss_ending && return true
    for k in vars_of_type(mod, :endogenous)
        a = Float64(ss_initial.vars[k]); b = Float64(ss_ending.vars[k])
        abs(a - b) <= rtol * max(1.0, abs(a), abs(b)) || return false
    end
    return true
end

# The exogenous paths at `paths_ss + s·dZ`; under a JVP `s` is a Dual, and so
# are the paths.
_paths_along(paths_ss::NamedTuple, dZ::NamedTuple, s) =
    NamedTuple{keys(paths_ss)}(Tuple(paths_ss[k] .+ s .* dZ[k] for k in keys(paths_ss)))

# ΔF₀ = F_Z·dZ at the steady state. The search vector carries Duals with zero
# partials so that every array the residual fills takes the Dual element type.
function _shock_jvp(residual_fn, X_ss::Vector{Float64}, paths_ss::NamedTuple,
                    dZ::NamedTuple)::Vector{Float64}
    f(s) = residual_fn(X_ss .+ zero(s), _paths_along(paths_ss, dZ, s))
    return Vector{Float64}(ForwardDiff.derivative(f, 0.0))
end

# dX = M_U·dU + M_Z·dZ: the sequentialized variables' first-order response
# (the genuine ones come back unchanged, as dU).
function _recovery_jvp(X_ss::Vector{Float64}, dU::Vector{Float64},
                       paths_ss::NamedTuple, dZ::NamedTuple,
                       mod, tr, ss_initial, ss_ending)::Vector{Float64}
    g(s) = expand_x_full(X_ss .+ s .* dU, _paths_along(paths_ss, dZ, s),
                         mod, tr, ss_initial, ss_ending)
    return Vector{Float64}(ForwardDiff.derivative(g, 0.0))
end

"""
    solve_perturbation(ss::SteadyStateResult, J::SparseMatrixCSC;
                       as_starting_path = false) -> SolvedModel

First-order sequence-space perturbation solver. Returns one IRF per shocked
exogenous variable plus a joint IRF, packaged into a `SolvedModel`.
`as_starting_path = true` (the perfect-foresight solve's starting path) prints
no shock line and no closer.

# Behaviour

For each exog whose `generate_exog_paths` output deviates from its SS value
(strict-zero with relative tolerance `1e-12`), takes the derivative of the
residual in the direction of that path, `ΔF₀_i = F_Z·dZ_i`, and back-solves
`−lu(J̅) \\ ΔF₀_i` (with a sparse QR fallback when the back-solve does not
verify). When the initial and ending steady states differ, one more back-solve
on the residual of the flat ending-state path gives the first-order transition
between them. The joint IRF is the sum of all these components (linearity).

# Returns

A `SolvedModel` where:

- `sequences` — joint *level* paths (`X_ss + dX`) as a flat `NamedTuple`
  over `T-1` periods; heterogeneous aggregates come from one nonlinear
  backward+forward pass on the perturbed path (first-order accurate, plus
  O(shock²) from the EGM step).
- `irfs` — `NamedTuple` keyed by shocked-exog symbol, each value a flat
  `NamedTuple` of variable IRFs (deviations: level minus ending-SS value).
- `policies` — empty (per-period policy matrices are not stored).
- `distributions` — the genuine distribution path from the joint forward
  iteration (so distribution figures work under perturbation; only
  policy-weighted profiles are unavailable).
- `diagnostics` — `(residual_norms, residual_norm_joint, linear_solve_residual,
  elapsed, shocked_exogs, n_lu_solves, steady_state_change)`.
  `linear_solve_residual` is the accuracy of the solve: the largest relative
  residual `‖J·dx + ΔF₀‖ / ‖ΔF₀‖` of the linear solves. The two `residual_norm`
  entries are `‖ΔF₀‖`, the size of the shocks in the equations.

If only one exog is shocked and the two steady states are one, `sequences` and
`irfs[only_shocked_key]` are computed from the same level pass.

# Errors

When no exogenous variable moves and the two steady states are one, nothing is
solved for: the paths are flat lines at the steady state (Vasudeva, 2026-12-03),
and `irfs` holds them under the first exogenous variable (`no_shock` in a model
without one).
"""
function solve_perturbation(ss,
                             J ::SparseMatrixCSC;
                             as_starting_path :: Bool = false) :: SolvedModel
    @unpack ss_initial, ss_ending, model, spec = ss
    mod = model
    @unpack T, n_endog = mod.compspec
    T1 = T - 1
    # A transition between DIFFERENT steady states is linearized too: the
    # residual of the flat ending-state path with every shock at its steady
    # state is the first-order image of the initial condition, and one
    # back-solve on it is the first-order transition path. It joins the shock
    # responses by linearity. With shocks AND a state change both are present.
    same_ss = _same_steady_state(mod, ss_initial, ss_ending)

    # ── Identify shocked exogs ───────────────────────────────────────────────────
    exog_paths  = generate_exog_paths(mod, T1)
    exog_keys_v = vars_of_type(mod, :exogenous)

    _is_shocked(path, ss_val) = maximum(abs.(path .- ss_val)) > 1e-12 * max(abs(ss_val), 1.0)
    shocked_keys = Tuple(k for k in exog_keys_v
                          if _is_shocked(exog_paths[k], ss_ending.vars[k]))

    # SS exog paths: each held constant at its SS value
    exog_paths_ss = NamedTuple{exog_keys_v}(
        Tuple(fill(Float64(ss_ending.vars[k]), T1) for k in exog_keys_v))

    # Build a single-shock exog-path NT: only `z` keeps its shocked path
    _single_shock(z) = NamedTuple{exog_keys_v}(
        Tuple(k === z ? exog_paths[k] : exog_paths_ss[k] for k in exog_keys_v))

    # ── Setup: residual fn, LU factorization, SS search vector ───────────────────
    tr     = build_transition_reduction(spec)
    has_tr = !isempty(tr.sequential_steps)
    residual_fn = build_residual_fn(mod, ss_initial, ss_ending;
                                     tr = has_tr ? tr : nothing)

    lu_fact = _pert_factorize(J)   # `nothing` when J is singular: the QR decides
    qr_ref  = Ref{Any}(nothing)   # sparse QR, built only if a back-solve fails to verify
    worst_relres = Ref(0.0)       # largest relative residual of the linear solves
    _restore_ss_warmstart!(mod)   # ΔF₀ from the find_ss household state (see _restore_ss_warmstart!)

    # SS search vector: levels of search variables, replicated across T-1 periods
    X_search_ss = _flat_x0(mod, has_tr ? tr : nothing, ss_ending)

    # Full endogenous SS vector (used for level reconstruction)
    endog_keys_v = collect(vars_of_type(mod, :endogenous))
    X_endog_ss   = Vector{Float64}(undef, n_endog * T1)
    for t in 1:T1, j in 1:n_endog
        X_endog_ss[(t - 1) * n_endog + j] = Float64(ss_ending.vars[endog_keys_v[j]])
    end

    # ── Per-shock solves ─────────────────────────────────────────────────────────
    # The `method: perturbation` line above is flow furniture (stage block);
    # this is its shock-list sub-line (more than 6 names truncate).
    if !as_starting_path
        helix_print(:HX_RUN_TR_PERT; level = 1, n = length(shocked_keys),
                    pl = length(shocked_keys) == 1 ? "" : "s",
                    shocks = isempty(shocked_keys) ? "none" :
                             _fmt_var_list(collect(shocked_keys)))
        length(shocked_keys) > 6 &&
            _log_line("(shocks, full list: $(join(shocked_keys, ", ")))")
        # (No gap before the closer since 2026-11-21: the shock list and the
        # ✓ line are sub-lines of one `Method:` group.)
    end
    same_ss || _log_line("(perturbation: initial ≠ ending steady state — the first-order transition path joins the shock responses)")
    t0 = time()

    per_shock_dx_endog = Dict{Symbol, Vector{Float64}}()
    per_shock_resnorms = Dict{Symbol, Float64}()
    per_shock_paths    = Dict{Symbol, NamedTuple}()

    for z_i in shocked_keys
        paths_i = _single_shock(z_i)
        dZ_i    = NamedTuple{exog_keys_v}(Tuple(paths_i[k] .- exog_paths_ss[k] for k in exog_keys_v))

        # The household evaluation starts from the canonical cache state (the
        # EGM caches are not pure; see `_restore_ss_warmstart!`).
        _restore_ss_warmstart!(mod)
        ΔF0_i = _shock_jvp(residual_fn, X_search_ss, exog_paths_ss, dZ_i)   # F_Z·dZ

        dx_i = _checked_backsolve(lu_fact, J, ΔF0_i, qr_ref, z_i; relres = worst_relres)  # search-space deviation

        # The sequentialized variables: M_U·dU + M_Z·dZ.
        dx_endog_i = has_tr ?
            _recovery_jvp(X_search_ss, dx_i, exog_paths_ss, dZ_i, mod, tr, ss_initial, ss_ending) :
            dx_i

        per_shock_dx_endog[z_i] = dx_endog_i
        per_shock_resnorms[z_i] = norm(ΔF0_i)
        per_shock_paths[z_i]    = paths_i
    end

    # ── Steady-state transition component (initial ≠ ending) ────────────────────
    # Not a derivative: the initial condition enters through the household
    # distribution and the t = 0 lags, so ΔF₀ is the residual of the flat
    # ending-state path itself. Its residual is zero when the two states
    # coincide, which is why it is skipped there rather than added as zero. The
    # sequentialized variables take their own image of the initial condition at
    # the flat path, M(U_ss, Z_ss) − X_ss (lags reaching back to the initial
    # state), plus their first-order response to dx, M_U·dx.
    dx_endog_ss = nothing
    if !same_ss
        _restore_ss_warmstart!(mod)
        ΔF0_ss = Vector{Float64}(residual_fn(X_search_ss, exog_paths_ss))
        dx_ss  = _checked_backsolve(lu_fact, J, ΔF0_ss, qr_ref, :steady_state; relres = worst_relres)
        if has_tr
            no_shock    = NamedTuple{exog_keys_v}(Tuple(zeros(T1) for _ in exog_keys_v))
            dx_endog_ss = (expand_x_full(X_search_ss, exog_paths_ss, mod, tr, ss_initial, ss_ending) .- X_endog_ss) .+
                          _recovery_jvp(X_search_ss, dx_ss, exog_paths_ss, no_shock, mod, tr, ss_initial, ss_ending)
        else
            dx_endog_ss = dx_ss
        end
    end

    # ── Joint endog deviation: by linearity, sum the components ─────────────────
    parts = Vector{Float64}[per_shock_dx_endog[k] for k in shocked_keys]
    dx_endog_ss === nothing || push!(parts, dx_endog_ss)
    joint_dx_endog = isempty(parts) ? zeros(length(X_endog_ss)) :
                     length(parts) == 1 ? parts[1] : sum(parts)
    X_endog_joint  = X_endog_ss .+ joint_dx_endog

    # ── Sequence assembly ────────────────────────────────────────────────────────
    # Joint: levels = X_ss + sum of dX_endog_i, run pipeline once.
    sequences, D_seqs = _assemble_perturbation_levels(
        X_endog_joint, exog_paths, mod, ss_initial, ss_ending)

    # SS reference NT for deviation computation (the ending SS).
    ss_full = NamedTuple(ss_ending.vars)

    _to_irf(level_nt) = NamedTuple{keys(level_nt)}(
        Tuple(haskey(ss_full, k) ? level_nt[k] .- Float64(ss_full[k]) : level_nt[k]
              for k in keys(level_nt)))

    if isempty(shocked_keys) && same_ss
        # No shock and one steady state: the responses are flat lines.
        flat_key = isempty(exog_keys_v) ? :no_shock : first(exog_keys_v)
        irfs_nt  = NamedTuple{(flat_key,)}((_to_irf(sequences),))
    elseif length(shocked_keys) == 1 && same_ss
        # Optimization: joint == single shock; reuse the level NT.
        irfs_nt = NamedTuple{shocked_keys}((_to_irf(sequences),))
    else
        irfs_pairs = map(shocked_keys) do z_i
            X_endog_i = X_endog_ss .+ per_shock_dx_endog[z_i]
            level_i, _ = _assemble_perturbation_levels(
                X_endog_i, per_shock_paths[z_i], mod, ss_initial, ss_ending)
            _to_irf(level_i)
        end
        irfs_nt = NamedTuple{shocked_keys}(irfs_pairs)
    end

    # Joint residual norm (informational): ‖F(X_ss, all-exogs-shocked)‖
    joint_resnorm = norm(residual_fn(X_search_ss, exog_paths))
    elapsed = round(time() - t0, digits=2)

    # ── Steady-state NamedTuples ─────────────────────────────────────────────────
    # `state` = full SteadyState objects; see _build_solved_model for rationale.
    steady_states = (
        initial = (vars = ss_initial.vars, state = ss_initial),
        ending  = (vars = ss_ending.vars,  state = ss_ending),
    )

    diagnostics = (
        residual_norms      = NamedTuple{shocked_keys}(
            Tuple(per_shock_resnorms[k] for k in shocked_keys)),
        residual_norm_joint = joint_resnorm,
        # The accuracy of the solve: the largest ‖J·dx + ΔF₀‖ / ‖ΔF₀‖ over the
        # linear solves (one for each shock, and one for the change of steady
        # state). `residual_norms` and `residual_norm_joint` are ‖ΔF₀‖, the
        # size of the shocks in the equations, and say nothing of accuracy.
        linear_solve_residual = worst_relres[],
        elapsed             = elapsed,
        shocked_exogs       = shocked_keys,
        n_lu_solves         = length(shocked_keys) + (same_ss ? 0 : 1),
        steady_state_change = !same_ss,
    )

    if !as_starting_path
        # ‖ΔF₀‖ (the size of the shock's impulse in the equations) is for the log only.
        _log_line("(perturbation: joint ‖ΔF₀‖ = $(_fmt_norm(joint_resnorm)))")
        helix_print(:HX_RUN_TR_PERT_DONE; level = 1,
                    n = diagnostics.n_lu_solves,
                    pl = diagnostics.n_lu_solves == 1 ? "" : "s", t = elapsed)
        _flow_quiet() || println()   # gap before "Model solved."
    end

    return SolvedModel(
        sequences,
        irfs_nt,
        NamedTuple(),                  # policies: empty (no nonlinear policy tracking)
        D_seqs,                        # distributions from joint forward iteration
        steady_states,
        J,
        mod,
        diagnostics,
        :perturbation,
    )
end


"""
    _assemble_perturbation_levels(x_endog_full, exog_paths, mod,
                                  ss_initial, ss_ending) -> (sequences, D_seqs)

Internal: builds a flat `NamedTuple` of *level paths* for every model variable
(endogenous, heterogeneous aggregate, exogenous) given a full
endogenous level path `x_endog_full = X_ss + dX`, plus the corresponding
distribution-evolution `D_seqs` from `ForwardIteration`.

Runs `BackwardIteration` and `ForwardIteration` once on the perturbed level
path. The aggregates are computed at first-order accuracy
(plus O(shock²) due to the nonlinear EGM step). Caller subtracts SS values to
get IRFs.
"""
function _assemble_perturbation_levels(x_endog_full :: Vector{Float64},
                                        exog_paths   :: NamedTuple,
                                        mod          :: SequenceModel,
                                        ss_initial,
                                        ss_ending)
    @unpack T, n_endog = mod.compspec
    T1 = T - 1

    endog_keys_v = collect(vars_of_type(mod, :endogenous))
    exog_keys_v  = collect(vars_of_type(mod, :exogenous))
    all_vars_tup = Tuple(Symbol[endog_keys_v; exog_keys_v])
    n_e = length(endog_keys_v)
    n_x = length(exog_keys_v)

    if is_rank(mod)
        agg_seqs = NamedTuple()
        D_seqs   = Vector{Vector{Float64}}()
    else
        Λ_exog_seqs = [
            begin
                endog_vals = ntuple(j -> x_endog_full[(t - 1) * n_endog + j], n_e)
                exog_vals  = ntuple(j -> exog_paths[exog_keys_v[j]][t], n_x)
                vars_nt    = NamedTuple{all_vars_tup}((endog_vals..., exog_vals...))
                mod.compiled_functions.exog_Λ_fn(mod.params, vars_nt)
            end
            for t in 1:T1
        ]

        policy_seqs       = BackwardIteration(x_endog_full, exog_paths, mod, ss_ending)
        agg_seqs, D_seqs  = ForwardIteration(policy_seqs, mod, ss_initial, Λ_exog_seqs)
    end

    # Het-block variables are NOT stored in sequences (user ruling 2026-08-18):
    # their aggregated content lives in the Σ-defined aggregate variables among
    # the endogenous rows.
    endog_keys = vars_of_type(mod, :endogenous)

    xMat_endog  = reshape(x_endog_full, n_endog, T1)
    endog_levs  = NamedTuple{endog_keys}(Tuple(xMat_endog[j, :] for j in 1:n_endog))

    sequences = merge(endog_levs, exog_paths)
    return sequences, D_seqs
end
