# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# Description: This file contains the functions that implement the forward iteration
# algorithm. Starting from the household policy sequences produced by BackwardIteration,
# it evolves the distribution of agents forward through time and aggregates each
# endogenous variable's policy into a time series of aggregate values.
#
# Convention:
#   - Endogenous dimensions are "fast" (inner, row index of policy matrices),
#     in NamedTuple order (dim 1 fastest) when there are several.
#   - Exogenous dimensions are "slow" (outer, column index of policy matrices).
#   - For the KS model: wealth is fast (n_a rows), productivity is slow (n_e cols).
#   - The vectorised state is j = (e_flat-1)*N_endog + cell, so endogenous cells
#     vary fastest (j = (e-1)*n_a + a in the 1-D case).
#
# The full per-period transition matrix is built in two steps:
#   1. make_endogenous_transition  — block-diagonal Young's matrix over the
#      endogenous state (2^N lattice-corner lottery; two-point lottery for N=1)
#   2. Kronecker composition       — compose with Π' to scatter across exog states
# This separation keeps the two mechanisms explicit and independently testable.


"""
    make_endogenous_transition(policies, dims, n_exog::Int) -> SparseMatrixCSC
    make_endogenous_transition(policy_mat, dim::HeterogeneityDimension, n_exog::Int)  # N=1 convenience

Constructs the endogenous transition matrix (Young 2010 non-stochastic simulation),
block-diagonal in the exogenous state, generalised to **N endogenous dimensions**.

`dims` is a `Vector` of the N endogenous `HeterogeneityDimension`s in canonical order
(dim 1 varies fastest in the flattened endogenous-state index). `policies` is a `Vector`
of N matrices; `policies[k]` is `(N_endog × n_exog)` with `N_endog = prod(d.n for d in dims)`,
and entry `[cell, e]` is the next-period value of endogenous state `k` for a household at
flattened endogenous cell `cell` and exogenous state `e`. The flattened cell index is
column-major over the grids: `cell = i₁ + (i₂-1)·n₁ + (i₃-1)·n₁·n₂ + …`.

Returns a sparse `(N_endog·n_exog) × (N_endog·n_exog)` **column-stochastic** matrix,
block-diagonal with `n_exog` blocks of size `N_endog × N_endog`. Within each block, each
current cell's mass is spread over the `2^N` corners of the lattice cell bracketing the
policy point: each axis is bracketed independently (the classic 1-D Young's lottery —
mass `1-w` on the lower grid point, `w` on the upper), and the corner weights are the
*product* of the per-axis weights (the next-period values on different axes are
independent). Out-of-grid policy values are clamped to the boundary cell on that axis.
Exogenous transitions are NOT applied here — composed separately (`Λ_exog`).

When `N = 1` this reduces exactly to the classic single-asset block-diagonal Young's
lottery (the convenience method preserves the historical signature for existing callers).
"""
function make_endogenous_transition(policies::AbstractVector, dims::AbstractVector, n_exog::Int)
    N = length(dims)
    @assert length(policies) == N "make_endogenous_transition: policies/dims length mismatch ($(length(policies)) vs $N)"
    @assert N >= 1 "make_endogenous_transition: need ≥1 endogenous dimension"

    grids   = [d.grid for d in dims]
    ns      = [d.n    for d in dims]
    N_endog = prod(ns)
    n_m     = N_endog * n_exog
    # strides[k] = n₁·n₂·…·n_{k-1}, so cell = 1 + Σ_k (i_k − 1)·strides[k].
    strides = [k == 1 ? 1 : prod(@view ns[1:k-1]) for k in 1:N]
    TF      = eltype(policies[1])

    Is = Int[]; Js = Int[]; Vs = TF[]

    # Reusable per-cell buffers: (lo, hi, w) bracketing on each axis. Convention:
    # mass `1 - w` lands on grid cell `lo`, mass `w` on grid cell `hi`; for an
    # out-of-grid (clamped) value lo == hi and w == 0 so all mass is on that cell.
    los = Vector{Int}(undef, N)
    his = Vector{Int}(undef, N)
    ws  = Vector{TF}(undef, N)

    for e in 1:n_exog
        e_off = (e - 1) * N_endog
        for cell in 1:N_endog
            col = e_off + cell

            # Bracket each axis independently from this cell's next-period policy.
            for k in 1:N
                p    = policies[k][cell, e]
                grid = grids[k]
                m    = searchsortedfirst(grid, p)
                if m == 1
                    los[k] = 1;     his[k] = 1;     ws[k] = zero(TF)          # at/below grid min
                elseif m > ns[k]
                    los[k] = ns[k]; his[k] = ns[k]; ws[k] = zero(TF)          # above grid max
                else
                    los[k] = m - 1; his[k] = m
                    ws[k]  = (p - grid[m - 1]) / (grid[m] - grid[m - 1])
                end
            end

            # Enumerate the 2^N lattice corners; corner weight = product of per-axis
            # weights. (Corners that coincide because an axis is clamped — lo == hi —
            # are summed by `sparse`, so total mass is conserved. For N=1 this is the
            # classic `{(lo, 1-w), (hi, w)}` two-point lottery.)
            for corner in 0:(1 << N) - 1
                wgt      = one(TF)
                row_cell = 1
                @inbounds for k in 1:N
                    if (corner >> (k - 1)) & 1 == 1
                        wgt      *= ws[k]
                        row_cell += (his[k] - 1) * strides[k]
                    else
                        wgt      *= (one(TF) - ws[k])
                        row_cell += (los[k] - 1) * strides[k]
                    end
                end
                push!(Is, e_off + row_cell)
                push!(Js, col)
                push!(Vs, wgt)
            end
        end
    end

    return sparse(Is, Js, Vs, n_m, n_m)
end

# N=1 convenience method: historical signature, byte-identical output to the
# pre-generalisation implementation (used by `transition_step` and the JFI sweep).
make_endogenous_transition(policy_mat::AbstractMatrix, dim::HeterogeneityDimension, n_exog::Int) =
    make_endogenous_transition([policy_mat], [dim], n_exog)


"""
    transition_step(policy_mat, D_prev, Λ_exog, endog_dim::HeterogeneityDimension,
                    n_exog::Int) -> Vector
    transition_step(policy_mats::AbstractVector, D_prev, Λ_exog,
                    endog_dims::AbstractVector, n_exog::Int) -> Vector  # N-D

One period of distribution evolution:

    D_new = Λ_exog * (Λ_endog(policy) * D_prev)

where `Λ_endog` is the block-diagonal Young's (2010) transition matrix built via
`make_endogenous_transition`. The N-D method takes one `(N_endog × n_exog)` policy
matrix per endogenous dimension (canonical `dims` order — see
`make_endogenous_transition`) and builds the 2^N-corner lattice lottery. The two
matrix-vector products are computed sequentially, never forming the n_m × n_m
Kronecker product. (The derivative of this step, used by the household Jacobian,
is in `_forward_iteration_pullback!`.)
"""
function transition_step(policy_mat, D_prev, Λ_exog,
                         endog_dim::HeterogeneityDimension, n_exog::Int)
    Λ_endog = make_endogenous_transition(policy_mat, endog_dim, n_exog)
    return Λ_exog * (Λ_endog * D_prev)
end

function transition_step(policy_mats::AbstractVector, D_prev, Λ_exog,
                         endog_dims::AbstractVector, n_exog::Int)
    Λ_endog = make_endogenous_transition(policy_mats, endog_dims, n_exog)
    return Λ_exog * (Λ_endog * D_prev)
end


# ─────────────────────────────────────────────────────────────────────────────
# The distribution step with entry, and its reverse step
# (the entry rule is built once with the block's HetSpace — Heterogeneity.jl §6)
# ─────────────────────────────────────────────────────────────────────────────

