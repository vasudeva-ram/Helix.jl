# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ─────────────────────────────────────────────────────────────────────────────
# ENGINE — ENdogenous Grid INterpolation and Extrapolation
#
# Multivariate linear interpolation on the curvilinear grids produced by EGM
# inversion. Implementation of Lujan (2026, §4): two-pass sequential 1D
# interpolation that exploits the topological regularity of EGM grids
# (fold-free + IPM + IPO) without geometric cell location.
#
# Status: WIRED INTO the het-block Stage-2 EGM interpolation. `_run_branch_runtime!`
# (HeterogeneousBlockCompiler.jl) dispatches per free-ESV count: d_free==1 uses the
# legacy `_egm_interpolate!`; d_free==2 calls `_engine_2d!` per (pinned-coord × exog)
# slice with `extrapolation=:flat`; d_free≥3 (ENGINE n-D) is not yet reached by any
# shipped model. Production callers pass `:flat` (economic-model use); `:slope`
# (paper-canonical) remains the standalone default for benchmark fidelity.
# Public API of Helix exposes nothing here; all helpers are private.
#
# Dimension order (Lujan §4.2): the INNER pass (j / dim-1 / `x`) is `free_esvs[1]`,
# the OUTER pass (k / dim-2 / `y`) is `free_esvs[2]`, in het-dimension declaration
# order. For the two-asset model that is (b, a) → liquid `b` interpolated first
# (smoother; no adjustment cost), illiquid `a` second — matching the paper's advice
# to interpolate the smoother dimension first. ENGINE's row binary-search REQUIRES
# the per-row y-crossing to be monotone in k (IPM/IPO); a continuation value that
# violates this yields wrong interpolants.
#
# Extrapolation modes: every kernel is parameterized by a `Val{:slope}` or
# `Val{:flat}` dispatch tag. `:slope` (default) is the paper-canonical
# behaviour — extend boundary slopes outside the grid, allowing the linear
# blend coefficient α to leave [0, 1]. `:flat` clamps to the boundary value,
# matching the existing N=1 `_egm_interpolate!` path. User-facing
# `_engine_*!` functions take `extrapolation::Symbol = :slope` as a kwarg
# and resolve to a Val at the entry point so the inner loop is type-stable.
#
# Scope of this file:
#   _engine_1d!  — vectorized 1D linear interpolation. Bit-equal to
#                  Interpolations.jl Gridded(Linear()) ∘ Flat() within the
#                  grid (and outside under `extrapolation=:flat`); under
#                  `:slope`, extends the first/last segment's slope.
#   _engine_2d!  — Algorithm 1 from Lujan (2026, §4.2): binary search on
#                  rows (the outer dim, "k") + plain binary search on
#                  columns (the inner dim, "j"). IPO-bounded bracket reuse
#                  is a follow-up; correctness is identical without it.
#   _engine_nd!  — generic dispatcher for any N ≥ 1. N=1 and N=2 forward
#                  to the optimized direct kernels above. N≥3 uses naive
#                  recursion: peel axis 1, 1D-interp at queries[1] for the
#                  function and every carried-axis coordinate, recurse on
#                  the (N-1)-D inner problem. Naive in the sense that
#                  intermediate arrays are allocated per query; pre-allocated
#                  buffers + bracket-sharing are deferred optimizations.
#                  Higher-dim IPO analogues (§4.2.1 of Lujan 2026) are
#                  also a follow-up — the recursion is correct without them,
#                  just slower.
#
# AD safety: comparisons (<, <=, >=, etc.) on ForwardDiff Duals reduce to
# the primal value, so binary searches are correct under AD without explicit
# `ForwardDiff.value` calls. Linear blends use the original (potentially Dual)
# arithmetic to preserve partial-derivative chains. No internal allocations
# in the hot path.
# ─────────────────────────────────────────────────────────────────────────────


# ── 1D — vectorized linear interpolation ────────────────────────────────────

