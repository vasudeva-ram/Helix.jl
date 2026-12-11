# =============================================================================
# userfn_reduction_regression.jl  —  opaque-user-fn vs transition-reduction
# =============================================================================
#
# Regression for the "opaque-function-breaks-isolability" reduction bug.
#
# UserFnDemo is economically identical to NK_RANK, except the NKPC slope term
# `κ·Y` is supplied by an inline OPAQUE user function `nkpc_slope(Y)`. Because the
# function buries `Y` inside an opaque `:user_runtime` block, the NKPC equation is
# no longer symbolically isolable for `Y`. The dissolution still certifies `Y` as
# sequential off the quotient graph, the emission pin (Y↔NKPC) is then dropped as
# non-isolable, and the free matching hands `Y` a CYCLIC home (Y←Taylor needs i,
# i←IS needs Y) — a same-period 2-cycle `expand_x_full` cannot resolve. The reducer
# over-reduces to n_g=1 {π} when the true irreducible core is n_g=2 {π, Y}.
#
# This is the aggregate-level analogue of what a user function φ(a) in a
# household block does, so it MUST be correct first.
#
# The test:
#   1. build_transition_reduction must NOT produce a cyclic sequentialization
#      (get_jacobian must not throw the expand_x_full cycle error), and
#   2. the reduced analytic Jacobian must match a finite-difference of the SAME
#      reduced residual closure to ~machine precision (the reduction is correct,
#      not just non-crashing).
#
# Standalone, not wired into runtests.jl:
#   JULIA_LOAD_PATH="@:@stdlib" julia --project=. --startup-file=no \
#       test/userfn_reduction_regression.jl
# =============================================================================

using Helix
using LinearAlgebra, SparseArrays, Printf

import Helix: build_model_from_yaml, get_steady_state, get_jacobian,
              build_transition_reduction, build_residual_fn, vars_of_type

const MODEL_PATH = "test/models/user_fn_demo/UserFnDemo.yaml"
const TOL_ABS    = 1e-6
const STEP       = 1e-5

function flat_exog_paths(model, ss_ending, T1)
    exog_keys = collect(vars_of_type(model, :exogenous))
    isempty(exog_keys) && return NamedTuple()
    vals = ntuple(length(exog_keys)) do j
        fill(Float64(ss_ending.vars[exog_keys[j]]), T1)
    end
    return NamedTuple{Tuple(exog_keys)}(vals)
end

function fd_columns(residual_fn, x_ss, exog_paths, h0)
    F0    = residual_fn(x_ss, exog_paths)
    nrows = length(F0)
    Jfd   = Matrix{Float64}(undef, nrows, length(x_ss))
    xp    = copy(x_ss)
    for j in eachindex(x_ss)
        h = h0 * max(1.0, abs(x_ss[j]))
        xp .= x_ss; xp[j] = x_ss[j] + h; Fp = residual_fn(xp, exog_paths)
        xp[j] = x_ss[j] - h;             Fm = residual_fn(xp, exog_paths)
        @views Jfd[:, j] .= (Fp .- Fm) ./ (2h)
    end
    return Jfd
end

function main()
    println("="^72)
    println("UserFnDemo reduction regression (opaque-fn isolability)")
    println("="^72)

    spec = build_model_from_yaml(MODEL_PATH)
    ss   = get_steady_state(spec)
    model, ss_initial, ss_ending = ss.model, ss.ss_initial, ss.ss_ending
    T1   = model.compspec.T - 1

    tr  = build_transition_reduction(spec)
    n_g = length(tr.genuine_var_keys)
    @printf("genuine set (n_g=%d): %s\n", n_g, tr.genuine_var_keys)
    for s in tr.sequential_steps
        @printf("   seq  :%s  <=  [eq %d]\n", s.var, s.eq_idx)
    end
    @assert !isempty(tr.sequential_steps) "expected a non-trivial reduction"

    # --- 1. reduced get_jacobian must not throw the same-period cycle ---------
    local J_red
    try
        J_red = get_jacobian(ss)
    catch e
        msg = sprint(showerror, e)
        println("\nFAIL: get_jacobian threw:\n  ", first(msg, 300))
        if occursin("cyclic same-period", msg)
            println("\n>>> REGRESSION REPRODUCED: cyclic sequentialization. " *
                    "The opaque NKPC made :Y non-isolable; the reducer over-reduced.")
        end
        return false
    end
    @printf("\nget_jacobian OK: reduced J is %d x %d, nnz=%d\n",
            size(J_red, 1), size(J_red, 2), nnz(J_red))

    # not the identity collapse
    Ired = sparse(1.0I, size(J_red)...)
    @printf("max|J_reduced - I| = %.3e  (must be >> 0)\n",
            maximum(abs, Matrix(J_red) .- Matrix(Ired)))

    # --- 2. reduced analytic J must match FD of the reduced residual ----------
    exog_paths = flat_exog_paths(model, ss_ending, T1)
    resid_red  = build_residual_fn(model, ss_initial, ss_ending; tr = tr)
    x_red      = repeat(Float64[ss_ending.vars[k] for k in tr.genuine_var_keys], T1)

    F0 = resid_red(x_red, exog_paths)
    @printf("|F_reduced(x_ss)|_inf = %.3e (should be ~0)\n", maximum(abs, F0))

    Jfd  = fd_columns(resid_red, x_red, exog_paths, STEP)
    Jana = Matrix(J_red)
    max_abs = maximum(abs, Jana .- Jfd)
    @printf("reduced analytic vs FD: max_abs = %.3e  (tol %.0e)\n", max_abs, TOL_ABS)

    pass = max_abs < TOL_ABS
    println("\n", pass ? "PASS ✓" : "FAIL ✗",
            "  (reduced Jacobian correct to FD)")
    return pass
end

ok = main()
exit(ok ? 0 : 1)
