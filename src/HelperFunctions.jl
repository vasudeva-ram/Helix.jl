# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ─────────────────────────────────────────────────────────────────────────────
# HelperFunctions.jl — canned, YAML-callable helper functions
#
# These functions can be referenced directly from YAML model files without any
# user-supplied Julia code:
#
#   Grid constructors (endogenous/exogenous dimensions):
#     double_exponential         — double-exponential wealth grid
#     rouwenhorst_discretization — Rouwenhorst (1995) AR(1) discretization
#
#   Exogenous path factories:
#     ar1_path(; z_0, z_1, σ_e) — AR(1) MIT shock path around mean z_0
#
# Usage in YAML:
#   grid: "double_exponential(n = 200, grid_min = 0.0, grid_max = 200.0)"
#   process: "rouwenhorst_discretization(n = 7, ρ = 0.966, σ = 0.283)"
#   path: "ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)"
# ─────────────────────────────────────────────────────────────────────────────

using Interpolations


"""
    invariant_dist(Π::AbstractMatrix; pin::Int = 1) -> Vector{Float64}

Calculates the invariant distribution of a Markov chain with transition matrix Π.
Π should be **row-stochastic** (rows sum to 1). For a column-stochastic Λ, call
`invariant_dist(Λ')`.

The solve fixes the mass of one state, the pinned state, at one, drops that
state's balance equation, solves the sparse system of the other states, and
normalises (the linear-system trick of
https://discourse.julialang.org/t/stationary-distribution-with-sparse-transition-matrix/40301/8).
That needs mass in the pinned state. `pin` (state 1 unless the caller knows a
better one) is only where the solve starts: if the pinned state turns out to
hold next to no mass, or the system is singular, the solve is repeated with the
heaviest state pinned (`_stationary_pinned`). A model whose state 1 holds mass
gets the answer of the first solve, bit for bit as before 2026-12-05.

For ForwardDiff dual-number inputs, dispatch goes to the specialised overload in
ForwardIteration.jl, which pins the same state and avoids propagating duals
through SuiteSparse via the Sherman-Morrison formula.
"""
function invariant_dist(Π; pin::Int = 1)
    ΠT  = Π'
    res = _stationary_pinned(ΠT, pin)
    return res === nothing ? _invariant_dist_normalized(ΠT) : res.D
end

# A pinned state counts as holding mass when its mass is at least this share of
# the heaviest state's.
const _PIN_SHARE_MIN = 1e-8

# One solve with state `k` pinned: D[k] = 1, the balance equations of the other
# states, then the normalisation. `nothing` when the system is singular or the
# answer is not finite. With `keep_factor` the factorization is returned for the
# derivative (the ForwardDiff overload), and the two ways of normalising are
# those the two callers have always used (they differ in the last bit).
function _try_pinned(ΠT, k::Int, keep_factor::Bool)
    n    = size(ΠT, 1)
    rest = k == 1 ? (2:n) : vcat(1:k-1, k+1:n)
    M    = I - ΠT[rest, rest]
    b    = Vector(ΠT[rest, k])
    local x, F
    try
        if keep_factor
            F = factorize(M)
            x = F \ b
        else
            F = nothing
            x = M \ b
        end
    catch e
        e isa LinearAlgebra.SingularException || rethrow()
        return nothing
    end
    s = one(eltype(b)) + sum(x)
    D = if k == 1
        vcat(one(eltype(b)), x)
    else
        d = zeros(eltype(b), n); d[k] = one(eltype(b)); d[rest] = x; d
    end
    D = keep_factor ? D ./ s : D ./ sum(D)
    all(isfinite, D) || return nothing
    return (; D, k, rest, x, s, F)
end

# A state that holds mass, without a solve: the heaviest state after the uniform
# distribution has moved `steps` times along the column-stochastic `ΠT`.
function _heavy_state(ΠT; steps::Int = 200)
    n = size(ΠT, 1)
    D = fill(1.0 / n, n)
    for _ in 1:steps
        D = ΠT * D
    end
    return argmax(D)
end

