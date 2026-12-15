# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# SteadyStateJacobian.jl — the sequence-space Jacobian at the steady state.
#
# The full residual map F(x) = Residuals(assemble(x, ForwardIteration(BackwardIteration(x))))
# is decomposed by the chain rule into three components:
#
#   JDI  — direct Jacobian:    dF/dx  with policies held fixed at SS
#   JBI  — backward Jacobian:  d(policy seqs)/dx  (ForwardDiff JVPs, or
#          shock-scale central secants under `solution.jbi_mode: fd_secant`)
#   JFI  — forward Jacobian:   dF/d(policy seqs)  (chain rule through the
#          aggregates: ForwardDiff for dF/dA, the hand-written reverse sweep of
#          ForwardIteration for dA/d(policy seqs); `_jfi_forwarddiff`)
#
# Anchor strategy (2026-05-30). k = max(max_lag, max_lead).
#
# JDI (NON-REDUCED): perturb at T-1-k, extract ALL T-1 per-residual blocks,
# tile at bands δ = s - p. The non-reduced direct map has only short bands (≤ k)
# — no variable is sequentialized — so a single anchor + band-Toeplitz tile is
# exact. (T-1-k keeps the band window inside [1, T-1].)
#
# JDI (REDUCED): computed EXACTLY by ForwardDiff over ALL n_g*(T-1) columns of
# the (cheap, household-frozen) reduced direct residual — see
# `_getDirectJacobianReducedExact`. The single-anchor tile is NOT used here:
# sequentializing a recursive STATE (e.g. K ⟵ K-LoM lag tail, Q ⟵ Q(+1)
# lead chain) densifies the direct map with arbitrarily long bands that a
# finite-bandwidth tile would truncate. Exact FD captures them, with correct
# finite-horizon boundary truncation.
#
# JFI (both paths): seed at T-1 (back-anchor). Gives full forward kernel
# range f at offsets [0, T-2].
#
# JBI (both paths): perturb the FULL x-vector at T-1 (back-anchor). Full
# backward kernel g at offsets [-(T-2), 0]. In full x-space the policy response
# to an input perturbation is backward-supported (backward induction from the
# terminal condition) and time-invariant, so the single terminal experiment
# characterises the complete kernel and the cumsum captures J̅_indirect exactly
# at finite T — no boundary correction needed.
#
# Combined Jacobian:
#   1. Direct: non-reduced tiles JDI via _tile_block_toeplitz (band-Toeplitz,
#      exact); reduced adds the exact-FD direct Jacobian directly.
#   2. Indirect (in `_assemble_indirect`, shared by both paths): cumsum of the
#      JFI·JBI contribution along diagonals, both kernels back-anchored at T-1.
#      Every period pair's JFI·JBI block comes from one stacked dense product
#      (BLAS), not one sparse product per pair (2026-11-09).
#   3. Exogenous-transition channel (`getLambdaJacobian`, both paths; nothing
#      for static transitions): when a transition matrix reads endogenous
#      variables (labor search: Π(f, s)), their effect on the distribution
#      through Λ_exog. JFI·JBI holds Λ_exog at the SS and JDI freezes the
#      aggregates, so this term is separate; the expectations half of the same
#      channel rides in JBI (the backward pass evaluates Π at live values).
#      Missing until 2026-09-26 — a wrong perturbation answer.
#
# REDUCED path (2026-07-08): J_red = P · (J_dir + J̅_ind) · E, the chain rule
# through the expansion x_full = expand_x_full(x_genuine):
#   * P — row selection onto the genuine equations (implemented by seeding JFI
#     only on the n_g genuine rows);
#   * J̅_ind — the FULL-x-space indirect channel above (JBI perturbs x_full
#     directions, NOT genuine directions through the expansion);
#   * E — the exact expansion Jacobian ∂x_full/∂x_genuine (one cheap algebraic
#     ForwardDiff over expand_x_full; no household solve involved).
# The direct term P·J_dir·E is computed in one shot by AD through the composed
# household-frozen reduced residual (`_getDirectJacobianReducedExact`).
#
# History: the previous reduced scheme composed the expansion INTO the anchored
# JBI experiment (perturb x_genuine at an interior anchor T-1-k, plus a terminal
# JBI_term boundary correction and a "lead-chain extra" band). That implicitly
# assumes ∂(household inputs)/∂x_genuine has time support within ±k of the
# perturbed period — true for static sequential steps, silently WRONG when a
# sequentialized RECURSION sits on a genuine→household-input path (for example
# K ⟵ (1-δ)K(-1)+I feeds rte via Y→d, giving a (1-δ)-decay forward tail of
# length ~T that the anchor truncated to k; FD showed O(0.7) sign-flipped
# errors in the I columns). Measuring the kernel in full x-space makes the
# backward-only support a theorem again, and E carries all expansion-induced
# time coupling exactly.
#
# Sparsity: no dense n_m x n_m matrix is ever formed. The reverse sweep through
# ForwardIteration (ForwardIteration.jl, `_forward_iteration_pullback!`) is a
# sequence of sparse matrix-vector products. The assembly's dense buffers are
# (live JFI rows · T1) × (active JBI columns · T1) for the result and at most
# `max_buffer` entries for each operand chunk.
#
# Until 2026-11-01 JFI came from Enzyme reverse-mode VJPs through the whole
# forward map; Enzyme itself derived only the residual part (dF/dA) and called
# the same hand-written sweep for the rest.
#
# Square-system invariant: Newton-Raphson requires n_eq == n_endog.  This is
# enforced by a check in getSteadyStateJacobian.  Throughout this file we use
# n_endog everywhere (not a separate n_eq) since they are always identical.

_anchor_period(T::Int, k::Int) = T - 1 - k
_lag_lead_k(model)             = max(model.compspec.max_lag, model.compspec.max_lead)


"""
    getSteadyStateJacobian(ss::SteadyState, model::SequenceModel) -> SparseMatrixCSC

Top-level entry point. Builds constant SS exogenous paths, calls the three
component Jacobian functions (and, when an exogenous transition reads endogenous
variables, `getLambdaJacobian`), assembles the full block Jacobian via the
one-pass recursion, and returns the consolidated sparse Jacobian of size
n_endog*(T-1) x n_endog*(T-1). A model without a household block takes the
direct Jacobian alone.

`ss` should be the ending steady state (the point around which the
transition path is linearised).

Raises `HX_JAC_NONSQUARE` unless length(model.equations) == model.compspec.n_endog,
i.e. the system is square, as required for Newton-Raphson.
"""
function getSteadyStateJacobian(ss::SteadyState, model::SequenceModel)
    @unpack T = model.compspec
    # User error, not an invariant: nothing upstream enforces a square
    # aggregate system (the parser accepts a mismatch and the SS search
    # deliberately tolerates one via least-squares) — this is the transition
    # pipeline's gate (HX-JAC-NONSQUARE).
    length(model.equations) == model.compspec.n_endog ||
        helix_error(:HX_JAC_NONSQUARE; n_eq = length(model.equations),
                    n_endog = model.compspec.n_endog)

    endog_keys    = vars_of_type(model, :endogenous)
    exog_keys     = vars_of_type(model, :exogenous)
    het_keys      = vars_of_type(model, :heterogeneous)

    # Computed once here and passed to all sub-functions to avoid duplication.
    xVec_endog    = repeat(Float64[ss.vars[k] for k in endog_keys], T - 1)
    exog_paths_ss = NamedTuple{exog_keys}(
        Tuple(fill(Float64(ss.vars[k]), T - 1) for k in exog_keys))
    agg_seqs_ss   = NamedTuple{het_keys}(
        Tuple(fill(Float64(ss.vars[k]), T - 1) for k in het_keys))

    # Representative-agent fast path: no household block ⇒ JBI = JFI = 0.
    # Build the block-Toeplitz Jacobian directly from JDI's lag/lead blocks.
    if is_rank(model)
        JDI = getDirectJacobian(ss, xVec_endog, agg_seqs_ss, exog_paths_ss, model)
        return _tile_block_toeplitz(JDI, model.compspec.n_endog, T - 1)
    end

    JDI = getDirectJacobian(ss, xVec_endog, agg_seqs_ss, exog_paths_ss, model)
    JBI, JFI = _household_jacobians(ss, xVec_endog, exog_paths_ss, model)   # in a chosen world
    return _jacgen_preline() do
        JΛ  = getLambdaJacobian(ss, xVec_endog, model)
        # JBI/JFI both at back-anchor T-1 → cumsum captures the full kernel.
        J = getJacobianFull(JBI, JFI, JDI, model)
        JΛ === nothing ? J : J + JΛ
    end
