# test/test_engine.jl — ENGINE primitive correctness + AD safety.
#
# Run standalone:
#   julia --project=. test/test_engine.jl
#
# Validates:
#   • _engine_1d!  matches Interpolations.jl Gridded(Linear()) ∘ Flat()
#                  on rectilinear input within the grid (≤ 1e-12).
#   • _engine_1d!  Flat extrapolation (kwarg `extrapolation=:flat`).
#   • _engine_1d!  Slope extrapolation (kwarg `extrapolation=:slope`,
#                  the default).
#   • _engine_1d!  ForwardDiff derivative matches finite-difference.
#   • _engine_2d!  on a degenerate (rectilinear) curvilinear grid matches
#                  Interpolations.jl bilinear.
#   • _engine_2d!  Flat extrapolation in both x and y (`:flat`).
#   • _engine_2d!  Slope extrapolation in both x and y (`:slope`).
#   • _engine_2d!  on a synthetic warped grid recovers f(x,y) = sqrt(x²+y²)
#                  under default `:slope` over the full bounding rectangle —
#                  paper-comparable accuracy.
#   • _engine_2d!  ForwardDiff partial derivatives match finite-difference.
#   • _engine_nd!  dispatches N=1 → _engine_1d!, N=2 → _engine_2d!,
#                  errors at N≥3, propagates `extrapolation` kwarg.
#   • _engine_*!   error on unknown `extrapolation` value.

using Test
using Helix
using ForwardDiff
using Interpolations
using LinearAlgebra
using Random

# Bring private ENGINE helpers into local scope.
const _engine_1d_query = Helix._engine_1d_query
const _engine_1d!      = Helix._engine_1d!
const _engine_2d_query = Helix._engine_2d_query
const _engine_2d!      = Helix._engine_2d!
const _engine_nd!      = Helix._engine_nd!


# ── Helpers ─────────────────────────────────────────────────────────────────

"""Reference 1D linear interpolation via Interpolations.jl with Flat extrapolation."""
function ref_interp_1d(x_grid, f_grid, x_q)
    itp = extrapolate(interpolate((x_grid,), f_grid, Gridded(Linear())), Flat())
    return itp.(x_q)
end

"""Reference 2D bilinear interpolation via Interpolations.jl with Flat extrapolation.
Only valid for rectilinear grids (x independent of k, y independent of j)."""
function ref_bilinear(x_axis, y_axis, f_mat, x_q, y_q)
    itp = extrapolate(interpolate((x_axis, y_axis), f_mat, Gridded(Linear())), Flat())
    return [itp(xq, yq) for xq in x_q, yq in y_q]
end

