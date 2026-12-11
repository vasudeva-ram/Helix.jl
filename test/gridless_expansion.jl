# Gridless-ESV expansion backend (WS-B Phase A, 2026-07-25).
# End-to-end: a two-type firm block with a gridless ESV `k` compiles into
# per-state aggregate equations (v1.0 "stack into the outer Newton" backend,
# Docs/exog_only_het_block_design.md §3) and the SS matches the analytic
# solution k_z = (α·A_z/(R-1+δ))^(1/(1-α)) per type.

@testset "Gridless expansion — two-type firm toy, analytic SS" begin
    toy = joinpath(@__DIR__, "GridlessFirmToy.yaml")
    spec = build_model(toy)

    # No gridded block → household machinery absent; block became equations.
    @test is_rank(spec)

    vnames = Set(var_names(spec))
    for v in (:k__lo, :k__hi, :Vk__lo, :Vk__hi, :y__lo, :y__hi,
              :d__lo, :d__hi, :i__lo, :i__hi, :K, :Y_agg, :KY)
        @test v in vnames
    end

    ssr = get_steady_state(spec)
    ssi = ssr.ss_initial

    α, δ, R = 0.3, 0.1, 1.05
    ω  = (0.6, 0.4)
    A  = (1.0, 1.2)
    k_lo = (α * A[1] / (R - 1 + δ))^(1 / (1 - α))
    k_hi = (α * A[2] / (R - 1 + δ))^(1 / (1 - α))
    K  = ω[1] * k_lo + ω[2] * k_hi
    Y  = ω[1] * A[1] * k_lo^α + ω[2] * A[2] * k_hi^α

    @test isapprox(ssi.vars.k__lo, k_lo;  atol = 1e-8)
    @test isapprox(ssi.vars.k__hi, k_hi;  atol = 1e-8)
    @test isapprox(ssi.vars.Vk__lo, R;    atol = 1e-8)   # FOC binds: Vk = R
    @test isapprox(ssi.vars.Vk__hi, R;    atol = 1e-8)
    @test isapprox(ssi.vars.K,     K;     atol = 1e-8)   # Σ = ω-weighted sum
    @test isapprox(ssi.vars.Y_agg, Y;     atol = 1e-8)
    @test isapprox(ssi.vars.KY,    K / Y; atol = 1e-8)   # aggregate coupling
    @test isapprox(ssi.vars.i__lo, δ * k_lo; atol = 1e-8)  # SS investment = δk
end
