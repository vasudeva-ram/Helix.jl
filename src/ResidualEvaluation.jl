# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# Description: Residual function builder shared by NewtonRaphson and PerturbationSolver.
#
# Lifts the inner closure that evaluates F(x_search; exog_paths) for a given model
# (full or reduced via TransitionReduction). NewtonRaphsonHANK calls
# build_residual_fn once before its outer loop and reuses the closure for every
# JVP / step. solve_perturbation calls it once and evaluates the closure once per
# shocked exog path.

"""
    build_residual_fn(mod, ss_initial, ss_ending; tr=nothing)
        -> (x_search, exog_paths) -> F

Returns a closure `(x_search, exog_paths) -> F` that evaluates the model
residual given a search vector and an exog-path NamedTuple.

- When `tr === nothing`, `x_search` is the full endogenous vector of length
  `n_endog * (T-1)` and `F` has the same length.
- When `tr::TransitionReduction` is supplied, `x_search` is the *reduced*
  vector of genuine unknowns (length `length(tr.genuine_var_keys) * (T-1)`),
  expanded internally via `expand_x_full`, and `F` returns only the genuine
  equation residuals (length `length(tr.genuine_eq_indices) * (T-1)`).

This is the same function body that lived as the `fullFunction` closure inside
`NewtonRaphsonHANK`, with `exog_paths` lifted from a captured constant to an
explicit argument so that the closure can be reused across different exog paths
(needed by the perturbation solver: one closure, many shock evaluations).
"""
function build_residual_fn(mod::SequenceModel,
                            ss_initial,
                            ss_ending;
                            tr::Union{TransitionReduction, Nothing} = nothing)

    @unpack T, n_endog = mod.compspec
    _endog_keys_v  = collect(vars_of_type(mod, :endogenous))
    _exog_keys_v   = collect(vars_of_type(mod, :exogenous))
    _all_vars_tup  = Tuple(Symbol[_endog_keys_v; _exog_keys_v])
    _n_e           = length(_endog_keys_v)
    _n_x           = length(_exog_keys_v)
    _n_g_eq        = isnothing(tr) ? n_endog : length(tr.genuine_eq_indices)

    # Representative-agent path: no household block, so skip BackwardIteration /
    # ForwardIteration / Λ_exog assembly entirely. The residual is the equation
    # block evaluated on the sequence directly.
    if is_rank(mod)
        function residual_fn_rank(x_Vec::AbstractVector, exog_paths::NamedTuple)
            x_full = isnothing(tr) ? x_Vec :
                     expand_x_full(x_Vec, exog_paths, mod, tr, ss_initial, ss_ending)
            padded_xMat = assemble_full_xMat(x_full, NamedTuple(), exog_paths,
                                              mod, ss_initial, ss_ending)
            F_full = Residuals(padded_xMat, mod)

            isnothing(tr) && return F_full

            T1  = T - 1
            F_r = similar(F_full, _n_g_eq * T1)
            for t in 1:T1, (k, eq_i) in enumerate(tr.genuine_eq_indices)
                F_r[(t - 1) * _n_g_eq + k] = F_full[(t - 1) * n_endog + eq_i]
            end
            return F_r
        end
        return residual_fn_rank
    end

    function residual_fn(x_Vec::AbstractVector, exog_paths::NamedTuple)
        x_full = isnothing(tr) ? x_Vec :
                 expand_x_full(x_Vec, exog_paths, mod, tr, ss_initial, ss_ending)

        # The exog transition is rebuilt per period from the live path, at the
        # path's element type: under the Newton JVP x_full carries Duals, and a
        # dynamic matrix (entries referencing model variables — labor search's
        # f, s) then carries ∂Λ/∂variables into the distribution, the same
        # channel the backward pass carries through E[V'] and the SS Jacobian
        # through its Λ term. (Until 2026-09-26 both were stripped to primals,
        # which left the channel out of J̄ — a wrong perturbation answer, not
        # just slower Newton.) Static matrices ignore `vars_nt`.
        Λ_exog_seqs = [
            begin
                endog_vals = ntuple(j -> x_full[(t - 1) * n_endog + j], _n_e)
                exog_vals  = ntuple(j -> exog_paths[_exog_keys_v[j]][t], _n_x)
                vars_nt    = NamedTuple{_all_vars_tup}((endog_vals..., exog_vals...))
                mod.compiled_functions.exog_Λ_fn(mod.params, vars_nt)
            end
            for t in 1:T - 1
        ]

        policy_seqs = BackwardIteration(x_full, exog_paths, mod, ss_ending)
        agg_seqs, _ = ForwardIteration(policy_seqs, mod, ss_initial, Λ_exog_seqs)
        padded_xMat = assemble_full_xMat(x_full, agg_seqs, exog_paths,
                                          mod, ss_initial, ss_ending)
        F_full = Residuals(padded_xMat, mod)

        isnothing(tr) && return F_full

        T1  = T - 1
        F_r = similar(F_full, _n_g_eq * T1)
        for t in 1:T1, (k, eq_i) in enumerate(tr.genuine_eq_indices)
            F_r[(t - 1) * _n_g_eq + k] = F_full[(t - 1) * n_endog + eq_i]
        end
        return F_r
    end

    return residual_fn
end
