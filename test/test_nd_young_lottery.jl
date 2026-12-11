# ─────────────────────────────────────────────────────────────────────────────
# test/test_nd_young_lottery.jl
#
# Unit tests for `make_endogenous_transition` — the N-D Young's (2010) non-
# stochastic-simulation lottery that builds the endogenous transition matrix
# `Λ_endog`. This is the forward-iteration kernel exercised by `get_xVals` /
# `get_steady_state` for N ≥ 2 endogenous states; it was rewritten general-N in
# Item 1 (committed in `1499259`) and never bit-tested for N ≥ 2.
#
# Self-contained: tiny synthetic `HeterogeneityDimension`s, no `build_model`, no
# src hooks. All checks are exact (no finite differences) — identity / constant /
# off-grid policies with hand-known answers, column-stochasticity, block-diagonal-
# in-exog structure, the N=1 classic two-point lottery, and a comparison against
# an independent brute-force reference (which linearises via `LinearIndices`,
# whereas the production code rolls its own `strides` — so it cross-checks the
# index arithmetic and the exog-block offsets).
#
# Run:  julia --project test/test_nd_young_lottery.jl
# (or `using Helix; include("test/test_nd_young_lottery.jl")`)
# ─────────────────────────────────────────────────────────────────────────────

using Helix
using Test
using SparseArrays, LinearAlgebra
using Random

const HD = Helix.HeterogeneityDimension
# Endogenous dim — only `.grid` and `.n` are used by `make_endogenous_transition`.
_dim(grid::Vector{Float64}) = HD(:endogenous, length(grid), grid, nothing)

# ── helpers ──────────────────────────────────────────────────────────────────

# Identity-policy matrices: policies[k][cell, e] = grids[k][i_k] for the cell's
# k-th multi-index, every exog e. Column-major over the grids: dim 1 fastest —
# exactly the convention `make_endogenous_transition` expects.
function identity_policies(grids::Vector{Vector{Float64}}, n_exog::Int)
    ns      = [length(g) for g in grids]
    N_endog = prod(ns)
    N       = length(grids)
    pols    = [Matrix{Float64}(undef, N_endog, n_exog) for _ in 1:N]
    for (cell, ci) in enumerate(CartesianIndices(Tuple(ns)))
        for e in 1:n_exog, k in 1:N
            pols[k][cell, e] = grids[k][ci[k]]
        end
    end
    return pols
end

# Constant-policy matrices: policies[k][cell, e] = vals[k] for all cells/e.
constant_policies(grids::Vector{Vector{Float64}}, n_exog::Int, vals::Vector{Float64}) =
    [fill(vals[k], prod(length(g) for g in grids), n_exog) for k in eachindex(grids)]

# Independent brute-force reference: for each (cell, e), bracket each axis with
# the classic 1-D Young lottery (mass 1−w on `lo`, w on `hi`, clamp out-of-grid),
# enumerate the 2^N corners, corner weight = ∏ per-axis weights, scatter — and
# linearise the destination cell with `LinearIndices` (a different mechanism than
# the production `strides`). Returns a dense (N_endog·n_exog)² matrix.
function bruteforce_endog_transition(policies, grids, n_exog)
    ns      = [length(g) for g in grids]
    N       = length(grids)
    N_endog = prod(ns)
    n_m     = N_endog * n_exog
    Λ       = zeros(Float64, n_m, n_m)
    lin     = LinearIndices(Tuple(ns))
    lo = zeros(Int, N); hi = zeros(Int, N); w = zeros(Float64, N)
    for e in 1:n_exog
        e_off = (e - 1) * N_endog
        for cell in 1:N_endog
            col = e_off + cell
            for k in 1:N
                p = policies[k][cell, e]; g = grids[k]; nk = ns[k]
                m = searchsortedfirst(g, p)             # mirror the production logic exactly
                if m == 1
                    lo[k] = 1;  hi[k] = 1;  w[k] = 0.0
                elseif m > nk
                    lo[k] = nk; hi[k] = nk; w[k] = 0.0
                else
                    lo[k] = m - 1; hi[k] = m; w[k] = (p - g[m-1]) / (g[m] - g[m-1])
                end
            end
            for corner in 0:(1 << N) - 1
                wgt = 1.0
                idx = ntuple(N) do k
                    if (corner >> (k - 1)) & 1 == 1
                        wgt *= w[k];        hi[k]
                    else
                        wgt *= (1.0 - w[k]); lo[k]
                    end
                end
                Λ[e_off + lin[idx...], col] += wgt
            end
        end
    end
    return Λ