end


"""
    _tile_block_toeplitz(JDI, n::Int, T1::Int) -> SparseMatrixCSC

Tile JDI's per-residual-period blocks into a block-Toeplitz sparse matrix of
size `n*T1 × n*T1`. JDI carries `blocks::Vector{SparseMatrixCSC}` of length T1
and a perturbation period `p`:

  blocks[s] = ∂z_s / ∂x_p   (sensitivity of residual at s to perturbation at p)

Each block lives at band `δ = s - p` (where δ = row - col in block coords of
the assembled Jacobian). δ > 0 → lag (sub-diagonal); δ < 0 → lead (super);
δ = 0 → main diagonal.

Zero-bandwidth short-circuit (`nnz(B) == 0 && continue`) means chain-free
reductions emit byte-identical sparse output to the previous 2k+1 truncation
even though all T1 blocks are now extracted.
"""
function _tile_block_toeplitz(JDI, n::Int, T1::Int)
    p = JDI.p
    rows = Int[]; cols = Int[]; vals = Float64[]
    for s in 1:T1
        delta = s - p
        B     = JDI.blocks[s]
        nnz(B) == 0 && continue
        Bi, Bj, Bv = findnz(B)
        for r in 1:T1
            c = r - delta
            (1 ≤ c ≤ T1) || continue
            row_off = (r - 1) * n
            col_off = (c - 1) * n
            for q in eachindex(Bi, Bj, Bv)
                push!(rows, row_off + Bi[q])
                push!(cols, col_off + Bj[q])
                push!(vals, Bv[q])
            end
        end
    end
    return sparse(rows, cols, vals, n * T1, n * T1)
end


"""
    getDirectJacobian(ss, xVec_endog, agg_seqs_ss, exog_paths_ss, model)
        -> (blocks, p)

Direct Jacobian: residual sensitivity to the endogenous sequence with policy
sequences held at their SS values.

## Perturbed period

Perturbs period `p = T - 1 - k` where `k = max(max_lag, max_lead)`. This is
the deepest interior period that keeps lead chains of depth ≤ k inside the
transition window: perturbing x_p lets sequentialized values at p+1..p+k =
T-1 land in [1, T-1] rather than slipping out to period T (which would zero
the lead-fed bands the way back-anchor T-1 did for KS reduced).

## Extracted blocks

Returns ALL T-1 per-residual-period blocks:

  blocks[s] = ∂z_s / ∂x_p     (s ∈ 1..T-1)

Each block lives at band `δ = s - p` in `_tile_block_toeplitz`. Zero bands are
short-circuited there so chain-free systems pay no extra cost vs the previous
2k+1 truncation; chain-densified residuals (NK_RANK Y(+1) sequentialization,
KS lead-fed prices) now have their full band structure captured.
"""
function getDirectJacobian(ss::SteadyState, xVec_endog::Vector{Float64},
                           agg_seqs_ss, exog_paths_ss, model::SequenceModel)
    @unpack T, n_endog = model.compspec

    T1 = T - 1
    n  = n_endog * T1

    function fullFunc(xVec_e::AbstractVector)
        padded_xMat = assemble_full_xMat(xVec_e, agg_seqs_ss, exog_paths_ss,
                                         model, ss, ss)
        return Residuals(padded_xMat, model)
    end

    k   = _lag_lead_k(model)
    p   = _anchor_period(T, k)
    k_e = (p - 1) * n_endog

    @assert 1 <= p <= T1 (
        "Perturbed period p=$p is out of range for T=$T.")

    chunk = ForwardDiff.Chunk(n_endog)
    function fullFunc_slice(dx::AbstractVector{TT}) where TT
        x_p = Vector{TT}(undef, n)
        x_p .= xVec_endog
        x_p[k_e+1 : k_e+n_endog] .+= dx
        return fullFunc(x_p)
    end
    cfg     = ForwardDiff.JacobianConfig(fullFunc_slice, zeros(n_endog), chunk)
    JDI_raw = sparse(ForwardDiff.jacobian(fullFunc_slice, zeros(n_endog), cfg))

    blocks = [JDI_raw[(s-1)*n_endog + 1 : s*n_endog, :] for s in 1:T1]

    return (blocks = blocks, p = p)
end


# Session overrides for the JBI mode (same pattern as HELIX_VFI_ACCEL): the
# ENV var beats the model's compspec, so cached-SS harness scripts and the
# validation dump can flip modes without re-parsing YAML.
function _jbi_mode(model::SequenceModel)
    raw = get(ENV, "HELIX_JBI_MODE", "")
    isempty(raw) && return model.compspec.jbi_mode
    s = lowercase(raw)
    s == "ad"        && return :ad
    s == "fd_secant" && return :fd_secant
    error("HELIX_JBI_MODE must be 'ad' or 'fd_secant', got '$raw'")
end

function _jbi_fd_h(model::SequenceModel)
    raw = get(ENV, "HELIX_JBI_FD_H", "")
    return isempty(raw) ? model.compspec.jbi_fd_h : parse(Float64, raw)
end

"""
    _jbi_fd_secant(backFunc_slice, xVec_endog, n_endog, h_rel, model;
                   cols = 1:n_endog) -> SparseMatrixCSC

Central-difference (secant) JBI: d(flat policy sequences)/dx_{T-1} by plain
Float64 evaluations of `backFunc_slice` at ±h_i per input, with
h_i = h_rel · max(|x_ss,i|, 1).

h_rel is DEFINED as the shock scale (default 2.5e-3 ≈ a 25bp rate shock),
not a truncation-optimal FD step: the object built here is the secant slope
of the household block over the neighborhood a shocked transition path
actually visits — NOT an approximation to the on-kink AD derivative. On kink
cells (the b′ = b_min constraint layer) the two deliberately differ: AD
returns the selected-regime one-sided derivative, which is valid only on the
measure-zero kink manifold the SS sits on; the central secant averages the
regimes on either side, which is what the true Jacobian looks like at any
shocked point (measured two-asset collapse: 230× within 25bp of the SS).

Determinism: EGM warm caches are snapshotted once at entry and restored
before EVERY evaluation (and at exit), so each eval sees the identical entry
state. Without this, cross-eval differences measure value_fn cache impurity
at marginal cells, not derivatives.

Noise control: entries below 64·eps·max|f|/(2h) — the central-difference
roundoff floor — are dropped, so structurally-zero columns stay structurally
zero in the sparse result. (Columns for variables the household block never
reads are bitwise zero anyway under restored caches; the threshold is a
guard, not load-bearing.)

Cost: 2 primal backward passes per column in `cols` — the columns
`_jbi_active_columns` found the household block to respond to; every other
column is bitwise zero and is not evaluated. A one-sided variant would
halve the passes; it is not built.
"""
function _jbi_fd_secant(backFunc_slice::F, xVec_endog::Vector{Float64},
                        n_endog::Int, h_rel::Float64,
                        model::SequenceModel;
                        cols::AbstractVector{Int} = 1:n_endog) where {F}
    n        = length(xVec_endog)
    snap     = model.compiled_functions.snapshot_egm_warmstart()
    restore! = model.compiled_functions.restore_egm_warmstart!

    dx = zeros(n_endog)
    Is = Int[]; Js = Int[]; Vs = Float64[]
    nJ = 0
    for i in cols
        _cancel_check!()   # Stop solve: one column = one household back-solve
        x_ss_i = xVec_endog[n - n_endog + i]
        h      = h_rel * max(abs(x_ss_i), 1.0)

        dx[i] = +h
        restore!(snap)
        f_plus = backFunc_slice(dx)

        dx[i] = -h
        restore!(snap)
        f_minus = backFunc_slice(dx)

        dx[i] = 0.0
        nJ = length(f_plus)

        scale = max(maximum(abs, f_plus), maximum(abs, f_minus))
        tol   = 64 * eps(Float64) * scale / (2h)
        @inbounds for r in 1:nJ
            v = (f_plus[r] - f_minus[r]) / (2h)
            if abs(v) > tol
                push!(Is, r); push!(Js, i); push!(Vs, v)
            end
        end
    end
    restore!(snap)
    return sparse(Is, Js, Vs, nJ, n_endog)
end

