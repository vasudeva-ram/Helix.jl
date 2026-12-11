# ─────────────────────────────────────────────────────────────────────────────
# test/test_engine_interpolation.jl
#
# Unit tests for EGM Stage-2 interpolation:
#   • `_egm_interpolate!` — the per-column 1-D linear interpolator used by the
#     d_free=1 branches (e.g. TwoAsset's [a slack, b binds]) and the fast-path
#     N=1 case: maps each Stage-1 output column from the endogenous (EGM) grid
#     back to the model's asset grid, with flat extrapolation. Tested with
#     synthetic inputs whose answers are known exactly — identity recovery,
#     linear data on a stretched x-axis, flat extrapolation, per-exog-column
#     independence, `skip_indices`, and the duplicate-knots case (the cap-pinned
#     / floor-clamped EGM x-axis) — which must NOT emit the `Interpolations`
#     "Duplicated knots" warning anymore (the `deduplicate_knots!` fix).
#   • `_engine_2d!` — smoke test of the d_free=2 ENGINE 2-D primitive (bilinear
#     identity recovery, off-grid query, flat extrapolation). Comprehensive
#     coverage of the ENGINE primitives lives in `test/test_engine.jl`.
#
# Self-contained: no `build_model`, no src hooks, all checks exact (no FD).
#
# Run:  julia --project test/test_engine_interpolation.jl
# (or `using Helix; include("test/test_engine_interpolation.jl")`)
# ─────────────────────────────────────────────────────────────────────────────

using Helix
using Test
using Logging

const _interp! = Helix._egm_interpolate!
const _eng2d!  = Helix._engine_2d!