end

# Map a 1-based flat state index `s ∈ 1..N_endog·n_exog` to its exog block.
exog_block(s, N_endog) = (s - 1) ÷ N_endog + 1

# ── tests ────────────────────────────────────────────────────────────────────

@testset "make_endogenous_transition (N-D Young's lottery)" begin

    @testset "N=2 identity policy ⇒ Λ_endog == I" begin
        grids   = [collect(range(0.0, 4.0; length = 5)), collect(range(1.0, 9.0; length = 4))]
        n_e     = 3
        dims    = _dim.(grids)
        N_endog = prod(length.(grids))
        Λ       = Helix.make_endogenous_transition(identity_policies(grids, n_e), dims, n_e)
        @test size(Λ) == (N_endog * n_e, N_endog * n_e)
        @test Λ == I                                   # exact: every cell maps to itself
    end

    @testset "N=3 identity policy ⇒ Λ_endog == I" begin
        grids   = [collect(range(0.0, 1.0; length = 3)),
                   collect(range(0.0, 2.0; length = 4)),
                   collect(range(0.0, 3.0; length = 2))]
        n_e     = 2
        Λ       = Helix.make_endogenous_transition(identity_policies(grids, n_e), _dim.(grids), n_e)
        @test Λ == I
    end

    @testset "constant policy at grid minima ⇒ all mass on cell (1,…,1,e)" begin
        grids   = [collect(range(0.0, 4.0; length = 5)), collect(range(1.0, 9.0; length = 4))]
        n_e     = 3
        N_endog = prod(length.(grids))
        vals    = [g[1] for g in grids]
        Λ       = Helix.make_endogenous_transition(constant_policies(grids, n_e, vals), _dim.(grids), n_e)
        for e in 1:n_e, cell in 1:N_endog
            col = (e - 1) * N_endog + cell
            @test Λ[(e - 1) * N_endog + 1, col] ≈ 1.0
            @test sum(Λ[:, col]) ≈ 1.0
            @test count(!iszero, Λ[:, col]) == 1
        end
    end

    @testset "constant interior off-grid policy ⇒ 2^N corners with product weights" begin
        # axis 1: between g1[2]=1.0 and g1[3]=2.0, 30% of the way ⇒ w1 = 0.3
        # axis 2: between g2[1]=0.0 and g2[2]=5.0, 70% of the way ⇒ w2 = 0.7
        g1 = [0.0, 1.0, 2.0, 3.0]; g2 = [0.0, 5.0, 10.0]
        grids = [g1, g2]; n_e = 2; dims = _dim.(grids)
        ns = length.(grids); N_endog = prod(ns)
        p1 = 1.3; p2 = 3.5
        w1 = (p1 - g1[2]) / (g1[3] - g1[2])      # 0.3
        w2 = (p2 - g2[1]) / (g2[2] - g2[1])      # 0.7
        Λ  = Helix.make_endogenous_transition(constant_policies(grids, n_e, [p1, p2]), dims, n_e)
        lin = LinearIndices(Tuple(ns))
        # destination corners: axis-1 ∈ {2,3}, axis-2 ∈ {1,2}; weights = ∏.
        expected = Dict(
            lin[2, 1] => (1 - w1) * (1 - w2),
            lin[3, 1] => w1       * (1 - w2),
            lin[2, 2] => (1 - w1) * w2,
            lin[3, 2] => w1       * w2,
        )
        for e in 1:n_e, cell in 1:N_endog
            col = (e - 1) * N_endog + cell
            @test sum(Λ[:, col]) ≈ 1.0
            @test count(!iszero, Λ[:, col]) == 4
            for (rc, wexp) in expected
                @test Λ[(e - 1) * N_endog + rc, col] ≈ wexp
            end
        end
    end

    @testset "column-stochastic & block-diagonal in exog (random policy)" begin
        Random.seed!(0xBEEF)
        grids   = [collect(range(0.0, 4.0; length = 6)), collect(range(-1.0, 7.0; length = 5))]
        n_e     = 4
        dims    = _dim.(grids)
        ns      = length.(grids); N_endog = prod(ns)
        # random next-period values, some deliberately out-of-grid (clamped).
        pols = [(-2.0 .+ 11.0 .* rand(N_endog, n_e)) for _ in 1:2]
        Λ    = Helix.make_endogenous_transition(pols, dims, n_e)
        @test all(≈(1.0), vec(sum(Λ; dims = 1)))                       # column-stochastic
        @test all(Λ.nzval .>= -eps())                                  # nonnegative
        # block-diagonal in exog: no nonzero straddling two exog blocks.
        I_, J_, _ = findnz(Λ)
        @test all(exog_block.(I_, N_endog) .== exog_block.(J_, N_endog))
    end

    @testset "N=1 ⇒ classic two-point lottery; convenience method agrees" begin
        g   = [0.0, 1.0, 2.0, 3.0, 4.0]
        n_e = 2
        dim = _dim(g)
        N_endog = length(g)
        p   = 1.6                                       # between g[2]=1 and g[3]=2 ⇒ w = 0.6
        w   = (p - g[2]) / (g[3] - g[2])
        pm  = fill(p, N_endog, n_e)
        Λv  = Helix.make_endogenous_transition([pm], [dim], n_e)            # general-N path
        Λ1  = Helix.make_endogenous_transition(pm, dim, n_e)               # N=1 convenience
        @test Λv == Λ1
        for e in 1:n_e, cell in 1:N_endog
            col = (e - 1) * N_endog + cell
            @test count(!iszero, Λv[:, col]) == 2
            @test Λv[(e - 1) * N_endog + 2, col] ≈ 1 - w
            @test Λv[(e - 1) * N_endog + 3, col] ≈ w
        end
        # N=1 identity ⇒ I
        Λid = Helix.make_endogenous_transition(identity_policies([g], n_e)[1], dim, n_e)
        @test Λid == I
    end

    @testset "matches independent brute-force reference (random, N=2 and N=3)" begin
        Random.seed!(0xC0FFEE)
        for (grids, n_e) in [
                ([collect(range(0.0, 5.0; length = 4)), collect(range(0.0, 3.0; length = 5))], 3),
                ([collect(range(0.0, 2.0; length = 3)), collect(range(-1.0, 1.0; length = 4)),
                  collect(range(0.0, 9.0; length = 3))], 2),
            ]
            ns = length.(grids); N_endog = prod(ns); N = length(grids)
            pols = [(-1.5 .+ (maximum(maximum.(grids)) + 2.0) .* rand(N_endog, n_e)) for _ in 1:N]
            Λ   = Matrix(Helix.make_endogenous_transition(pols, _dim.(grids), n_e))
            Λbf = bruteforce_endog_transition(pols, grids, n_e)
            @test maximum(abs, Λ .- Λbf) < 1e-13
        end
    end

    @testset "invariant_dist of (Λ_exog·Λ_endog) — sums to 1, ≥ 0, fixed point" begin
        # Small ergodic exog chain (2 states), a contracting endog policy (everyone
        # drifts toward the grid minima), composed transition Λ_full = Λ_exog·Λ_endog.
        grids   = [collect(range(0.0, 4.0; length = 5)), collect(range(0.0, 2.0; length = 4))]
        n_e     = 2
        dims    = _dim.(grids)
        ns      = length.(grids); N_endog = prod(ns)
        # contracting policy: a' = max(grid_min, a − big step), b' similarly.
        cis  = CartesianIndices(Tuple(ns))
        pols = [Matrix{Float64}(undef, N_endog, n_e) for _ in 1:2]
        for (cell, ci) in enumerate(cis), e in 1:n_e, k in 1:2
            pols[k][cell, e] = max(grids[k][1], grids[k][ci[k]] - 0.6 * (grids[k][end] - grids[k][1]))
        end
        Λ_endog = Helix.make_endogenous_transition(pols, dims, n_e)
        # row-stochastic 2-state chain → column-stochastic Λ_exog = kron(Π', I(N_endog)).
        Π   = [0.8 0.2; 0.3 0.7]
        Λ_exog  = kron(sparse(Π'), sparse(I, N_endog, N_endog))
        Λ_full  = Λ_exog * Λ_endog
        @test all(≈(1.0), vec(sum(Λ_full; dims = 1)))
        π = Helix.invariant_dist(Λ_full)
        @test length(π) == N_endog * n_e
        @test sum(π) ≈ 1.0
        @test all(π .>= -1e-12)
        # fixed point under whichever orientation `invariant_dist` expects.
        @test min(norm(Λ_full * π - π), norm(Matrix(Λ_full)' * π - π)) < 1e-8
    end
end