# Tests/diagnostics only: `false` restores the unrestricted kernels (every JBI
# column perturbed, every JFI row seeded) so the restriction can be checked
# for exactness against them in one process. Never set in production.
const _JAC_WIDTH_RESTRICT = Ref(true)
# What the last `getIntdJacobians` kept: the JBI columns (endogenous variable
# names) and the JFI rows (equation indices) — for the solve log and tests.
const _JAC_WIDTH_LAST = Ref{Any}(nothing)

# One ForwardDiff tag for both JBI Dual evaluations — the probe's and the
# backward pass's. With the same tag and the same chunk width they share one
# Dual type, so the household block's Dual code (the costly compile) is built
# once per model instead of once per evaluation. The two are sequential, never
# nested, so sharing a tag cannot cause perturbation confusion; the tag check
# (`Val{false}()`) is off only because the tag is not derived from the
# function being differentiated.
struct _JBITagF end
_jbi_tag() = ForwardDiff.Tag(_JBITagF(), Float64)

"""
    _jbi_active_columns(ss, xVec_endog, exog_paths_ss, model, mode, h_rel)
        -> (cols::Vector{Int}, width::Int)

The endogenous variables (columns of JBI) the household block responds to,
found by probing ONE period of the backward pass — the last one, where JBI's
perturbation enters. Every other JBI column is exactly zero, so the backward
pass carries only these directions (width, not pass count, is the cost: a
Dual{n_endog} backward pass costs its full width even where the household
never reads the variable).

Why one period decides the whole column. `get_xvals_at_t` hands `value_fn`
period-t aggregates only, so the perturbation at T-1 enters the backward pass
at t = T-1 alone; earlier periods see it only through what that step leaves
behind — the continuation value it returns and, since `value_fn` is impure,
the EGM warm start it writes. The probe replays that step exactly as
`BackwardIteration` runs it (the recentering evaluation at the SS, then
period T-1 on `ss.marg_value .+ 0` in the pass's element type) and asks the
question each mode's full pass asks:
  * `:fd_secant` — ±h evaluations per column from the same restored warm
    start; a column is active iff the outputs OR the warm start left behind
    differ bitwise. If neither does, every later period is fed identical
    inputs from an identical state, and f₊ == f₋ over the whole pass.
  * `:ad` — Dual evaluations; a column is active iff any output partial is
    nonzero (NaN counts as nonzero, as it does in the full pass). The warm
    start stores primal values only, so it cannot carry a partial. The ±h
    screen above runs first, only to pick the Dual width: it costs no new
    compile, and the Dual evaluation then runs at the width the backward pass
    will use, with the pass's tag (`_jbi_tag`), so the pass reuses the
    household block's Dual code compiled here. The screen never decides the
    set in this mode — the partials do.
`width` is that Dual chunk width (`:ad`; 0 for `:fd_secant`), as requested of
`ForwardDiff.Chunk`, which caps it at 12 — wider sets run in several chunks,
each from the restored warm start.
If x_j moves nothing at T-1, nothing at t < T-1 moves either, and the full
column is the same exact zero the unrestricted pass computes.

Reading the answer off the compiled function, rather than off a parse-time
list of household inputs, covers every read path the block has — including
Σ-target summands that read aggregates (`Φ(a, a(-1), ra)`) and the
exogenous transition's reads of primal aggregates — and any added later.

The warm start is snapshotted at entry and restored before every evaluation
and at exit: the backward pass that follows starts from exactly the state it
would have without the probe.
"""
function _jbi_active_columns(ss::SteadyState, xVec_endog::Vector{Float64},
                             exog_paths_ss, model::SequenceModel,
                             mode::Symbol, h_rel::Float64)
    @unpack T, n_v, n_endog = model.compspec
    _JAC_WIDTH_RESTRICT[] || return (collect(1:n_endog), n_endog)
    all_keys   = var_names(model)
    endog_keys = vars_of_type(model, :endogenous)
    exog_keys  = vars_of_type(model, :exogenous)
    het_keys   = vars_of_type(model, :heterogeneous)

    # xVals at t = T-1, as BackwardIteration's get_xvals_at_t builds it.
    n  = length(xVec_endog)
    xv = Vector{Float64}(undef, n_v)
    for (j, k) in enumerate(endog_keys)
        xv[findfirst(==(k), all_keys)] = xVec_endog[n - n_endog + j]
    end
    for k in exog_keys
        xv[findfirst(==(k), all_keys)] = exog_paths_ss[k][T - 1]
    end
    for k in het_keys
        xv[findfirst(==(k), all_keys)] = ss.vars[k]
    end
    endog_rows = Int[findfirst(==(k), all_keys) for k in endog_keys]
    xvals_ss   = Float64[ss.vars[k] for k in all_keys]
    env_keys   = keys(ss.marg_value)

    vf       = model.compiled_functions.value_fn
    snapshot = model.compiled_functions.snapshot_egm_warmstart
    restore! = model.compiled_functions.restore_egm_warmstart!
    snap     = snapshot()
    _flat(r) = reduce(vcat, (v isa AbstractArray ? vec(v) : [v] for v in values(r)))

    # BackwardIteration's first step (recenter = true): the recentering call at
    # the SS — which also writes the warm start — then period T-1 with the
    # terminal value `ss.marg_value .+ dv`, dv = 0 in the pass's element type.
    function step_T1(x::AbstractVector{TT}) where TT
        vf(ss.marg_value, xvals_ss, model)
        v_T = NamedTuple{env_keys}(
            Tuple(ss.marg_value[k] .+ zeros(TT, size(ss.marg_value[k])) for k in env_keys))
        return _flat(vf(v_T, x, model))
    end
    function probe(dx::AbstractVector{TT}) where TT
        x = Vector{TT}(undef, n_v)
        x .= xv
        for j in 1:n_endog
            x[endog_rows[j]] += dx[j]
        end
        return step_T1(x)
    end

    moved = falses(n_endog)
    width = 0
    try
        # ±h screen — same steps as `_jbi_fd_secant`: h from the SS value, x + dx.
        dx = zeros(n_endog)
        for j in 1:n_endog
            _cancel_check!()
            h = h_rel * max(abs(xv[endog_rows[j]]), 1.0)
            dx[j] = +h; restore!(snap); fp = probe(dx); sp = snapshot()
            dx[j] = -h; restore!(snap); fm = probe(dx); sm = snapshot()
            dx[j] = 0.0
            moved[j] = !(isequal(fp, fm) && isequal(sp, sm))
        end
        mode === :fd_secant && return (findall(moved), 0)

        width = max(count(moved), 1)
        probe_ad(dx) = (restore!(snap); probe(dx))
        cfg = ForwardDiff.JacobianConfig(nothing, zeros(n_endog),
                                         ForwardDiff.Chunk(width), _jbi_tag())
        Jp  = ForwardDiff.jacobian(probe_ad, zeros(n_endog), cfg, Val{false}())
        active = [any(!iszero, @view Jp[:, j]) for j in 1:n_endog]
        return (findall(active), width)
    finally
        restore!(snap)
    end
end

"""
    _jfi_live_rows(eq_texts, seed_rows, agg_keys) -> BitVector

Which of the equation rows JFI would seed can respond to the household
policies at all. The forward pass hands the policies to the residuals only
through the aggregated variables `agg_keys` (the Σ-summands), written into
their own rows of the variable matrix; a residual reads such a row only if its
equation names the symbol. An equation that names none of them has an
exactly zero JFI row, and seeding it would run a full reverse pass through
the distribution to return zeros. `eq_texts` are the model's equation strings
(`model.equations[r].text`), the strings the residuals are compiled from. The
test collects every symbol in the parsed equation (call heads included, so
`c(+1)` counts as `c`) — a superset of what the residual reads; an equation
that does not parse to a complete expression is kept.
"""
function _jfi_live_rows(eq_texts::AbstractVector{<:AbstractString},
                        seed_rows::AbstractVector{Int}, agg_keys)
    _JAC_WIDTH_RESTRICT[] || return trues(length(seed_rows))
    aggs = Set{Symbol}(agg_keys)
    function mentions(ex)
        ex isa Symbol && return ex in aggs
        ex isa Expr   && return any(mentions, ex.args)
        return false
    end
    unparsed(ast) = ast === nothing ||
                    (ast isa Expr && ast.head in (:incomplete, :error))
    return BitVector([begin
        ast = try Meta.parse(eq_texts[r]) catch; nothing end
        unparsed(ast) || mentions(ast)
    end for r in seed_rows])
