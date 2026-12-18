# tr_pivot_guard.jl — the transition reducer's zero-pivot guard (2026-09-17),
# the transition twin of F-12 invariant (d). The reducer certifies an isolation
# symbolically; the guard evaluates the inversion coefficient numerically, at
# the F-12 reference point when the reduction is derived and at the solved
# steady state before the Jacobian is built. The Phase B TANK file was the
# repro (the TANK tutorial file, with the same Rotemberg definition, is
# checked below): the goods condition shifted the matching so output was derived from
# the Rotemberg definition `Ψ = c·log(1+π)²·Y`, dividing by log(1+π)² = 0 at
# the zero-inflation steady state (reduced Jacobian entries of 6.8e29).
using Test, LinearAlgebra, SparseArrays
import Helix
import Helix: build_model_from_yaml, build_transition_reduction, get_steady_state

@testset "transition reduction — zero-pivot guard" begin
    @testset "_qr_pivot_degenerate on equation strings" begin
        vset = Set([:Ψ, :π, :Y])
        vals = Dict{Symbol,Float64}(:Ψ => 0.0, :π => 0.0, :Y => 1.0, :κ => 0.1, :μp => 1.2)
        eq   = "Ψ = (μp/(μp - 1)) * (1/(2*κ)) * (log(1 + π)^2) * Y"
        rhsY = "2*Ψ*κ*(μp - 1)/(log(1 + π)^2*μp)"
        rhsΨ = "(μp/(μp - 1)) * (1/(2*κ)) * (log(1 + π)^2) * Y"
        # output from the Rotemberg definition: the coefficient log(1+π)² is zero
        @test Helix._qr_pivot_degenerate(eq, rhsY, :Y, vals, nothing, vset) !== nothing
        # the cost from its own definition: coefficient 1
        @test Helix._qr_pivot_degenerate(eq, rhsΨ, :Ψ, vals, nothing, vset) === nothing
        # away from zero inflation the same inversion is sound
        vals2 = copy(vals); vals2[:π] = 0.02; vals2[:Ψ] = 0.01
        @test Helix._qr_pivot_degenerate(eq, rhsY, :Y, vals2, nothing, vset) === nothing
        # a tiny-but-finite coefficient (the solved steady state's π ≈ 1e-12) is caught too
        vals3 = copy(vals); vals3[:π] = 1e-12; vals3[:Ψ] = 1e-24
        @test Helix._qr_pivot_degenerate(eq, rhsY, :Y, vals3, nothing, vset) === :zero
        # only the shift-0 occurrence is the pivot: the price accumulation and an
        # Euler equation both have shift-0 coefficient 1 even though every shift
        # collapsed together would give 0 at the steady state
        @test Helix._qr_pivot_degenerate("P = P(-1) * (1 + π)", "P(-1) * (1 + π)", :P,
                                         Dict{Symbol,Float64}(:P => 1.0, :π => 0.0), nothing,
                                         Set([:P, :π])) === nothing
        @test Helix._qr_pivot_degenerate("λ = β * (1 + r(+1)) * λ(+1)", "β * (1 + r(+1)) * λ(+1)", :λ,
                                         Dict{Symbol,Float64}(:λ => 2.0, :r => 0.005, :β => 1/1.005),
                                         nothing, Set([:λ, :r])) === nothing
        # an unknown symbol is left alone
        @test Helix._qr_pivot_degenerate(eq, rhsY, :Y, Dict{Symbol,Float64}(:Y => 1.0),
                                         nothing, vset) === nothing
    end

    @testset "Phase B TANK: output is never derived from the Rotemberg definition" begin
        yaml = joinpath(@__DIR__, "..", "tutorials", "tank", "TANK-Tutorial.yaml")
        spec = build_model_from_yaml(yaml)
        tr   = build_transition_reduction(spec)
        rot  = findfirst(eq -> occursin("log(1 + π)^2", eq.text), spec.equations)
        @test rot !== nothing
        @test !any(st -> st.var === :Y && st.eq_idx == rot, tr.sequential_steps)
        ss = get_steady_state(spec)
        J  = Helix.get_jacobian(ss)
        @test maximum(abs, nonzeros(J)) < 1e3
        # the guard leaves nothing degenerate at the solved steady state
        tr2 = build_transition_reduction(spec)
        vals = Dict{Symbol,Float64}(k => Float64(v) for (k, v) in pairs(ss.ending.vars) if v isa Real)
        for (k, v) in pairs(ss.model.params)
            v isa Real && !haskey(vals, k) && (vals[k] = Float64(v))
        end
        scope   = Helix.RuntimeScope(ss.model.params, ss.model.heterogeneity)
        eq_strs = String[String(eq.text) for eq in spec.equations]
        @test isempty(Helix._tr_degenerate_steps(tr2.sequential_steps, eq_strs, vals, scope,
                                                 Helix._tr_var_set(spec)))
    end
end