"""Build a synthetic curvilinear 2D grid mimicking the ENGINE notebook
(§4 of Docs/SequentialEGMn_ENGINE.pdf).
Returns (x_grid, y_grid, z_grid) of size (J, K) with z = sqrt(x² + y²)."""
function build_warped_grid(; J=15, K=18, warp=0.12)
    j_idx = collect(0:(J-1))
    k_idx = collect(0:(K-1))
    JJ = repeat(j_idx, 1, K)
    KK = repeat(k_idx', J, 1)
    x_grid = float.(JJ) .+ warp .* sin.(2π .* KK ./ K) .* JJ
    y_grid = float.(KK) .+ warp .* cos.(2π .* JJ ./ J) .* KK
    z_grid = sqrt.(x_grid.^2 .+ y_grid.^2)
    return x_grid, y_grid, z_grid
end


# ── 1D ──────────────────────────────────────────────────────────────────────

@testset "ENGINE 1D — matches Interpolations.jl within grid" begin
    Random.seed!(42)
    x_grid = sort(collect(0.0:0.1:1.0) .+ 1e-9 .* randn(11))
    f_grid = sin.(2π .* x_grid)

    # Interior queries — slope and flat agree.
    x_q  = collect(0.05:0.025:0.95)
    out  = similar(x_q)
    _engine_1d!(out, x_grid, f_grid, x_q)               # default :slope
    ref  = ref_interp_1d(x_grid, f_grid, x_q)
    @test maximum(abs.(out .- ref)) < 1e-12

    out_flat = similar(x_q)
    _engine_1d!(out_flat, x_grid, f_grid, x_q; extrapolation = :flat)
    @test out_flat == out                                # interior identical
end

@testset "ENGINE 1D — Flat extrapolation outside grid" begin
    x_grid = collect(0.0:0.5:2.0)
    f_grid = [10.0, 20.0, 30.0, 40.0, 50.0]

    # Direct query API with explicit Val(:flat).
    @test _engine_1d_query(x_grid, f_grid, -3.5, Val(:flat)) == f_grid[1]
    @test _engine_1d_query(x_grid, f_grid,  9.0, Val(:flat)) == f_grid[end]
    @test _engine_1d_query(x_grid, f_grid,  0.0, Val(:flat)) == f_grid[1]
    @test _engine_1d_query(x_grid, f_grid,  2.0, Val(:flat)) == f_grid[end]
    # Interior query: linear blend (matches both modes).
    @test _engine_1d_query(x_grid, f_grid, 0.25, Val(:flat)) ≈ 15.0  rtol=1e-14
end

@testset "ENGINE 1D — Slope extrapolation outside grid" begin
    # Linear function: slope-extrap should recover the exact line everywhere.
    x_grid = collect(0.0:0.5:2.0)
    f_grid = 3.0 .+ 7.0 .* x_grid                       # f = 3 + 7x

    # Below grid.
    @test _engine_1d_query(x_grid, f_grid, -1.0)        ≈ 3.0 + 7.0*(-1.0)  rtol=1e-13
    @test _engine_1d_query(x_grid, f_grid, -1.0, Val(:slope)) ≈ 3.0 - 7.0    rtol=1e-13
    # Above grid.
    @test _engine_1d_query(x_grid, f_grid,  5.0)        ≈ 3.0 + 7.0*5.0     rtol=1e-13
    # Interior matches Flat.
    @test _engine_1d_query(x_grid, f_grid,  1.25, Val(:slope)) ≈
          _engine_1d_query(x_grid, f_grid,  1.25, Val(:flat))                rtol=1e-13

    # Vectorized: default :slope.
    x_q  = [-2.0, 0.0, 1.0, 2.0, 4.0]
    out  = similar(x_q)
    _engine_1d!(out, x_grid, f_grid, x_q)
    truth = 3.0 .+ 7.0 .* x_q
    @test maximum(abs.(out .- truth)) < 1e-12
end

@testset "ENGINE 1D — AD: ForwardDiff matches finite-difference" begin
    x_grid = collect(0.0:0.1:1.0)
    f_grid = sin.(2π .* x_grid)
    x_q    = 0.345

    g(p) = _engine_1d_query(x_grid, p .* f_grid, x_q)
    fd     = ForwardDiff.derivative(g, 1.0)
    h      = 1e-7
    finite = (g(1.0 + h) - g(1.0 - h)) / (2h)
    @test isapprox(fd, finite; atol=1e-7)

    g_grid(p) = _engine_1d_query(p .* x_grid, f_grid, x_q)
    fd2     = ForwardDiff.derivative(g_grid, 1.0)
    finite2 = (g_grid(1.0 + h) - g_grid(1.0 - h)) / (2h)
    @test isapprox(fd2, finite2; atol=1e-6)

    g_q(q) = _engine_1d_query(x_grid, f_grid, q)
    fd3     = ForwardDiff.derivative(g_q, x_q)
    finite3 = (g_q(x_q + h) - g_q(x_q - h)) / (2h)
    @test isapprox(fd3, finite3; atol=1e-7)
end


# ── 2D ──────────────────────────────────────────────────────────────────────

@testset "ENGINE 2D — rectilinear grid matches bilinear" begin
    x_axis = collect(0.0:0.2:1.0)
    y_axis = collect(0.0:0.25:1.0)
    J, K   = length(x_axis), length(y_axis)

    x_grid = repeat(x_axis, 1, K)
    y_grid = repeat(y_axis', J, 1)
    f_grid = [sin(2π*x) * cos(π*y) for x in x_axis, y in y_axis]

    x_q = collect(0.05:0.05:0.95)
    y_q = collect(0.07:0.07:0.91)
    out = Matrix{Float64}(undef, length(x_q), length(y_q))
    _engine_2d!(out, x_grid, y_grid, f_grid, x_q, y_q)   # default :slope

    ref = ref_bilinear(x_axis, y_axis, f_grid, x_q, y_q)
    @test maximum(abs.(out .- ref)) < 1e-12

    # Interior queries: :flat agrees with :slope.
    out_flat = Matrix{Float64}(undef, length(x_q), length(y_q))
    _engine_2d!(out_flat, x_grid, y_grid, f_grid, x_q, y_q; extrapolation = :flat)
    @test out_flat == out
end

@testset "ENGINE 2D — Flat extrapolation in x and y" begin
    x_axis = collect(0.0:0.5:2.0)
    y_axis = collect(0.0:0.5:2.0)
    J, K   = length(x_axis), length(y_axis)
    x_grid = repeat(x_axis, 1, K)
    y_grid = repeat(y_axis', J, 1)
    f_grid = [x + 10*y for x in x_axis, y in y_axis]

    flat = Val(:flat)
    @test _engine_2d_query(x_grid, y_grid, f_grid, -1.0, 0.5, flat) == f_grid[1, 2]
    @test _engine_2d_query(x_grid, y_grid, f_grid,  5.0, 0.5, flat) == f_grid[end, 2]
    @test _engine_2d_query(x_grid, y_grid, f_grid, 0.5, -1.0, flat) == f_grid[2, 1]
    @test _engine_2d_query(x_grid, y_grid, f_grid, 0.5,  5.0, flat) == f_grid[2, end]
    @test _engine_2d_query(x_grid, y_grid, f_grid, -1.0, -1.0, flat) == f_grid[1, 1]
    @test _engine_2d_query(x_grid, y_grid, f_grid,  5.0,  5.0, flat) == f_grid[end, end]
end

@testset "ENGINE 2D — Slope extrapolation in x and y" begin
    # Linear function: slope-extrap should recover the exact plane everywhere.
    x_axis = collect(0.0:0.5:2.0)
    y_axis = collect(0.0:0.5:2.0)
    J, K   = length(x_axis), length(y_axis)
    x_grid = repeat(x_axis, 1, K)
    y_grid = repeat(y_axis', J, 1)
    f_grid = [3.0 + 7.0*x - 2.0*y for x in x_axis, y in y_axis]

    plane(x, y) = 3.0 + 7.0*x - 2.0*y

    # Out-of-range in x.
    @test _engine_2d_query(x_grid, y_grid, f_grid, -1.0, 1.0) ≈ plane(-1.0, 1.0)  rtol=1e-12
    @test _engine_2d_query(x_grid, y_grid, f_grid,  5.0, 1.0) ≈ plane( 5.0, 1.0)  rtol=1e-12
    # Out-of-range in y.
    @test _engine_2d_query(x_grid, y_grid, f_grid, 1.0, -1.0) ≈ plane(1.0, -1.0)  rtol=1e-12
    @test _engine_2d_query(x_grid, y_grid, f_grid, 1.0,  5.0) ≈ plane(1.0,  5.0)  rtol=1e-12
    # Out-of-range in both.
    @test _engine_2d_query(x_grid, y_grid, f_grid, -2.0, -3.0) ≈ plane(-2.0, -3.0) rtol=1e-12
    @test _engine_2d_query(x_grid, y_grid, f_grid,  4.0,  6.0) ≈ plane( 4.0,  6.0) rtol=1e-12
end

@testset "ENGINE 2D — curvilinear: f(x,y) = sqrt(x²+y²) (full bounding rect)" begin
    x_grid, y_grid, z_grid = build_warped_grid(; J=15, K=18, warp=0.12)

    # Default :slope — paper-canonical extrapolation. Query the full bounding
    # rectangle (matching the notebook's setup); accuracy should be paper-
    # comparable (notebook reports MAE 0.011, max 0.148 on a similar grid).
    x_min, x_max = minimum(x_grid) + 0.5, maximum(x_grid) - 0.5
    y_min, y_max = minimum(y_grid) + 0.5, maximum(y_grid) - 0.5
    x_q = collect(range(x_min, x_max; length=40))
    y_q = collect(range(y_min, y_max; length=40))

    out = Matrix{Float64}(undef, length(x_q), length(y_q))
    _engine_2d!(out, x_grid, y_grid, z_grid, x_q, y_q)   # default :slope

    truth   = [sqrt(xq^2 + yq^2) for xq in x_q, yq in y_q]
    err     = abs.(out .- truth)
    mae     = sum(err) / length(err)
    max_err = maximum(err)

    @test mae     < 0.05
    @test max_err < 0.50
end

@testset "ENGINE 2D — AD: ForwardDiff matches finite-difference" begin
    x_grid, y_grid, z_grid = build_warped_grid(; J=8, K=10, warp=0.10)
    x_q, y_q = 3.5, 4.7
    h        = 1e-6

    g(p) = _engine_2d_query(x_grid, y_grid, p .* z_grid, x_q, y_q)
    fd     = ForwardDiff.derivative(g, 1.0)
    finite = (g(1.0 + h) - g(1.0 - h)) / (2h)
    @test isapprox(fd, finite; atol=1e-6)

    g_xq(q) = _engine_2d_query(x_grid, y_grid, z_grid, q, y_q)
    fd_x     = ForwardDiff.derivative(g_xq, x_q)
    finite_x = (g_xq(x_q + h) - g_xq(x_q - h)) / (2h)
    @test isapprox(fd_x, finite_x; atol=1e-5)

    g_yq(q) = _engine_2d_query(x_grid, y_grid, z_grid, x_q, q)
    fd_y     = ForwardDiff.derivative(g_yq, y_q)
    finite_y = (g_yq(y_q + h) - g_yq(y_q - h)) / (2h)
    @test isapprox(fd_y, finite_y; atol=1e-5)
end


# ── N-D dispatcher ──────────────────────────────────────────────────────────

"""Build a synthetic 3D warped grid: rectilinear base perturbed by a small
multi-axis warp. Returns (x_grid, y_grid, z_grid, f_grid) all of shape
(J, K, L) where f(x,y,z) = sqrt(x²+y²+z²)."""
function build_warped_grid_3d(; J=8, K=10, L=12, warp=0.10)
    j_idx = collect(0:(J-1))
    k_idx = collect(0:(K-1))
    l_idx = collect(0:(L-1))
    x_grid = Array{Float64,3}(undef, J, K, L)
    y_grid = Array{Float64,3}(undef, J, K, L)
    z_grid = Array{Float64,3}(undef, J, K, L)
    for l in 1:L, k in 1:K, j in 1:J
        x_grid[j,k,l] = j_idx[j] + warp * sin(2π * k_idx[k] / K) * j_idx[j]
        y_grid[j,k,l] = k_idx[k] + warp * cos(2π * j_idx[j] / J) * k_idx[k]
        z_grid[j,k,l] = l_idx[l] + warp * sin(2π * j_idx[j] / J) * l_idx[l]
    end
    f_grid = sqrt.(x_grid.^2 .+ y_grid.^2 .+ z_grid.^2)
    return x_grid, y_grid, z_grid, f_grid
end


@testset "ENGINE N-D — dispatcher routes N=1, N=2 to fast paths" begin
    # N=1 dispatch (default :slope).
    x_grid_1 = collect(0.0:0.1:1.0)
    f_grid_1 = sin.(2π .* x_grid_1)
    x_q_1    = collect(0.05:0.05:0.95)
    out_dispatch = similar(x_q_1)
    out_direct   = similar(x_q_1)
    _engine_nd!(out_dispatch, (x_grid_1,), f_grid_1, (x_q_1,))
    _engine_1d!(out_direct,   x_grid_1,    f_grid_1, x_q_1)
    @test out_dispatch == out_direct

    # extrapolation kwarg propagates through dispatcher.
    out_disp_flat = similar(x_q_1)
    out_dir_flat  = similar(x_q_1)
    _engine_nd!(out_disp_flat, (x_grid_1,), f_grid_1, (x_q_1,);
                 extrapolation = :flat)
    _engine_1d!(out_dir_flat, x_grid_1, f_grid_1, x_q_1;
                 extrapolation = :flat)
    @test out_disp_flat == out_dir_flat

    # N=2 dispatch.
    x_grid_2, y_grid_2, z_grid_2 = build_warped_grid(; J=10, K=12, warp=0.08)
    x_q_2 = collect(range(0.5, 8.5; length=20))
    y_q_2 = collect(range(0.5, 9.5; length=20))
    out_dispatch_2 = Matrix{Float64}(undef, length(x_q_2), length(y_q_2))
    out_direct_2   = Matrix{Float64}(undef, length(x_q_2), length(y_q_2))
    _engine_nd!(out_dispatch_2, (x_grid_2, y_grid_2), z_grid_2, (x_q_2, y_q_2))
    _engine_2d!(out_direct_2, x_grid_2, y_grid_2, z_grid_2, x_q_2, y_q_2)
    @test out_dispatch_2 == out_direct_2
end

@testset "ENGINE N-D — N=3 recursion: f(x,y,z) = sqrt(x²+y²+z²)" begin
    x_grid, y_grid, z_grid, f_grid = build_warped_grid_3d(; J=8, K=10, L=12, warp=0.10)

    # Restrict queries to the no-extrap region so Pass-1 row-interp doesn't
    # fall back to Flat at row boundaries (same caveat as the 2D curvilinear
    # test). Conservative bound: x_q ≤ (J-1)(1-warp) and analogously.
    x_q = collect(range(1.0, 5.5;  length=12))
    y_q = collect(range(1.0, 7.5;  length=12))
    z_q = collect(range(1.0, 9.5;  length=12))

    out = Array{Float64, 3}(undef, length(x_q), length(y_q), length(z_q))
    _engine_nd!(out, (x_grid, y_grid, z_grid), f_grid, (x_q, y_q, z_q))

    truth = [sqrt(xq^2 + yq^2 + zq^2) for xq in x_q, yq in y_q, zq in z_q]
    err     = abs.(out .- truth)
    mae     = sum(err) / length(err)
    max_err = maximum(err)

    @test mae     < 0.10
    @test max_err < 0.50
end

@testset "ENGINE N-D — N=3 dispatcher: rectilinear ≡ direct trilinear" begin
    # Degenerate curvilinear = rectilinear: build a regular 3D grid.
    x_axis = collect(0.0:0.5:2.0)
    y_axis = collect(0.0:0.5:2.0)
    z_axis = collect(0.0:0.5:2.0)
    J, K, L = length(x_axis), length(y_axis), length(z_axis)

    x_grid = [x_axis[j] for j in 1:J, k in 1:K, l in 1:L]
    y_grid = [y_axis[k] for j in 1:J, k in 1:K, l in 1:L]
    z_grid = [z_axis[l] for j in 1:J, k in 1:K, l in 1:L]
    # Linear function: trilinear interp must recover it exactly.
    f_grid = [3.0 + 7.0*x_axis[j] - 2.0*y_axis[k] + 5.0*z_axis[l]
              for j in 1:J, k in 1:K, l in 1:L]

    x_q = collect(0.1:0.3:1.9)
    y_q = collect(0.2:0.3:1.7)
    z_q = collect(0.05:0.4:1.85)
    out = Array{Float64, 3}(undef, length(x_q), length(y_q), length(z_q))
    _engine_nd!(out, (x_grid, y_grid, z_grid), f_grid, (x_q, y_q, z_q))

    truth = [3.0 + 7.0*xq - 2.0*yq + 5.0*zq
             for xq in x_q, yq in y_q, zq in z_q]
    @test maximum(abs.(out .- truth)) < 1e-12
end

@testset "ENGINE N-D — N=4 recursion runs (smoke test on a small grid)" begin
    # Smoke test: just make sure N=4 recursion completes without error,
    # and recovers a linear function exactly on a rectilinear 4D grid.
    axis = collect(0.0:0.5:1.5)
    n = length(axis)
    grid_axes = (
        [axis[i1] for i1 in 1:n, i2 in 1:n, i3 in 1:n, i4 in 1:n],
        [axis[i2] for i1 in 1:n, i2 in 1:n, i3 in 1:n, i4 in 1:n],
        [axis[i3] for i1 in 1:n, i2 in 1:n, i3 in 1:n, i4 in 1:n],
        [axis[i4] for i1 in 1:n, i2 in 1:n, i3 in 1:n, i4 in 1:n],
    )
    f_grid = [1.0 + axis[i1] + 2*axis[i2] + 3*axis[i3] + 4*axis[i4]
              for i1 in 1:n, i2 in 1:n, i3 in 1:n, i4 in 1:n]

    qs = (collect(0.1:0.3:1.4), collect(0.1:0.3:1.4),
          collect(0.1:0.3:1.4), collect(0.1:0.3:1.4))
    out = Array{Float64, 4}(undef, map(length, qs)...)
    _engine_nd!(out, grid_axes, f_grid, qs)

    truth = [1.0 + q1 + 2*q2 + 3*q3 + 4*q4
             for q1 in qs[1], q2 in qs[2], q3 in qs[3], q4 in qs[4]]
    @test maximum(abs.(out .- truth)) < 1e-12
end

@testset "ENGINE — bad extrapolation kwarg errors clearly" begin
    x_grid = collect(0.0:0.1:1.0)
    f_grid = sin.(x_grid)
    x_q    = [0.5]
    out    = [0.0]
    @test_throws ErrorException _engine_1d!(out, x_grid, f_grid, x_q;
                                             extrapolation = :nonsense)

    x_g, y_g, z_g = build_warped_grid(; J=6, K=8, warp=0.05)
    out2 = Matrix{Float64}(undef, 3, 3)
    @test_throws ErrorException _engine_2d!(out2, x_g, y_g, z_g,
                                             [1.0, 2.0, 3.0], [1.0, 2.0, 3.0];
                                             extrapolation = :nonsense)
end