end

"""
    _hh_forward_layout(ss, model) -> NamedTuple

The household-to-residual layout shared by the indirect Jacobian
(`getIntdJacobians`) and the exogenous-transition term (`getLambdaJacobian`):
which policies are tracked through `ForwardIteration`, their flat SS sequence
`a_vec`, the distribution drivers, and the `xMat` rows `assemble_full_xMat`
fills. One definition, so the two terms can never disagree on it.
"""
function _hh_forward_layout(ss::SteadyState, model::SequenceModel)
    @unpack T = model.compspec
    # Identify which policy variables need to be aggregated via ForwardIteration.
    # The correct criterion is: variables that appear inside Σ(...) in the Newton
    # equations (model.equations).  This is more general than filtering by
    # var_type == :heterogeneous because:
    #   (a) a :heterogeneous_policy var could appear in Σ() in some equations, and
    #   (b) future equation-subset Newton solves may use only a sub-block of
    #       model.equations, changing which vars need to be tracked here.
    # We preserve the ordering from policy_var_names(model) so that backFunc and
    # the JFI sweep use a consistent layout.
    newton_eq_strings = String[eq.text for eq in model.equations]
    newton_sigma_set  = _find_sigma_vars(newton_eq_strings)
    newton_agg_keys   = Tuple(k for k in policy_var_names(model) if k in newton_sigma_set)
    n_agg = length(newton_agg_keys)

    # The endogenous-state policy DRIVES the distribution's evolution and must be tracked
    # in the policy array even when it is never aggregated bare. Legacy models have
    # A = Σ(a), so :a ∈ newton_agg_keys; but a composite-asset model aggregates only
    # Σ(phi(a)·a) and Σ((1-phi(a))·a), never Σ(a), so :a is absent. Append every endogenous
    # driver policy not already aggregated — for legacy models this is a no-op
    # (track_keys == newton_agg_keys), so the resulting Jacobian is byte-identical there.
    endog_dim_keys = Symbol[name for (name, dim) in pairs(model.heterogeneity)
                            if dim.dim_type == :endogenous]
    track_keys = (newton_agg_keys..., (k for k in endog_dim_keys if k ∉ newton_agg_keys)...)
    n_track    = length(track_keys)

    # a_vec: flat SS policy sequences for the tracked variables (aggregated summands plus
    # the distribution-driving endogenous policy). ss.policies is keyed by the het policy
    # vars; all track_keys ⊆ ss.policies.
    a_vec = vcat([repeat(vec(ss.policies[k]), T - 1) for k in track_keys]...)

    # Pre-compute row indices and flat exog paths (constants; computed once outside closures).
    all_keys_v   = collect(var_names(model))
    endog_keys_v = collect(vars_of_type(model, :endogenous))
    exog_keys_v  = collect(vars_of_type(model, :exogenous))

    endog_rows = Int[findfirst(==(k), all_keys_v) for k in endog_keys_v]
    # Use newton_agg_keys (not all het vars) so het_rows matches the row count of
    # agg_seqs_flat returned by ForwardIteration. When a het var (e.g. c) appears
    # in no Σ() Newton equation it is absent from newton_agg_keys, so ForwardIteration
    # skips it; het_rows must reflect the same subset.
    het_rows   = Int[findfirst(==(k), all_keys_v) for k in newton_agg_keys]
    exog_rows  = Int[findfirst(==(k), all_keys_v) for k in exog_keys_v]

    # Matrix layout: exog_seqs_flat[j, t] = value of exog variable j at period t.
    # A plain Matrix (a layout first chosen for Enzyme, which needed a concrete type).
    exog_seqs_flat = Matrix{Float64}(undef, length(exog_keys_v), T - 1)
    for (j, k) in enumerate(exog_keys_v)
        fill!(view(exog_seqs_flat, j, :), Float64(ss.vars[k]))
    end

    # endog_policy_idxs: positions of the endogenous-state driver policies within
    # track_keys (one per endogenous dim, model.heterogeneity order) — the policies
    # whose Young's lottery evolves the distribution in ForwardIteration. track_keys
    # guarantees every driver is present even when it is never aggregated bare.
    # Passed as the historical Int for a single dim (byte-identical path) and as a
    # Vector{Int} for N≥2 (2^N-corner pullback, multi-driver accumulation).
    endog_policy_idxs = Int[findfirst(==(k), track_keys) for k in endog_dim_keys]
    endog_policy_idx  = length(endog_policy_idxs) == 1 ? endog_policy_idxs[1] :
                        endog_policy_idxs

    return (; newton_eq_strings, newton_agg_keys, n_agg, endog_dim_keys, track_keys,
              n_track, a_vec, all_keys_v, endog_keys_v, exog_keys_v, endog_rows,
              het_rows, exog_rows, exog_seqs_flat, endog_policy_idx)
end


"""
    _household_jacobians(ss, xVec_endog, exog_paths_ss, model; kwargs...) -> (JBI, JFI)

`getIntdJacobians` in the latest world, so that a model's own functions (a
function file included after the calling task started) are visible to it.
(Until 2026-11-01 a model without user functions in its aggregate equations
was differentiated in the world Helix loaded in, because Enzyme keyed its
compiled derivatives on the calling task's world age.)
"""
_household_jacobians(ss, xVec_endog, exog_paths_ss, model; kwargs...) =
    Base.invokelatest(getIntdJacobians, ss, xVec_endog, exog_paths_ss, model; kwargs...)