"""
    _engine_1d_query(x_grid, f_grid, x_q[, ::Val{S}=Val(:slope)]) -> f̂

Single-query 1D linear interpolation. Binary search on the sorted `x_grid`
to bracket `x_q`, then linear blend `f_grid[lo]` and `f_grid[lo+1]`.

Extrapolation outside `[x_grid[1], x_grid[end]]`:
- `Val(:slope)` (default): extend the first/last segment's slope (α may be
  outside `[0, 1]`).
- `Val(:flat)`: return the boundary `f_grid` value.

Caller's responsibility: `x_grid` is sorted ascending; `length(f_grid) == length(x_grid)`.
"""
@inline function _engine_1d_query(x_grid::AbstractVector,
                                   f_grid::AbstractVector,
                                   x_q,
                                   ::Val{S}) where S
    n = length(x_grid)
    @inbounds begin
        if x_q <= x_grid[1]
            if S === :flat
                return f_grid[1]
            else  # :slope
                α = (x_q - x_grid[1]) / (x_grid[2] - x_grid[1])
                return (one(α) - α) * f_grid[1] + α * f_grid[2]
            end
        elseif x_q >= x_grid[n]
            if S === :flat
                return f_grid[n]
            else  # :slope
                α = (x_q - x_grid[n-1]) / (x_grid[n] - x_grid[n-1])
                return (one(α) - α) * f_grid[n-1] + α * f_grid[n]
            end
        end
        # Interior: binary search bracket then linear blend.
        lo, hi = 1, n
        while hi - lo > 1
            mid = (lo + hi) >>> 1
            if x_grid[mid] <= x_q
                lo = mid
            else
                hi = mid
            end
        end
        α = (x_q - x_grid[lo]) / (x_grid[lo+1] - x_grid[lo])
        return (one(α) - α) * f_grid[lo] + α * f_grid[lo+1]
    end
end

@inline _engine_1d_query(x_grid::AbstractVector, f_grid::AbstractVector, x_q) =
    _engine_1d_query(x_grid, f_grid, x_q, Val(:slope))


"""
    _engine_1d!(out, x_grid, f_grid, x_query; extrapolation = :slope) -> out

Vectorized 1D linear interpolation. Writes
`out[q] = _engine_1d_query(x_grid, f_grid, x_query[q], Val(extrapolation))` for
each `q`.

- `out`:           pre-allocated length-(n_q) vector.
- `x_grid`:        sorted ascending, length n_g.
- `f_grid`:        function values at each grid point, length n_g.
- `x_query`:       query points (any order), length n_q.
- `extrapolation`: `:slope` (default) or `:flat`. See `_engine_1d_query`.
"""
function _engine_1d!(out::AbstractVector,
                      x_grid::AbstractVector,
                      f_grid::AbstractVector,
                      x_query::AbstractVector;
                      extrapolation::Symbol = :slope)
    if extrapolation === :slope
        return _engine_1d_kernel!(out, x_grid, f_grid, x_query, Val(:slope))
    elseif extrapolation === :flat
        return _engine_1d_kernel!(out, x_grid, f_grid, x_query, Val(:flat))
    else
        error("_engine_1d!: extrapolation must be :slope or :flat, got :$extrapolation")
    end
end

function _engine_1d_kernel!(out::AbstractVector,
                             x_grid::AbstractVector,
                             f_grid::AbstractVector,
                             x_query::AbstractVector,
                             extrap::Val)
    @assert length(f_grid) == length(x_grid) "ENGINE 1D: f_grid length must match x_grid"
    @assert length(out)    == length(x_query) "ENGINE 1D: out length must match x_query"
    @inbounds for q in eachindex(x_query)
        out[q] = _engine_1d_query(x_grid, f_grid, x_query[q], extrap)
    end
    return out
end


# ── 2D — Algorithm 1 (Lujan 2026) ───────────────────────────────────────────