"""
    apply_entry(S, rule::EntryRule; mass = nothing, growth = nothing) -> Vector

The entry part of one period of the distribution:

    D′ = (S + b·e) / g

`S = Λ_exog·Λ_endog·D` is the survivors' distribution (the output of
`transition_step`), `e` the entry distribution of `rule`, `b` the entry mass and `g`
the normalisation.

- `mass = nothing` — the default, **replacement**: `b = g − 1ᵀS`, so that `D′` has
  mass 1 whatever `S` lost (DECIDED, Vasudeva, 2026-11-12: mass is reset to 1, not
  held at `1ᵀD`, which would make any gap in mass permanent and keep the path from
  reaching the ending steady state).
- `growth = nothing` — the default, `g = 1`, and then no division is performed: the
  default step is exactly the arithmetic of the former `rebalance_olg`,
  `D′ = S + (1 − 1ᵀS)·e`, operation for operation (the corpus is bit-identical).

With the default mass and a given `growth`, `b = g − 1ᵀS` is checked to be at least
zero (HX-SS-ENTRY-VALUE, `mass_default`). It can be negative only when
`g < 1` and more than `g` survive; with `g = 1` the survivors never exceed the mass
of 1, so the default step is left without the check.

Type-preserving: `ForwardDiff.Dual` entries in `S`, `mass` or `growth` propagate.
Its reverse step is `apply_entry_pullback!`.
"""
function apply_entry(S::AbstractVector{T}, rule::EntryRule;
                     mass = nothing, growth = nothing) where T
    g  = growth === nothing ? one(T) : growth
    b  = mass   === nothing ? g - sum(S) : mass
    (mass === nothing && growth !== nothing) && _check_default_mass(b, g, "a step of the distribution")
    TD = promote_type(T, typeof(b), typeof(g))
    D  = Vector{TD}(S)                         # a copy: S is not changed
    idx, w = rule.source_indices, rule.source_weights
    @inbounds for k in eachindex(idx)
        D[idx[k]] += b * w[k]
    end
    growth === nothing || (D ./= g)
    return D
end

# The default entry mass b = g − 1ᵀS must not be negative. A rounding
# margin of 1e-12: b is a difference of two numbers of order one.
function _check_default_mass(b, g, where::AbstractString)
    b < -1e-12 || return nothing
    val(x) = x isa ForwardDiff.Dual ? val(ForwardDiff.value(x)) : Float64(x)
    helix_error(:HX_SS_ENTRY_VALUE; issue = :mass_default, where,
                got = round(val(b), sigdigits = 6), g = val(g))
end

"""
    apply_entry_pullback!(ΔD, rule::EntryRule; mass_given = false, growth = nothing) -> ΔD

The reverse step of `apply_entry` with `b`, `e` and `g` held fixed (the policy
channel of the household Jacobian, where the operators do not move). Overwrites the
cotangent of `D′` with the cotangent of `S`:

- default `b` (`mass_given = false`): `∂D′/∂S = (I − e·1ᵀ)/g`, so
  `ΔS = (ΔD′ − (eᵀΔD′)·1) / g` — subtract the scalar `eᵀΔD′` from every entry;
- explicit `b`: `∂D′/∂S = I/g`, so `ΔS = ΔD′ / g`.

`D′` does not depend on `D_t` except through `S`, since the default `b` reads `1ᵀS`
and not `1ᵀD_t` (as amended 2026-11-12). With `growth = nothing` nothing
is divided, which keeps the former reinjection pullback's arithmetic exactly.
"""
function apply_entry_pullback!(ΔD::AbstractVector, rule::EntryRule;
                               mass_given::Bool = false, growth = nothing)
    if !mass_given
        idx, w = rule.source_indices, rule.source_weights
        s = zero(eltype(ΔD))
        @inbounds for k in eachindex(idx)
            s += w[k] * ΔD[idx[k]]
        end
        ΔD .-= s
    end
    growth === nothing || (ΔD ./= growth)
    return ΔD
end

"""
    EntryStep

The triple `(b, e, g)` of the distribution step at one point of the parameters
(`resolve_entry`): `rule` carries `e` on its support, `mass` is `b` (`nothing` ⇒
replacement, `b = g − 1ᵀS`) and `growth` is `g` (`nothing` ⇒ 1, with no division).
"""
struct EntryStep
    rule   :: EntryRule
    mass   :: Union{Nothing, Float64}
    growth :: Union{Nothing, Float64}
end

"""
    resolve_entry(space::HetSpace, params, vars = nothing) -> Union{Nothing, EntryStep}

The block's entry triple at the parameters `params` — the full parameters of the
steady-state evaluation, or `model.params` on the path. `nothing` when nothing
enters. The `entry:` section's functions read parameters only, so the
triple is the same in every period of a path; each value is checked
(HX-SS-ENTRY-VALUE, HX-PARSE-PROBVEC). `e` is formed again only when it can change
(`rule.reform`). `params` may be `nothing` only for a rule with no functions.

`vars`: the values of the model variables at a steady-state evaluation. A rule that
reads them (`rule.reads_vars`: the default entry along a kernel that reads model
variables) needs them; the model of the path carries a rule frozen
at the ending steady state instead (`freeze_entry`), which needs none.
"""
function resolve_entry(space::HetSpace, params, vars = nothing)
    rule = space.entry
    rule === nothing && return nothing
    if rule.mass === nothing && rule.growth === nothing && rule.reform === nothing
        return EntryStep(rule, nothing, nothing)
    end
    params === nothing &&
        error("Internal: the entry rule of this block reads parameters; " *
              "resolve_entry was called without them.")
    (rule.reads_vars && vars === nothing) &&
        error("Internal: the entry rule of this block is formed at the steady-state " *
              "values of model variables; resolve_entry was called without them. " *
              "The model of the path carries the rule frozen at the ending steady " *
              "state (freeze_entry).")
    where  = "the parameters of the solve"
    mass   = rule.mass   === nothing ? nothing : _entry_scalar(rule.mass,   params, :mass,   where)
    growth = rule.growth === nothing ? nothing : _entry_scalar(rule.growth, params, :growth, where)
    e = rule.reform === nothing ? rule : EntryRule(rule.reform(params, vars, where)...)
    return EntryStep(e, mass, growth)
end

"""
    distribution_step(S, step::Union{Nothing, EntryStep}) -> Vector

The entry part of the period's distribution step for a block: `apply_entry` with the
block's triple, or `S` itself when nothing enters. Frozen marginal forcing is a
separate step (`force_marginals`), applied only in a block without entry.
"""
distribution_step(S::AbstractVector, step::Union{Nothing, EntryStep}) =
    step === nothing ? S : apply_entry(S, step.rule; mass = step.mass, growth = step.growth)

"The reverse step of `distribution_step` (a no-op when nothing enters)."
distribution_step_pullback!(ΔD::AbstractVector, step::Union{Nothing, EntryStep}) =
    step === nothing ? ΔD :
    apply_entry_pullback!(ΔD, step.rule; mass_given = step.mass !== nothing,
                          growth = step.growth)


# ─────────────────────────────────────────────────────────────────────────────
# Marginal forcing — ν_d-authoritative specified distributions
# (general mechanism)
# ─────────────────────────────────────────────────────────────────────────────

"""
    _force_one_marginal(D, stride, n_p, ν) -> Vector

Rescale every slice `{state : dim = k}` of `D` by `ν[k] / m[k]`, where
`m[k] = Σ_{state : dim = k} D` is the current marginal of that dimension. The
result has marginal exactly `ν` along the dimension while every within-slice
conditional `D(other | dim=k)` is preserved (uniform rescale within a slice).
Type-preserving for `ForwardDiff.Dual` element types.
"""
function _force_one_marginal(D::AbstractVector{T}, stride::Int, n_p::Int,
                             ν::Vector{Float64}) where T
    ntot = length(D)
    m = zeros(T, n_p)
    @inbounds for j in 1:ntot
        kp = (div(j - 1, stride) % n_p) + 1
        m[kp] += D[j]
    end
    Dout = similar(D)
    @inbounds for j in 1:ntot
        kp = (div(j - 1, stride) % n_p) + 1
        Dout[j] = m[kp] > 0 ? D[j] * (ν[kp] / m[kp]) : D[j]
    end
    return Dout
end

"""
    force_marginals(D, force_spec) -> Vector

Apply the marginal-forcing step: force each specified dimension's marginal to
its target `ν`, preserving within-slice conditionals. No-op for an empty spec.
Multiple specified dims compose exactly and order-independently — exogenous dims
are mutually independent (Kronecker transitions + Young's lottery conserves
endogenous mass), so no IPFP is needed.
"""
function force_marginals(D::AbstractVector, force_spec)
    isempty(force_spec) && return D
    Dout = D
    for s in force_spec
        Dout = _force_one_marginal(Dout, s.stride, s.n, s.ν)
    end
    return Dout