"""
    getIntdJacobians(ss, xVec_endog, exog_paths_ss, model;
                     seed_eq_indices = nothing) -> (JBI, JFI)

Computes the two intermediate Jacobians needed for the indirect
(policy-mediated) part of the full sequence-space Jacobian.

### JBI — backward Jacobian  (nJ x n_endog, sparse)

d(flattened policy sequences)/dx_{T-1}. Perturbs each of the n_endog
variables at the last transition period. By time-translation invariance the
resulting column blocks characterise the full Toeplitz structure.

Two construction modes (`solution.jbi_mode`, override `HELIX_JBI_MODE`):
`:ad` (default) — ForwardDiff Duals through BackwardIteration, exact
selected-branch derivatives; `:fd_secant` — central finite differences at
shock scale via `_jbi_fd_secant`, for models whose SS sits on a
constraint-kink manifold where the on-kink AD derivative misrepresents the
shocked neighborhood the transition solver traverses.

### JFI — forward Jacobian  (n_seed x nJ, sparse)

dz_{T-1}/d(flattened policy sequences), the residuals at the last period with
respect to every policy at every period, by the chain rule through the
aggregated policies (`_jfi_forwarddiff`). `seed_eq_indices = nothing` (default)
gives every equation row (n_seed = n_endog, the non-reduced path); the reduced
path passes `tr.genuine_eq_indices` so only the n_g genuine rows are computed
(~n_endog/n_g fewer reverse sweeps).

nJ = n_track * Tv * (T-1) where Tv = n_total(model.heterogeneity) and n_track
is the number of tracked policies (below).

### Flat policy layout

`flatten_policies` stacks the tracked policies in the order of `track_keys`
(`_hh_forward_layout`: the aggregated policies, then any distribution-driving
policy that is not aggregated). The
layout is: all T-1 time slices for variable 1 (each flattened column-major),
then all T-1 slices for variable 2, etc.

### Sparsity

Each row is computed as a dense Vector of length nJ (flat policy sequences);
for large grids this can be O(10s of MB) but is not an n_m x n_m matrix.
Its zeros are dropped as JFI is assembled.
"""
function getIntdJacobians(ss::SteadyState, xVec_endog::Vector{Float64},
                          exog_paths_ss, model::SequenceModel;
                          seed_eq_indices::Union{Nothing,Vector{Int}} = nothing)
    # Pre-line for the household block's differentiation (JBI and JFI) —
    # het-only by construction (RANK branches away before this function).
    # Closed by `_fd_preline_done!` once JFI is done.
    #
    # Join-don't-race, enforced here for every caller: the first Jacobian waits
    # for an in-flight warm-up instead of compiling the same code beside it.
    # `get_jacobian` and the solve flow already join before this point, so there
    # it is a no-op; the prewarm's own call is exempt (`_join_prewarm!` skips the
    # current task).
    _join_prewarm!()
    _fd_preline!()
    @unpack T, n_endog = model.compspec
    Tv    = n_total(model.heterogeneity)
    n     = n_endog * (T - 1)
    n_res = n_endog * (T - 1)    # == n since n_eq == n_endog (asserted in caller)

    layout = _hh_forward_layout(ss, model)
    (; newton_eq_strings, newton_agg_keys, n_agg, track_keys, n_track, a_vec,
       endog_keys_v, endog_rows, het_rows, exog_rows, exog_seqs_flat,
       endog_policy_idx) = layout

    # Equation rows to seed on the JFI side: every row (non-reduced path) or
    # the caller-supplied genuine rows (reduced path).
    seed_rows = seed_eq_indices === nothing ? collect(1:n_endog) : seed_eq_indices
    n_seed    = length(seed_rows)

    # Flatten NamedTuple of policy sequences -> single vector.
    # Layout: [var1_t1_flat | var1_t2_flat | ... | var1_t(T-1)_flat | var2_t1_flat | ...]
    # Key order follows track_keys.
    function flatten_policies(policy_seqs::NamedTuple)
        return vcat([vcat([vec(mat) for mat in seq]...)
                     for seq in values(policy_seqs)]...)
    end

    # backFunc: xVec_endog -> flat aggregated-policy sequences (ForwardDiff JBI).
    # Filters BackwardIteration output to only the variables that appear in Σ(...)
    # in the Newton equations — the exact set ForwardIteration needs.
    function backFunc(xVec_e::AbstractVector)
        policy_seqs = BackwardIteration(xVec_e, exog_paths_ss, model, ss)
        agg_seqs    = NamedTuple{track_keys}(Tuple(policy_seqs[k] for k in track_keys))
        return flatten_policies(agg_seqs)
    end

    # Pre-compute Λ_exog_seqs: at Jacobian time all aggregate vars are at SS values,
    # so the exogenous Kronecker transition is time-invariant. Pass ss.vars directly
    # so the compiled exog_Λ_fn can look up whatever variables it needs (e.g. s, f).
    Λ_exog_ss   = model.compiled_functions.exog_Λ_fn(model.params, ss.vars)
    Λ_exog_seqs = [Λ_exog_ss for _ in 1:T-1]

    # JBI (non-reduced): perturb at T-1 (back). Full kernel coverage; no
    # lead-fed issue since variables aren't sequentialized in the non-reduced
    # system. No boundary correction needed.
    #
    # Width: only the columns `_jbi_active_columns` finds the household block
    # responding to are perturbed; the rest are exact zeros and are left out of
    # the pass (a Dual carries one partial per perturbed column through every
    # step of the backward pass). The result is embedded back into the full
    # n_endog columns, so everything downstream is unchanged.
    _t_jbi   = _sweep_now()
    jbi_mode = _jbi_mode(model)
    jbi_cols, jbi_width = _jbi_active_columns(ss, xVec_endog, exog_paths_ss, model,
                                              jbi_mode, _jbi_fd_h(model))
    _rec_sweep!(:jac_jbi_probe, _t_jbi)
    # Full-width perturbation of x_{T-1} (column i of `dx` is endogenous
    # variable i). The active-width slice scatters into it, so every entry of
    # x_{T-1} — perturbed or not — goes through the same `x + dx` as in the
    # unrestricted pass.
    function backFunc_full(dx::AbstractVector{TT}) where TT
        x_p = Vector{TT}(undef, n)
        x_p .= xVec_endog
        x_p[n - n_endog + 1 : n] .+= dx
        return backFunc(x_p)
    end
    function backFunc_slice(dx::AbstractVector{TT}) where TT
        dx_full = zeros(TT, n_endog)
        dx_full[jbi_cols] .= @view dx[1:length(jbi_cols)]
        return backFunc_full(dx_full)
    end
    n_cols = length(jbi_cols)
    if n_cols == 0
        JBI = spzeros(length(a_vec), n_endog)
    elseif jbi_mode === :fd_secant
        _t_jbi = _sweep_now()
        JBI = _jbi_fd_secant(backFunc_full, xVec_endog, n_endog,
                             _jbi_fd_h(model), model; cols = jbi_cols)
        _rec_sweep!(:jac_jbi_fd_secant, _t_jbi)
    else
        _t_jbi   = _sweep_now()
        # The probe's tag and width: the household block's Dual code compiled
        # there is reused. ForwardDiff needs length(x) ≥ chunk, so when the
        # screen over-counted (a primal-only read, e.g. an exogenous transition
        # that reads aggregates) the input is padded with directions
        # `backFunc_slice` ignores; their columns are zero and dropped.
        #
        # ForwardDiff evaluates the slice once per chunk, and `Chunk(n)` caps
        # the width at 12 — so a wide pass is several backward passes. The
        # warm start is restored before each: `value_fn` is impure, and a chunk
        # started from the cache the previous chunk's pass left behind would
        # measure its columns along a primal trajectory that differs at the
        # solver tolerance (J̄ ~1e-13 relative on the two-asset tutorial, and
        # dependent on how the columns happen to be chunked). Every column is
        # then measured from the same state, as `_jbi_fd_secant` does per column.
        n_in     = max(n_cols, jbi_width)
        cfg_bi   = ForwardDiff.JacobianConfig(nothing, zeros(n_in),
                                              ForwardDiff.Chunk(jbi_width), _jbi_tag())
        snap_bi  = model.compiled_functions.snapshot_egm_warmstart()
        restore_bi! = model.compiled_functions.restore_egm_warmstart!
        backFunc_chunk(dx) = (restore_bi!(snap_bi); backFunc_slice(dx))
        JBI_d    = ForwardDiff.jacobian(backFunc_chunk, zeros(n_in), cfg_bi, Val{false}())
        JBI_act  = sparse(n_in == n_cols ? JBI_d : JBI_d[:, 1:n_cols])
        Ib, Jb, Vb = findnz(JBI_act)
        JBI      = sparse(Ib, jbi_cols[Jb], Vb, size(JBI_act, 1), n_endog)
        _rec_sweep!(:jac_jbi_forwarddiff, _t_jbi)
    end

    # JFI by the chain rule through the aggregates (`_jfi_forwarddiff`):
    # ForwardDiff for ∂z_{T-1}/∂A, the hand-written reverse sweep of
    # ForwardIteration for (∂A/∂a)ᵀ.
    #
    # Only the rows `_jfi_live_rows` finds reading a household aggregate are
    # computed; every other row of JFI is an exact zero and stays empty. Each
    # row is a full reverse sweep through the distribution, so this is the
    # JFI twin of the JBI width restriction above.
    _t_jfi     = _sweep_now()
    nJ_len     = length(a_vec)
    live_seeds = findall(_jfi_live_rows(newton_eq_strings, seed_rows, newton_agg_keys))
    n_live     = length(live_seeds)
    _JAC_WIDTH_LAST[] = (jbi_cols = endog_keys_v[jbi_cols], n_endog = n_endog,
                         jfi_rows = seed_rows[live_seeds], n_seed = n_seed)
    _log_line("Jacobian width: the household block responds to $(length(jbi_cols)) " *
              "of $n_endog endogenous variables ($(join(endog_keys_v[jbi_cols], ", "))); " *
              "$n_live of $n_seed seeded equations read a household aggregate")
    JFI_rows   = Vector{Vector{Float64}}(undef, n_seed)
    if n_live > 0
        rows_q = _jfi_forwarddiff(layout, ss, xVec_endog, Λ_exog_seqs, model,
                                  seed_rows[live_seeds])
        for (q, i) in enumerate(live_seeds)
            JFI_rows[i] = rows_q[q]
        end
    end
    _fd_preline_done!()
    Is = Int[]; Js = Int[]; Vs = Float64[]
    for i in live_seeds, (j, v) in enumerate(JFI_rows[i])
        iszero(v) && continue            # the entries sparse(row) would drop
        push!(Is, i); push!(Js, j); push!(Vs, v)
    end
    JFI = sparse(Is, Js, Vs, n_seed, nJ_len)
    _rec_sweep!(:jac_jfi_forwarddiff, _t_jfi)

    return JBI, JFI
end


struct _JFITagF end

