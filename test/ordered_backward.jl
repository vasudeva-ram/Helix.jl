# test/ordered_backward.jl — ordered backward pass over nilpotent exogenous
# dims (src/OrderedBackward.jl; design: Docs/olg_ordered_pass_plan.md).
#
# Fast tests: eligibility detector units (hand-built dims, no model build) and
# the slice-expectation algebra against the full Kronecker product.

@testset "OrderedBackward" begin
    HD = Helix.HeterogeneityDimension

    leslie(n; g = 0.0) = (p, v) -> [Float64(j == i + 1) / (1 + g) for i in 1:n, j in 1:n]
    dim_j  = HD(:exogenous, 4, collect(1.0:4.0), leslie(4))
    dim_e  = HD(:exogenous, 3, [0.5, 1.0, 2.0],
                (p, v) -> [0.8 0.2 0.0; 0.1 0.8 0.1; 0.0 0.2 0.8])
    dim_a  = HD(:endogenous, 5, collect(range(0.0, 1.0, 5)), nothing)

    @testset "detector: eligibility conditions" begin
        # OLG-style: ergodic e × nilpotent j ⇒ eligible on j, terminal-first topo.
        plan = detect_ordered_plan((a = dim_a, e = dim_e, j = dim_j),
                                   NamedTuple(), NamedTuple())
        @test plan !== nothing
        @test plan.dim == :j
        @test plan.topo == [4, 3, 2, 1]
        @test plan.n_cols == 3 && plan.n_e_joint == 12
        @test plan.cols[2] == [4, 5, 6]              # stride n_e, contiguous
        @test plan.succ[1] == [(2, 1.0)] && isempty(plan.succ[4])

        # Deflated Leslie (population growth): weights carry 1/(1+n_pop).
        dim_jn = HD(:exogenous, 4, collect(1.0:4.0), leslie(4; g = 0.01))
        plan_n = detect_ordered_plan((a = dim_a, e = dim_e, j = dim_jn),
                                     NamedTuple(), NamedTuple())
        @test plan_n !== nothing && plan_n.succ[1][1][2] ≈ 1 / 1.01

        # LEAKY IS NOT SUFFICIENT: an exit hazard (substochastic but with
        # self-loops — heterogeneous-firm exit) must be rejected.
        dim_exit = HD(:exogenous, 3, [1.0, 2.0, 3.0],
                      (p, v) -> [0.85 0.05 0.0; 0.05 0.85 0.05; 0.0 0.05 0.85])
        @test detect_ordered_plan((a = dim_a, x = dim_exit),
                                  NamedTuple(), NamedTuple()) === nothing

        # Ergodic-only models: ineligible.
        @test detect_ordered_plan((a = dim_a, e = dim_e),
                                  NamedTuple(), NamedTuple()) === nothing

        # A vars_nt-dependent (genuinely dynamic) kernel: rejected by the
        # two-point constancy test even though its pattern is nilpotent.
        dim_dyn = HD(:exogenous, 3, [1.0, 2.0, 3.0],
                     (p, v) -> [0.0 (0.5 + 0.1 * v.x) 0.0; 0.0 0.0 0.5; 0.0 0.0 0.0])
        @test detect_ordered_plan((a = dim_a, d = dim_dyn),
                                  NamedTuple(), (; x = 1.0)) === nothing

        # Multiple eligible nilpotent dims: the LARGER wins.
        dim_j2 = HD(:exogenous, 6, collect(1.0:6.0), leslie(6))
        plan2  = detect_ordered_plan((a = dim_a, j = dim_j, k = dim_j2),
                                     NamedTuple(), NamedTuple())
        @test plan2 !== nothing && plan2.dim == :k && plan2.n_slices == 6
    end

    @testset "terminal-first topological order" begin
        # Permuted DAG: 3 → 1 → 2 (state 2 terminal).
        P = [false true false; false false false; true false false]
        @test Helix._terminal_first_order(P) == [2, 1, 3]
        # Cycle ⇒ nothing; self-loop ⇒ nothing.
        @test Helix._terminal_first_order([false true; true false]) === nothing
        @test Helix._terminal_first_order([true false; true false]) === nothing
    end

    @testset "slice expectation ≡ full Kronecker product" begin
        plan = detect_ordered_plan((a = dim_a, e = dim_e, j = dim_j),
                                   NamedTuple(), NamedTuple())
        Qe = dim_e.trans_fn(NamedTuple(), NamedTuple())
        Qj = dim_j.trans_fn(NamedTuple(), NamedTuple())
        Π_joint = kron(Qj, Qe)                       # first dim innermost
        V = reshape(sin.(1.0:60.0), 5, 12)           # deterministic, no RNG
        E_full = V * Π_joint'
        for v in 1:4
            E_slice = zeros(5, 3)
            for (u, w) in plan.succ[v]
                E_slice .+= w .* (V[:, plan.cols[u]] * plan.Π_others_t)
            end
            @test maximum(abs.(E_slice .- E_full[:, plan.cols[v]])) < 1e-14
        end
    end

    @testset "ineligible model: dispatch is a no-op (fast, ergodic-only)" begin
        yaml = joinpath(@__DIR__, "OneAsset_Test.yaml")
        spec = build_model_from_yaml(yaml)
        @test detect_ordered_plan(spec.heterogeneity, spec.known_params,
                                  NamedTuple{var_names(spec)}(
                                      Tuple(1.0 for _ in var_names(spec)))) === nothing
        # And with mode :on the residual path still works (falls through to
        # production; HX-SS-ORDERED-INELIGIBLE goes to the log only).
        setup = Helix._ss_probe_setup(spec, spec.ss_initial, "ord-ineligible")
        Helix.set_ordered_backward!(:on)
        try
            F = setup.resid(setup.p0)
            @test all(isfinite, F)
        finally
            Helix.set_ordered_backward!(nothing)
        end
    end
end
