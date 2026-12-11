# ─────────────────────────────────────────────────────────────────────────────
# test/nd_lottery_pullback.jl
#
# Unit tests for the N-D (2^N-corner) pullbacks of the forward layer — step 3
# of the two-asset transition campaign; since 2026-11-01 (Helix no longer uses
# Enzyme) they test the hand-written code directly rather than through Enzyme:
#   • `_add_lottery_policy_pullback!` — the product-rule kernel
#     (∂weight/∂policy_k = ±(∏_{j≠k} w_j-terms)/Δgrid_k)
#   • `_forward_iteration_record` / `_forward_iteration_pullback!` — the reverse
#     sweep of the flat-array `ForwardIteration` (the JFI sweep), both its 1-D
#     loop and its multi-driver branch
#
# Validation strategy (conventions mirror test_nd_young_lottery.jl):
#   1. analytic hand-computed 2-D case (constant off-grid policy);
#   2. kernel VJP vs central finite differences of the N-D primal (N=2, N=3),
#      random policies incl. clamped cells, random D incl. exact-zero mass;
#   3. N=1 cross-check through the sweep: kernel path ≡ verbatim historical 1-D
#      loop — must agree bitwise;
#   4. end-to-end flat-array ForwardIteration sweep on a synthetic 2-endog-dim
#      SequenceModel: VJP vs FD over EVERY policy_array entry (both drivers +
#      a pure-aggregation variable), composed over T-1 periods.
#
# FD caveat: the lottery is piecewise-LINEAR in each policy entry with kinks
# only where a policy value crosses a grid knot; at random interior points
# central FD is exact up to roundoff (fixed seeds ⇒ deterministic, kink-free).
#
# Run:  julia --project test/nd_lottery_pullback.jl
# (or `using Helix; include("test/nd_lottery_pullback.jl")`)
# ─────────────────────────────────────────────────────────────────────────────

using Helix
using Test
using SparseArrays, LinearAlgebra
using Random

const _NDLP_HD = Helix.HeterogeneityDimension
_ndlp_dim(grid::Vector{Float64}) = _NDLP_HD(:endogenous, length(grid), grid, nothing)

# The hand-written VJP of w' · transition_step(policies, D, Λ_exog, dims, n_exog)
# w.r.t. (policies, D), N-D form: u = Λ_exog' w, ΔD = Λ_endog' u, and the policy
# leg from the 2^N-corner kernel `_add_lottery_policy_pullback!` (the kernel the
# JFI sweep, `_forward_iteration_pullback!`, uses for N ≥ 2).
function _ndlp_vjp_ts(pms, D, Λ, dims, n_e, w)
    u    = Λ' * w
    dD   = Helix.make_endogenous_transition(pms, dims, n_e)' * u
    dpms = [zeros(size(p)) for p in pms]
    Helix._add_lottery_policy_pullback!(dpms, u, D, pms, dims, n_e)
    return dpms, dD
end

# Central-difference oracle for the same VJP (per-entry loops; sizes are tiny).
function _ndlp_fd_ts(pms, D, Λ, dims, n_e, w; h = 1e-6)
    g(p_, D_) = dot(w, Helix.transition_step(p_, D_, Λ, dims, n_e))
    grads = [zeros(size(p)) for p in pms]
    for k in eachindex(pms), i in eachindex(pms[k])
        pp = deepcopy(pms); pp[k][i] += h
        pm = deepcopy(pms); pm[k][i] -= h
        grads[k][i] = (g(pp, D) - g(pm, D)) / (2h)
    end
    dD = zeros(length(D))
    for i in eachindex(D)
        Dp = copy(D); Dp[i] += h
        Dm = copy(D); Dm[i] -= h
        dD[i] = (g(pms, Dp) - g(pms, Dm)) / (2h)
    end
    return grads, dD
end

# Random policies in the k-th grid's interior, with a few deliberately clamped
# cells (well beyond the boundary, > FD step away from the boundary knot).
function _ndlp_random_policies(rng, grids, n_e; n_clamped = 2)
    N_endog = prod(length.(grids))
    pols = map(grids) do g
        lo, hi = g[1], g[end]
        p = lo .+ (hi - lo) .* (0.05 .+ 0.9 .* rand(rng, N_endog, n_e))
        p
    end
    for k in eachindex(pols)
        g = grids[k]
        for _ in 1:n_clamped
            pols[k][rand(rng, 1:N_endog), rand(rng, 1:n_e)] = g[1]   - 0.7  # below
            pols[k][rand(rng, 1:N_endog), rand(rng, 1:n_e)] = g[end] + 0.9  # above
        end
    end
    return pols
end