"""
    _jfi_forwarddiff(layout, ss, xVec_endog, Λ_exog_seqs, model, rows)
        -> Vector{Vector{Float64}}

JFI rows without reverse-mode AD. For each equation row `r` in `rows`, the
gradient of the residual at the last period, z_{T-1,r}, with respect to the flat
policy sequences, by the chain rule through the aggregated policies
`A_{j,t} = a_{j,t}ᵀ D_t` — the only way the residuals see the policies:

    ∂z_{T-1,r}/∂a = (∂z_{T-1,r}/∂A) · (∂A/∂a)

The first factor by ForwardDiff through `assemble_full_xMat` and `Residuals`,
over every aggregate at every period (`n_track·(T-1)` inputs; no assumption on
which periods a residual reads). The second, transposed, by the hand-written
reverse sweep of `ForwardIteration` (`_forward_iteration_pullback!`: the
expectation-vector recursion of Auclert et al. 2021 and the derivative of the
lottery), from one forward record shared by all rows, which run threaded.
`layout` is `_hh_forward_layout(ss, model)`. Row `q` of the result is the dense
gradient for `rows[q]`, in the flat policy layout of `layout.a_vec`.
"""
function _jfi_forwarddiff(layout, ss::SteadyState, xVec_endog::Vector{Float64},
                          Λ_exog_seqs, model::SequenceModel, rows::Vector{Int})
    @unpack T, n_endog = model.compspec
    T1 = T - 1
    Tv = n_total(model.heterogeneity)
    L  = layout
    pa = reshape(L.a_vec, Tv, T1, L.n_track)        # read only, by the record too
    agg, record = _forward_iteration_record(pa, L.endog_policy_idx, model, ss, Λ_exog_seqs)

    # z_{T-1, rows} as a function of the aggregates (n_track × T1, flattened).
    zrows = (n_endog * (T1 - 1)) .+ rows
    function z_last(A_flat::AbstractVector{TT}) where TT
        A = reshape(A_flat, L.n_track, T1)
        X = assemble_full_xMat(convert(Vector{TT}, xVec_endog), A, L.exog_seqs_flat,
                               L.endog_rows, L.het_rows, L.exog_rows, model, ss, ss)
        return Residuals(X, model)[zrows]
    end
    A0   = vec(agg)
    cfg  = ForwardDiff.JacobianConfig(nothing, A0, ForwardDiff.Chunk(A0),
                                      ForwardDiff.Tag(_JFITagF(), Float64))
    dZdA = ForwardDiff.jacobian(z_last, A0, cfg, Val{false}())   # length(rows) × n_track·T1

    out = Vector{Vector{Float64}}(undef, length(rows))
    Threads.@threads for q in eachindex(rows)
        _cancel_check!()   # Stop solve: one row = one unit of work
        dpa = zeros(Float64, Tv, T1, L.n_track)
        _forward_iteration_pullback!(dpa, reshape(dZdA[q, :], L.n_track, T1), record)
        out[q] = vec(dpa)
    end
    return out
end


struct _LambdaJacTag end

"""
    getLambdaJacobian(ss, xVec_endog, model; seed_eq_indices = nothing)
        -> Union{Nothing, SparseMatrixCSC}

The exogenous-transition channel of the SS sequence-space Jacobian: how the
residuals respond, through the DISTRIBUTION, to endogenous variables that an
exogenous transition matrix reads (labor search: `Ω` moves by
`[1-f f; s 1-s]`, with f and s endogenous). `nothing` when no transition
matrix reads an endogenous variable — every static-transition model — so their
Jacobians are untouched.

A change in such a variable v at period t changes Λ_exog,t, hence D_{t+1}
(`ForwardIteration`: D_{t+1} = Λ_exog,t · Λ_endog,t · D_t), and every later
distribution. `JFI·JBI` cannot see this: it moves the policies with Λ_exog held
at the SS (and JDI freezes the aggregates). The other half of the channel —
households' expectations, E[V'] = V'·Π_t' in the backward pass — is carried by
JBI itself, since the backward pass evaluates Π at the live (Dual) values.

Computed exactly by forward-mode AD through the same `ForwardIteration` →
`assemble_full_xMat` → `Residuals` pipeline as JFI, with SS policies and a Dual
Λ_exog carrying one direction per variable at period 1. At the SS the response
depends only on s − t (the forward iteration never sees the terminal
condition), so the period-1 column tiles every period exactly; a second set of
directions at period 2 checks that shift invariance, loudly.

Rows follow the caller's layout — every equation (`seed_eq_indices = nothing`)
or the genuine rows of the reduced system, `(s-1)·n_seed + k` — and columns
are full-x `(t-1)·n_endog + j`, like `_assemble_indirect`'s output.
"""
function getLambdaJacobian(ss::SteadyState, xVec_endog::Vector{Float64},
                           model::SequenceModel;
                           seed_eq_indices::Union{Nothing,Vector{Int}} = nothing)
    is_rank(model) && return nothing
    @unpack T, n_endog = model.compspec
    T1 = T - 1
    endog_keys_v = collect(vars_of_type(model, :endogenous))
    exog_keys_v  = collect(vars_of_type(model, :exogenous))
    all_vars_tup = Tuple(Symbol[endog_keys_v; exog_keys_v])
    exog_vals    = Tuple(Float64(ss.vars[k]) for k in exog_keys_v)
    x_ss         = Float64[ss.vars[k] for k in endog_keys_v]
    Λfn          = model.compiled_functions.exog_Λ_fn

    # Λ at the SS, endogenous variable j carrying `wt(j)` on direction `slot[j]`
    # (0 = no direction).
    function Λ_at(::Type{DT}, slot, wt = _ -> 1.0) where DT
        N = ForwardDiff.npartials(DT)
        endog_vals = ntuple(j -> slot[j] == 0 ? DT(x_ss[j]) :
                                 DT(x_ss[j], ForwardDiff.Partials(ntuple(q -> q == slot[j] ? wt(j) : 0.0, N))),
                            length(endog_keys_v))
        return Λfn(model.params, NamedTuple{all_vars_tup}((endog_vals..., exog_vals...)))
    end
    reads(Λ, q = 1) = eltype(Λ) <: ForwardDiff.Dual &&
                      any(x -> !iszero(ForwardDiff.partials(x, q)), nonzeros(Λ))

    # ── Which endogenous variables does the exogenous transition read? ─────────
    # One probe moving every variable at once (distinct weights, so entries cannot
    # cancel by accident) settles the static case — every model but labor search —
    # cheaply; only a dynamic transition pays one probe per variable.
    D1 = ForwardDiff.Dual{_LambdaJacTag, Float64, 1}
    reads(Λ_at(D1, ones(Int, n_endog), j -> 1.0 + j / (n_endog + π))) || return nothing
    lam_vars = [j for j in 1:n_endog if reads(Λ_at(D1, [Int(k == j) for k in 1:n_endog]))]
    isempty(lam_vars) && return nothing
    n_v = length(lam_vars)
    _log_line("Jacobian: the exogenous transition reads " *
              join(string.(endog_keys_v[lam_vars]), ", ") *
              " — adding their distribution channel (getLambdaJacobian)")

    # ── One forward pass: direction v at period 1 (slot v), at period 2 (n_v+v) ─
    DT   = ForwardDiff.Dual{_LambdaJacTag, Float64, 2n_v}
    s1   = zeros(Int, n_endog); s1[lam_vars] .= 1:n_v
    s2   = zeros(Int, n_endog); s2[lam_vars] .= n_v .+ (1:n_v)
    Λ_ss = SparseMatrixCSC{DT, Int}(Λfn(model.params,
                                        NamedTuple{all_vars_tup}((x_ss..., exog_vals...))))
    Λ_seqs = [t == 1 ? Λ_at(DT, s1) : t == 2 ? Λ_at(DT, s2) : Λ_ss for t in 1:T1]
    Λ_seqs = Vector{SparseMatrixCSC{DT, Int}}(Λ_seqs)

    L      = _hh_forward_layout(ss, model)     # only now: a_vec is Tv·T1·n_track floats
    Tv     = n_total(model.heterogeneity)
    policy = reshape(L.a_vec, Tv, T1, L.n_track)                  # SS policies, Float64
    agg    = ForwardIteration(policy, L.endog_policy_idx, model, ss, Λ_seqs)
    xMat   = assemble_full_xMat(DT.(xVec_endog), agg, L.exog_seqs_flat,
                                L.endog_rows, L.het_rows, L.exog_rows, model, ss, ss)
    F      = Residuals(xMat, model)

    seed_rows = seed_eq_indices === nothing ? collect(1:n_endog) : seed_eq_indices
    n_seed    = length(seed_rows)
    # col[q][(p-1)·n_seed + k] = ∂F_{p, seed_rows[k]} / ∂(direction q)
    col(q) = [ForwardDiff.partials(F[(p - 1) * n_endog + seed_rows[k]], q)
              for p in 1:T1 for k in 1:n_seed]

    Is = Int[]; Js = Int[]; Vs = Float64[]
    for (v, j) in enumerate(lam_vars)
        c1 = col(v); c2 = col(n_v + v)
        # Shift invariance: the period-2 column is the period-1 column one
        # period later (to the SS distribution's fixed-point accuracy).
        scale = max(1.0, maximum(abs, c1))
        gap   = max(maximum(abs, view(c2, 1:n_seed)),
                    maximum(abs, view(c2, n_seed+1:n_seed*T1) .- view(c1, 1:n_seed*(T1-1))))
        gap <= 1e-8 * scale || error(
            "getLambdaJacobian: the response to $(endog_keys_v[j]) is not shift-invariant " *
            "(gap $(gap) vs scale $(scale)) — a residual reads household aggregates at a " *
            "lead, which this term does not support. Please report this model.")
        for idx in eachindex(c1)
            val = c1[idx]
            iszero(val) && continue
            p = (idx - 1) ÷ n_seed + 1; k = (idx - 1) % n_seed + 1
            for t in 1:(T1 - p + 1)                        # response at s = t + p - 1
                push!(Is, (t + p - 2) * n_seed + k)
                push!(Js, (t - 1) * n_endog + j)
                push!(Vs, val)
            end
        end
    end
    return sparse(Is, Js, Vs, n_seed * T1, n_endog * T1)