"""
    _engine_2d_row_interp(x_grid, y_grid, f_grid, k, x_q, ::Val{S}) -> (ŷ_k, f̂_k)

Pass-1 inner kernel: within column `k` (a fixed "row" of the 2D curvilinear
grid in the paper's terminology), 1D-interpolate along the j-axis at query
`x_q`. Returns the intermediate y-coordinate `ŷ_k` and function value `f̂_k`
at `x_q` along that row.

Extrapolation in `x` outside the row's range follows the dispatch tag:
`Val(:slope)` extends the first/last j-segment's slope; `Val(:flat)` clamps
to the corner value.
"""
@inline function _engine_2d_row_interp(x_grid::AbstractMatrix,
                                        y_grid::AbstractMatrix,
                                        f_grid::AbstractMatrix,
                                        k::Int, x_q,
                                        ::Val{S}) where S
    n_j = size(x_grid, 1)
    @inbounds begin
        x_lo = x_grid[1, k]
        x_hi = x_grid[n_j, k]
        if x_q <= x_lo
            if S === :flat
                return (y_grid[1, k], f_grid[1, k])
            else  # :slope
                α = (x_q - x_lo) / (x_grid[2, k] - x_lo)
                one_minus_α = one(α) - α
                ŷ = one_minus_α * y_grid[1, k] + α * y_grid[2, k]
                f̂ = one_minus_α * f_grid[1, k] + α * f_grid[2, k]
                return (ŷ, f̂)
            end
        elseif x_q >= x_hi
            if S === :flat
                return (y_grid[n_j, k], f_grid[n_j, k])
            else  # :slope
                α = (x_q - x_grid[n_j-1, k]) / (x_hi - x_grid[n_j-1, k])
                one_minus_α = one(α) - α
                ŷ = one_minus_α * y_grid[n_j-1, k] + α * y_grid[n_j, k]
                f̂ = one_minus_α * f_grid[n_j-1, k] + α * f_grid[n_j, k]
                return (ŷ, f̂)
            end
        end
        # Interior: binary search along j.
        lo, hi = 1, n_j
        while hi - lo > 1
            mid = (lo + hi) >>> 1
            if x_grid[mid, k] <= x_q
                lo = mid
            else
                hi = mid
            end
        end
        α = (x_q - x_grid[lo, k]) / (x_grid[lo+1, k] - x_grid[lo, k])
        one_minus_α = one(α) - α
        ŷ = one_minus_α * y_grid[lo,   k] + α * y_grid[lo+1, k]
        f̂ = one_minus_α * f_grid[lo,   k] + α * f_grid[lo+1, k]
        return (ŷ, f̂)
    end
end


"""
    _engine_2d_query(x_grid, y_grid, f_grid, x_q, y_q[, ::Val{S}=Val(:slope)]) -> f̂

Single-query ENGINE 2D interpolation. Implements Algorithm 1 from
Lujan (2026, §4.2):

  Pass 1 — for each visited row k, compute (ŷ_k, f̂_k) at `x_q` via
  `_engine_2d_row_interp`. Binary-search rows so the bounding row band
  [k_l, k_h] satisfies ŷ_l ≤ y_q < ŷ_h.

  Pass 2 — linear blend f̂ = (1 - t) · f̂_l + t · f̂_h with
  t = (y_q - ŷ_l) / (ŷ_h - ŷ_l).

Extrapolation in y is governed by the dispatch tag: `Val(:slope)` (default)
extends the first/last k-segment's slope across rows, allowing t to leave
`[0, 1]`. `Val(:flat)` clamps to the boundary row's f̂.

Grid layout: index `(j, k)` ↔ physical coordinate `(x_grid[j,k], y_grid[j,k])`
with function value `f_grid[j,k]`. The j-direction (inner pass, ESV1 in the
EGM context) varies along the first matrix dim; the k-direction (outer pass,
ESV2) varies along the second.
"""
function _engine_2d_query(x_grid::AbstractMatrix,
                           y_grid::AbstractMatrix,
                           f_grid::AbstractMatrix,
                           x_q, y_q,
                           extrap::Val{S}) where S
    n_k = size(x_grid, 2)

    # Always evaluate row 1 and row n_k — needed for the y-boundary check
    # under both modes, and for the binary-search initial bracket under :flat.
    ŷ_1, f̂_1 = _engine_2d_row_interp(x_grid, y_grid, f_grid, 1,   x_q, extrap)
    ŷ_K, f̂_K = _engine_2d_row_interp(x_grid, y_grid, f_grid, n_k, x_q, extrap)

    if y_q <= ŷ_1
        if S === :flat
            return f̂_1
        else  # :slope: extend slope using rows (1, 2)
            ŷ_2, f̂_2 = _engine_2d_row_interp(x_grid, y_grid, f_grid, 2, x_q, extrap)
            t = (y_q - ŷ_1) / (ŷ_2 - ŷ_1)
            return (one(t) - t) * f̂_1 + t * f̂_2
        end
    end
    if y_q >= ŷ_K
        if S === :flat
            return f̂_K
        else  # :slope: extend slope using rows (n_k-1, n_k)
            ŷ_Km1, f̂_Km1 = _engine_2d_row_interp(x_grid, y_grid, f_grid, n_k - 1, x_q, extrap)
            t = (y_q - ŷ_Km1) / (ŷ_K - ŷ_Km1)
            return (one(t) - t) * f̂_Km1 + t * f̂_K
        end
    end

    # Interior: binary search rows.
    k_l, ŷ_l, f̂_l = 1,   ŷ_1, f̂_1
    k_h, ŷ_h, f̂_h = n_k, ŷ_K, f̂_K
    while k_h - k_l > 1
        k_m = (k_l + k_h) >>> 1
        ŷ_m, f̂_m = _engine_2d_row_interp(x_grid, y_grid, f_grid, k_m, x_q, extrap)
        if ŷ_m <= y_q
            k_l, ŷ_l, f̂_l = k_m, ŷ_m, f̂_m
        else
            k_h, ŷ_h, f̂_h = k_m, ŷ_m, f̂_m
        end
    end

    # Pass 2: linear blend in y.
    t = (y_q - ŷ_l) / (ŷ_h - ŷ_l)
    return (one(t) - t) * f̂_l + t * f̂_h