"""
    _stationary_pinned(ΠT, pin; keep_factor = false)

The stationary distribution of the column-stochastic `ΠT` from a solve whose
pinned state holds mass. Fixing D[k] = 1 is a division by the mass of state k.
With no mass there the system is singular in exact arithmetic, and what a solve
then returns is left to rounding: on the Mac numbers of size 1e16 that normalise
to the right distribution, on Linux x86 a `SingularException`, which the
steady-state search took for a bad trial point (found by CI, 2026-12-05, on the
model of test/name_independence.jl, whose state 1 holds no mass).

So the first solve, pinned at `pin`, is kept only if its pinned state holds at
least `_PIN_SHARE_MIN` of the heaviest state's mass. Otherwise its answer only
names the heaviest state, and the solve is repeated pinned there; that system is
well posed. When a solve throws, the heaviest state comes from `_heavy_state`.
Returns `nothing` if no pinned solve works; the caller then uses
`_invariant_dist_normalized`, which is slow on a large sparse matrix (its dense
row fills the factorization: 14 s against 0.4 s at 42,000 states) and is the
last resort for that reason.
"""
function _stationary_pinned(ΠT, pin::Int; keep_factor::Bool = false)
    n = size(ΠT, 1)
    n == 1 && return (; D = ones(eltype(ΠT), 1), k = 1, rest = 2:1,
                        x = zeros(eltype(ΠT), 0), s = one(eltype(ΠT)), F = nothing)
    k     = pin
    tried = Int[]
    while true
        push!(tried, k)
        res = _try_pinned(ΠT, k, keep_factor)
        if res !== nothing
            kmax = argmax(res.D)
            (res.D[k] >= _PIN_SHARE_MIN * res.D[kmax] || kmax in tried) && return res
            k = kmax
        else
            k = _heavy_state(ΠT)
            k in tried && return nothing
        end
    end
end

# The stationary distribution of the column-stochastic `ΠT` without fixing any
# state: the balance equations (I − ΠT)·D = 0 with the first one replaced by
# Σ D = 1. Any one balance equation follows from the others (the columns of
# I − ΠT sum to zero), so this system has one solution whenever the chain has
# one stationary distribution, whichever states hold no mass.
_normalized_system(ΠT) = begin
    n = size(ΠT, 1)
    A = I - ΠT
    A isa SparseMatrixCSC ? vcat(sparse(ones(eltype(A), 1, n)), A[2:end, :]) :
                            vcat(ones(eltype(A), 1, n), Matrix(A)[2:end, :])
end
function _invariant_dist_normalized(ΠT)
    A   = _normalized_system(ΠT)
    rhs = zeros(eltype(A), size(A, 1)); rhs[1] = one(eltype(A))
    return A \ rhs
end


"""
    make_DoubleExponentialGrid(amin::Float64, amax::Float64, n_a::Int64) -> Vector{Float64}

Produces a double-exponential grid of asset holdings on `[amin, amax]` with
`n_a` points. Compared to a uniform grid, the double-exponential grid places
more points near the origin, providing greater precision for the savings
decisions of low-wealth households where policy function nonlinearities are
most prevalent.

The transformation is: `a = amin + exp(exp(u) - 1) - 1` where `u` is uniform
on `[0, log(1 + log(1 + amax - amin))]`.
"""
function make_DoubleExponentialGrid(amin::Float64,
    amax::Float64,
    n_a::Int64)

    𝕌 = log(1 + log(1 + amax - amin))
    𝕌grid = range(0, 𝕌, n_a)
    agrid = amin .+ exp.(exp.(𝕌grid) .- 1) .- 1

    return agrid
end


