# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# BackwardIteration.jl — EGM backward pass along the transition path.
#
# Starting from the terminal marginal value at t=T (taken from the ending
# steady state), iterates backward to t=1 by calling model.value_fn at each
# period, collecting the sequence of policy matrices for all heterogeneous
# variables.


"""
    BackwardIteration(xVec_endog, exog_paths::NamedTuple,
                      model::SequenceModel, ss_end;
                      recenter::Bool = true) -> NamedTuple

Backward iteration over the T-1 transition periods.

## Arguments

- `xVec_endog`: flat vector of length `n_endog × (T-1)`. Reshaped internally
  to `(n_endog × T-1)` where column `t` holds endogenous values at period `t`.
- `exog_paths`: NamedTuple mapping each `:exogenous` variable name to a
  length-(T-1) vector (from `generate_exog_paths`).
- `model`: the `SequenceModel`.
- `ss_end`: ending steady state. Must expose `.value` (terminal marginal value
  NamedTuple keyed by env_var name(s)), `.vars` (aggregate SS
  values used to fill heterogeneous rows of xVals, which `value_fn` ignores
  but the signature requires), and `.policies` (SS policy matrices, used by
  the recentered path).

## Keyword

- `recenter::Bool = true`: Auclert et al. (2021) Appendix C.1 eq 54 recentering.
  At each backward step, subtract `v(v_ss, X_ss)` from the value-fn output and
  the corresponding SS policy residuals from each policy. The constant residual
  cancels exactly each step instead of compounding over T steps and corrupting
  the SS Jacobian. Set `false` to recover the un-recentered iteration for
  A/B testing.

## Returns

NamedTuple mapping each `:heterogeneous` (and `:heterogeneous_policy`) variable
name to a `Vector{Matrix}` of length T-1, e.g. `(KD = [mat_1, …, mat_{T-1}],)`.

## AD compatibility

When `xVec_endog` carries ForwardDiff dual numbers, the marginal value carried
across iterations is promoted to per-env-var matrices of `Dual` from the first
backward step. The terminal `ss_end.marg_value` and the recentering offset (when
`recenter=true`) are pure Float64, so partials flow only through the endogenous
sequence and the shock-driven exogenous path.
"""
function BackwardIteration(xVec_endog,
                           exog_paths::NamedTuple,
                           model::SequenceModel,
                           ss_end;
                           recenter::Bool = true)
    @unpack T, n_v, n_endog = model.compspec
    TF = eltype(xVec_endog)

    xMat_endog = reshape(xVec_endog, n_endog, T - 1)

    all_keys        = var_names(model)
    endog_keys      = vars_of_type(model, :endogenous)
    xmat_het_keys   = vars_of_type(model, :heterogeneous)
    policy_keys     = policy_var_names(model)
    exog_keys       = vars_of_type(model, :exogenous)

    endog_rows    = [findfirst(==(k), all_keys) for k in endog_keys]
    exog_rows     = [findfirst(==(k), all_keys) for k in exog_keys]
    xmat_het_rows = [findfirst(==(k), all_keys) for k in xmat_het_keys]

    het_ss_vals = [ss_end.vars[k] for k in xmat_het_keys]

    # Per-env-var marginal value. `ss_end.marg_value` is a
    # NamedTuple keyed by env_var name(s) — singular for N=1, length-N for
    # N≥2. Recentering math is element-wise per env_var.
    env_var_keys = keys(ss_end.marg_value)

    function get_xvals_at_t(t::Int)
        xVals = Vector{TF}(undef, n_v)
        for (j, row) in enumerate(endog_rows)
            xVals[row] = xMat_endog[j, t]
        end
        for (j, row) in enumerate(exog_rows)
            xVals[row] = exog_paths[exog_keys[j]][t]
        end
        for (j, row) in enumerate(xmat_het_rows)
            xVals[row] = het_ss_vals[j]
        end
        return xVals
    end

    seqs_data = [Vector{Matrix{TF}}(undef, T - 1) for _ in policy_keys]

    function _validate(result)
        result isa NamedTuple ||
            helix_error(:HX_BUILD_VALUEFN_SHAPE; issue = :not_nt,
                        got = typeof(result))
        for k in env_var_keys
            k in keys(result) ||
                helix_error(:HX_BUILD_VALUEFN_SHAPE; issue = :env_key, k,
                            keys = keys(result))
        end
        for k in policy_keys
            k in keys(result) ||
                helix_error(:HX_BUILD_VALUEFN_SHAPE; issue = :key, k,
                            keys = keys(result))
        end
    end

    if recenter
        # Compute v(v_ss, X_ss) once. With exact VFI this equals v_ss and the
        # policy residuals are zero; in practice VFI tolerance leaves an O(ε_vfi)
        # offset that, without recentering, accumulates over T backward steps
        # and corrupts the AD-derived SS Jacobian. See Auclert et al. (2021)
        # Econometrica Appendix C.1 eq 54.
        xvals_ss    = Float64[ss_end.vars[k] for k in all_keys]
        ss_residual = model.compiled_functions.value_fn(ss_end.marg_value, xvals_ss, model)
        _validate(ss_residual)
        ss_value_resid = NamedTuple{env_var_keys}(
            Tuple(ss_residual[k] for k in env_var_keys))

        # dv_T = v_T - v_ss = 0 by construction (per env_var).
        dv = NamedTuple{env_var_keys}(
            Tuple(zeros(TF, size(ss_end.marg_value[k])) for k in env_var_keys))

        for i in 1:T-1
            t           = T - i
            value_input = NamedTuple{env_var_keys}(
                Tuple(ss_end.marg_value[k] .+ dv[k] for k in env_var_keys))
            result      = model.compiled_functions.value_fn(value_input, get_xvals_at_t(t), model)

            dv = NamedTuple{env_var_keys}(
                Tuple(result[k] .- ss_value_resid[k] for k in env_var_keys))
            for (j, varname) in enumerate(policy_keys)
                seqs_data[j][t] = ss_end.policies[varname] .+
                                  (result[varname] .- ss_residual[varname])
            end
        end
    else
        value = NamedTuple{env_var_keys}(
            Tuple(Matrix{TF}(ss_end.marg_value[k]) for k in env_var_keys))

        for i in 1:T-1
            t      = T - i
            result = model.compiled_functions.value_fn(value, get_xvals_at_t(t), model)
            i == 1 && _validate(result)

            value = NamedTuple{env_var_keys}(
                Tuple(result[k] for k in env_var_keys))
            for (j, varname) in enumerate(policy_keys)
                seqs_data[j][t] = result[varname]
            end
        end
    end

    return NamedTuple{policy_keys}(Tuple(seqs_data))
end
