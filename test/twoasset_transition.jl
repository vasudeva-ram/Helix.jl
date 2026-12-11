# twoasset_transition.jl (slow, ~15 min) — the two-asset HANK nonlinear
# transition converges end to end on the production pipeline.
#
# History: this solve had NEVER converged before 2026-08-28. The blocker was the
# transition driver's household warm-start reset (see `_restore_ss_warmstart!`),
# not the model, the Jacobian, or the starting path. With the find_ss warm
# state reinstated and the first-order first step, Newton-GMRES converges in
# 3–4 iterations from the flat MIT-shock path. This test pins that.
using Test, LinearAlgebra
import Helix

@testset "two-asset HANK — nonlinear transition converges (production pipeline)" begin
    yaml = joinpath(@__DIR__, "models", "two-asset-hank", "TwoAsset_compiled.yaml")
    spec = Helix.build_model(yaml)
    @test spec.method === :perfect_foresight
    solved = Helix.solve_model(spec)
    @test solved isa Helix.SolvedModel
    d = solved.diagnostics
    @test d.converged
    @test d.n_iterations <= 6
    @test d.final_residual < spec.compspec.ε
    # sanity on the path: an expansionary monetary shock raises output on impact
    Y = solved.sequences.Y
    @test Y[1] > Y[end] && abs(Y[1] / Y[end] - 1) < 0.02
end
