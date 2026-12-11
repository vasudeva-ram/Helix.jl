# =============================================================================
# reduction_solution_equivalence.jl  —  reduced vs full SOLUTION equivalence
# =============================================================================
#
# Validates that the transition reduction (flatten lags/leads to knowns → MTK
# tearing → genuine vars + sequential steps) yields the SAME solved transition
# path as the non-reduced (full) solve. This is the *solution*-level companion to
# `bench/certify/certify_model.jl` (which checks the Jacobian): here we actually
# run Newton-Raphson both ways on the same shocked exog paths and compare the
# full reconstructed paths variable-by-variable.
#
# Why this matters (the worry it guards against): the reduction treats every
# lag/lead as a known constant when deciding which variables are sequential. That
# discards lead/lag structure, so in principle a variable could be wrongly
# sequentialized, a genuine cross-period coupling could be dropped, or an
# extracted sequential-RHS could fail to reconstruct the true sequence. If any of
# those happened, the reduced IRF would diverge from the full IRF somewhere along
# the path. This test asserts they agree to Newton tolerance for every corpus
# model — turning the 2026-06-06 OneAsset/TwoBeta spot-check into a standing
# guarantee.
#
# Method (per model):
#   1. build + steady states (full EGM build — slow, minutes per HA model).
#   2. shared shocked exog paths via generate_exog_paths.
#   3. REDUCED solve: getSteadyStateJacobianReduced + reduced Newton over genuine
#      vars, then expand_x_full back to all endog.
#   4. FULL solve: getSteadyStateJacobian + full Newton (tr = nothing).
#   5. compare the two full paths; assert max relative diff < TOL.
# Both solves use the same per-variable bounds as `solve_model`, so the comparison
# reflects the production solve path.
#
# The difference floor is Newton tolerance, NOT machine precision: the two solves
# generally halt at slightly different ‖f‖, so the paths agree to ~max(‖f‖)/scale,
# not to 1e-16. A STRUCTURAL reduction bug would instead produce an O(1) divergence
# — that is what TOL is set to catch.
#
# Models with no reduction (no sequential steps) are reported as TRIVIAL: the
# reduced and full search vectors coincide, so there is nothing to compare.
#
# This is a VALIDATION/TEST script. It does NOT modify any src/ files and is
# deliberately NOT wired into runtests.jl (the :slow tagging + Pkg.test sandbox
# do not cooperate under this Test.jl version).
# Run directly (note: the project requires Julia 1.11/1.12 — the launcher, not a
# stale 1.9 on PATH):
#
#   cd <repo root>
#   JULIA_LOAD_PATH="@:@stdlib" julia --project=. --startup-file=no \
#       test/reduction_solution_equivalence.jl
# =============================================================================

using Helix
using Printf

import Helix: build_model_from_yaml, get_SteadyStates, build_transition_reduction,
              getSteadyStateJacobianReduced, getSteadyStateJacobian,
              generate_exog_paths,
              NewtonRaphsonHANK, expand_x_full, _map_solver, vars_of_type

# -----------------------------------------------------------------------------
# Configuration
# -----------------------------------------------------------------------------

const CORPUS = [
    (name = "OLG_3period",     path = "test/models/olg/OLG_3period.yaml"),
    (name = "KrusellSmith",    path = "test/models/krusell_smith/KrusellSmith_compiled.yaml"),
    (name = "NK_RANK",         path = "test/models/nk_rank/NK_RANK.yaml"),
    (name = "OneAssetHANK",    path = "test/models/one-asset-hank/OneAsset_compiled.yaml"),
    (name = "TwoBeta_KS",      path = "test/models/two-beta/TwoBeta_KS.yaml"),
    (name = "LaborSearchHANK", path = "test/models/labor-search-hank/LaborSearchHank_compiled.yaml"),
]

# Pass threshold on the RELATIVE path difference. Newton-tolerance differences sit
# many orders of magnitude below this; a structural reduction bug produces O(1).
const TOL = 1e-5

# -----------------------------------------------------------------------------
# Per-variable bounds, replicating solve_model's extraction so the two solves run
# under the same constraints production uses.
# -----------------------------------------------------------------------------

function bounds_for(spec, search_keys)
    lb = Float64[get(spec.ss_initial.lower_bounds, k, -Inf) for k in search_keys]
    ub = Float64[get(spec.ss_initial.upper_bounds, k, +Inf) for k in search_keys]
    has = any(isfinite, lb) || any(isfinite, ub)
    return (has ? lb : nothing), (has ? ub : nothing)
end

# -----------------------------------------------------------------------------
# Per-model comparison
# -----------------------------------------------------------------------------