end


"""
    getJacobianFull(JBI, JFI, JDI, model) -> SparseMatrixCSC

Assemble the (non-reduced) SS sequence-space Jacobian as a flat
n_endog*T1 × n_endog*T1 sparse matrix (T1 = T-1). Sum of:

  1. Direct (JDI): strict band-Toeplitz, tiled via `_tile_block_toeplitz`.

  2. Indirect (JFI·JBI): chain-rule contribution through the policy channel,
     assembled by the back-anchored cumsum in `_assemble_indirect` — exact at
     finite T (both kernels measured at T-1).
"""
function getJacobianFull(JBI, JFI, JDI, model::SequenceModel)
    J̅_direct = _tile_block_toeplitz(JDI, model.compspec.n_endog,
                                     model.compspec.T - 1)
    return J̅_direct + _assemble_indirect(JBI, JFI, model)
end


"""
    _assemble_indirect(JBI, JFI, model) -> SparseMatrixCSC
    _assemble_indirect(JBI, JFI, T1, Tv; max_buffer = 2^25) -> SparseMatrixCSC

The indirect (household policy-channel) contribution J̅_indirect to the SS
sequence-space Jacobian: the cumsum of JFI·JBI along diagonals, both kernels
back-anchored at T-1. Exact at finite T — the terminal AD experiments
naturally truncate anticipation at V_T = SS.

Per-period block shapes are inferred from the kernels: JFI carries one row
per seeded equation (all n_endog on the non-reduced path; the n_g genuine
rows on the reduced path), JBI one column per perturbed x-direction (always
the full n_endog — the reduced path measures its kernel in full x-space and
contracts with the expansion Jacobian E afterwards; see the file header).

With the flat policy layout (tracked policy k, period i, grid point g), write
JFI_i for JFI's columns at period i and JBI_i for JBI's rows at period i. Then

    inc(s, t)    = JFI_{T1-s+1} · JBI_{T1-t+1}
    J̅_ind[s, t] = inc(s, t) + J̅_ind[s-1, t-1]      (inc alone when s = 1 or t = 1)

Every inc at once is one matrix product, the periods of JFI stacked down the
rows and those of JBI across the columns, so it is computed as dense products
(BLAS), accumulated over k and over chunks of the grid so that neither dense
operand holds more than `max_buffer` entries. Only the rows of JFI and the
columns of JBI that hold a nonzero take part; the rest of J̅_ind is exact zeros,
left out of the result, as are entries that come out exactly zero. The cumsum
adds the same two numbers in the same order as the block loop it replaced
(2026-11-09), so the two differ only in the summation order
inside each inc, at rounding level.
"""
_assemble_indirect(JBI::SparseMatrixCSC, JFI::SparseMatrixCSC, model::SequenceModel) =
    _assemble_indirect(JBI, JFI, model.compspec.T - 1, n_total(model.heterogeneity))

function _assemble_indirect(JBI::SparseMatrixCSC, JFI::SparseMatrixCSC, T1::Int, Tv::Int;
                            max_buffer::Int = 1 << 25)
    nJ      = size(JBI, 1)            # = n_track * T1 * Tv
    n_track = nJ ÷ (Tv * T1)
    (n_track * T1 * Tv == nJ && size(JFI, 2) == nJ) ||
        throw(DimensionMismatch("_assemble_indirect: JBI has $nJ rows and JFI " *
            "$(size(JFI, 2)) columns; both must be n_track·T1·Tv with T1 = $T1, Tv = $Tv"))
    n_seed, n_x = size(JFI, 1), size(JBI, 2)

    # The rows of JFI and the columns of JBI that hold a nonzero.
    live = sort!(unique(rowvals(JFI)))
    act  = Int[j for j in 1:n_x if !isempty(nzrange(JBI, j))]
    nl, na = length(live), length(act)
    (nl == 0 || na == 0) && return spzeros(n_seed * T1, n_x * T1)
    r_of = zeros(Int, n_seed)
    r_of[live] .= 1:nl

    # P[(i-1)·nl + r, (i'-1)·na + j] = Σ_{k,g} JFI[live[r], (k,i,g)] · JBI[(k,i',g), act[j]],
    # that is, block (i, i') of P is inc(T1-i+1, T1-i'+1).
    P  = zeros(nl * T1, na * T1)
    Gc = clamp(max_buffer ÷ (max(nl, na) * T1), 1, Tv)
    F  = Matrix{Float64}(undef, nl * T1, Gc)
    B  = Matrix{Float64}(undef, Gc, na * T1)
    rvF, nzF = rowvals(JFI), nonzeros(JFI)
    rvB, nzB = rowvals(JBI), nonzeros(JBI)
    for k in 1:n_track, g0 in 1:Gc:Tv
        g1   = min(g0 + Gc - 1, Tv)
        G    = g1 - g0 + 1
        Fv   = view(F, :, 1:G)
        Bv   = view(B, 1:G, :)
        fill!(Fv, 0.0)
        fill!(Bv, 0.0)
        base = (k - 1) * T1 * Tv
        any_f = false
        for i in 1:T1, g in g0:g1
            for p in nzrange(JFI, base + (i - 1) * Tv + g)
                Fv[(i - 1) * nl + r_of[rvF[p]], g - g0 + 1] = nzF[p]
                any_f = true
            end
        end
        any_b = false
        for (jl, j) in enumerate(act)
            rng  = nzrange(JBI, j)
            rows = view(rvB, rng)
            for i in 1:T1
                off = base + (i - 1) * Tv
                lo  = first(rng) - 1 + searchsortedfirst(rows, off + g0)
                hi  = first(rng) - 1 + searchsortedlast(rows, off + g1)
                for p in lo:hi
                    Bv[rvB[p] - off - g0 + 1, (i - 1) * na + jl] = nzB[p]
                    any_b = true
                end
            end
        end
        (any_f && any_b) && mul!(P, Fv, Bv, 1.0, 1.0)
    end

    # The diagonal cumsum, in place: J̅_ind[s, t] = inc(s, t) + J̅_ind[s-1, t-1] is
    # block (i, i') += block (i+1, i'+1), from the last period block upward.
    for i in T1-1:-1:1, ip in 1:T1-1, jl in 1:na
        cd, cs = (ip - 1) * na + jl, ip * na + jl
        rd, rs = (i - 1) * nl, i * nl
        @inbounds for r in 1:nl
            P[rd + r, cd] += P[rs + r, cs]
        end
    end

    # J̅_ind: row (s-1)·n_seed + live[r], column (t-1)·n_x + act[j], from block
    # (T1-s+1, T1-t+1) of P. Columns in order, rows ascending within each.
    j_of = zeros(Int, n_x)
    j_of[act] .= 1:na
    colptr = Vector{Int}(undef, n_x * T1 + 1)
    colptr[1] = 1
    rowval = Int[]
    nzval  = Float64[]
    sizehint!(rowval, length(P))
    sizehint!(nzval, length(P))
    for t in 1:T1, j in 1:n_x
        jl = j_of[j]
        if jl > 0
            cP = (T1 - t) * na + jl
            for s in 1:T1, r in 1:nl
                v = P[(T1 - s) * nl + r, cP]
                iszero(v) && continue
                push!(rowval, (s - 1) * n_seed + live[r])
                push!(nzval, v)
            end
        end
        colptr[(t - 1) * n_x + j + 1] = length(rowval) + 1
    end
    return SparseMatrixCSC(n_seed * T1, n_x * T1, colptr, rowval, nzval)
