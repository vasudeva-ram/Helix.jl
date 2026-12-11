# Steady-state diagnostics (src/GeneralStructures.jl SSDiagnostics, src/SteadyState.jl
# find_ss/get_SteadyStates, src/PostProcess.jl ss_svd).
#
# find_ss / get_steady_state capture an SSDiagnostics bundle AT the point the solver
# reached — converged or floored — and ss_svd CONSUMES it (no re-solving, no residual
# duplication). This guards: the 3-value return + back-compat destructuring; the
# never-throw (strict=false) default with a `converged` flag; the reproducible
# residual closure; and ss_svd reading the captured point.

@testset "SS diagnostics — converged (NK_RANK)" begin
    nk_dir = joinpath(@__DIR__, "models", "nk_rank")
    spec   = build_model_from_yaml(joinpath(nk_dir, "NK_RANK.yaml"))

    # find_ss now returns (SteadyState, unknown_param_vals, SSDiagnostics). The old
    # 2-value destructuring must still work (Julia ignores the extra element).
    ss2, upv2 = find_ss(spec, spec.ss_initial, "compat")
    @test upv2 isa NamedTuple
    @test haskey(ss2.vars, :Y)

    ss3, _, diag = find_ss(spec, spec.ss_initial, "diag")
    @test diag isa SSDiagnostics
    @test diag.converged
    @test diag.resid_norm < 1e-6
    @test length(diag.unknowns)  == length(diag.point)
    @test length(diag.eq_labels) == length(diag.eq_indices)

    # get_steady_state carries the diagnostics for both steady states.
    ss = get_steady_state(spec)
    @test ss.diagnostics.initial isa SSDiagnostics
    @test ss.diagnostics.initial.converged
    @test ss.diagnostics.ending.converged

    # The residual closure is REPRODUCIBLE: identical output across calls (warm-start
    # reset), and it reproduces the recorded residual norm at the captured point.
    d = ss.diagnostics.initial
    @test d.residual(d.point) == d.residual(d.point)
    @test isapprox(norm(d.residual(d.point)), d.resid_norm; atol = 1e-10)

    # ss_svd consumes the bundle (no re-solve) and returns a labelled spectrum.
    r = ss_svd(ss; verbose = false)
    @test all(isfinite, r.S.S)
    @test length(r.S.S)     == min(size(r.J)...)
    @test length(r.unknowns) == size(r.J, 2)
    @test length(r.eq_labels) == size(r.J, 1)
    @test r.converged
end

@testset "SS diagnostics — floored, never throws (NK_RANK bounded)" begin
    nk_dir = joinpath(@__DIR__, "models", "nk_rank")
    # π is bounded away from its true SS value ⇒ the solver floors at ‖F‖ ≈ 0.15.
    spec = build_model_from_yaml(joinpath(nk_dir, "NK_RANK_floored.yaml"))

    # strict=false (the default): NEVER throws — returns the floored point flagged
    # not-converged, with a full diagnostics bundle.
    ss = get_steady_state(spec)
    @test !ss.diagnostics.initial.converged
    @test ss.diagnostics.initial.resid_norm > 1e-3

    # strict=true restores fail-fast.
    @test_throws Exception get_steady_state(spec; strict = true)

    # ss_svd still works at the floored point (this is the whole point of the feature).
    r = ss_svd(ss; verbose = false)
    @test all(isfinite, r.S.S)
    @test !r.converged
end