function compare_model(name, path)
    println("\n" * "="^78)
    println("MODEL: $name   ($path)")
    println("="^78)
    t0 = time()

    spec = build_model_from_yaml(path)
    ssi, sse, mod = get_SteadyStates(spec)
    tr   = build_transition_reduction(spec)
    n_e  = mod.compspec.n_endog
    T1   = mod.compspec.T - 1
    endog = collect(vars_of_type(mod, :endogenous))

    genuine = tr.genuine_var_keys
    seqvars = [s.var for s in tr.sequential_steps]
    @printf("  reduction: genuine(%d)=%s  seq(%d)=%s\n",
            length(genuine), string(genuine), length(seqvars), string(seqvars))

    if isempty(tr.sequential_steps)
        println("  TRIVIAL: no sequential steps — reduced solve == full solve by construction.")
        return (name = name, trivial = true, ok = true, max_abs = 0.0, max_rel = 0.0,
                conv_r = true, conv_f = true, n_g = n_e, n_e = n_e, time = time() - t0)
    end

    exog = generate_exog_paths(mod, T1)   # shared shocked paths

    # --- REDUCED solve over genuine vars, reconstructed to full path ---
    lb_r, ub_r = bounds_for(spec, genuine)
    Jr  = getSteadyStateJacobianReduced(sse, mod, tr)
    x0r = Helix._flat_x0(mod, tr, sse)
    rr  = NewtonRaphsonHANK(x0r, Jr, exog, mod, ssi, sse;
                            solver = _map_solver(spec.solver), tr = tr, lb = lb_r, ub = ub_r)
    xr  = expand_x_full(rr.x, exog, mod, tr, ssi, sse)

    # --- FULL solve over all endog (no reduction) ---
    lb_f, ub_f = bounds_for(spec, collect(endog))
    Jf  = getSteadyStateJacobian(sse, mod)
    x0f = Helix._flat_x0(mod, nothing, sse)
    rf  = NewtonRaphsonHANK(x0f, Jf, exog, mod, ssi, sse;
                            solver = _map_solver(spec.solver), tr = nothing, lb = lb_f, ub = ub_f)
    xf  = rf.x

    @printf("  REDUCED: conv=%s iters=%d  ‖f‖=%.2e   (n_g=%d)\n",
            rr.converged, rr.n_iterations, rr.final_residual, length(genuine))
    @printf("  FULL   : conv=%s iters=%d  ‖f‖=%.2e   (n_e=%d)\n",
            rf.converged, rf.n_iterations, rf.final_residual, n_e)

    max_abs = maximum(abs.(xr .- xf))
    scale   = max(1e-12, maximum(abs.(xf)))
    max_rel = max_abs / scale
    ok = rr.converged && rf.converged && max_rel < TOL
    @printf("  >>> max|x_reduced - x_full| = %.3e   (rel %.3e)   %s\n",
            max_abs, max_rel, ok ? "✓ MATCH" : "✗ DIVERGE")

    # per-variable worst over the path
    errv = zeros(n_e)
    for t in 1:T1, v in 1:n_e
        errv[v] = max(errv[v], abs(xr[(t-1)*n_e + v] - xf[(t-1)*n_e + v]))
    end
    println("  per-variable max|Δ| over the path:")
    for (v, k) in enumerate(endog)
        tag = k in seqvars ? " (seq)" : (k in genuine ? " (genuine)" : "")
        @printf("    %-8s %.2e%s\n", k, errv[v], tag)
    end

    return (name = name, trivial = false, ok = ok, max_abs = max_abs, max_rel = max_rel,
            conv_r = rr.converged, conv_f = rf.converged,
            n_g = length(genuine), n_e = n_e, time = time() - t0)
end

# -----------------------------------------------------------------------------
# Driver
# -----------------------------------------------------------------------------

function main()
    println("Helix reduced-vs-full SOLUTION equivalence harness")
    println("TOL (relative) = ", TOL)

    results = Any[]
    t0 = time()
    for m in CORPUS
        r = try
            compare_model(m.name, m.path)
        catch e
            msg = sprint(showerror, e)
            @printf("\n  !! MODEL %s ERRORED: %s\n", m.name, first(msg, 500))
            (name = m.name, trivial = false, ok = false, max_abs = NaN, max_rel = NaN,
             conv_r = false, conv_f = false, n_g = 0, n_e = 0, time = NaN)
        end
        push!(results, r)
    end
    total = time() - t0

    println("\n\n" * "#"^84)
    println("SUMMARY  (reduced solve path  vs  full solve path)")
    println("#"^84)
    @printf("%-16s | %-5s | %-9s | %-11s | %-7s | %-6s\n",
            "model", "n_g/n_e", "max_rel", "converged r/f", "status", "time(s)")
    println("-"^84)
    all_ok = true
    for r in results
        all_ok &= r.ok
        status = r.trivial ? "TRIVIAL" : (r.ok ? "MATCH" : "DIVERGE")
        @printf("%-16s | %2d/%-3d | %-9s | %-11s | %-7s | %6.1f\n",
                r.name, r.n_g, r.n_e,
                isnan(r.max_rel) ? "ERR" : @sprintf("%.2e", r.max_rel),
                "$(r.conv_r)/$(r.conv_f)", status, isnan(r.time) ? 0.0 : r.time)
    end
    println("-"^84)
    @printf("TOTAL: %.1fs (%.1f min)   OVERALL: %s\n",
            total, total / 60, all_ok ? "✓ ALL MATCH" : "✗ FAILURES")

    exit(all_ok ? 0 : 1)
end

main()