end


"""
    getConsolidatedJacobian(J̅, model::SequenceModel) -> SparseMatrixCSC

Stacks the (T-1) x (T-1) array of n_endog x n_endog blocks into a single
sparse n_endog*(T-1) x n_endog*(T-1) matrix.

Block J̄[s, t] maps to rows (s-1)*n_endog+1 : s*n_endog and
columns (t-1)*n_endog+1 : t*n_endog of the output.
"""
function getConsolidatedJacobian(J̅, model::SequenceModel)
    # Stack each column of blocks vertically, then stack those columns horizontally.
    # vcat and hcat on SparseMatrixCSC are natively defined and return a SparseMatrixCSC.
    return reduce(hcat, reduce(vcat, J̅[:, t]) for t in 1:model.compspec.T-1)
end


# ─────────────────────────────────────────────────────────────────────────────
# Reduced Jacobian: operates on the n_genuine*(T-1) system directly.
# Avoids computing and extracting from the full n_endog*(T-1) Jacobian.
# ─────────────────────────────────────────────────────────────────────────────

"""
    getSteadyStateJacobianReduced(ss, model, tr) -> SparseMatrixCSC

Compute the sequence-space Jacobian for the reduced system that searches only
over `tr.genuine_var_keys` (n_g variables), returning only `tr.genuine_eq_indices`
residuals. The result is an `n_g*(T-1) × n_g*(T-1)` sparse matrix.

Structure (see the file header): J_red = P·(J_dir + J̅_ind)·E. The direct term
is exact ForwardDiff through the composed household-frozen reduced residual
(expansion included). The indirect term measures the household kernel in FULL
x-space at the T-1 back anchor and contracts with the exact expansion Jacobian
E = ∂x_full/∂x_genuine — sequential-step time coupling of ANY depth (incl.
recursion tails) enters through E, never through a band-limited anchor. JFI is
computed only for the n_g genuine equation rows — giving ~n_e/n_g speedup.
"""
function getSteadyStateJacobianReduced(ss::SteadyState,
                                        model::SequenceModel,
                                        tr::TransitionReduction)
    @unpack T, n_endog = model.compspec
    n_g    = length(tr.genuine_var_keys)
    n_g_eq = length(tr.genuine_eq_indices)
    @assert n_g == n_g_eq "TransitionReduction: n_genuine_vars ($n_g) ≠ n_genuine_eqs ($n_g_eq)"

    exog_keys  = vars_of_type(model, :exogenous)
    het_keys   = vars_of_type(model, :heterogeneous)

    xVec_genuine  = repeat(Float64[ss.vars[k] for k in tr.genuine_var_keys], T - 1)
    exog_paths_ss = NamedTuple{exog_keys}(
        Tuple(fill(Float64(ss.vars[k]), T - 1) for k in exog_keys))
    agg_seqs_ss   = NamedTuple{het_keys}(
        Tuple(fill(Float64(ss.vars[k]), T - 1) for k in het_keys))

    # expand_xVec: x_genuine (n_g*(T-1)) → x_full (n_endog*(T-1))
    # ForwardDiff Duals propagate through expand_x_full automatically.
    function expand_xVec(x_g::AbstractVector{TF}) where TF
        return expand_x_full(x_g, exog_paths_ss, model, tr, ss, ss)
    end

    # Representative-agent fast path: JBI/JFI both zero ⇒ the exact-FD direct
    # Jacobian is the whole answer.
    if is_rank(model)
        return _getDirectJacobianReducedExact(ss, xVec_genuine, agg_seqs_ss,
                                              exog_paths_ss, model, tr, expand_xVec)
    end

    # Direct channel: exact FD over all reduced columns (aggregates frozen at SS) —
    # captures the full Toeplitz band structure incl. long recursion tails, with
    # correct finite-horizon boundary truncation. Replaces the old single-anchor tile.
    _t_part = _sweep_now()
    J_direct_exact = _getDirectJacobianReducedExact(ss, xVec_genuine, agg_seqs_ss,
                                                    exog_paths_ss, model, tr, expand_xVec)
    _rec_sweep!(:jac_red_direct_exact, _t_part)

    # Indirect (household) channel by the chain rule J_ind_red = P·J̅_ind_full·E:
    # kernels measured in FULL x-space at the T-1 back anchor (JBI perturbs x_full
    # directions — backward-only support is a theorem there; see the file header),
    # JFI seeded on the n_g genuine rows (= P), then contracted with the exact
    # expansion Jacobian E = ∂x_full/∂x_genuine. E carries all expansion-induced
    # time coupling — including unbounded recursion tails (K ⟵ I) that the
    # old interior-anchor scheme truncated to ±k.
    _t_part = _sweep_now()
    xVec_endog_ss   = Vector{Float64}(expand_xVec(xVec_genuine))
    JBI_full, JFI_g = _household_jacobians(ss, xVec_endog_ss, exog_paths_ss, model;
                                           seed_eq_indices = tr.genuine_eq_indices)
    _rec_sweep!(:jac_red_household, _t_part)
    return _jacgen_preline() do
        _t_q = _sweep_now()
        E = sparse(ForwardDiff.jacobian(expand_xVec, xVec_genuine))
        _rec_sweep!(:jac_red_expansion_E, _t_q)
        # Exogenous-transition (distribution) channel, same P·(·)·E contraction.
        _t_q = _sweep_now()
        JΛ_g  = getLambdaJacobian(ss, xVec_endog_ss, model;
                                  seed_eq_indices = tr.genuine_eq_indices)
        _rec_sweep!(:jac_red_lambda, _t_q)
        _t_q = _sweep_now()
        J_ind = _assemble_indirect(JBI_full, JFI_g, model)
        JΛ_g === nothing || (J_ind += JΛ_g)
        _rec_sweep!(:jac_red_assemble_indirect, _t_q)
        _t_q = _sweep_now()
        J_red = J_direct_exact + J_ind * E
        _rec_sweep!(:jac_red_contract_E, _t_q)
        J_red
    end
end


# Exact reduced DIRECT Jacobian: ∂(genuine residuals)/∂(genuine path) with household
# aggregates FROZEN at SS (agg_seqs_ss). This direct map is purely algebraic — the
# genuine path flows through the sequential-step substitutions (expand_xVec) into the
# residuals, with NO household block to solve — so differentiating it EXACTLY over all
# n_g*(T-1) columns is cheap. Doing so captures the full Toeplitz band structure,
# INCLUDING the arbitrarily long lag/lead bands a sequentialized recursive state induces
# (e.g. a K ⟵ K-LoM lag tail ~(1-δ)/period, Q ⟵ Q(+1) lead chain), with correct
# finite-horizon boundary truncation. This supersedes the old single-back-anchor
# `_tile_block_toeplitz` capture, which assumed finite bandwidth (≤ max_lag/max_lead)
# and silently truncated such tails — the source of a reduced-Jacobian error.
function _getDirectJacobianReducedExact(ss, xVec_genuine, agg_seqs_ss, exog_paths_ss,
                                         model, tr, expand_xVec)
    @unpack T, n_endog = model.compspec
    n_g_eq = length(tr.genuine_eq_indices)
    T1     = T - 1

    function fullFunc_reduced(x_g::AbstractVector)
        x_full      = expand_xVec(x_g)
        padded_xMat = assemble_full_xMat(x_full, agg_seqs_ss, exog_paths_ss,
                                          model, ss, ss)
        F_full = Residuals(padded_xMat, model)
        F_r    = similar(F_full, n_g_eq * T1)
        for t in 1:T1, (k, eq_i) in enumerate(tr.genuine_eq_indices)
            F_r[(t - 1) * n_g_eq + k] = F_full[(t - 1) * n_endog + eq_i]
        end
        return F_r
    end

    # Exact full Jacobian (default ForwardDiff chunking over the n_g*T1 inputs).
    return sparse(ForwardDiff.jacobian(fullFunc_reduced, xVec_genuine))
end