@testset "EGM Stage-2 interpolation" begin

    # ── _egm_interpolate! (d_free=1 / fast-path N=1 per-column 1-D interpolator) ──

    @testset "_egm_interpolate!: identity x-axis recovers the function exactly" begin
        a_grid   = collect(range(0.0, 10.0; length = 6))
        n_a, n_e = length(a_grid), 3
        a_endog  = repeat(a_grid, 1, n_e)                 # EGM x-axis == target grid, every exog column
        f1(x) = 2x + 3; f2(x) = -0.5x + 1; f3(x) = x
        in_mats  = [f1.(a_endog), f2.(a_endog), f3.(a_endog)]
        out_mats = [zeros(n_a, n_e) for _ in 1:3]
        _interp!(out_mats, in_mats, a_endog, a_grid)
        @test out_mats[1] ≈ f1.(repeat(a_grid, 1, n_e))
        @test out_mats[2] ≈ f2.(repeat(a_grid, 1, n_e))
        @test out_mats[3] ≈ f3.(repeat(a_grid, 1, n_e))
    end

    @testset "_egm_interpolate!: linear data on a stretched x-axis" begin
        # pairs (x_i, y_i) with x = 2·a_grid (sorted), y = a_grid ⇒ y = x/2 on [x_1, x_end].
        a_grid  = collect(range(0.0, 8.0; length = 5))    # [0,2,4,6,8]
        n_a     = length(a_grid)
        a_endog = reshape(2.0 .* a_grid, n_a, 1)          # [0,4,8,12,16]
        in_mat  = reshape(copy(a_grid), n_a, 1)
        out     = [zeros(n_a, 1)]
        _interp!(out, [in_mat], a_endog, a_grid)          # queries a_grid=[0..8] ⊂ x-axis [0..16]
        @test vec(out[1]) ≈ a_grid ./ 2                   # [0,1,2,3,4]
    end

    @testset "_egm_interpolate!: flat extrapolation outside the x-axis range" begin
        a_endog = reshape([2.0, 3.0, 4.0, 5.0, 6.0], 5, 1)      # x-axis range [2,6], sorted
        in_mat  = reshape([20.0, 30.0, 40.0, 50.0, 60.0], 5, 1)  # = 10·x
        a_grid  = [0.0, 2.0, 3.5, 6.0, 10.0]                    # 0 below, 10 above
        out     = [zeros(length(a_grid), 1)]
        _interp!(out, [in_mat], a_endog, a_grid)
        @test out[1][1, 1] ≈ 20.0       # query 0 < x_min ⇒ flat at in[1]
        @test out[1][2, 1] ≈ 20.0       # query 2 == x_min ⇒ in[1]
        @test out[1][3, 1] ≈ 35.0       # query 3.5 ⇒ 10·3.5
        @test out[1][4, 1] ≈ 60.0       # query 6 == x_max ⇒ in[end]
        @test out[1][5, 1] ≈ 60.0       # query 10 > x_max ⇒ flat at in[end]
    end

    @testset "_egm_interpolate!: per-exog-column independence" begin
        a_endog = hcat([1.0, 2.0, 3.0, 4.0], [0.0, 10.0, 20.0, 30.0])   # two different sorted columns
        in_mat  = hcat([1.0, 4.0, 9.0, 16.0], [-1.0, -2.0, -3.0, -4.0])
        a_grid  = [1.5, 2.5, 3.5, 4.0]
        out     = [zeros(length(a_grid), 2)]
        _interp!(out, [in_mat], a_endog, a_grid)
        # col 1: interp (1,1)(2,4)(3,9)(4,16) at [1.5,2.5,3.5,4] = [2.5,6.5,12.5,16]
        @test vec(out[1][:, 1]) ≈ [2.5, 6.5, 12.5, 16.0]
        # col 2: x-axis [0,10,20,30]; queries all ∈ (0,10) ⇒ interp (0,-1)(10,-2) = -1 - x/10
        @test vec(out[1][:, 2]) ≈ -1.0 .- a_grid ./ 10.0   # [-1.15,-1.25,-1.35,-1.4]
    end

    @testset "_egm_interpolate!: skip_indices leaves those outputs untouched" begin
        a_grid   = collect(range(0.0, 4.0; length = 5)); n_a = length(a_grid); n_e = 2
        a_endog  = repeat(a_grid, 1, n_e)
        in_mats  = [a_endog .* 2, a_endog .* 3, a_endog .* 4]
        out_mats = [fill(-99.0, n_a, n_e) for _ in 1:3]
        _interp!(out_mats, in_mats, a_endog, a_grid; skip_indices = Set(2))
        @test out_mats[1] ≈ repeat(a_grid, 1, n_e) .* 2
        @test out_mats[2] == fill(-99.0, n_a, n_e)         # untouched (skipped)
        @test out_mats[3] ≈ repeat(a_grid, 1, n_e) .* 4
    end

    @testset "_egm_interpolate!: duplicate knots — no crash, no warning, sane output" begin
        # mimics the cap-pinned / floor-clamped EGM x-axis: sorted with runs of duplicates.
        a_endog = reshape([0.0, 0.0, 0.0, 1.0, 2.0, 2.0, 4.004e6], 7, 1)
        in_mat  = reshape([10.0, 11.0, 12.0, 13.0, 14.0, 15.0, 99.0], 7, 1)
        a_grid  = [0.0, 0.5, 1.5, 2.0]
        out     = [zeros(length(a_grid), 1)]
        @test_logs min_level = Logging.Warn _interp!(out, [in_mat], a_endog, a_grid)   # no Warn-level logs
        @test all(isfinite, out[1])
        @test all(10.0 .<= vec(out[1]) .<= 99.0)
        @test out[1][1, 1] ≈ 10.0          # query at the leading knot (x=0) ⇒ in[1]
        @test issorted(vec(out[1]))         # in monotone, knots sorted ⇒ output monotone
    end

    # ── _engine_2d! (d_free=2 ENGINE 2-D primitive — smoke test) ──────────────

    @testset "_engine_2d!: bilinear identity recovery + off-grid + flat extrapolation" begin
        xg = [0.0, 1.5, 3.0]; yg = [0.0, 2.0, 4.0]
        n1, n2 = length(xg), length(yg)
        x_grid = repeat(xg,  1, n2)         # rectilinear: x_grid[i,j] = xg[i]
        y_grid = repeat(yg', n1, 1)         #              y_grid[i,j] = yg[j]
        h(x, y) = 2x + 3y + 5               # affine ⇒ exactly representable by bilinear interp
        f_grid = h.(x_grid, y_grid)
        # query at the grid points themselves ⇒ recover f exactly
        out_at_grid = zeros(n1, n2)
        _eng2d!(out_at_grid, x_grid, y_grid, f_grid, xg, yg; extrapolation = :flat)
        @test out_at_grid ≈ f_grid
        # query a general rectilinear grid within the hull ⇒ the bilinear interpolant = h exactly
        xq = [0.0, 1.0, 2.0, 3.0]; yq = [0.0, 2.0, 4.0]
        out = zeros(length(xq), length(yq))
        _eng2d!(out, x_grid, y_grid, f_grid, xq, yq; extrapolation = :flat)
        @test out ≈ [h(x, y) for x in xq, y in yq]
        # flat extrapolation: a query x below the grid's x-min clamps in x
        out_lo = zeros(1, 1)
        _eng2d!(out_lo, x_grid, y_grid, f_grid, [-5.0], [2.0]; extrapolation = :flat)
        @test out_lo[1, 1] ≈ h(xg[1], 2.0)   # x clamped to xg[1]; y = 2.0 on-grid
    end
end
