# Leaky-path JVP regression (merge blocker #2 close-out, 2026-07-07).
#
# HISTORY: session 10c reported a ForwardDiff Dual MethodError through the leaky
# (Regime C / sub-stochastic Π) household path, which would block the :gmres and
# :richardson inner solvers — whose refresh IS the JVP — on every OLG/lifecycle
# model. Session 11 could not reproduce the throw anywhere and validated the JVP
# against the analytic transition Jacobian on a life-cycle model to cos = 1.0. This test locks
# the property in on the canonical leaky model (OLG_3period: 3 cohorts, zero
# terminal Leslie row, entry reinjection). Leaky dims force the BRANCHING EGM
# compiler, so this exercises the leaky × branching × Dual combination — the
# exact operation NewtonRaphsonHANK's JVP-based solvers perform each iteration.
#
# Assertions:
#   (1) Helix.JVP(f, x0, v) through the leaky path does not throw and is finite
#       (the historical failure mode was a MethodError from a Dual hitting a
#       typed container);
#   (2) it equals the central-FD directional derivative of the SAME unreduced
#       residual (measured: rel ≈ 5e-9 at h = 1e-5; tolerance leaves 100×
#       headroom for grid/VFI noise).
#
# The unreduced residual is deliberate: the reduced transition path has a known
# incorrect-Jacobian bug (merge blocker #4), so nothing here may depend on it.

@testset "JVP — leaky (Regime C) path regression, OLG_3period" begin
    olg_yaml = joinpath(@__DIR__, "models", "olg", "OLG_3period.yaml")
    spec = build_model_from_yaml(olg_yaml)
    ss   = get_steady_state(spec; ss_reduction = false)
    mod, ssi, sse = ss.model, ss.ss_initial, ss.ss_ending
    @test ss.diagnostics.initial.converged

    T1 = mod.compspec.T - 1
    endog_keys  = collect(Helix.vars_of_type(mod, :endogenous))
    exog_paths  = Helix.generate_exog_paths(mod, T1)
    residual_fn = Helix.build_residual_fn(mod, ssi, sse; tr = nothing)
    f(x) = residual_fn(x, exog_paths)
    x0 = repeat(Float64[ssi.vars[k] for k in endog_keys], T1)

    rng = Random.MersenneTwister(2026)          # fixed direction — deterministic test
    v = randn(rng, length(x0)); v ./= norm(v)

    # (1) the historical regression: this call is exactly what :gmres/:richardson
    # evaluate every inner iteration; it must not throw through the leaky path.
    jv = Vector{Float64}(Helix.JVP(f, x0, v))
    @test all(isfinite, jv)
    @test norm(jv) > 0.1                        # non-degenerate direction

    # (2) correctness against the central-FD oracle on the same residual.
    h  = 1e-5
    fd = (Vector{Float64}(f(x0 .+ h .* v)) .- Vector{Float64}(f(x0 .- h .* v))) ./ (2h)
    @test dot(jv, fd) / (norm(jv) * norm(fd)) > 1 - 1e-9
    @test norm(jv .- fd) / norm(fd) < 1e-6
end