# Column-stochastic exogenous transition kron(Π', I) for a random row-stochastic Π.
function _ndlp_lambda_exog(rng, n_e, N_endog)
    Π = rand(rng, n_e, n_e) .+ 0.1
    Π ./= sum(Π; dims = 2)
    return kron(sparse(Π'), sparse(1.0I, N_endog, N_endog)), Π
end

@testset "N-D lottery pullbacks (2^N corners)" begin

    @testset "analytic 2-D case — constant off-grid policy" begin
        # axis 1: p1 between g1[2]=1.0 and g1[3]=2.0 ⇒ w1 = 0.3, Δg1 = 1.0
        # axis 2: p2 between g2[1]=0.0 and g2[2]=5.0 ⇒ w2 = 0.7, Δg2 = 5.0
        g1 = [0.0, 1.0, 2.0, 3.0]; g2 = [0.0, 5.0, 10.0]
        grids = [g1, g2]; n_e = 2; dims = _ndlp_dim.(grids)
        ns = length.(grids); N_endog = prod(ns); n_m = N_endog * n_e
        p1, p2 = 1.3, 3.5
        w1 = (p1 - g1[2]) / (g1[3] - g1[2]); Δg1 = g1[3] - g1[2]
        w2 = (p2 - g2[1]) / (g2[2] - g2[1]); Δg2 = g2[2] - g2[1]
        pms = [fill(p1, N_endog, n_e), fill(p2, N_endog, n_e)]

        rng = Random.MersenneTwister(0x5EED)
        D   = rand(rng, n_m); D ./= sum(D)
        Λ, _ = _ndlp_lambda_exog(rng, n_e, N_endog)
        w    = randn(rng, n_m)

        (dpms, dD) = _ndlp_vjp_ts(pms, D, Λ, dims, n_e, w)

        # Hand formula: u = Λ' w; destination corners lin(2/3, 1/2); per cell/e:
        #   Δp1 = D[col]/Δg1 · [(1−w2)(u[3,1]−u[2,1]) + w2(u[3,2]−u[2,2])]
        #   Δp2 = D[col]/Δg2 · [(1−w1)(u[2,2]−u[2,1]) + w1(u[3,2]−u[3,1])]
        u   = Λ' * w
        lin = LinearIndices(Tuple(ns))
        for e in 1:n_e, cell in 1:N_endog
            off = (e - 1) * N_endog
            col = off + cell
            d1  = D[col] / Δg1 * ((1 - w2) * (u[off + lin[3, 1]] - u[off + lin[2, 1]]) +
                                  w2       * (u[off + lin[3, 2]] - u[off + lin[2, 2]]))
            d2  = D[col] / Δg2 * ((1 - w1) * (u[off + lin[2, 2]] - u[off + lin[2, 1]]) +
                                  w1       * (u[off + lin[3, 2]] - u[off + lin[3, 1]]))
            @test dpms[1][cell, e] ≈ d1 atol = 1e-13
            @test dpms[2][cell, e] ≈ d2 atol = 1e-13
        end
        # ΔD_prev leg: analytic Λ_endog' Λ_exog' w.
        Λ_endog = Helix.make_endogenous_transition(pms, dims, n_e)
        @test dD ≈ Λ_endog' * u atol = 1e-13
    end

    @testset "kernel VJP == central FD (random, N=2 and N=3, clamped + zero-mass)" begin
        rng = Random.MersenneTwister(0xC0DE)
        for grids in [
                [collect(range(0.0, 5.0; length = 4)), collect(range(-1.0, 3.0; length = 5))],
                [collect(range(0.0, 2.0; length = 3)), collect(range(-1.0, 1.0; length = 4)),
                 collect(range(0.0, 6.0; length = 3))],
            ]
            n_e     = 3
            dims    = _ndlp_dim.(grids)
            N_endog = prod(length.(grids)); n_m = N_endog * n_e
            pms     = _ndlp_random_policies(rng, grids, n_e)
            D       = rand(rng, n_m)
            D[rand(rng, 1:n_m, 3)] .= 0.0          # exercise the zero-mass skip
            D ./= sum(D)
            Λ, _    = _ndlp_lambda_exog(rng, n_e, N_endog)
            w       = randn(rng, n_m)

            (dpms, dD)       = _ndlp_vjp_ts(pms, D, Λ, dims, n_e, w)
            (dpms_fd, dD_fd) = _ndlp_fd_ts(pms, D, Λ, dims, n_e, w)

            for k in eachindex(pms)
                @test maximum(abs, dpms[k] .- dpms_fd[k]) < 1e-8
            end
            @test maximum(abs, dD .- dD_fd) < 1e-8
        end
    end

    @testset "N=1: kernel ≡ verbatim 1-D loop, through the JFI sweep" begin
        # `_forward_iteration_pullback!` takes the historical 1-D loop when the
        # record's `endog_dim` is a single dimension and the 2^N-corner kernel
        # when it is a Vector; for N = 1 the two must agree bitwise.
        rng  = Random.MersenneTwister(0xFACE)
        g    = collect(range(0.0, 4.0; length = 6))
        dim  = _ndlp_dim(g)
        n_e  = 2
        Tv   = dim.n * n_e; T = 4; n_agg = 2
        het  = (a = dim, z = _NDLP_HD(:exogenous, n_e, [0.0, 1.0], nothing))
        Λ, Π = _ndlp_lambda_exog(rng, n_e, dim.n)
        compspec = Helix.ComputationalSpec(T, 1e-9, 0, 0, 1, 1,
                                           1e-13, 1e-14, 1e-5, true, true, false,
                                           :auto, :ad, 2.5e-3)
        model = Helix.SequenceModel(NamedTuple(), (), compspec, NamedTuple(), NamedTuple(),
                                    het, Helix.HetSpace(het, NamedTuple(), NamedTuple()),
                                    Λ, Matrix(Π), Dict{Symbol, Vector{Float64}}())
        D0 = rand(rng, Tv); D0[3] = 0.0; D0 ./= sum(D0)
        pa = Array{Float64,3}(undef, Tv, T - 1, n_agg)
        for t in 1:T-1
            pm = 0.2 .+ 3.6 .* rand(rng, dim.n, n_e)
            pm[2, 1] = -0.8; pm[4, 2] = 5.3            # clamped cells
            pa[:, t, 1] = vec(pm)
            pa[:, t, 2] = randn(rng, Tv)
        end
        Δagg = randn(rng, n_agg, T - 1)
        _, rec = Helix._forward_iteration_record(pa, 1, model, (D = D0,), [Λ for _ in 1:T-1])
        @test rec.endog_dim isa Helix.HeterogeneityDimension
        d_loop   = Helix._forward_iteration_pullback!(zeros(size(pa)), Δagg, rec)
        rec_k    = merge(rec, (endog_dim = [rec.endog_dim], epi = [rec.epi]))
        d_kernel = Helix._forward_iteration_pullback!(zeros(size(pa)), Δagg, rec_k)
        @test d_loop == d_kernel                     # bitwise: same arithmetic
        @test any(!iszero, d_loop[:, :, 1])
    end

    @testset "ForwardIteration flat-array sweep — 2 drivers, VJP == FD end-to-end" begin
        rng = Random.MersenneTwister(0xD1CE)
        g1  = collect(range(0.0, 3.0; length = 4))
        g2  = collect(range(0.0, 2.0; length = 3))
        n_e = 2
        het = (b = _NDLP_HD(:endogenous, 4, g1, nothing),
               a = _NDLP_HD(:endogenous, 3, g2, nothing),
               z = _NDLP_HD(:exogenous,  n_e, [0.0, 1.0], nothing))
        N_endog = 12; Tv = N_endog * n_e; T = 5; n_agg = 3

        Λ_exog, Π = _ndlp_lambda_exog(rng, n_e, N_endog)
        Λ_seqs    = [Λ_exog for _ in 1:T-1]

        # Minimal SequenceModel: the flat-array ForwardIteration (and its record
        # and sweep) reads only compspec.T, heterogeneity and space; everything else inert.
        compspec = Helix.ComputationalSpec(T, 1e-9, 0, 0, 1, 1,
                                           1e-13, 1e-14, 1e-5, true, true, false,
                                           :auto, :ad, 2.5e-3)
        model    = Helix.SequenceModel(NamedTuple(), (), compspec, NamedTuple(), NamedTuple(),
                                       het, Helix.HetSpace(het, NamedTuple(), NamedTuple()),
                                       Λ_exog, Matrix(Π), Dict{Symbol, Vector{Float64}}())
        D0 = rand(rng, Tv); D0 ./= sum(D0)
        ss = (D = D0,)

        # policy_array: drivers (vars 1, 2) in-grid with a few clamped cells;
        # var 3 is aggregation-only (arbitrary values, no lottery role).
        pa = Array{Float64,3}(undef, Tv, T - 1, n_agg)
        for t in 1:T-1
            pols = _ndlp_random_policies(rng, [g1, g2], n_e; n_clamped = 1)
            pa[:, t, 1] = vec(pols[1])
            pa[:, t, 2] = vec(pols[2])
            pa[:, t, 3] = randn(rng, Tv)
        end
        a_vec = vec(copy(pa))
        seed  = randn(rng, n_agg * (T - 1))

        fFI = (s_, a_) -> begin
            pa_  = reshape(a_, Tv, T - 1, n_agg)
            agg  = Helix.ForwardIteration(pa_, [1, 2], model, ss, Λ_seqs)
            dot(s_, vec(agg))
        end

        agg_rec, rec = Helix._forward_iteration_record(pa, [1, 2], model, ss, Λ_seqs)
        da = vec(Helix._forward_iteration_pullback!(zeros(size(pa)),
                                                    reshape(seed, n_agg, T - 1), rec))

        # Primal sanity: the record's forward pass must equal the plain primal.
        agg_plain = Helix.ForwardIteration(reshape(a_vec, Tv, T - 1, n_agg),
                                           [1, 2], model, ss, Λ_seqs)
        @test agg_rec == agg_plain

        # FD oracle over every entry (288 entries; piecewise-linear ⇒ tight tol).
        h     = 1e-6
        da_fd = similar(a_vec)
        for i in eachindex(a_vec)
            ap = copy(a_vec); ap[i] += h
            am = copy(a_vec); am[i] -= h
            da_fd[i] = (fFI(seed, ap) - fFI(seed, am)) / (2h)
        end
        @test maximum(abs, da .- da_fd) < 1e-7
    end
end
