# Multi-exog-dim gridless blocks (2026-07-28): the block state space is the
# cartesian PRODUCT of its exog dims — labels "_"-composed, joint weights the
# OUTER PRODUCT of per-dim equilibrium_distributions (independence convention;
# bundle attributes on ONE dim for correlated weights), identity checked per
# Kronecker factor, dynamic transition matrices rejected. This is the
# 19-NAICS × 2-legal-type pattern the framework's pitch rests on, in miniature.

@testset "Gridless multi-exog-dim" begin
    mkdim(var, vec, dist, labels; trans = "[1.0 0.0; 0.0 1.0]") =
        Dict("state" => var, "type" => "exogenous",
             "grid" => vec, "transition" => trans,
             "equilibrium_distribution" => dist, "labels" => labels)
    mkblock(dims...) = Dict(
        "agent_name" => "T",
        "state_spec" => [Dict("state" => "k(-1)", "type" => "endogenous",
                              "envelope_var" => "Vk",
                              "envelope_condition" => "Vk = α*A_z*k(-1)^(α-1) + 1 - δ"),
                         dims...],
        "policies"  => [Dict("policy" => "k", "expression" => "R*χ_f = Vk(+1)")],
        "aggregates" => [Dict("aggregate_var" => "K", "expression" => "K = Σ(k)")])
    params = Set{Symbol}([:α, :δ, :R])
    pctx   = Dict{Symbol,Float64}()
    dimA   = mkdim("A_z", [1.0, 1.2], [0.6, 0.4], ["lo", "hi"])
    dimF   = mkdim("χ_f", [1.0, 1.1], [0.5, 0.5], ["a", "b"])

    @testset "product expansion: labels, weights, per-state attrs" begin
        gl = Helix._expand_gridless_block(mkblock(dimA, dimF), params, pctx)
        vnames = Set(String(v["variable"]) for v in gl.endog_var_dicts)
        for lbl in ("lo_a", "hi_a", "lo_b", "hi_b")
            @test "k__$lbl" in vnames && "Vk__$lbl" in vnames
        end
        # joint weights = outer product, all four in the Σ equation
        Σeq = only(e for e in gl.eq_dicts if occursin("K =", e["expression"]))
        for w in ("0.3", "0.2")
            @test occursin(w, Σeq["expression"])
        end
        # per-state attrs from the owning dim's coordinate: the hi_b FOC
        # carries A_z = 1.2 (envelope substitution) and χ_f = 1.1
        foc_hib = only(e for e in gl.eq_dicts
                       if endswith(e["description"], "policy") &&
                          occursin("k__hi_b", e["expression"]))
        @test occursin("1.2", foc_hib["expression"])
        @test occursin("1.1", foc_hib["expression"])
    end

    @testset "guards" begin
        # identity checked per factor
        bad = mkdim("A_z", [1.0, 1.2], [0.6, 0.4], ["lo", "hi"];
                    trans = "[0.9 0.1; 0.1 0.9]")
        @test_throws "exactly the identity matrix, and it is not" Helix._expand_gridless_block(
            mkblock(bad, dimF), params, pctx)
        # dynamic transition matrices rejected — two routes, both loud:
        # with equilibrium_distribution, the dim builder itself refuses the
        # combination (a dynamic Π moves its own marginal);
        dyn = mkdim("A_z", [1.0, 1.2], [0.6, 0.4], ["lo", "hi"];
                    trans = "[1-s s; s 1-s]")
        @test_throws "cannot also be pinned" Helix._expand_gridless_block(
            mkblock(dyn, dimF), params, pctx)
        # without it, the gridless parse-time evaluation check fires.
        dyn_nodist = Dict(k => v for (k, v) in dyn if k != "equilibrium_distribution")
        @test_throws "this one reads model variables" Helix._expand_gridless_block(
            mkblock(dyn_nodist, dimF), params, pctx)
        # attribute names unique across dims
        dup = mkdim("A_z", [7.0, 8.0], [0.5, 0.5], ["x", "y"])
        @test_throws "more than one exogenous dimension" Helix._expand_gridless_block(
            mkblock(dimA, dup), params, pctx)
        # composed-label collisions are loud
        d1 = mkdim("A_z", [1.0, 1.2], [0.6, 0.4], ["p", "p_q"])
        d2 = mkdim("χ_f", [1.0, 1.1], [0.5, 0.5], ["q_r", "r"])
        @test_throws "labels" Helix._expand_gridless_block(
            mkblock(d1, d2), params, pctx)
    end

    @testset "2D toy solves to the analytic per-joint-type SS" begin
        spec = build_model(joinpath(@__DIR__, "GridlessFirmToy2D.yaml"))
        ssi  = get_steady_state(spec).ss_initial
        α, δ, R = 0.3, 0.1, 1.05
        A  = Dict("lo" => 1.0, "hi" => 1.2)
        χ  = Dict("a" => 1.0, "b" => 1.1)
        w  = Dict("lo" => 0.6, "hi" => 0.4)
        wf = Dict("a" => 0.5, "b" => 0.5)
        K = 0.0
        for z in ("lo", "hi"), f in ("a", "b")
            k = (α * A[z] / (R * χ[f] - 1 + δ))^(1 / (1 - α))
            @test isapprox(ssi.vars[Symbol("k__$(z)_$(f)")], k; atol = 1e-8)
            @test isapprox(ssi.vars[Symbol("Vk__$(z)_$(f)")], R * χ[f]; atol = 1e-8)
            K += w[z] * wf[f] * k
        end
        @test isapprox(ssi.vars.K, K; atol = 1e-8)
    end
end