end


# ── out-of-domain predicates ────────────────────────────────────────────────

"""
    _engine_1d_extrapolated(x_grid, x_q) -> Bool

True iff `x_q` lies outside the knot range `[x_grid[1], x_grid[end]]`, i.e. the
value returned by `_engine_1d_query` / `_egm_interpolate!` is a `:flat` clamp
rather than an interpolant. Callers use this to mark the query as OUT OF DOMAIN
for the branch that produced `x_grid`.
"""
@inline _engine_1d_extrapolated(x_grid::AbstractVector, x_q) =
    (x_q <= x_grid[1]) || (x_q >= x_grid[length(x_grid)])

"""
    _engine_2d_extrapolated(x_grid, y_grid, x_q, y_q) -> Bool

True iff `_engine_2d_query(..., Val(:flat))` would clamp rather than interpolate
at `(x_q, y_q)`. Mirrors that function's control flow exactly:

  * y-clamp — `y_q` outside `[ŷ_1, ŷ_{n_k}]`, the row-interpolated y-crossings
    at the first and last rows.
  * x-clamp — `x_q` outside `[x_grid[1,k], x_grid[n_j,k]]` for either of the two
    rows that bracket `y_q` (those are the rows whose values get blended).

Comparisons on ForwardDiff Duals reduce to the primal, so this is AD-safe.
"""
function _engine_2d_extrapolated(x_grid::AbstractMatrix, y_grid::AbstractMatrix, x_q, y_q)
    n_j, n_k = size(x_grid)
    @inbounds begin
        rowx(k) = (x_q <= x_grid[1, k]) || (x_q >= x_grid[n_j, k])
        # ŷ_k at x_q. `f_grid` is unused for the y-coordinate, so pass y_grid.
        ŷ(k) = _engine_2d_row_interp(x_grid, y_grid, y_grid, k, x_q, Val(:flat))[1]

        ŷ_1 = ŷ(1); ŷ_K = ŷ(n_k)
        (y_q <= ŷ_1 || y_q >= ŷ_K) && return true

        k_l, k_h = 1, n_k
        while k_h - k_l > 1
            k_m = (k_l + k_h) >>> 1
            if ŷ(k_m) <= y_q; k_l = k_m else k_h = k_m end
        end
        return rowx(k_l) || rowx(k_h)
    end
end

"""
    _engine_2d_extrap_mask!(out, x_grid, y_grid, x_query, y_query) -> out

Fill `out[qx, qy]` with `_engine_2d_extrapolated(...)` over the query cross-product,
matching `_engine_2d!`'s output layout.
"""
function _engine_2d_extrap_mask!(out::AbstractMatrix{Bool},
                                  x_grid::AbstractMatrix, y_grid::AbstractMatrix,
                                  x_query::AbstractVector, y_query::AbstractVector)
    @inbounds for qy in eachindex(y_query), qx in eachindex(x_query)
        out[qx, qy] = _engine_2d_extrapolated(x_grid, y_grid, x_query[qx], y_query[qy])
    end
    out
end


@inline _engine_2d_query(x_grid::AbstractMatrix, y_grid::AbstractMatrix,
                          f_grid::AbstractMatrix, x_q, y_q) =
    _engine_2d_query(x_grid, y_grid, f_grid, x_q, y_q, Val(:slope))