"""
    get_RouwenhorstDiscretization(n::Int64, ρ::Float64, σ::Float64) -> (Π, D, z)

Discretizes an AR(1) process using the Rouwenhorst (1995) method. Returns:
- `Π`: `n × n` transition matrix
- `D`: stationary distribution vector (length `n`)
- `z`: state-space grid, normalized so that `E[z] = 1`

The Rouwenhorst method is preferred over Tauchen (1986) for highly persistent
processes (large `ρ`). See Kopecky and Suen (2009) for details.

Calls `invariant_dist(Π)` to compute the stationary distribution.
"""
function get_RouwenhorstDiscretization(n::Int64,
    ρ::Float64,
    σ::Float64)

    p = (1 + ρ) / 2

    Π = [p 1-p; 1-p p]

    for i = 3:n
        Π_old = Π
        Π = zeros(i, i)
        Π[1:i-1, 1:i-1] += p * Π_old
        Π[1:i-1, 2:end] += (1-p) * Π_old
        Π[2:end, 1:i-1] += (1-p) * Π_old
        Π[2:end, 2:end] += p * Π_old
        Π[2:i-1, 1:end] /= 2
    end

    D = invariant_dist(Π)

    α = 2 * (σ / sqrt(n - 1))
    z = exp.(α * collect(0:n-1))
    z = z ./ sum(z .* D)

    return Π, D, z
end


"""
    double_exponential(; n, grid_min, grid_max) -> Vector{Float64}

Out-of-the-box endogenous grid function for YAML model specifications.
Constructs a double-exponential asset grid of `n` points on `[grid_min, grid_max]`.
Thin wrapper over `make_DoubleExponentialGrid`.

Endogenous dimension convention: returns a single `Vector{Float64}`.
"""
function double_exponential(; n, grid_min, grid_max)
    return collect(Float64, make_DoubleExponentialGrid(Float64(grid_min), Float64(grid_max), Int(n)))
end


"""
    rouwenhorst_discretization(; n, ρ, σ) -> (Vector{Float64}, Matrix{Float64})

Out-of-the-box exogenous grid function for YAML model specifications.
Discretizes an AR(1) process via Rouwenhorst (1995). Thin wrapper over
`get_RouwenhorstDiscretization`.

Exogenous dimension convention: returns a **2-tuple `(grid, Π)`** where
- `grid` is the length-`n` state-space vector (normalized so E[z] = 1)
- `Π` is the `n × n` row-stochastic transition matrix
"""
function rouwenhorst_discretization(; n, ρ, σ)
    Π, _, z = get_RouwenhorstDiscretization(Int(n), Float64(ρ), Float64(σ))
    return z, Π   # (grid, transition_matrix) — grid first, matrix second
end


"""
    ar1_path(; z_0, z_1, σ_e) → Function (T::Int) → Vector{Float64}

Factory for a deterministic MIT-shock AR(1) path. Returns a closure with
signature `(T::Int) -> Vector{Float64}` suitable for use as an exogenous
`seq_fn` in Helix.

The process is an AR(1) in deviations from mean:

    Z_t = z_0 + z_1 * (Z_{t-1} - z_0) + e_t

with a one-time shock `e_1 = σ_e` at period 1 and `e_t = 0` for all t > 1.
The pre-shock state is `Z_0 = z_0` (the steady-state value), so:

    Z[1]   = z_0 + σ_e                        (impact period)
    Z[t]   = z_0 + z_1 * (Z[t-1] - z_0)      (mean reversion, t = 2…T-1)
    Z[T]   = z_0                              (enforced exactly)

For `|z_1| < 1` the path decays monotonically back to `z_0` by period T.

**Usage** — in the YAML aggregate block:

```yaml
exogenous_vars:
  - variable: "Z"
    path: "ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)"
```

**Arguments:**
- `z_0`  — steady-state (mean) value of the process
- `z_1`  — AR(1) persistence coefficient (|z_1| < 1 for stationarity)
- `σ_e`  — size of the one-time impulse at t = 1
"""
function ar1_path(; z_0, z_1, σ_e)
    z_0 = Float64(z_0); z_1 = Float64(z_1); σ_e = Float64(σ_e)
    return function (T::Int)
        Z    = fill(z_0, T)
        Z[1] = z_0 + σ_e
        for t in 2:T-1
            Z[t] = z_0 + z_1 * (Z[t-1] - z_0)
        end
        # Z[T] = z_0 already from fill — enforced exactly
        return Z
    end
end

