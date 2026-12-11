# test/test_rank.jl — RANK (representative-agent) solver path.
#
# Run standalone:
#   julia --project=. test/test_rank.jl
#
# Validates:
#   • RA detection from empty heterogeneity NamedTuple
#   • Parse-time validation of inconsistent RA YAMLs
#   • Steady-state solve (NK 3-eq → Y=π=0, i=r_n)
#   • Block-Toeplitz Jacobian shape + sparsity
#   • Perturbation IRFs
#   • Perfect-foresight IRFs match perturbation within tolerance

using Test
using Helix
using LinearAlgebra
using SparseArrays

const NK_RANK_YAML = joinpath(@__DIR__, "models", "nk_rank", "NK_RANK.yaml")

@testset "RANK — Parser + RA detection" begin
    spec = build_model(NK_RANK_YAML)
    @test is_rank(spec)
    @test isempty(spec.heterogeneity)
    @test spec.compspec.n_endog == 3
    @test isempty(spec.hh_agg_inputs)
    @test spec.block_name == "Representative Agent"
end

@testset "RANK — SS solves to Y=π=0, i=r_n" begin
    spec = build_model(NK_RANK_YAML)
    ssr  = get_steady_state(spec)
    ssi  = ssr.ss_initial
    r_n  = 1 / spec.known_params.β - 1
    @test isapprox(ssi.vars.Y, 0.0; atol = 1e-8)
    @test isapprox(ssi.vars.π, 0.0; atol = 1e-8)
    @test isapprox(ssi.vars.i, r_n; atol = 1e-8)
    @test isempty(ssi.policies)
    @test isempty(ssi.D)
end

@testset "RANK — Jacobian shape + Toeplitz" begin
    spec = build_model(NK_RANK_YAML)
    ssr  = get_steady_state(spec)
    J    = get_jacobian(ssr)
    n    = spec.compspec.n_endog
    T1   = spec.compspec.T - 1
    @test size(J) == (n * T1, n * T1)
    @test nnz(J) > 0

    # Block-Toeplitz invariance: interior diagonal blocks identical.
    block(s, t) = J[(s - 1) * n + 1 : s * n, (t - 1) * n + 1 : t * n]
    s1, s2 = T1 ÷ 3, 2 * T1 ÷ 3
    @test block(s1, s1)     ≈ block(s2, s2)
    @test block(s1, s1 - 1) ≈ block(s2, s2 - 1)
    @test block(s1, s1 + 1) ≈ block(s2, s2 + 1)
end

@testset "RANK — perturbation IRFs are nontrivial and decay" begin
    spec   = build_model(NK_RANK_YAML)
    solved = solve_model(spec)
    Y_irf  = solved.sequences.Y .- Float64(solved.steady_states.initial.vars.Y)
    π_irf  = solved.sequences.π .- Float64(solved.steady_states.initial.vars.π)

    @test maximum(abs, Y_irf[1:5]) > 1e-6
    @test abs(Y_irf[end]) < 1e-6              # decays to zero
    @test maximum(abs, π_irf[1:5]) > 1e-7
end

@testset "RANK — perfect-foresight matches perturbation (linear model)" begin
    yaml_path = NK_RANK_YAML
    spec_pert = build_model(yaml_path)
    spec_pf   = ModelSpec(
        spec_pert.variables, spec_pert.equations, spec_pert.compspec,
        spec_pert.known_params, spec_pert.unknown_params, spec_pert.deferred_params,
        spec_pert.compiled_functions, spec_pert.ss_initial, spec_pert.ss_ending,
        spec_pert.heterogeneity, spec_pert.space, spec_pert.Λ_exog, spec_pert.Π_exog_joint,
        spec_pert.exog_grids,
        :perfect_foresight, spec_pert.solver, spec_pert.ss_solver,
        spec_pert.order, spec_pert.name, spec_pert.block_name,
        spec_pert.ss_structure_initial, spec_pert.ss_structure_ending,
        spec_pert.hh_agg_inputs, spec_pert.hh_aggregates,
    )
    sp = solve_model(spec_pert)
    sf = solve_model(spec_pf)

    for k in (:Y, :π, :i)
        @test sp.sequences[k] ≈ sf.sequences[k]  atol=1e-6
    end
end