"""
    _engine_2d_rows_ordered(x_grid, y_grid, x_query) -> Bool

The condition that the row search of `_engine_2d_query` needs. For a query
`x_q`, the search brackets the query between two rows `k` by a binary search on
the crossing ŷ_k(x_q): the value of `y` along row `k` at `x = x_q`. The search
is right only if ŷ_k(x_q) increases with `k`, at every `x_q`. Knots sorted
along each axis do not imply it. Returns `false` at the first query column
where it fails. The crossings use the flat rule beyond a row's ends, as the
search does. Measured on the two-asset tutorial (2026-11-30): no failure in
4.07 million columns; the test costs about 5% of the interpolation.
"""
function _engine_2d_rows_ordered(x_grid::AbstractMatrix, y_grid::AbstractMatrix,
                                 x_query::AbstractVector)
    n_k = size(x_grid, 2)
    @inbounds for x_q in x_query
        prev = _engine_2d_row_interp(x_grid, y_grid, y_grid, 1, x_q, Val(:flat))[1]
        for k in 2:n_k
            cur = _engine_2d_row_interp(x_grid, y_grid, y_grid, k, x_q, Val(:flat))[1]
            cur < prev && return false
            prev = cur
        end
    end
    return true
end

"""
    _engine_2d!(out, x_grid, y_grid, f_grid, x_query, y_query; extrapolation = :slope) -> out

Vectorized ENGINE 2D over a rectilinear query grid. Each `(qx, qy)` cell of
`out` is filled by `_engine_2d_query(x_grid, y_grid, f_grid, x_query[qx],
y_query[qy], Val(extrapolation))`.

- `out`:           pre-allocated `(n_qx, n_qy)` matrix.
- `x_grid`:        `(n_g1, n_g2)` curvilinear x-coords.
- `y_grid`:        `(n_g1, n_g2)` curvilinear y-coords.
- `f_grid`:        `(n_g1, n_g2)` function values at each grid point.
- `x_query`:       length-`n_qx` rectilinear x query points.
- `y_query`:       length-`n_qy` rectilinear y query points.
- `extrapolation`: `:slope` (default) or `:flat`. See `_engine_2d_query`.

The inner loop iterates `qx` fastest (column-major friendly for downstream
reshapes).
"""
function _engine_2d!(out::AbstractMatrix,
                      x_grid::AbstractMatrix,
                      y_grid::AbstractMatrix,
                      f_grid::AbstractMatrix,
                      x_query::AbstractVector,
                      y_query::AbstractVector;
                      extrapolation::Symbol = :slope)
    if extrapolation === :slope
        return _engine_2d_kernel!(out, x_grid, y_grid, f_grid, x_query, y_query, Val(:slope))
    elseif extrapolation === :flat
        return _engine_2d_kernel!(out, x_grid, y_grid, f_grid, x_query, y_query, Val(:flat))
    else
        error("_engine_2d!: extrapolation must be :slope or :flat, got :$extrapolation")
    end
end

function _engine_2d_kernel!(out::AbstractMatrix,
                             x_grid::AbstractMatrix,
                             y_grid::AbstractMatrix,
                             f_grid::AbstractMatrix,
                             x_query::AbstractVector,
                             y_query::AbstractVector,
                             extrap::Val)
    n_qx = length(x_query)
    n_qy = length(y_query)
    @assert size(out) == (n_qx, n_qy) "ENGINE 2D: out shape must be (n_qx, n_qy)"
    @assert size(x_grid) == size(y_grid) == size(f_grid) "ENGINE 2D: x_grid, y_grid, f_grid must share shape"
    @inbounds for qy in 1:n_qy, qx in 1:n_qx
        out[qx, qy] = _engine_2d_query(x_grid, y_grid, f_grid,
                                        x_query[qx], y_query[qy], extrap)
    end
    return out
end


# ── N-D — generic dispatcher with naive recursion for N ≥ 3 ────────────────

