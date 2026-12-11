# invariant_dist_transient.jl — the stationary distribution when state 1 holds
# no mass (chunk 3, 2026-12-05). `invariant_dist` fixes D[1] = 1; with no mass
# in state 1 that system is singular, and its outcome was left to rounding: the
# right distribution on the Mac, `SingularException` on Linux x86, where the
# steady-state search of test/name_independence.jl then took the 1e6 penalty.
using Test, LinearAlgebra, SparseArrays
import Helix

@testset "invariant_dist — state 1 holds no mass" begin
    # State 1 moves to state 2 for sure and is never entered.
    Π = [0.0 1.0 0.0; 0.0 0.5 0.5; 0.0 0.5 0.5]          # row-stochastic
    ΠT = Matrix(Π')
    # The system with D[1] = 1 is singular exactly, so the first form cannot be used:
    @test_throws SingularException (I - ΠT[2:end, 2:end]) \ ΠT[2:end, 1]
    for P in (Π, sparse(Π))
        D = Helix.invariant_dist(P)
        @test D ≈ [0.0, 0.5, 0.5] atol = 1e-14
        @test sum(D) ≈ 1.0
    end
    # A chain where state 1 holds mass keeps the first form, bit for bit.
    Q = [0.9 0.1; 0.3 0.7]
    QT = Matrix(Q')
    x  = (I - QT[2:end, 2:end]) \ QT[2:end, 1]
    @test Helix.invariant_dist(Q) == vcat(1.0, x) ./ (1.0 + sum(x))
    @test Helix.invariant_dist(Q) ≈ [0.75, 0.25]
end

# Follow-up of 2026-12-05: the solve pins a state that holds mass, for every
# model, in the plain version and in the ForwardDiff one.
import ForwardDiff
@testset "invariant_dist — the pin moves to a state that holds mass" begin
    # State 1 is entered with probability 1e-13: the solve pinned there does not
    # throw, but it divides by a mass of order 1e-13. The answer must be the one
    # of the solve pinned at the heaviest state.
    Π = [0.5 0.5 0.0; 0.0 0.5 0.5; 1e-13 0.5 0.5-1e-13]
    ΠT = sparse(Matrix(Π'))
    first_try = Helix._try_pinned(ΠT, 1, false)
    @test first_try !== nothing
    res = Helix._stationary_pinned(ΠT, 1)
    @test res.k != 1
    @test res.k == argmax(res.D)
    D = Helix.invariant_dist(sparse(Π))
    @test D == Helix._try_pinned(ΠT, res.k, false).D
    @test norm(ΠT * D - D, Inf) < 1e-15
    @test D[1] ≈ 1e-13 rtol = 1e-10
    # A pin named by the caller is used when its state holds mass, and any pin
    # gives the same distribution.
    Q = sparse([0.9 0.1 0.0; 0.2 0.7 0.1; 0.0 0.4 0.6])
    @test Helix._stationary_pinned(sparse(Q'), 3).k == 3
    @test Helix.invariant_dist(Q; pin = 3) ≈ Helix.invariant_dist(Q) rtol = 1e-14
    # State 1 is never entered. The solve pinned there throws on Linux x86 and
    # returns numbers of size 1e16 on the Mac; on both the pin ends on a state
    # that holds mass (found, when the solve throws, by moving the uniform
    # distribution), and no solve is the slow form.
    P = sparse([0.0 1.0 0.0; 0.0 0.5 0.5; 0.0 0.5 0.5])
    @test Helix._heavy_state(sparse(P')) in (2, 3)
    resP = Helix._stationary_pinned(sparse(P'), 1)
    @test resP !== nothing && resP.k in (2, 3)
    @test resP.D == [0.0, 0.5, 0.5]
    # The last resort agrees.
    @test Helix._invariant_dist_normalized(sparse(Q')) ≈ Helix.invariant_dist(Q) rtol = 1e-13
    # One state.
    @test Helix.invariant_dist(sparse(ones(1, 1))) == [1.0]
end

@testset "invariant_dist — derivative when state 1 holds no mass" begin
    # Λ(θ), column-stochastic, as the machinery passes it: invariant_dist(Λ').
    # θ[1] moves mass between states 2 and 3; θ[2] is the probability of
    # entering state 1 from state 3, zero at the point of differentiation, so
    # D[1] = 0 there and dD[1]/dθ[2] > 0.
    Λ(θ) = sparse([zero(θ[1]) zero(θ[1]) θ[2];
                   0.4+zero(θ[1]) θ[1] 0.3-θ[2]+zero(θ[1]);
                   0.6+zero(θ[1]) 1-θ[1] 0.7+zero(θ[1])])
    f(θ) = Helix.invariant_dist(Λ(θ)')
    θ0 = [0.5, 0.0]
    D0 = f(θ0)
    @test D0 ≈ [0.0, 0.375, 0.625] atol = 1e-14
    J = ForwardDiff.jacobian(f, θ0)
    @test size(J) == (3, 2)
    @test maximum(abs, sum(J; dims = 1)) < 1e-13          # mass stays one
    h = 1e-6
    fd1 = (f(θ0 .+ [h, 0]) .- f(θ0 .- [h, 0])) ./ 2h      # central
    fd2 = (f(θ0 .+ [0, h]) .- D0) ./ h                    # one-sided: θ[2] ≥ 0
    @test J[:, 1] ≈ fd1 rtol = 1e-7
    @test J[:, 2] ≈ fd2 rtol = 1e-4
    @test J[1, 2] > 0.5
    # With mass in state 1 the derivative is that of the solve pinned there,
    # whichever pin the caller names.
    θ1 = [0.5, 0.1]
    J1 = ForwardDiff.jacobian(f, θ1)
    J3 = ForwardDiff.jacobian(θ -> Helix.invariant_dist(Λ(θ)'; pin = 3), θ1)
    @test J1 ≈ J3 rtol = 1e-12
    fd = hcat((f(θ1 .+ [h, 0]) .- f(θ1 .- [h, 0])) ./ 2h, (f(θ1 .+ [0, h]) .- f(θ1 .- [0, h])) ./ 2h)
    @test J1 ≈ fd rtol = 1e-7
end