end

"""
    ss_distribution_blockwise(Λ_exog, Λ_endog, force_spec) -> Vector

Exact, non-iterative SS distribution for the frozen (Regime A) case: every dim in
`force_spec` is frozen (identity transition). Such dims partition the joint state
into independent blocks (no mass flows between them); within each block the
remaining (ergodic-exog × endogenous) sub-system has a unique stationary recovered
by the linear `invariant_dist`. Each block is then scaled by the product of the
user marginals `∏_d μ_d(k_d)`.

This is the marginal-forcing applied *analytically* rather than by iteration —
correct and fast, for the TANK / saver-non-saver / fixed-type family.
"""
function ss_distribution_blockwise(Λ_exog::AbstractMatrix, Λ_endog::AbstractMatrix,
                                    force_spec)
    Λ       = Λ_exog * Λ_endog                 # column-stochastic joint update
    n_total = size(Λ, 1)
    n_blocks = prod(s.n for s in force_spec)

    # Bucket each flat state into its block (combination of specified-dim values).
    buckets = [Int[] for _ in 1:n_blocks]
    weights = ones(Float64, n_blocks)
    for j in 1:n_total
        bi = 0; mult = 1
        for s in force_spec
            kp  = (div(j - 1, s.stride) % s.n)   # 0-based value of dim s at state j
            bi += kp * mult
            mult *= s.n
        end
        push!(buckets[bi + 1], j)
    end
    # Per-block scaling weight = ∏ ν_d(k_d).
    for bi in 0:(n_blocks - 1)
        rem = bi; w = 1.0
        for s in force_spec
            kp   = rem % s.n
            w   *= s.ν[kp + 1]
            rem  = div(rem, s.n)
        end
        weights[bi + 1] = w
    end

    D = zeros(eltype(Λ), n_total)
    for b in 1:n_blocks
        idx = buckets[b]
        isempty(idx) && continue
        # Within-block column-stochastic operator; invariant_dist wants row-stochastic.
        π_block  = invariant_dist(Λ[idx, idx]')
        @inbounds for (m, j) in enumerate(idx)
            D[j] = weights[b] * π_block[m]
        end
    end
    return D
end


# ─────────────────────────────────────────────────────────────────────────────
# Unified distribution operator  M = Q + r·eᵀ
# ─────────────────────────────────────────────────────────────────────────────

"""
    _entry_dist_full(space::HetSpace) -> SparseVector{Float64}

The joint entry distribution `e` of the block's entry rule over the full flat
`(endogenous × exogenous)` state, as a sparse vector (support only on entry cells).
An all-zero sparse vector when nothing enters.
"""
function _entry_dist_full(space::HetSpace)
    rule = space.entry
    rule === nothing && return spzeros(Float64, space.n_total)
    return sparsevec(rule.source_indices, rule.source_weights, space.n_total)
end

"""
    build_M(Λ_exog, Λ_endog, step::Union{Nothing, EntryStep}; rtol=1e-12) -> (M_T, c)

Assemble the distribution operator of the default entry mass in **column-stochastic**
form:

    M_T = (Λ_full + e·cᵀ) / g,     c = g·1 − colsums(Λ_full)

- `Λ_full = Λ_exog · Λ_endog` is the composed (sub-stochastic where leaky) update;
- `c` is the per-state mass that the replacement entry brings back, thresholded to
  exactly zero below `rtol` so an ergodic operator stays **byte-identical** to
  `Λ_full` (KS/TANK bit-identical guarantee). With `g = 1` it is the leaked mass
  `r = 1 − colsums`;
- `e` is the entry distribution of `step` (sparse, never densified);
- `g` is the normalisation of `step`; with `step.growth === nothing` (`g = 1`)
  nothing is divided and the arithmetic is exactly that of the former `M = Q + r·eᵀ`.

`M_T·D` reproduces the default distribution step `apply_entry`,
`D′ = (Λ_full·D + (g − 1ᵀΛ_full·D)·e)/g`, whenever `1ᵀD = 1`. When `c ≡ 0` (nothing
leaks and `g = 1`) `M_T == Λ_full`. `M_T` is a `SparseMatrixCSC`, so both
`invariant_dist` paths (Float64 and the ForwardDiff Dual overload) apply unchanged.
Callers pass `M_T'` (row-stochastic) to `invariant_dist`. Only for the default mass:
with an explicit `b` the stationary `D` solves `(g·I − Λ_full)·D = b·e` instead
(`_ss_distribution_given_mass`).
"""
function build_M(Λ_exog::AbstractMatrix, Λ_endog::AbstractMatrix,
                 step::Union{Nothing, EntryStep}; rtol::Float64 = 1e-12)
    Λ_full  = Λ_exog * Λ_endog
    n       = size(Λ_full, 1)
    T       = eltype(Λ_full)
    colsums = vec(sum(Λ_full, dims = 1))
    grown   = step !== nothing && step.growth !== nothing
    r       = grown ? step.growth .- colsums : one(T) .- colsums
    # Threshold tiny inflow to exactly zero ⇒ ergodic M_T is identical to Λ_full.
    @inbounds for i in eachindex(r)
        abs(r[i]) < rtol && (r[i] = zero(T))
    end
    r_sp = sparse(r)
    nnz(r_sp) == 0 && return Λ_full, r_sp            # M = Q (no inflow)

    ei, ev = step === nothing ? (Int[], Float64[]) :
             (step.rule.source_indices, step.rule.source_weights)
    ri, rv = findnz(r_sp)
    # Sparse outer product e·cᵀ: M_T[ei, ri] += ev·rvᵀ.
    Is = repeat(ei, outer = length(ri))
    Js = repeat(ri, inner = length(ei))
    Vs = vec(ev * rv')
    M_T = Λ_full + sparse(Is, Js, Vs, n, n)
    grown && (M_T = M_T ./ step.growth)
    return M_T, r_sp
end

"""
    _ss_distribution_given_mass(Λ_exog, Λ_endog, step) -> Vector

The stationary distribution when the `entry:` section gives the entry mass `b`:
`g·D = A·D + b·e`, so `D = (g·I − A)⁻¹·b·e` with `A = Λ_exog·Λ_endog`,
one sparse linear solve. Total mass is whatever the model implies.

It exists, and is non-negative, exactly when the spectral radius of `A` is below `g`
— with `g = 1`, when every agent eventually leaves. Two checks, otherwise
HX-SS-ENTRY-NO-EXIT:

1. For `g ≤ 1`, structural and exact: the columns of `A` sum to at most one, so
   `ρ(A) < 1` if and only if from every state some path along `A` reaches a state
   that leaks (a column summing to less than one). A breadth-first search backwards
   from the leaking states. (A factorisation of a matrix that is singular only up to
   rounding need not fail, so this is checked before solving.) For `g > 1`,
   `ρ(A) ≤ 1 < g` always.
2. From the same factorisation: `B = g·I − A` is a Z-matrix, and a Z-matrix is a
   nonsingular M-matrix if and only if some `u ≥ 0` has `Bᵀu > 0`. So the check
   solves `Bᵀu = 1` and requires `u > 0` (`uᵢ` is the expected discounted number of
   periods an agent in state `i` remains in the population). This covers `g < 1`.
"""
function _ss_distribution_given_mass(Λ_exog::AbstractMatrix, Λ_endog::AbstractMatrix,
                                     step::EntryStep)
    A = sparse(Λ_exog * Λ_endog)
    n = size(A, 1)
    g = step.growth === nothing ? 1.0 : step.growth
    b = step.mass
    g <= 1 && !_every_state_reaches_exit(A) && helix_error(:HX_SS_ENTRY_NO_EXIT; g)
    B = g * sparse(1.0I, n, n) - A
    F = try
        lu(B)
    catch err
        err isa LinearAlgebra.SingularException || rethrow()
        helix_error(:HX_SS_ENTRY_NO_EXIT; g)
    end
    u = F' \ ones(n)
    (all(isfinite, u) && all(>(0), u)) || helix_error(:HX_SS_ENTRY_NO_EXIT; g)
    rhs = zeros(n)
    @inbounds for (i, w) in zip(step.rule.source_indices, step.rule.source_weights)
        rhs[i] = b * w
    end
    D = F \ rhs
    # Round-off may leave tiny negatives where the true value is zero.
    @inbounds for i in eachindex(D)
        D[i] < 0 && (D[i] = 0.0)
    end
    return D
end


# Whether every state reaches, along the column-substochastic `A` (A[i, j] > 0: mass
# moves from j to i), a state whose column sums to less than one.
function _every_state_reaches_exit(A::SparseMatrixCSC; tol::Float64 = 1e-12)
    n       = size(A, 1)
    colsums = vec(sum(A, dims = 1))
    seen    = falses(n)
    queue   = Int[]
    for j in 1:n
        colsums[j] < 1 - tol && (seen[j] = true; push!(queue, j))
    end
    At = sparse(A')                       # column x of Aᵀ: the states j with A[x, j] > 0
    rows, vals = rowvals(At), nonzeros(At)
    while !isempty(queue)
        x = pop!(queue)
        for k in nzrange(At, x)
            j = rows[k]
            (vals[k] > 0 && !seen[j]) || continue
            seen[j] = true
            push!(queue, j)
        end
    end
    return all(seen)
end

"""
    stationary_distribution(Λ_exog, Λ_endog, space::HetSpace, params = nothing,
                            vars = nothing) -> Vector

The joint SS distribution of a block, dispatched on its stored facts and its entry
triple at `params` (the full parameters of the steady-state evaluation) and `vars`
(its values of the model variables, read only by an entry rule that is formed at
them):

1. **Frozen dims and no entry** — the frozen dims partition the state into
   independent blocks; `ss_distribution_blockwise` solves each block and scales by
   the user marginals `∏μ_d` (TANK / fixed-type — **preserved, bit-identical**).
   (`force_spec` is empty in a block with entry.)
2. **The default entry mass** (or no entry) — a single solve on the operator `M` of
   `build_M`: `invariant_dist(M')`. `M = Q` when nothing leaks, so KS / labor-search
   stay **bit-identical** to the prior `invariant_dist((Λ_exog·Λ_endog)')` path; with
   entry (one or several leaky dims, frozen dims among them, a normalisation `g`)
   the same solve applies, since exit and entry connect every state the entrants
   reach.
3. **An explicit entry mass** — the linear solve `(g·I − A)·D = b·e`
   (`_ss_distribution_given_mass`).
"""
function stationary_distribution(Λ_exog::AbstractMatrix, Λ_endog::AbstractMatrix,
                                 space::HetSpace, params = nothing, vars = nothing)
    isempty(space.force_spec) ||
        return ss_distribution_blockwise(Λ_exog, Λ_endog, space.force_spec)
    step = resolve_entry(space, params, vars)
    if step === nothing || step.mass === nothing
        # Pass the sparse adjoint M' (row-stochastic) — never densified — so the
        # ergodic case reuses the exact prior call. `invariant_dist` starts with
        # D[1] = 1, which needs D[1] > 0. Entrants who never reach state 1 (all
        # born healthy, health declared bad-first) leave it transient with
        # D[1] = 0; the solve then starts pinned at the heaviest entry cell, which
        # has mass ≥ b·eₖ/g > 0. Wherever it starts, `invariant_dist` moves the
        # pin to the heaviest state if the pinned one holds no mass (2026-12-05).
        M_T, _ = build_M(Λ_exog, Λ_endog, step)
        pin = (step === nothing || first(step.rule.source_indices) == 1) ? 1 :
              step.rule.source_indices[argmax(step.rule.source_weights)]
        D = invariant_dist(M_T'; pin)
        # The default mass at the steady state, b = g − 1ᵀ(A·D), with 1ᵀD = 1.
        # Only a given `growth` below 1 can make it negative.
        if step !== nothing && step.growth !== nothing && step.growth < 1
            _check_default_mass(step.growth - sum(Λ_exog * (Λ_endog * D)), step.growth,
                                "the steady state")
        end
        return D
    end
    return _ss_distribution_given_mass(Λ_exog, Λ_endog, step)
end


"""
    _add_lottery_policy_pullback!(Δpolicies, u, D, policies, dims, n_exog)

Reverse-mode kernel for the policy gradient of the N-D 2^N-corner Young's
lottery — the ∂/∂policy leg of the JFI sweep (`_forward_iteration_pullback!`).

Forward (per exog block e, current cell `cell`, col = e_off + cell):
mass `D[col]` is scattered over the 2^N lattice corners with weight
`W(c) = ∏_k [bit_k(c) = 1 ? w_k : 1 − w_k]`, where on each interior axis
`w_k = (p_k − grid_k[lo_k]) / Δgrid_k`. Given `u = Λ_exog' ΔD_new` (the
cotangent of `Λ_endog · D`), the product rule over corners gives, per axis k:

    ∂W(c)/∂p_k = ±(∏_{j≠k} wterm_j(c)) / Δgrid_k      (+ on hi_k, − on lo_k)

    Δpolicies[k][cell, e] += D[col] / Δgrid_k ·
        Σ_{c′ ∈ corners of axes j≠k} (∏_{j≠k} wterm_j(c′)) ·
            (u[row(c′, k=hi)] − u[row(c′, k=lo)])

Clamped axes (policy at/off the grid boundary, `lo == hi`, `w = 0`): their own
gradient is exactly 0 (matches the 1-D rule's `m == 1 || m > n_a` case), and as
a "j≠k" factor only their `bit = 0` term survives (weight 1 at the boundary
cell) — consistent with the primal, where the clamped corners coincide.

For N = 1 this reduces exactly to the classic two-point-lottery formula
`Δpolicy[ia, e] += D[col] · (u[row_hi] − u[row_lo]) / Δgrid` (the 1-D branch of
`_forward_iteration_pullback!` keeps its historical loop verbatim; this kernel
serves N ≥ 2).

`Δpolicies` is a Vector of N accumulator matrices (`+=`); `policies` the
matching N policy matrices; `dims` the endogenous
`HeterogeneityDimension`s in canonical order (dim 1 fastest, same `strides`
convention as `make_endogenous_transition`).
"""
function _add_lottery_policy_pullback!(Δpolicies::AbstractVector, u::AbstractVector,
                                       D::AbstractVector, policies::AbstractVector,
                                       dims::AbstractVector, n_exog::Int)
    N       = length(dims)
    grids   = [d.grid for d in dims]
    ns      = [d.n    for d in dims]
    N_endog = prod(ns)
    strides = [k == 1 ? 1 : prod(@view ns[1:k-1]) for k in 1:N]

    los    = Vector{Int}(undef, N)
    his    = Vector{Int}(undef, N)
    ws     = Vector{Float64}(undef, N)
    invdgs = Vector{Float64}(undef, N)   # 1/Δgrid_k on interior axes
    act    = Vector{Bool}(undef, N)      # interior (differentiable) on axis k?

    for e in 1:n_exog
        e_off = (e - 1) * N_endog
        for cell in 1:N_endog
            col = e_off + cell
            Dc  = D[col]
            # Every contribution below scales by D[col]; skipping zero-mass cells
            # is exact (u is finite) and skips most of a sparse distribution.
            Dc == 0.0 && continue

            # Bracket each axis independently (mirrors make_endogenous_transition).
            for k in 1:N
                p    = policies[k][cell, e]
                grid = grids[k]
                m    = searchsortedfirst(grid, p)
                if m == 1 || m > ns[k]
                    b      = m == 1 ? 1 : ns[k]
                    los[k] = b; his[k] = b; ws[k] = 0.0; invdgs[k] = 0.0
                    act[k] = false                       # clamped ⇒ zero gradient
                else
                    los[k]    = m - 1; his[k] = m
                    ws[k]     = (p - grid[m - 1]) / (grid[m] - grid[m - 1])
                    invdgs[k] = 1.0 / (grid[m] - grid[m - 1])
                    act[k]    = true
                end
            end

            # Per differentiable axis k: sum the product-weight difference over
            # the 2^(N-1) corner settings of the other axes.
            for k in 1:N
                act[k] || continue
                acc = 0.0
                for corner in 0:(1 << (N - 1)) - 1
                    wgt     = 1.0
                    rowbase = 1
                    bi      = 0
                    @inbounds for j in 1:N
                        j == k && continue
                        if (corner >> bi) & 1 == 1
                            wgt     *= ws[j]
                            rowbase += (his[j] - 1) * strides[j]
                        else
                            wgt     *= (1.0 - ws[j])
                            rowbase += (los[j] - 1) * strides[j]
                        end
                        bi += 1
                    end
                    wgt == 0.0 && continue               # e.g. clamped axis j, bit=1
                    row_lo = rowbase + (los[k] - 1) * strides[k]
                    row_hi = rowbase + (his[k] - 1) * strides[k]
                    acc   += wgt * (u[e_off + row_hi] - u[e_off + row_lo])
                end
                Δpolicies[k][cell, e] += Dc * acc * invdgs[k]
            end
        end
    end
    return nothing
end


"""
    ForwardIteration(policy_seqs::NamedTuple, model::SequenceModel,
                     ss_initial, Λ_exog_seqs) -> Tuple{NamedTuple, Vector{Vector{Float64}}}

Generic forward iteration: evolves the distribution of agents over all T-1
transition periods and aggregates each `:heterogeneous` variable's policy into
a time series of scalar aggregate values.

## Arguments

- `policy_seqs`: NamedTuple from `BackwardIteration` — maps each heterogeneous
  variable name to a `Vector{Matrix}` of length T-1.
- `model`: the `SequenceModel`.
- `ss_initial`: the starting steady state; must expose `.D::Vector{Float64}`
  (the initial stationary distribution at `t = 0`).
- `Λ_exog_seqs`: a `Vector` of T-1 sparse exogenous transition matrices, one
  per period (from `exog_Λ_fn` along the path).

## Returns

A 2-tuple `(agg_seqs, D_seqs)` where:
- `agg_seqs`: NamedTuple mapping each `:heterogeneous` variable name to a `Vector`
  of length T-1 containing the sequence of aggregate values, e.g.
  `(KD = [0.32, 0.31, …],)`. Consumed by `assemble_full_xMat`.
- `D_seqs`: `Vector{Vector{Float64}}` of length T-1. `D_seqs[t]` is the
  BEGINNING-of-period-t distribution (`D_seqs[1] = ss_initial.D`), dated with
  `policies_t` and `agg_seqs[t]` — the correct pairing per the 2026-07-17
  shade-econ fix (aggregate first, then transition).

## State-space ordering

Dimensions are partitioned by type (preserving `model.heterogeneity` order):
- Endogenous dims → **fastest** (inner) indices, in NamedTuple order (dim 1 fastest)
- Exogenous dims  → **slower** (outer) indices, in NamedTuple order

With N endogenous dims (n₁, …, n_N; N_endog = ∏ nₖ) and K exogenous dims:
```
j = (e_flat - 1)·N_endog + cell,   e_flat = column-major index over e1,…,eK,
                                   cell   = column-major index over the endog grids
```

**Policy matrix convention**: `policy_seqs[varname][t]` must be `(N_endog × n_exog)`
with columns indexed by `e_flat` (matches the output of `BackwardIteration` and
the SS-side `value_fn` extraction).

## Algorithm (per period t)

1. **Endogenous transition** — block-diagonal Young's matrix `Λ_endog` of size
   `(N_endog·n_exog)²` via `make_endogenous_transition` (2^N lattice-corner
   lottery; the classic two-point lottery when N = 1).
2. **Exogenous transition** `Λ_exog_seqs[t]` — the period's Kronecker product,
   passed in; each exogenous dim's row-stochastic Π is transposed to column-stochastic.
3. **Composition** — `Λ_t = Λ_exog_seqs[t] * Λ_endog`.
4. **Aggregation** — `dot(vec(policy_t), D_t)` for each heterogeneous variable,
   against the beginning-of-period `D_t` (`D_1 = ss_initial.D`).
5. **Distribution update** — `D_{t+1} = Λ_t * D_t`, followed by the block's
   entry step (`distribution_step`) and frozen-marginal forcing (`force_marginals`).

Multiple endogenous dimensions are supported (each contributes its own driver
policy); multiple exogenous dimensions via the Kronecker composition.

## AD compatibility

When `policy_seqs` carries `ForwardDiff.Dual` element types, `D` is
initialised from `ss_initial.D` (Float64) but immediately promoted to Dual
on the first matrix-vector multiply. The element type of `agg_seqs` matches
the element type of the policy matrices.
"""
function ForwardIteration(policy_seqs::NamedTuple,
                          model::SequenceModel,
                          ss_initial,
                          Λ_exog_seqs::Vector{<:SparseMatrixCSC})
    @unpack T = model.compspec

    # Partition heterogeneity dimensions by type, preserving NamedTuple order.
    endog_dims = [(name, dim) for (name, dim) in pairs(model.heterogeneity)
                  if dim.dim_type == :endogenous]
    exog_dims  = [(name, dim) for (name, dim) in pairs(model.heterogeneity)
                  if dim.dim_type == :exogenous]

    n_exog_states  = prod(d.n for (_, d) in exog_dims)

    N_endog_dims = length(endog_dims)
    endog_keys_v = Symbol[name for (name, _) in endog_dims]
    endog_dims_v = [dim for (_, dim) in endog_dims]

    het_keys = vars_of_type(model, :heterogeneous)

    # Infer element type from the first policy matrix so the output vector
    # carries Dual numbers when backward iteration produced them — or when a
    # dynamic exog transition does (∂Λ/∂variables; Float64 paths unchanged).
    TF = promote_type(eltype(policy_seqs[het_keys[1]][1]), eltype(eltype(Λ_exog_seqs)))

    # Initial distribution from starting SS, promoted to TF (zero partials).
    D = Vector{TF}(ss_initial.D)

    # The block's entry triple (b, e, g) at the model's parameters — the same in
    # every period — and its frozen-marginal forcing specs, built once
    # with its HetSpace (no entry / forcing empty ⇒ that step is a no-op).
    space = model.space
    step  = resolve_entry(space, model.params)

    agg_data = [Vector{TF}(undef, T - 1) for _ in het_keys]
    D_seqs   = Vector{Vector{TF}}(undef, T - 1)

    for t in 1:T-1
        # Aggregate each heterogeneous variable against the BEGINNING-of-period
        # distribution: Σ_t = E_{D_t}[policy_t] (D_1 = initial SS). Aggregating
        # against the post-transition D_{t+1} (the historical pairing) is
        # value-identical at a stationary SS but double-counts the
        # contemporaneous policy channel in derivatives (lottery preserves the
        # mean, so ∂/∂policy flows once through the dot and once through the
        # weights) — caught by the shade-econ external validation (2026-07-17).
        for (j, varname) in enumerate(het_keys)
            agg_data[j][t] = dot(vec(policy_seqs[varname][t]), D)
        end

        # D_seqs[t] = beginning-of-period-t distribution, dated with policies_t
        # and agg_data[:, t] (consumers: SolvedModel.distributions, aggregate_path).
        D_seqs[t] = copy(D)

        # Evolve distribution: D_{t+1} = Λ_exog_seqs[t] * Λ_endog(policies_t) * D_t.
        # The N=1 call form is preserved exactly (byte-identical Float64 path).
        D = if N_endog_dims == 1
            transition_step(policy_seqs[endog_keys_v[1]][t], D,
                            Λ_exog_seqs[t], endog_dims_v[1], n_exog_states)
        else
            transition_step([policy_seqs[k][t] for k in endog_keys_v], D,
                            Λ_exog_seqs[t], endog_dims_v, n_exog_states)
        end

        # Entry: with a sub-stochastic Λ_exog the natural transition loses mass to
        # exit each period; the entry step brings the entrants in at the entry
        # distribution, D′ = (S + b·e)/g — at the defaults D′ = S + (1 − 1ᵀS)·e (the
        # matrix-free form of Mᵀ). A no-op for a block without entry.
        D = distribution_step(D, step)

        # Frozen-marginal forcing: pin frozen exogenous marginals to their targets
        # each period (no-op when force_spec is empty).
        D = force_marginals(D, space.force_spec)
    end

    return NamedTuple{het_keys}(Tuple(agg_data)), D_seqs
end


"""
    ForwardIteration(policy_array::AbstractArray{<:Any,3},
                     endog_policy_idx, model::SequenceModel, ss_initial,
                     Λ_exog_seqs) -> Matrix

Flat-array overload, the forward map of the household Jacobian's JFI and Λ
terms (SteadyStateJacobian.jl). Accepts policy
sequences as a 3D array of shape `(Tv, T-1, n_agg)` where:
  - `Tv = n_total(model.heterogeneity)` = total household states (e.g. n_a * n_e)
  - `T-1` = number of transition periods
  - `n_agg` = number of heterogeneous variables

`policy_array[:, t, k]` is the flattened policy matrix for variable k at time t.

Returns a `Matrix{TF}` of shape `(n_agg, T-1)` where `agg_data[j, t]` is the
aggregate of variable j at period t.

## Why a 3D array instead of Vector{Vector{Matrix}}?

A 3D `Array{Float64,3}` is a single contiguous block, and slicing it with
`view` gives a 1D `SubArray`. (The layout was chosen when Enzyme differentiated
this function; its loop cache could not hold nested pointer chains.)

The column-major layout of `reshape(a_flat, Tv, T-1, n_agg)` matches the flat
`a_vec` construction in `getIntdJacobians` exactly, so no data copy is needed.

`endog_policy_idx` gives the 1-based index(es) into the third dimension of
`policy_array` identifying which policy matrices drive distribution evolution
(the endogenous state policies): an `Int` for the single-endogenous-dim case
(historical signature, unchanged) or a `Vector{Int}` with one driver per
endogenous dimension, in `model.heterogeneity` order.
"""
function ForwardIteration(policy_array::AbstractArray{<:Any,3},
                          endog_policy_idx::Union{Int,AbstractVector{Int}},
                          model::SequenceModel,
                          ss_initial,
                          Λ_exog_seqs::Vector{<:SparseMatrixCSC})
    @unpack T = model.compspec

    endog_dims = [(name, dim) for (name, dim) in pairs(model.heterogeneity)
                  if dim.dim_type == :endogenous]
    exog_dims  = [(name, dim) for (name, dim) in pairs(model.heterogeneity)
                  if dim.dim_type == :exogenous]

    n_exog_states  = prod(d.n for (_, d) in exog_dims)

    N_endog_dims = length(endog_dims)
    endog_dims_v = [dim for (_, dim) in endog_dims]
    N_endog      = prod(d.n for d in endog_dims_v)
    epis         = endog_policy_idx isa Int ? [endog_policy_idx] : collect(endog_policy_idx)
    length(epis) == N_endog_dims ||
        error("ForwardIteration: got $(length(epis)) driver policy indices for " *
              "$N_endog_dims endogenous dimensions")

    # The per-period step is `D ← Λ_exog·(Λ_endog·D)`; its derivative is written
    # out by hand (`_forward_iteration_record` / `_forward_iteration_pullback!`
    # below, which keep Λ_endog_t and D_t and sweep back through them). For a leaky (Regime C)
    # dim it ALSO applies the entry step `D ← D + δ·e` (δ = 1 − 1ᵀD; `apply_entry`), which
    # is load-bearing (a sub-stochastic transition leaks mass every period; omitting it ⇒
    # a wrong Jacobian). Here the entry distribution `e` is a model CONSTANT w.r.t.
    # the differentiation variables, so the entry step's pullback is a rank-1 correction
    # on the distribution cotangent with NO policy-gradient term (see the pullback).
    # The block's entry rule is `nothing` without entry, and the step then no-ops.
    # (Frozen / Regime A dims need no wiring: force_marginals is a transition no-op —
    # an identity transition + mass-conserving Young's lottery conserves the frozen
    # marginal, which starts at μ from the SS — so omitting it leaves both the forward
    # map and its Jacobian unchanged; validated by FD against build_residual_fn for the
    # two-β model.) The SS distribution and its derivative route through invariant_dist(M).
    step = resolve_entry(model.space, model.params)   # the entry triple (b, e, g)

    n_agg    = size(policy_array, 3)
    # Dual when the policies or a dynamic exog transition carry Duals (the SS
    # Jacobian's Λ term runs SS policies through a Dual Λ); Float64 otherwise.
    TF       = promote_type(eltype(policy_array), eltype(eltype(Λ_exog_seqs)))
    D        = Vector{TF}(ss_initial.D)
    # Matrix layout: agg_data[j, t] = aggregate of variable j at period t.
    agg_data = Matrix{TF}(undef, n_agg, T - 1)

    for t in 1:T-1
        # Aggregate against the BEGINNING-of-period distribution D_t (D_1 = SS):
        # Σ_t = E_{D_t}[policy_t]. See the NamedTuple method for why aggregating
        # against the post-transition D_{t+1} double-counts the contemporaneous
        # policy channel in derivatives (shade-econ external validation, 2026-07-17).
        for j in 1:n_agg
            agg_data[j, t] = dot(view(policy_array, :, t, j), D)
        end
        # reshape(view(...)) is a zero-copy ReshapedArray; shadow flows directly
        # back into policy_array's shadow via the custom transition_step rule.
        # The N=1 call form is preserved exactly (byte-identical Float64 path).
        D = if N_endog_dims == 1
            pm_t = reshape(view(policy_array, :, t, epis[1]), N_endog, n_exog_states)
            transition_step(pm_t, D, Λ_exog_seqs[t], endog_dims_v[1], n_exog_states)
        else
            pms_t = [reshape(view(policy_array, :, t, epis[k]), N_endog, n_exog_states)
                     for k in 1:N_endog_dims]
            transition_step(pms_t, D, Λ_exog_seqs[t], endog_dims_v, n_exog_states)
        end
        # Entry: D′ = (S + b·e)/g (at the defaults, the exited mass δ = 1 − 1ᵀS back
        # at the entry cells), so period-(t+1)'s aggregation sees the distribution
        # after entry.
        D = distribution_step(D, step)
    end

    return agg_data
end


"""
    _forward_iteration_record(policy_array, endog_policy_idx, model, ss_initial,
                              Λ_exog_seqs) -> (agg_data, record)

The forward half of the reverse-mode derivative of the 3-D `ForwardIteration`
(Float64 only): the same aggregates, `agg_data[j, t] = policy_array[:, t, j]ᵀ D_t`,
and the record its reverse sweep reads — the beginning-of-period distribution
`D_t` of every period (after entry, in a block with entry) and the
endogenous transition matrix `Λ_endog,t` built from that period's driver
policies. One record serves any number of reverse sweeps
(`_forward_iteration_pullback!`); it keeps a reference to `policy_array`, which
must not change while the record is in use.
"""
function _forward_iteration_record(pa::AbstractArray{<:Any,3}, epi, mod::SequenceModel,
                                   ss, Λ_seqs::Vector{<:SparseMatrixCSC})
    @unpack T = mod.compspec

    endog_dims = [(name, dim) for (name, dim) in pairs(mod.heterogeneity)
                  if dim.dim_type == :endogenous]
    exog_dims  = [(name, dim) for (name, dim) in pairs(mod.heterogeneity)
                  if dim.dim_type == :exogenous]

    n_exog_states  = prod(d.n for (_, d) in exog_dims)

    # N == 1 keeps the historical two-point-lottery path verbatim (scalar driver
    # index); N ≥ 2 routes through the N-D lattice lottery with one driver policy
    # per endogenous dimension. The record's `endog_dim` / `epi` fields carry the
    # scalar forms for N == 1 and Vectors for N ≥ 2; the reverse sweep branches
    # on the type.
    N_endog_dims = length(endog_dims)
    endog_dims_v = [dim for (_, dim) in endog_dims]
    N_endog      = prod(d.n for d in endog_dims_v)
    if N_endog_dims == 1
        endog_dim = endog_dims[1][2]
        # A length-1 Vector{Int} means the same single driver as the Int form.
        epi = epi isa Int ? epi : only(epi)
    else
        endog_dim = endog_dims_v
        epi = epi isa Int ? [epi] : collect(epi)
        length(epi) == N_endog_dims ||
            error("ForwardIteration (record): got $(length(epi)) driver policy " *
                  "indices for $N_endog_dims endogenous dimensions")
    end

    n_agg = size(pa, 3)
    n_m   = length(ss.D)

    # The block's entry rule — a model CONSTANT here (the entry distribution `e`
    # does not depend on the differentiation variables). `nothing` for a block
    # without entry, in which case the entry step no-ops here and in the sweep.
    # NOTE: force_marginals (frozen / Regime A) is intentionally NOT applied — it is a
    # transition no-op (identity exog transition + mass-conserving Young's lottery
    # conserves the frozen marginal) so the forward map and its Jacobian are unchanged.
    # Endogenous entry (e = e(b̄), bequests) is not handled: `e` would gain a
    # policy-gradient term and `b̄` a new aggregate column.
    step = resolve_entry(mod.space, mod.params)   # (b, e, g); constant along the path

    # Forward pass: keep D_seqs (after entry) and Λ_endog_seqs for the sweep.
    D_seqs       = Vector{Vector{Float64}}(undef, T)
    D_seqs[1]    = copy(ss.D)
    Λ_endog_seqs = Vector{SparseMatrixCSC{Float64,Int}}(undef, T - 1)
    agg_data     = Matrix{Float64}(undef, n_agg, T - 1)

    for t in 1:T-1
        # Aggregation FIRST, against the beginning-of-period D_t (correct pairing
        # Σ_t = E_{D_t}[policy_t]; mirrors the primal methods above).
        for j in 1:n_agg
            agg_data[j, t] = dot(view(pa, :, t, j), D_seqs[t])
        end
        # N == 1 call form preserved exactly; N ≥ 2 assembles one policy view per
        # endogenous dimension (mirrors the primal 3D overload above).
        Λ_endog_t = if endog_dim isa HeterogeneityDimension
            pm_t = reshape(view(pa, :, t, epi), endog_dim.n, n_exog_states)
            make_endogenous_transition(pm_t, endog_dim, n_exog_states)
        else
            pms_t = [reshape(view(pa, :, t, epi[k]), N_endog, n_exog_states)
                     for k in 1:N_endog_dims]
            make_endogenous_transition(pms_t, endog_dim, n_exog_states)
        end
        D_next       = Λ_seqs[t] * (Λ_endog_t * D_seqs[t])
        D_next       = distribution_step(D_next, step)
        D_seqs[t+1]     = D_next
        Λ_endog_seqs[t] = Λ_endog_t
    end

    record = (D_seqs        = D_seqs,
              Λ_endog_seqs  = Λ_endog_seqs,
              Λ_exog_seqs   = Λ_seqs,      # per-period sparse matrices
              endog_dim     = endog_dim,
              n_exog_states = n_exog_states,
              pa            = pa,
              epi           = epi,
              T             = T,
              n_agg         = n_agg,
              n_m           = n_m,
              entry         = step)        # nothing without entry; constant (b, e, g) here
    return agg_data, record
end

"""
    _forward_iteration_pullback!(dpa, Δagg_data, record) -> dpa

The reverse sweep of the 3-D `ForwardIteration`, written by hand: given the
cotangent `Δagg_data` of the aggregates (`n_agg × (T−1)`), add `(∂A/∂a)ᵀ Δagg_data`
to `dpa` (the shape of the policy array). `Δagg_data` is not changed; `record`
comes from `_forward_iteration_record` and is only read, so sweeps for
different cotangents can run at the same time.

At the steady state, with the cotangent at one period, the distribution
cotangent `ΔD` is the expectation-vector recursion of Auclert et al. (2021),
Lemma 3, and the lottery line is the derivative of the transition matrix with
respect to the driver policy.

## Math

Forward at each step t (aggregation against the BEGINNING-of-period D_t —
the correct pairing Σ_t = E_{D_t}[policy_t]; fixed 2026-07-17 after the
shade-econ external validation caught the historical D_{t+1} pairing
double-counting the contemporaneous policy channel):
    agg_data[j, t] = dot(policy_array[:, t, j], D_t)
    D_{t+1}        = Λ_exog * (Λ_endog_t(pm_t) * D_t)

Reverse (entering step t, ΔD = cotangent of D_{t+1} from all later periods):

  For t = T-1, T-2, …, 1:

    1. Entry backward (blocks with entry only; see inline).

    2. Transition backward:
       u                           = Λ_exog' * ΔD_{t+1}
       ΔD_t                        = Λ_endog_t' * u
       Δpolicy_array[x, t, epi]   += D_t[col] * (u[row_hi] - u[row_lo]) / Δgrid
         where x = (e-1)*n_a + ia = col, row_lo/hi = interpolation bracket of pm_t[x]
         (1-D form; for N ≥ 2 endogenous dims the policy gradient is the 2^N-corner
         product-rule pullback `_add_lottery_policy_pullback!`, accumulated into
         each driver policy's slice Δpolicy_array[:, t, epi[k]])

    3. Aggregation backward (period t, against D_t):
       ΔD_t                        += Σ_j  Δagg_data[j,t] * policy_array[:, t, j]
       Δpolicy_array[:, t, j]      += Δagg_data[j,t] * D_t

  Boundary: ΔD_1 is discarded (the initial distribution is not differentiated).
"""
function _forward_iteration_pullback!(dpa::AbstractArray{<:Any,3}, Δagg_data::AbstractMatrix,
                                      record)
    (; D_seqs, Λ_endog_seqs, Λ_exog_seqs, endog_dim, n_exog_states,
       pa, epi, T, n_agg, n_m, entry) = record

    if endog_dim isa HeterogeneityDimension
        n_a  = endog_dim.n            # 1-D: historical loop below, verbatim
        grid = endog_dim.grid
    else
        N_drv   = length(endog_dim)   # N ≥ 2: kernel pullback below
        N_endog = prod(d.n for d in endog_dim)
    end

    ΔD = zeros(Float64, n_m)   # cotangent of D_{t+1}

    for t in T-1:-1:1
        # (Forward order is agg(D_t) → transition(D_t → D_{t+1}) → entry, so the
        # reverse order is entry⁻¹ → transition⁻¹ → aggregation⁻¹. Entering this
        # iteration, ΔD = cotangent of D_{t+1} accumulated from all later
        # periods' transitions and aggregations.)

        # ── 1. Entry backward (blocks with entry only) ─────────────────────────
        # Forward: D' = (S + b·e)/g with (b, e, g) model CONSTANTS here. Default b
        # (= g − 1ᵀS): ∂D'/∂S = (I − e·1ᵀ)/g ⇒ ΔS = (ΔD' − (eᵀΔD')·1)/g, i.e.
        # subtract the scalar eᵀΔD' from every entry (and divide by g when g ≠ 1).
        # Explicit b: ΔS = ΔD'/g. Matrix-free, O(nnz(e)); no policy-gradient term.
        distribution_step_pullback!(ΔD, entry)

        # ── 2. Transition backward ─────────────────────────────────────────────
        # D_{t+1} = Λ_exog_seqs[t] * (Λ_endog_t * D_t)
        Λ_endog_t = Λ_endog_seqs[t]
        u  = Λ_exog_seqs[t]' * ΔD   # peel off per-period exogenous transition
        ΔD = Λ_endog_t' * u          # cotangent of D_t

        # Gradient w.r.t. the driver policy slice(s) via the interpolation chain rule.
        D_t = D_seqs[t]
        if endog_dim isa HeterogeneityDimension
            # 1-D two-point lottery — historical loop, verbatim.
            for e in 1:n_exog_states
                for ia in 1:n_a
                    x   = (e - 1) * n_a + ia   # flat state index = col in Λ_endog
                    p   = pa[x, t, epi]         # policy value for this state at time t
                    m   = searchsortedfirst(grid, p)
                    if m > 1 && m <= n_a
                        row_lo = (e - 1) * n_a + m - 1
                        row_hi = (e - 1) * n_a + m
                        δ_grid = 1.0 / (grid[m] - grid[m - 1])
                        dpa[x, t, epi] += D_t[x] * (u[row_hi] - u[row_lo]) * δ_grid
                    end
                    # m == 1 or m > n_a: policy clamped at grid boundary, gradient is 0
                end
            end
        else
            # N ≥ 2: 2^N-corner product-rule pullback, accumulated into every
            # driver policy's slice of dpa (zero-copy reshaped views).
            pms_t  = [reshape(view(pa,  :, t, epi[k]), N_endog, n_exog_states)
                      for k in 1:N_drv]
            Δpms_t = [reshape(view(dpa, :, t, epi[k]), N_endog, n_exog_states)
                      for k in 1:N_drv]
            _add_lottery_policy_pullback!(Δpms_t, u, D_t, pms_t, endog_dim,
                                          n_exog_states)
        end

        # ── 3. Aggregation backward ────────────────────────────────────────────
        # Forward: agg_data[j, t] = dot(policy_array[:, t, j], D_t) with D_t
        # the beginning-of-period distribution. ΔD now holds the cotangent of
        # D_t from the dynamics; add the aggregation's own contribution.
        for j in 1:n_agg
            δ = Δagg_data[j, t]
            # Gradient w.r.t. policy_array[:, t, j]
            dpa[:, t, j] .+= δ .* D_t
            # Gradient w.r.t. D_t
            ΔD .+= δ .* view(pa, :, t, j)
        end
    end
    return dpa
end

"""
    invariant_dist(Π::AbstractMatrix{<:ForwardDiff.Dual}; pin::Int = 1) -> Vector{<:ForwardDiff.Dual}

ForwardDiff-compatible overload that avoids propagating dual numbers through
SuiteSparse (which only handles `AbstractFloat` element types).

## Algorithm

**Primal** — strips dual values and calls the Float64 sparse solver (identical to
the non-Dual method).

**Tangent** — differentiates the stationarity equation `(I − Λ) D = 0, 1ᵀD = 1`
analytically via the Implicit Function Theorem. For the k-th partial direction:

    (I − Λ) ΔD = ΔΛ D₀     (IFT tangent equation)
    1ᵀ ΔD = 0              (differentiated normalisation)

Eliminating `ΔD[1] = −sum(ΔD[2:end])` from the second equation and substituting
`u = Λ[2:end, 1]` turns this into a rank-1 update of the primal matrix
`M = I − Λ[2:end, 2:end]`:

    (M + u 1ᵀ) ΔD[2:end] = (ΔΛ D₀)[2:end]

Solved via the Sherman-Morrison formula with two sparse backsolves (M factorised
once and reused across all N partials):

    ΔD[2:end] = y1 − y2 · sum(y1) / (1 + sum(y2))
        y1 = Mfac \\ rhs_k      (rhs_k = (ΔΛ_k D₀)[2:end], O(nnz) SpMV)
        y2 = Mfac \\ u          (= unnormalised primal tail; already available)

Note: `1 + sum(y2) = s`, the primal normalisation factor, so no extra work.

The formulas above are written for the pinned state 1. The pinned state is the
one the non-Dual method ends on (`_stationary_pinned`: state `pin` if it holds
mass, else the heaviest state, 2026-12-05); for pinned state k read `rest`, the
states other than k, in place of `2:end`, and `Λ[rest, k]` for `u`.

**Complexity**: O(nnz · N) for the SpMV pass + N sparse backsolves with the
cached factorisation. No densification; memory scales with nnz, not n².
"""
function invariant_dist(Π::AbstractMatrix{<:ForwardDiff.Dual}; pin::Int = 1)
    ET  = eltype(Π)
    Tag = ForwardDiff.tagtype(ET)
    V   = ForwardDiff.valtype(ET)
    N   = ForwardDiff.npartials(ET)

    # ΠT = Π' = Λ (column-stochastic).
    # For the canonical call invariant_dist(Λ') with Λ::SparseMatrixCSC{Dual},
    # Π is Adjoint{Dual,SparseMatrixCSC{Dual}} and ΠT is SparseMatrixCSC{Dual}.
    ΠT = Π'

    if ΠT isa SparseMatrixCSC
        # ── Sparse path: IFT + Sherman-Morrison (O(nnz · N)) ──────────────────

        # Extract Float64 values in one pass over nzval, preserving sparsity.
        ΠT0 = SparseMatrixCSC(ΠT.m, ΠT.n,
                              copy(ΠT.colptr), copy(ΠT.rowval),
                              ForwardDiff.value.(ΠT.nzval))

        # Primal: Float64 sparse solve, pinned where the non-Dual method pins
        # (`_stationary_pinned`: state `pin` if it holds mass, else the heaviest).
        res = _stationary_pinned(ΠT0, pin; keep_factor = true)
        n   = ΠT.n

        if res !== nothing
            k, rest, Mfac, y2, s, D0 = res.k, res.rest, res.F, res.x, res.s, res.D
            # y2 = M⁻¹u is the unnormalised primal tail and s = 1 + 1ᵀy2 the
            # normalisation factor (also the Sherman–Morrison denominator), with
            # M = I − Λ[rest, rest] and u = Λ[rest, k].

            # Build rhs_all ((n−1) × N) with one pass over the non-zero structure.
            # rhs_all[:, m] = (ΔΛ_m · D₀)[rest]  where ΔΛ_m has the same sparsity as ΠT.
            rhs_all = zeros(V, n - 1, N)
            for col in 1:ΠT.n
                d0_col = D0[col]
                for idx in ΠT.colptr[col]:ΠT.colptr[col+1]-1
                    row = ΠT.rowval[idx]
                    row == k && continue          # rhs only needs the rows of `rest`
                    r  = row < k ? row : row - 1  # the row's place in `rest`
                    ps = ForwardDiff.partials(ΠT.nzval[idx])
                    for m in 1:N
                        @inbounds rhs_all[r, m] += ps[m] * d0_col
                    end
                end
            end

            # Batch backsolve: N right-hand sides with the same factorisation.
            Y1 = Mfac \ rhs_all   # (n−1) × N

            # Sherman-Morrison correction: ΔD_tail = y1 − y2 · sum(y1) / s
            ΔD = Matrix{V}(undef, n, N)
            for m in 1:N
                y1m     = @view Y1[:, m]
                ΔD_tail = y1m .- y2 .* (sum(y1m) / s)
                ΔD[k, m]     = -sum(ΔD_tail)   # from 1ᵀΔD = 0
                ΔD[rest, m] .= ΔD_tail
            end
        else
            # No pinned solve works: the form that fixes no state (slow on a
            # large matrix; see `_stationary_pinned`). Its first row is Σ D = 1,
            # which does not depend on Λ, so the tangent solves
            # A·ΔD = (0, (ΔΛ·D₀)[2:n]) with the same factorisation.
            A    = _normalized_system(ΠT0)
            Afac = factorize(A)
            e1   = zeros(V, n); e1[1] = one(V)
            D0   = Afac \ e1
            rhs_all = zeros(V, n, N)
            for col in 1:ΠT.n
                d0_col = D0[col]
                for idx in ΠT.colptr[col]:ΠT.colptr[col+1]-1
                    row = ΠT.rowval[idx]
                    row >= 2 || continue
                    ps = ForwardDiff.partials(ΠT.nzval[idx])
                    for m in 1:N
                        @inbounds rhs_all[row, m] += ps[m] * d0_col
                    end
                end
            end
            ΔD = Afac \ rhs_all
        end

    else
        # ── Dense path: hard error ─────────────────────────────────────────────
        # The ForwardDiff overload only supports SparseMatrixCSC inputs.
        # Densifying an n×n dual matrix requires O(n²) memory, which is
        # prohibitive for large transition matrices (e.g. 50,400×50,400 ≈ 20 GiB).
        #
        # If you reach this branch, ensure the transition matrix is built via
        # make_ss_transition (which always returns SparseMatrixCSC), not by
        # calling Matrix(Λ) or any function that materialises a dense copy.
        n = size(ΠT, 1)
        mem_gib = round(n^2 * 8 / 2^30; digits = 1)
        error("invariant_dist (ForwardDiff overload): received a $(n)×$(n) dense " *
              "Dual matrix (~$(mem_gib) GiB if densified). Only SparseMatrixCSC " *
              "inputs are supported. Build your transition matrix via " *
              "make_ss_transition, which always returns a SparseMatrixCSC.")
    end

    # Assemble output as Vector{Dual}
    return [ForwardDiff.Dual{Tag,V,N}(
                D0[i],
                ForwardDiff.Partials{N,V}(ntuple(k -> ΔD[i, k], Val(N))))
            for i in 1:n]
end

