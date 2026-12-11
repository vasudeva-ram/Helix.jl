# Sugar equality (WS-B validation plan, design doc §5): the gridless het-block
# surface is pure sugar over hand-written aggregate equations — so a model
# written BOTH ways must solve identically. The killer regression only
# validates the identical-types (symmetric) slice; this test uses ASYMMETRIC
# types (A = 1.0 vs 1.2), so per-type minting, attribute substitution, the
# envelope shift+substitute, and Σ-weighting are each pinned against a
# hand-written ground truth with nothing hidden by symmetry.

@testset "Sugar equality — hand-expanded ≡ gridless-compiled (toy)" begin
    toy = build_model(joinpath(@__DIR__, "GridlessFirmToy.yaml"))
    man = build_model(joinpath(@__DIR__, "GridlessFirmToy_manual.yaml"))

    # Same variable universe (the expansion mints exactly the hand-declared set)
    @test Set(var_names(toy)) == Set(var_names(man))
    @test length(toy.equations) == length(man.equations)

    ss_toy = get_steady_state(toy).ss_initial.vars
    ss_man = get_steady_state(man).ss_initial.vars

    worst = 0.0
    for k in keys(ss_toy)
        @test haskey(ss_man, k)
        Δ = abs(ss_toy[k] - ss_man[k])
        worst = max(worst, Δ)
        @test isapprox(ss_toy[k], ss_man[k]; atol = 1e-9)
    end
    @info "sugar-equality worst SS deviation: $worst"
end