"""
    _engine_nd_query(grid_axes, f_grid, queries, ::Val{S}) -> f̂

Single-query N-D ENGINE interpolation for any N ≥ 1. Dispatches:
  - N=1 → `_engine_1d_query`
  - N=2 → `_engine_2d_query`
  - N≥3 → naive recursion: peel axis 1, 1D-interp at `queries[1]` for every
          inner cell — both the function value AND each axis (k=2..N)'s
          carried coordinate — to produce an (N-1)-D inner problem; recurse.

Naive in the sense that intermediate `(J_2, …, J_N)`-shaped arrays are
allocated at each recursion level. Acceptable for correctness; pre-allocated
shared buffers and bracket-sharing across the (N-1) carried interpolations
are deferred optimizations. The IPO analogue for higher dims (§4.2.1 of
Lujan 2026) is also a follow-up; until then, complexity is
`O(∏_{m=2..N} J_m · log J_1)` per query for the outermost level, recursing.
"""
function _engine_nd_query(grid_axes::NTuple{N, <:AbstractArray},
                           f_grid::AbstractArray{T_f, N},
                           queries::NTuple{N, <:Real},
                           extrap::Val{S}) where {N, T_f, S}
    if N == 1
        return _engine_1d_query(grid_axes[1], f_grid, queries[1], extrap)
    elseif N == 2
        return _engine_2d_query(grid_axes[1], grid_axes[2], f_grid,
                                  queries[1], queries[2], extrap)
    end

    # N ≥ 3: peel axis 1.
    # For each (i_2, …, i_N), 1D-interp at queries[1] for f and for each
    # carried axis k=2..N to produce an (N-1)-D inner problem.
    inner_shape = size(f_grid)[2:end]   # (J_2, …, J_N)

    # Intermediate (N-1)-D arrays. Eltype = T_f catches the promoted output
    # of any 1D linear blend with grid axes (works under ForwardDiff Duals).
    inner_grid_axes = ntuple(N - 1) do _
        Array{T_f}(undef, inner_shape...)
    end
    inner_f_grid = Array{T_f}(undef, inner_shape...)

    @inbounds for I in CartesianIndices(inner_shape)
        x_grid_j1 = view(grid_axes[1], :, I.I...)   # length J_1
        # Carried axis coords (k = 2..N).
        for k in 2:N
            inner_grid_axes[k - 1][I] = _engine_1d_query(
                x_grid_j1,
                view(grid_axes[k], :, I.I...),
                queries[1],
                extrap)
        end
        # Function value.
        inner_f_grid[I] = _engine_1d_query(
            x_grid_j1,
            view(f_grid, :, I.I...),
            queries[1],
            extrap)
    end

    inner_queries = ntuple(i -> queries[i + 1], Val(N - 1))
    return _engine_nd_query(inner_grid_axes, inner_f_grid, inner_queries, extrap)
end


"""
    _engine_nd!(out, grid_axes, f_grid, queries; extrapolation = :slope) -> out

Vectorized N-D ENGINE over a rectilinear query grid. Dispatches N=1 / N=2
to the optimized direct kernels (`_engine_1d!` / `_engine_2d!`); for N ≥ 3
loops over the query Cartesian product and calls `_engine_nd_query` per
point.

- `grid_axes`:     NTuple of N AbstractArrays, each shape `(n_g1, …, n_gN)`,
                   giving the physical coordinate of each axis at every grid index.
- `f_grid`:        `(n_g1, …, n_gN)` function values.
- `queries`:       NTuple of N AbstractVectors, the rectilinear query points.
- `out`:           N-D output array of size matching `queries` lengths.
- `extrapolation`: `:slope` (default) or `:flat`.
"""
function _engine_nd!(out::AbstractArray{T_out, N},
                      grid_axes::NTuple{N, <:AbstractArray},
                      f_grid::AbstractArray{T_f, N},
                      queries::NTuple{N, <:AbstractVector};
                      extrapolation::Symbol = :slope) where {T_out, T_f, N}
    if N == 1
        return _engine_1d!(vec(out), grid_axes[1], vec(f_grid), queries[1];
                            extrapolation)
    elseif N == 2
        return _engine_2d!(out,
                            grid_axes[1], grid_axes[2], f_grid,
                            queries[1], queries[2];
                            extrapolation)
    end

    # N ≥ 3: loop over query Cartesian product, dispatch to recursive kernel.
    if extrapolation === :slope
        return _engine_nd_kernel!(out, grid_axes, f_grid, queries, Val(:slope))
    elseif extrapolation === :flat
        return _engine_nd_kernel!(out, grid_axes, f_grid, queries, Val(:flat))
    else
        error("_engine_nd!: extrapolation must be :slope or :flat, got :$extrapolation")
    end
end

function _engine_nd_kernel!(out::AbstractArray{T_out, N},
                             grid_axes::NTuple{N, <:AbstractArray},
                             f_grid::AbstractArray{T_f, N},
                             queries::NTuple{N, <:AbstractVector},
                             extrap::Val) where {T_out, T_f, N}
    @assert size(out) == map(length, queries) "ENGINE n-D: out shape must match queries lengths"
    @inbounds for I in CartesianIndices(out)
        q_tuple = ntuple(i -> queries[i][I[i]], Val(N))
        out[I]  = _engine_nd_query(grid_axes, f_grid, q_tuple, extrap)
    end
    return out
end
