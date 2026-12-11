# tr_pert_x0.jl — the perfect-foresight solve starts from the perturbation
# path, and from nothing else (2026-09-17): the perturbation solve always runs,
# its path is Newton's x₀, the ramp and the driver's own first-order first
# step are gone, and the driver factorizes with true partial pivoting and
# verifies the factorization. Phase B NK2 at T = 300 is the regression: its
# perfect-foresight solve failed for a week on a relaxed-pivot factorization
# whose back-solve residual was 1.46, misread as an economic instability.
using Test, LinearAlgebra, SparseArrays
import Helix
import Helix: build_model_from_yaml

const _NK_YAML  = joinpath(@__DIR__, "..", "tutorials", "nk", "NK-Tutorial.yaml")
const _NK2_YAML = joinpath(@__DIR__, "..", "tutorials", "nk2", "NK2-Tutorial.yaml")

function _pf_copy(src)
    dir = mktempdir(); p = joinpath(dir, basename(src))
    write(p, replace(read(src, String), "method: \"perturbation\"" => "method: \"perfect_foresight\""))
    return p
end

@testset "transition — the perturbation path is the starting path" begin
    @testset "NK: the nonlinear solve starts from the first-order path" begin
        spec = build_model_from_yaml(_pf_copy(_NK_YAML))
        sol  = nothing
        path, io = mktemp()
        redirect_stdout(io) do
            sol = Helix.solve_model(spec)
        end
        close(io)
        out = read(path, String)
        @test sol.diagnostics.converged
        @test occursin("Starting path: first-order response", out)
        # continuing an explicit perturbation solve reuses it and lands on the same path
        pert = Helix.solve_model(build_model_from_yaml(_NK_YAML))
        cont = Helix.solve_transition(spec, pert)
        @test cont.diagnostics.converged
        for k in (:Y, :π, :i)
            @test maximum(abs.(cont.sequences[k] .- sol.sequences[k])) < 1e-8
            # the first-order path is close to the nonlinear one on a 25 bp shock
            @test maximum(abs.(pert.sequences[k] .- sol.sequences[k])) <
                  0.05 * max(1e-12, maximum(abs.(sol.sequences[k] .- sol.sequences[k][end])))
        end
    end

    @testset "Phase B NK2 at T = 300 converges (relaxed-pivot factorization regression)" begin
        spec = build_model_from_yaml(_pf_copy(_NK2_YAML))
        sol  = Helix.solve_model(spec)
        @test sol.diagnostics.converged
        @test sol.diagnostics.n_iterations <= 6
        @test maximum(abs.(sol.sequences[:B] .- 2.8)) < 1e-6
    end

    @testset "factorization helpers" begin
        A = sparse([4.0 1.0; 1.0 3.0])
        F = Helix._lu_partial_pivot(A)
        @test Helix._lu_backsolve_relres(F, A, [1.0, 2.0]) < 1e-14
        @test_throws LinearAlgebra.SingularException Helix._lu_partial_pivot(sparse([1.0 2.0; 2.0 4.0]))
        @test Helix._same_steady_state(nothing, 1, 1)   # identical objects short-circuit
    end
end
