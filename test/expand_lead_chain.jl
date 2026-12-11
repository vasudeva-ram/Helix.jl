# `expand_x_full` on a self-lead sequential step at a long horizon.
# `rstar = rstar(+1)` (a constant pinned by its terminal condition) is
# sequentialised by the transition reducer; resolving it at t = 1 used to
# recurse to the horizon before memoising anything, one Dual-typed frame per
# period — a StackOverflowError at T = 800 on a two-asset model
# (2026-09-22). The fix evaluates lead-reading steps horizon-first.
# NK_RANK_leadchain.yaml is NK_RANK.yaml with that intercept at T = 3000.

@testset "expand_x_full — self-lead sequential step at T = 3000 (NK_RANK_leadchain)" begin
    yaml   = joinpath(@__DIR__, "models", "nk_rank", "NK_RANK_leadchain.yaml")
    spec   = build_model(yaml)
    solved = solve_model(spec)                        # perturbation, RANK: seconds
    @test solved isa Helix.SolvedModel
    r_n = 1 / 0.99 - 1
    rstar = solved.sequences.rstar
    @test length(rstar) >= 2999
    @test maximum(abs.(rstar .- r_n)) < 1e-9          # the constant is the terminal value everywhere
    @test all(isfinite, solved.sequences.Y)
    @test abs(solved.sequences.Y[1]) > 0               # the monetary shock moved output on impact
    @test abs(solved.sequences.Y[end]) < 1e-6          # and the path returns to the steady state
end
