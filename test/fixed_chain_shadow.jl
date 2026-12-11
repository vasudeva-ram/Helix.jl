# `fixed:` expression chains must never let an unresolved model name fall
# through to a Julia global of the same name. `I` is LinearAlgebra.I, `π` is
# Base.pi, and Float64(...) converts both silently, so a chain that mentioned
# investment `I` or inflation `π` before that entry resolved (dictionary
# order) was evaluated against the wrong object (2026-09-22, a two-asset model
# calibration: mc = −0.035, α = −10.5, Z_ss = 3e10 with no error). The
# evaluator now throws UndefVarError for any bare value-position name not in
# the context, which the multi-pass resolver treats as "not yet".

@testset "fixed: chain — unresolved names defer, never shadow Julia globals" begin
    ev = Helix._eval_expr_with_context
    # The two globals that bit, plus a plain unknown.
    @test_throws UndefVarError ev("δ * I", Dict(:δ => 0.02))
    @test_throws UndefVarError ev("2 * π", Dict{Symbol,Float64}())
    @test_throws UndefVarError ev("ℯ + 1", Dict{Symbol,Float64}())
    @test_throws UndefVarError ev("x + y", Dict(:x => 1.0))
    # Once in the context they are ordinary numbers.
    @test ev("δ * I", Dict(:δ => 0.02, :I => 10.0)) == 0.2
    @test ev("2 * π", Dict(:π => 0.0)) == 0.0
    # Callee names and literals still resolve in the module.
    @test ev("exp(x)", Dict(:x => 0.0)) == 1.0
    @test ev("log(1 + r)", Dict(:r => 0.0)) == 0.0
    @test ev("Inf", Dict{Symbol,Float64}()) == Inf
    @test ev("-x", Dict(:x => 2.0)) == -2.0

    # The whole chain, order-independent: D references I, x references π.
    known  = Dict{Symbol,Float64}(:δ => 0.02)
    fixed  = Dict{Any,Any}("K" => 10.0, "I" => "δ * K", "Y" => 1.0,
                           "D" => "Y - I", "π" => 0.0, "x" => "2 * π + D")
    spec   = Dict{Any,Any}("fixed" => fixed, "guesses" => Dict{Any,Any}())
    ss     = Helix._parse_ss_spec(spec, known, Set([:K, :I, :Y, :D, :π, :x]), Set{Symbol}())
    @test ss.fixed[:I] == 0.2
    @test ss.fixed[:D] == 0.8
    @test ss.fixed[:x] == 0.8

    # A genuine cycle / missing reference is still reported.
    bad = Dict{Any,Any}("fixed" => Dict{Any,Any}("a" => "b + 1", "b" => "a + 1"),
                        "guesses" => Dict{Any,Any}())
    @test_throws ErrorException Helix._parse_ss_spec(bad, known, Set([:a, :b]), Set{Symbol}())
end
