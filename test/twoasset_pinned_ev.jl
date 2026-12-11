# twoasset_pinned_ev.jl — KKT branches with a pinned endogenous state
# (Docs/twoasset_pinned_ev_handoff.md, 2026-09-27).
#
# Fast: E[V'] read at the bound on pinned axes (`_pin_expectation`), the cold
# Stage-1 continuation path (`_pinned_prev_at`), branch validity per
# interpolation unit (`_branch_invalid_cells`), and the steady-state search's
# cold retry / rollback of the household warm start (`_ss_solve_with_cold_retry!`
# with stand-in solves — the rollback does not happen on any corpus model).
# Slow: the two-asset calibration from its own guesses. Before the cold retry,
# one degenerate trial point seeded every later evaluation and the search died
# in its line search (LineSearchException).

@testset "Pinned KKT axes — E[V'] at the bound, cold continuation, cold retry" begin
    # Two endogenous dims (b: 3 points fastest, a: 4 points), 2 exogenous states.
    gb, ga = [0.0, 0.5, 2.0], [0.0, 1.0, 3.0, 9.0]
    nb, na, ne = length(gb), length(ga), 2
    EV  = reshape(Float64.(1:nb*na*ne), nb * na, ne)
    ctx = (endog_dim_sizes = [nb, na], endog_grids = [gb, ga], params_local = (b_min = 0.5,),
           endog_grid_mats = [repeat(repeat(gb, na), 1, ne), repeat(repeat(ga; inner = nb), 1, ne)])
    A3(m) = reshape(m, nb, na, ne)

    @testset "_pin_expectation" begin
        free = (pinned_esvs = Int[], pinned_bound_per_esv = Any[NaN, NaN])
        @test Helix._pin_expectation(EV, free, ctx) === EV
        # b pinned at a symbolic bound on a gridpoint: every b row reads row 2.
        pb = (pinned_esvs = [1], pinned_bound_per_esv = Any[:b_min, NaN])
        R  = A3(Helix._pin_expectation(EV, pb, ctx))
        @test all(R[i, :, :] == A3(EV)[2, :, :] for i in 1:nb)
        # Between gridpoints: linear along the pinned axis.
        pb2 = (pinned_esvs = [1], pinned_bound_per_esv = Any[1.25, NaN])
        R2  = A3(Helix._pin_expectation(EV, pb2, ctx))
        @test R2[3, :, :] ≈ 0.5 .* A3(EV)[2, :, :] .+ 0.5 .* A3(EV)[3, :, :]
        # a pinned at 0 (the grid minimum): every a column reads column 1.
        pa = (pinned_esvs = [2], pinned_bound_per_esv = Any[NaN, 0.0])
        Ra = A3(Helix._pin_expectation(EV, pa, ctx))
        @test all(Ra[:, j, :] == A3(EV)[:, 1, :] for j in 1:na)
        # A bound outside the grid is an error, not an extrapolation.
        @test_throws ErrorException Helix._pin_expectation(EV,
            (pinned_esvs = [1], pinned_bound_per_esv = Any[-1.0, NaN]), ctx)
    end

    @testset "_pinned_prev_at" begin
        brt = (pinned_esvs = [1], pinned_bound_per_esv = Any[:b_min, NaN],
               endog_policy_vars = [:b, :a])
        @test keys(Helix._pinned_prev_at(brt, ctx, 0.0)) == (:b_prev,)
        @test all(==(0.5), Helix._pinned_prev_at(brt, ctx, 0.0).b_prev)
        @test Helix._pinned_prev_at(brt, ctx, 1.0).b_prev ≈ ctx.endog_grid_mats[1]
        @test Helix._pinned_prev_at(brt, ctx, 0.5).b_prev ≈
              0.5 .* (0.5 .+ ctx.endog_grid_mats[1])
    end

    @testset "_branch_invalid_cells — the interpolation unit" begin
        sizes = [nb, na]
        c     = ones(nb * na, ne)
        # a free (axis 2), b pinned (axis 1): knots sorted along a in every fibre.
        knots = reshape(Float64[ga[ia] - 0.1 * ib for ib in 1:nb, ia in 1:na, j in 1:ne], nb * na, ne)
        mixed = (k_stage1 = 2, free_egm_idx_stage1 = [2], free_esvs = [2], n_endog = 2,
                 d_free = 1, pinned_esvs = [1])
        B(x, brt) = reshape(Helix._branch_invalid_cells(x, brt, sizes, ne), nb, na, ne)
        @test !any(B([c, knots], mixed))
        # A NaN at (b=3, a=2, e=1) loses the fibre (b=3, e=1) — not the e=1 column.
        c2 = copy(c); c2[3 + nb, 1] = NaN
        bad = B([c2, knots], mixed)
        @test all(bad[3, :, 1]) && count(bad) == na
        # Unsorted knots in the fibre (b=1, e=2): that fibre only.
        k2 = copy(knots); reshape(k2, nb, na, ne)[1, 3, 2] = -5.0
        bad = B([c, k2], mixed)
        @test all(bad[1, :, 2]) && count(bad) == na
        # Two free ESVs (one 2-D interpolation per column): the whole column.
        bknots = reshape(Float64[ib for ib in 1:nb, ia in 1:na, j in 1:ne], nb * na, ne)
        free2  = (k_stage1 = 3, free_egm_idx_stage1 = [2, 3], free_esvs = [1, 2], n_endog = 2,
                  d_free = 2, pinned_esvs = Int[])
        bad = B([c2, bknots, knots], free2)
        @test all(bad[:, :, 1]) && !any(bad[:, :, 2])
        # One endogenous state: the fibre IS the column.
        n1 = (k_stage1 = 2, free_egm_idx_stage1 = [2], free_esvs = [1], n_endog = 1,
              d_free = 1, pinned_esvs = Int[])
        c1 = ones(na, ne); c1[2, 2] = NaN
        bad = Helix._branch_invalid_cells([c1, repeat(ga, 1, ne)], n1, [na], ne)
        @test all(bad[:, 2]) && !any(bad[:, 1])
    end

    @testset "_kkt_fallback_share / _warmstart_is_cold" begin
        D  = fill(1 / 12, 12)                         # 6 endog cells × 2 exog states
        fb = [(1, 1, 0.3), (2, 1, 1e-9), (6, 2, 2.0)] # the 1e-9 one is a boundary tie
        @test Helix._kkt_fallback_share(fb, D, 2) ≈ 2 / 12
        @test Helix._kkt_fallback_share(Tuple{Int,Int,Float64}[], D, 2) == 0.0
        @test Helix._warmstart_is_cold((nothing, [(nothing, nothing), (nothing, nothing)]))
        @test !Helix._warmstart_is_cold((nothing, [(nothing, nothing), ([ones(2, 2)], nothing)]))
        @test !Helix._warmstart_is_cold(((Va = ones(2, 2),), [(nothing, nothing)]))
    end

    @testset "_ss_solve_with_cold_retry!" begin
        good, bad  = (:warm_ok, nothing, [0.0]), (:degenerate, nothing, [1.0])
        cold_good  = (:cold_ok, nothing, [0.0])
        share_of   = D -> D[1]              # stand-in: the "D" slot carries the share
        warm_snap  = ((Va = ones(2, 2),), [([ones(2, 2)], nothing)])
        cold_snap  = (nothing, [(nothing, nothing)])
        function attempt(w, c, snap)              # → (result, the restore! calls made)
            calls = Any[]
            out   = Helix._ss_solve_with_cold_retry!(() -> w, () -> c, share_of,
                                                     s -> push!(calls, s), snap)
            return out, calls
        end
        # Clean warm solve: nothing else happens.
        @test attempt(good, cold_good, warm_snap) == (good, Any[])
        # Not a branching block: never retried, whatever the share.
        @test attempt(bad, cold_good, nothing) == (bad, Any[])
        # Degenerate from a warm start, clean cold: go cold, keep the cold result.
        @test attempt(bad, cold_good, warm_snap) == (cold_good, Any[nothing])
        # Degenerate both ways: go cold, then roll back to the entry warm start.
        out, calls = attempt(bad, bad, warm_snap)
        @test out == bad && calls == Any[nothing, warm_snap]
        # Degenerate from an already-cold start: no pointless retry, just the rollback.
        out, calls = attempt(bad, cold_good, cold_snap)
        @test out == bad && calls == Any[cold_snap]

        # A warm solve that stopped converging (4th slot `true`): go cold, keep the
        # cold result; no rollback, since the cold solve's share is fine.
        stall, cold4 = (:stalled, nothing, [0.0], true), (:cold_ok, nothing, [0.0], false)
        attempt4(w, c, snap) = begin
            calls = Any[]
            out   = Helix._ss_solve_with_cold_retry!(() -> w, () -> c, share_of,
                                                     s -> push!(calls, s), snap;
                                                     stalled = o -> o[4])
            (out, calls)
        end
        @test attempt4(stall, cold4, warm_snap) == (cold4, Any[nothing])
        # Not a branching block, or already cold: nothing to retry with.
        @test attempt4(stall, cold4, nothing) == (stall, Any[])
        @test attempt4(stall, cold4, cold_snap) == (stall, Any[])
        # A clean warm solve is left alone.
        ok4 = (:warm_ok, nothing, [0.0], false)
        @test attempt4(ok4, cold4, warm_snap) == (ok4, Any[])
    end
end

run_test(:slow) && @testset "Two-asset calibration from its own guesses (slow)" begin
    path  = joinpath(@__DIR__, "..", "tutorials", "two-asset-hank",
                     "TwoAssetHANK-Tutorial-Calibration.yaml")
    ss    = Helix.get_steady_state(Helix.build_model_from_yaml(path))
    v, p  = ss.ss_ending.vars, ss.model.params
    @test ss.diagnostics.initial.converged
    @test v[:A] + v[:B] ≈ 14.0 atol = 1e-7
    @test v[:B] ≈ 1.04 atol = 1e-7
    @test v[:Ns] ≈ 1.0 atol = 1e-7
    # The hard-coded values in TwoAssetHANK-Tutorial.yaml come from this run.
    @test p.β  ≈ 0.9775084775 rtol = 1e-8
    @test p.χ1 ≈ 6.304372631 rtol = 1e-8
    @test p.ω  ≈ 1.699071773 rtol = 1e-8
end
