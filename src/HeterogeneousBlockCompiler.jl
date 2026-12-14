# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ─────────────────────────────────────────────────────────────────────────────
# HeterogeneousBlockCompiler.jl — N-asset EGM compilation via MTK
#
# Compiles a household-block specification (`ParsedHetBlock`) into per-branch
# EGM closures using the same MTK structural-analysis pipeline that drives the
# aggregate block (`_mtk_structural_analysis` in SSAnalyzer.jl).
#
# Public entry point:
#   compile_het_block(block, heterogeneity, params, param_names) → (value_fn, reset_warmstart!)
#
# Status: production. The MTK compiler in this file is the only EGM compiler
# in Helix. Two paths coexist:
#   - DEFAULT (production): N=1 fast-path — `_compile_branch_n1`,
#     `_compile_stage*_n1`, fast-path closure in `compile_het_block`. Single
#     slack branch + Stage 2 clamp. Stages 1–3 only; no Stage 4.
#   - OPT-IN: 2^M binding-pattern enumeration + Stage 4 KKT selection —
#     reach via `force_branching=true` kwarg on `compile_het_block` or the
#     `_force_branching[]` Ref. Required for N>1 (ENGINE interpolation);
#     also serves as a verification harness for the fast-path on N=1.
#
# Stage glossary (used throughout this file):
#   Stage 1 — invert FOCs on the EGM grid; produce per-branch endogenous
#             coordinates and Stage-1 unknowns (policies, eq-lagrangians,
#             binding μ's, _egm_a_prev for free ESVs).
#   Stage 2 — interpolate Stage-1 outputs from the curvilinear endogenous
#             grid back to the rectilinear exogenous query grid. Kernel
#             dimensionality = number of free ESVs in the branch (d_free):
#             d_free=0 no-op, d_free=1 stacked 1D (existing _egm_interpolate!),
#             d_free≥2 ENGINE.
#   Stage 3 — solve [non-endog FOCs ∪ envelope ∪ eq_constraints] on the
#             exogenous grid using Stage-2 outputs as θ-knowns; produces
#             authoritative policies + current-period envelope `Va`.
#   Stage 4 — (BRANCHING PATH ONLY) per-cell KKT-feasibility selection
#             across the 2^M branch results. Picks the most-interior
#             feasible branch per cell; falls back to min-violation when
#             no branch is feasible. Implemented in `_select_branch_outputs`.
#
# History: the pre-MTK custom compiler was removed in 2026-05.
#
# ─────────────────────────────────────────────────────────────────────────────
# Design notes
# ─────────────────────────────────────────────────────────────────────────────
#
# Design conclusions (2026-05-01):
#
# A. Reuse `_normalize_egm_ast` and `_normalize_envelope_ast` from
#    ModelCompilation.jl verbatim. They already produce the symbols the naming
#    convention table describes (`_egm_a_prev`, `_egm_a_next`, `_egm_EVa`,
#    `_egm_Va_new`). No new normalizer needed; the table above is the
#    user-facing description.
#
# B. MTK pipeline:
#       1. Pre-rewrite each het-block equation string by parsing → applying
#          `_normalize_egm_ast` (Stage 1) or `_normalize_envelope_ast` (Stage 3)
#          → re-stringifying. Result: equations contain ONLY bare symbols
#          (`_egm_a_prev`, etc.) — no `(±k)` notation.
#       2. Call `_mtk_structural_analysis(rewritten_eqs, unknowns,
#                                          Symbol[], Symbol[], Symbol[],
#                                          known_syms, true)`.
#          → returns `(genuine_vars, seq_steps, genuine_eq_indices)`.
#       3. For each `seq_step`, recursively resolve its RHS by substituting
#          earlier seq_steps (topological order). Result: each seq var has
#          an RHS expressed in θ + genuine vars only.
#       4. AST-substitute the resolved seq RHSs into each genuine equation.
#          Now the genuine equations have `genuine_vars` as their only unknowns.
#       5. Run `_detect_strategy` on the substituted genuine equations and
#          `genuine_vars`. → returns `(strategy, block_order, scalar_fns,
#                                       analytic_fn, block_fns)`.
#       6. Walk the strategy's block_order; if any block has size > 3, throw
#          a hard compile-time error naming the SCC.
#       7. Package into `EGMStageReduction`.
#
# C. Fast-path rule:
#    N == 1 alone triggers the fast path. The number of declared
#    comp-constraints is irrelevant. With a single ESV, the cell-wise
#    branch decision degenerates to a clamp regardless of how many
#    comp-constraints exist on that ESV (a binding lower bound dominates
#    any other constraint on the same scalar policy by FOC structure).
#
#    The full 2^M branch-and-select machinery (M = number of
#    comp-constraints) is also built; for N == 1 it is bypassed by default.
#    A `force_branching::Bool` test hook on `compile_het_block` verifies the
#    branching path against the fast path on N=1 — results must match
#    modulo numerical noise.
#
# C'. N=1 fast-path shape:
#
#     Stage 1 — invert ESV on the EGM grid:
#       equations = all FOCs ∪ eq_constraints
#       unknowns  = [non_endog_policies, eq_lagrangians, :_egm_a_prev]
#       knowns    = params, agg_vars, exog_grids,
#                   _egm_a_next = a_grid (the EGM trick),
#                   _egm_EVa = E_Va,
#                   comp_lagrangians = 0
#       For OneAsset: 4 eqs (c-FOC, a-FOC, n-FOC, budget) over
#       4 unknowns (c, n, λ, _egm_a_prev).
#
#     Stage 2 — pure inversion + clamp:
#       a) `_egm_interpolate!` per column: maps Stage 1 outputs from the
#          EGM grid back to the original `a_grid` axis using
#          x_stage1[:_egm_a_prev] as the interpolation x-axis.
#       b) Clamp the savings policy to the comp-constraint bound.
#       Stage 2 has no FOC enforcement — interpolated policies and
#       lagrangians are *warm-starts* for Stage 3, not authoritative
#       values. No surgical recovery (the legacy `residual_policy_fns`
#       mechanism is gone); Stage 3 reconciles c with the clamped
#       a_prime through the full FOC+budget system.
#
#     Stage 3 — recover policies + current-period envelope:
#       equations = [non-endog FOCs ∪ envelope_cond ∪ eq_constraints]
#                   The ESV FOC (e.g. a-FOC) is **dropped**; the envelope
#                   condition takes its place. This keeps the system
#                   square (same eq count as Stage 1) while replacing
#                   the unknown that was `_egm_a_prev` with `Va_new`.
#       unknowns  = [non_endog_policies, eq_lagrangians, :_egm_Va_new]
#       knowns    = params, agg_vars, exog_grids,
#                   a_prev = a_grid (state),
#                   a_next = a_prime (Stage 2 output, clamped),
#                   _egm_EVa, comp_lagrangians = 0
#       For OneAsset: 4 eqs (c-FOC, n-FOC, envelope, budget) over
#       4 unknowns (c, n, λ, _egm_Va_new). Note: a-FOC is NOT in the
#       equation set; envelope `Va = λ·(1+r)` replaces it.
#
#       MTK tears the system; for KS / OneAsset the genuine block lands
#       in :triangular (mostly analytic). The strategy log shows the
#       chosen layout per stage.
#
#       Why drop the ESV FOC and add the envelope (not just append the
#       envelope on top of all FOCs)?
#         - Adding the envelope leaves the system over-determined
#           (5 eqs / 4 unknowns for OneAsset).
#         - The ESV FOC is a backward-iteration condition for the
#           lagged envelope (it relates λ to Va(+1) via β). Once we're
#           computing the *current-period* envelope `Va`, the
#           appropriate equation is `Va = λ·(1+r)` — the ESV FOC's
#           role is replaced.
#
# D. Branching mechanics (NO YAML schema change required, 2026-05-04):
#
#    The YAML already supplies everything. Each `comp_constraints` entry
#    declares both an inequality expression (e.g. `a >= 0`) and the
#    multiplier symbol attached to it (`multiplier: "μx"`). The pair
#    (expression, multiplier) IS the constraint. There is no need to
#    declare which ESV a multiplier "belongs to" — the user already wrote
#    it in the expression.
#
#    Per comp-constraint k with declared (expr_k, μ_k):
#      Branch bit = 0 (slack):  μ_k = 0 known; expr_k UNUSED as an equation
#                               (the variable inside expr_k floats freely
#                               and the system stays square because we
#                               removed the equation along with the unknown).
#      Branch bit = 1 (binds):  expr_k = 0 used as equality; μ_k floats as
#                               an unknown ≥ 0. The variable referenced by
#                               expr_k is consequently pinned at the bound.
#
#    Square-system invariant: for every comp-constraint, exactly ONE of
#    {expr_k as equality, μ_k as unknown} enters the stage's system. This
#    is enforced at compile-time when assembling per-branch (knowns,
#    unknowns) — no possibility of double-counting either side.
#
#    Compile-time well-posedness check: in any binding branch, expr_k must
#    contain only knowns + the bound variable (and resolve to a closed
#    form for that variable). If expr_k after substitution is not solvable
#    for a single variable, the model is ill-posed for that branch — throw
#    a hard compile-time error naming the constraint and the branch.
#
#    Out of scope: comp-constraints whose expressions do NOT involve an
#    ESV. The current grammar admits them but they have no clean branching
#    semantics in this framework. `_resolve_block_basics` rejects them at
#    compile time with a message asking the user to reformulate.
#
# ─────────────────────────────────────────────────────────────────────────────
#
# ─────────────────────────────────────────────────────────────────────────────
# Naming convention (canonical reference for the MTK-path EGM compiler)
# ─────────────────────────────────────────────────────────────────────────────
#
# YAML form     │ Role                                    │ MTK symbol  │ Helix codegen
# ──────────────┼─────────────────────────────────────────┼─────────────┼────────────────
#   a           │ period-`t` policy                       │ a_t         │ x[idx_a]
#   a(-1)       │ period-`t` state (lag)                  │ a_prev      │ θ.a_prev
#   a(+1)       │ period-`t+1` (NOT USED in het block)    │ —           │ HARD ERROR
#   Va          │ period-`t` envelope (Stage 3 unknown)   │ Va_t        │ x[idx_Va]
#   Va(+1)      │ period-`t+1` envelope (Stage 1 known)   │ Va_next     │ θ.EVa
#   c, λ, μ, …  │ bare period-`t` policies / Lagrangians  │ c_t, …      │ x[idx_*] / θ.*
#
# `_prev` / `_next` suffix matches the existing `θ.a_prev` / `θ.a_next`
# convention in EGMSolver.jl. Bare period-`t` symbols (non-state policies and
# Lagrangians) carry no decoration. `a(+1)` in the household block is rejected
# at parse time — semantics are ambiguous (carrying next-period policies into
# this period?) and no current model needs it.
#
# ─────────────────────────────────────────────────────────────────────────────


# Debug: last compiled EGMBranch (for REPL inspection).
const _debug_compiled_het = Ref{Any}(nothing)

# TEMP DIAGNOSTIC (jac-check) — offline Jacobian-correctness test hooks.
# `test/test_twoasset_jacobian_check.jl` arms these by assigning an empty
# `Any[]`; left `nothing` they cost one branch per call. REMOVE once the
# branch-[0,1] Stage-1 Newton convergence issue is resolved.
#  • `_debug_stage_eqs`    — `_mtk_compile_stage` pushes the post-substitution
#    genuine equation strings + unknowns + (endog_states, env_vars) per stage.
#  • `_debug_stage_solves` — `_solve_stage_reduction!` pushes (strategy,
#    genuine_vars, block_order, cold genuine x-vector, θ) for the first ~64
#    runtime solves, so the test can evaluate the *compiled* resid_fn/jac_fn
#    on a real warm-start and FD-cross-check the symbolic Jacobian.
#  • `_debug_branch_select` — `_select_branch_outputs` pushes (per-branch result
#    NamedTuples, the per-cell `chosen` branch index, the `feas` mask, the
#    composed output, + the comp-constraint metadata) for the first few Stage-4
#    selections, so `test/test_het_block_stages.jl` can sanity-check the
#    per-branch outputs and the KKT branch selection on the real model.
const _debug_stage_eqs     = Ref{Any}(nothing)
const _debug_stage_solves  = Ref{Any}(nothing)
const _debug_branch_select = Ref{Any}(nothing)

# Test hook: when true, `compile_het_block` takes the 2^M-branch
# enumeration path even for N=1, instead of the fast-path single-branch +
# clamp. The kwarg on `compile_het_block` defaults to this Ref's value, so
# driver scripts can flip it before `build_model` without signature changes.
# Default false → preserves the fast-path behaviour for KS / OneAsset.
const _force_branching = Ref{Bool}(false)


# ─────────────────────────────────────────────────────────────────────────────
# Structural-reduction container — one per (stage × branch) pair
# ─────────────────────────────────────────────────────────────────────────────

"""
    EGMStageReduction

Compile-time output of `_mtk_compile_stage` — captures the structural plan plus
compiled per-block residual/Jacobian functions for one (stage × branch) pair.
Consumed at runtime by `_solve_stage_reduction!`, which dispatches to
`_sequential_egm_solve!`, `_block_egm_solve!` or `_anderson_egm_solve!` from
EGMSolver.jl.

Fields:
- `stage`            — :stage1 | :stage3 (debug / strategy log only)
- `unknowns`         — ordered Vector{Symbol} of Newton unknowns in this stage
- `seq_steps`        — Vector{SequentialStep} from MTK; analytic substitutions,
                       evaluated in topological order after the numeric block
- `seq_step_eval_fns`— runtime evaluators `(idx, eval_fn)` for the seq_step RHSs
- `genuine_vars`     — Vector{Symbol} after MTK reduction; the remaining numeric solve
- `genuine_eq_idxs`  — Vector{Int} into the stage's equation list
- `genuine_to_full`  — full x_mats index of each genuine var
- `block_order`      — output of MTK SCC analysis; shape depends on solve_strategy
- `solve_strategy`   — :analytic_joint | :triangular | :block | :joint | :sequential_only
- `resid_fn`,`jac_fn`— RuntimeGeneratedFunctions for the numeric block
                       (nothing unless :block or :joint)
- `analytic_fn`      — non-nothing only when :analytic_joint
- `block_fns`,`scalar_fns` — strategy-dependent per-block / per-scalar fns
"""
struct EGMStageReduction
    stage             :: Symbol
    unknowns          :: Vector{Symbol}
    seq_steps         :: Vector{SequentialStep}
    seq_step_eval_fns :: Vector   # NamedTuple{(:idx, :eval_fn)}: runtime evaluators
                                  # for seq_step RHSs. `idx` is the FULL x_mats index
                                  # for the seq_var; `eval_fn(x_mats, θ)` reads from
                                  # full x_mats and returns the new value matrix.
    genuine_vars      :: Vector{Symbol}
    genuine_eq_idxs   :: Vector{Int}
    genuine_to_full   :: Vector{Int}   # genuine_to_full[i] = full x_mats index for
                                       # the i-th genuine var. Used at runtime to
                                       # build/restore the genuine sub-vector
                                       # consumed by the strategy-specific solver.
    block_order       :: Any
    solve_strategy    :: Symbol   # :analytic_joint | :triangular | :block | :joint | :sequential_only
    resid_fn          :: Union{Function, Nothing}
    jac_fn            :: Union{Function, Nothing}
    analytic_fn       :: Union{Function, Nothing}
    block_fns         :: Union{Vector, Nothing}
    scalar_fns        :: Union{Vector, Nothing}
end


"""
    EGMStagePlan

Plain-data ("recipe") counterpart of [`EGMStageReduction`](@ref): the output of
the expensive symbolic derivation (`_derive_stage_plan`) *before* any code is
`eval`'d into a live function. Every field that `EGMStageReduction` holds as a
`RuntimeGeneratedFunction` is held here as the source `Expr` (or `nothing`); all
other fields are carried through unchanged.

Because it contains no live closures — only `Expr`/`Symbol`/`Int`/`String` — an
`EGMStagePlan` is (a) serializable to disk as text (the on-disk `Expr` cache in PlanCache.jl)
and (b) shippable across a process boundary (a future process-based parallel
branch compile). `_materialize_stage` turns one back into the bit-identical
`EGMStageReduction` the runtime consumes, by `@RuntimeGeneratedFunction`-ing each
`Expr` (~1 s) — the cheap half of the compile that always runs live.

Field-for-field mirror of `EGMStageReduction`, with the six function-valued
fields replaced by their recipes:
- `seq_step_exprs` — Vector of `(idx::Int, eval_expr::Expr)`
- `resid_expr`, `jac_expr`, `analytic_expr` — `Union{Expr, Nothing}`
- `block_exprs`  — `Union{Vector, Nothing}` of `Union{Expr, Nothing}` (per block)
- `scalar_exprs` — `Union{Vector, Nothing}` of `(resid_expr, jac_expr, eval_expr)`,
                   each element `Union{Expr, Nothing}` (mirrors the `:triangular`
                   scalar-step NamedTuples).
"""
struct EGMStagePlan
    stage             :: Symbol
    unknowns          :: Vector{Symbol}
    seq_steps         :: Vector{SequentialStep}
    seq_step_exprs    :: Vector   # NamedTuple{(:idx, :eval_expr)}: recipe for the
                                  # seq_step runtime evaluators (cooked in materialize)
    genuine_vars      :: Vector{Symbol}
    genuine_eq_idxs   :: Vector{Int}
    genuine_to_full   :: Vector{Int}
    block_order       :: Any
    solve_strategy    :: Symbol
    resid_expr        :: Union{Expr, Nothing}
    jac_expr          :: Union{Expr, Nothing}
    analytic_expr     :: Union{Expr, Nothing}
    block_exprs       :: Union{Vector, Nothing}
    scalar_exprs      :: Union{Vector, Nothing}
end


# ─────────────────────────────────────────────────────────────────────────────
# Branch container — one per element of the 2^N comp-constraint enumeration
# ─────────────────────────────────────────────────────────────────────────────

"""
    EGMBranch

One branch in the 2^M comp-constraint enumeration. Holds the three stage
reductions plus the binding-pattern that produced it.

Fields:
- `binding_pattern` — BitVector of length M (number of comp-constraints);
                      `binding_pattern[i] = true` means the i-th comp
                      constraint binds in this branch.
- `stage1`          — EGMStageReduction for the endog-state Newton on the EGM grid
- `stage2_meta`     — interpolation metadata: the clamp bound on the N=1 fast
                      path; per-ESV kernel, bound and `d_free` on the branching path
- `stage3`          — EGMStageReduction for the policy + envelope solve
- `stage1_cache`    — warm-start cache for Stage 1 unknowns (Float64 only).
- `stage3_cache`    — warm-start cache for Stage 3 unknowns (Float64 only).

Both caches are branch-local — never shared across branches. The Float64 /
Dual gating (`_cache_primal` / `_store_stage3_cache!` in EGMSolver.jl) is
applied at the call site.
"""
struct EGMBranch
    binding_pattern :: BitVector
    stage1          :: EGMStageReduction
    stage2_meta     :: NamedTuple
    stage3          :: EGMStageReduction
    stage1_cache    :: Ref{Any}
    stage3_cache    :: Ref{Any}
end


# ─────────────────────────────────────────────────────────────────────────────
# BranchTopology — per-branch partition of ESVs / Lagrangians into known/unknown
# ─────────────────────────────────────────────────────────────────────────────

"""
    BranchTopology

Compile-time partition of the household block under one binding_pattern. Decides
which ESVs are EGM-axis (free) vs. exog-axis (pinned), which Lagrangians are
unknowns vs. zero-knowns, and asserts well-posedness of the binding pattern.

For an N-ESV, M-comp model, one BranchTopology is produced per binding pattern
in {0,1}^M and consumed by every per-stage compiler in this branch.

Fields (N = number of ESVs, M = number of comp_constraints):
- `binding_pattern`        — BitVector length M; binding_pattern[k] = true if comp k binds.
- `well_posed`             — false if this binding pattern is geometrically
                              infeasible (e.g. two binding comps targeting the
                              same ESV with different bounds). Branches with
                              `well_posed=false` are skipped at compile time —
                              never compiled, never solved at runtime.
- `diagnostic`             — explanation when `well_posed=false`.
- `free_esvs`              — Vector{Int} of ESV indices (1..N) whose policy is
                              free in this branch (i.e. on the EGM grid axis).
- `pinned_esvs`            — Vector{Int} of ESV indices whose policy is pinned
                              by some binding comp_k in this branch.
- `pinned_bound_per_esv`   — length-N Vector. Entry i is the pinned bound value
                              for ESV i if pinned, NaN otherwise.
- `binding_lag_unknowns`   — μ_k symbols treated as Stage 1 unknowns.
- `slack_lag_zeros`        — μ_k symbols set to 0 in θ.
- `pinning_comp_of_esv`    — length-N Vector. Entry i is the comp index k
                              that pins ESV i (if any), 0 otherwise.
"""
struct BranchTopology
    binding_pattern        :: BitVector
    well_posed             :: Bool
    diagnostic             :: String
    free_esvs              :: Vector{Int}
    pinned_esvs            :: Vector{Int}
    pinned_bound_per_esv   :: Vector{Any}     # Float64 or Symbol (param ref) or NaN
    binding_lag_unknowns   :: Vector{Symbol}
    slack_lag_zeros        :: Vector{Symbol}
    pinning_comp_of_esv    :: Vector{Int}
end


# ─────────────────────────────────────────────────────────────────────────────
# _parse_comp_expr — extract the pinned variable from a comp_constraint expr
# ─────────────────────────────────────────────────────────────────────────────

"""
    _parse_comp_expr(comp_constraint::Tuple) -> (var_sym::Symbol, bound::Any)

A comp_constraint comes from the parser as `(expr_str, μ_sym, bound_val)`. The
expression is YAML like `"a >= 0"` or `"a >= borrow_cons"`. We require the LHS
to resolve to a single Symbol — i.e. the constraint pins exactly one variable.

Returns the LHS symbol (the variable being pinned) and the bound value
(numeric Float64 or Symbol param ref, already parsed by the parser).

Throws if the LHS is not a bare symbol (e.g. `a + b >= 0`) — these have no
clean branching semantics in this framework. Per design note D in the file
header, such constraints are deferred.
"""
function _parse_comp_expr(comp_constraint::Tuple{String, Symbol, Any})
    expr_str, _μ_sym, bound_val = comp_constraint
    sep = occursin(">=", expr_str) ? ">=" : (occursin("<=", expr_str) ? "<=" : nothing)
    sep === nothing &&
        helix_error(:HX_BUILD_COMP_MALFORMED; issue = :no_ineq, expr = expr_str)
    parts = split(expr_str, sep; limit = 2)
    lhs_str = strip(String(parts[1]))
    lhs_ast = Meta.parse(lhs_str)
    lhs_ast isa Symbol ||
        helix_error(:HX_BUILD_COMP_MALFORMED; issue = :lhs, lhs = lhs_str)
    return (lhs_ast, bound_val)
end


# ─────────────────────────────────────────────────────────────────────────────
# _enumerate_binding_patterns — produce all 2^M binding patterns
# ─────────────────────────────────────────────────────────────────────────────

"""
    _enumerate_binding_patterns(M::Int) -> Vector{BitVector}

Returns all 2^M BitVectors of length M. For M=0 returns `[BitVector()]` (one
trivial branch — no comp-constraints to enumerate). Order is by integer value
of the binding pattern (LSB = first comp), so `patterns[1]` is always all-slack.
"""
function _enumerate_binding_patterns(M::Int) :: Vector{BitVector}
    M < 0 && error("_enumerate_binding_patterns: M must be ≥ 0, got $M")
    M == 0 && return [BitVector()]
    nB = 2^M
    out = Vector{BitVector}(undef, nB)
    for b in 0:(nB - 1)
        bv = falses(M)
        for k in 1:M
            bv[k] = (b >> (k - 1)) & 1 == 1
        end
        out[b + 1] = bv
    end
    return out
end


# ─────────────────────────────────────────────────────────────────────────────
# _resolve_branch_topology — partition ESVs/Lagrangians for one binding pattern
# ─────────────────────────────────────────────────────────────────────────────

"""
    _resolve_branch_topology(basics, binding_pattern) -> BranchTopology

Walks the comp-constraints under `binding_pattern` and partitions every ESV
into free vs. pinned, every μ_k into unknown vs. zero-known. See the
BranchTopology docstring for the field-by-field meaning.

Detects ill-posed branches (two binding comps targeting the same ESV with
different bounds) and returns `well_posed=false` so the compiler can skip
the branch rather than erroring globally — other patterns may still be valid.

Per design note D: comp-constraints whose pinned variable is NOT an ESV
policy (e.g. a labor constraint `n >= 0`) are rejected at compile time. The
restriction can be lifted in a future phase.
"""
function _resolve_branch_topology(basics::NamedTuple,
                                    binding_pattern::BitVector) :: BranchTopology
    N = length(basics.endog_policy_vars)
    M = length(basics.comp_var_for_k)
    length(binding_pattern) == M || error(
        "_resolve_branch_topology: binding_pattern length $(length(binding_pattern)) " *
        "≠ M = $M comp_constraints")

    esv_is_pinned        = falses(N)
    pinned_bound_per_esv = Vector{Any}(undef, N);  fill!(pinned_bound_per_esv, NaN)
    pinning_comp_of_esv  = zeros(Int, N)

    binding_lag_unknowns = Symbol[]
    slack_lag_zeros      = Symbol[]

    for k in 1:M
        μ_k     = basics.comp_lag_syms[k]
        var_k   = basics.comp_var_for_k[k]
        bound_k = basics.comp_bound_for_k[k]

        if binding_pattern[k]
            push!(binding_lag_unknowns, μ_k)
            i = findfirst(==(var_k), basics.endog_policy_vars)
            i === nothing && error(
                "_resolve_branch_topology: comp_constraint $k pins variable '$var_k' " *
                "which is not an ESV policy (endog_policy_vars = $(basics.endog_policy_vars)). " *
                "Only ESV-pinning comp_constraints are supported in Phase 3.")

            if esv_is_pinned[i]
                if pinned_bound_per_esv[i] != bound_k
                    return BranchTopology(
                        binding_pattern, false,
                        "ESV '$(basics.endog_policy_vars[i])' pinned to two different " *
                        "bounds ($(pinned_bound_per_esv[i]) and $bound_k) under this " *
                        "binding pattern; branch is geometrically infeasible.",
                        Int[], Int[], Any[NaN for _ in 1:N], Symbol[], Symbol[],
                        zeros(Int, N))
                end
            else
                esv_is_pinned[i]        = true
                pinned_bound_per_esv[i] = bound_k
                pinning_comp_of_esv[i]  = k
            end
        else
            push!(slack_lag_zeros, μ_k)
        end
    end

    free_esvs   = [i for i in 1:N if !esv_is_pinned[i]]
    pinned_esvs = [i for i in 1:N if  esv_is_pinned[i]]

    return BranchTopology(binding_pattern, true, "",
                           free_esvs, pinned_esvs, pinned_bound_per_esv,
                           binding_lag_unknowns, slack_lag_zeros,
                           pinning_comp_of_esv)
end


# ─────────────────────────────────────────────────────────────────────────────
# AST utilities — pre-rewrite + seq-step substitution
# ─────────────────────────────────────────────────────────────────────────────

"""
    _prewrite_eq_with_normalizer(eq_str, normalizer, endog_states, env_vars) -> String

Parse an equation string `lhs = rhs`, apply `normalizer` (one of
`_normalize_egm_ast` / `_normalize_envelope_ast`) to both sides, re-stringify.
The output contains only bare symbols — every `(±k)` lag/lead has been
collapsed to its canonical `_egm_*` form.

This is step B.1 of the MTK pipeline: hand `_mtk_structural_analysis` a
pre-flattened equation list so that `ss_mode=true` is the correct semantic
match (no further lag/lead handling needed downstream).
"""
function _prewrite_eq_with_normalizer(eq_str::AbstractString,
                                       normalizer::Function,
                                       endog_states::Vector{Symbol},
                                       env_vars::Vector{Symbol}) :: String
    parts = split(eq_str, "="; limit = 2)
    length(parts) == 2 ||
        helix_error(:HX_BUILD_EQ_MALFORMED; form = :het, eq = eq_str)
    lhs = normalizer(Meta.parse(strip(String(parts[1]))), endog_states, env_vars)
    rhs = normalizer(Meta.parse(strip(String(parts[2]))), endog_states, env_vars)
    return string(lhs) * " = " * string(rhs)
end


"""
    _substitute_symbols(expr, subs::Dict{Symbol,Any}) -> AST

Walk `expr` and replace any `Symbol` whose key is in `subs` with the
corresponding AST. Numbers, unknown symbols, and call-heads are left
unchanged. Used to inline resolved sequential RHSs into genuine equations.
"""
function _substitute_symbols(expr, subs::Dict{Symbol,Any})
    expr isa Number && return expr
    if expr isa Symbol
        haskey(subs, expr) && return subs[expr]
        return expr
    end
    expr isa Expr || return expr
    # Don't rewrite call heads — only argument positions.
    if expr.head == :call
        new_args = Any[expr.args[1]]
        for a in expr.args[2:end]
            push!(new_args, _substitute_symbols(a, subs))
        end
        return Expr(:call, new_args...)
    end
    return Expr(expr.head, [_substitute_symbols(a, subs) for a in expr.args]...)
end


"""
    _apply_pin_substitution(eq_strs, topology, endog_policy_vars) -> Vector{String}

Substitute pinned-ESV policy-variable symbols in `eq_strs` with their pinned
bound values per `topology`. Returns a fresh vector of equation strings;
input is not mutated. No-op (returns input as-is) when `topology.pinned_esvs`
is empty — covers both the all-slack branch and models with zero
comp_constraints.

The substituted bound is whatever the parser stored on the comp_constraint:
either a `Float64` literal (`a >= 0` → `0.0`) or a `Symbol` parameter
reference (`a >= borrow_cons` → `:borrow_cons`). Both are valid AST nodes.
Symbol-bound substitutions are subsequently folded to literals by
`_full_param_simplify` inside `_derive_stage_plan` Step 4½.

The lagged state form `_egm_<state>_prev` is a syntactically distinct
`Symbol` from the policy `<state>` (created by the normalizers in
`_normalize_egm_ast` / `_normalize_envelope_ast`), so `_substitute_symbols`
leaves it untouched — exactly as required, since the lagged value is a real
runtime variable, not a pinned bound.
"""
function _apply_pin_substitution(eq_strs::Vector{String},
                                  topology::BranchTopology,
                                  endog_policy_vars::Vector{Symbol})
    isempty(topology.pinned_esvs) && return eq_strs
    pin_subs = Dict{Symbol,Any}()
    for i in topology.pinned_esvs
        pin_subs[endog_policy_vars[i]] = topology.pinned_bound_per_esv[i]
    end
    return map(eq_strs) do s
        parts = split(s, "="; limit = 2)
        length(parts) == 2 || return s
        lhs = _substitute_symbols(Meta.parse(strip(String(parts[1]))), pin_subs)
        rhs = _substitute_symbols(Meta.parse(strip(String(parts[2]))), pin_subs)
        string(lhs) * " = " * string(rhs)
    end
end


"""
    _resolve_seq_steps(seq_steps::Vector{SequentialStep}) -> Dict{Symbol,Any}

Given the topologically-ordered `seq_steps` returned by
`_mtk_structural_analysis`, build a substitution map `var → resolved_RHS_AST`
in which every prior sequential variable has already been inlined. Result is
a closed-form expression for each sequential variable in terms of MTK
parameters + the genuine variables only.
"""
function _resolve_seq_steps(seq_steps::Vector{SequentialStep}) :: Dict{Symbol,Any}
    resolved = Dict{Symbol,Any}()
    for step in seq_steps
        rhs_ast = Meta.parse(step.rhs_str)
        # Inline any earlier sequential RHSs into this one (topological order
        # guarantees they're already in `resolved`).
        rhs_ast = _substitute_symbols(rhs_ast, resolved)
        resolved[step.var] = rhs_ast
    end
    return resolved
end


"""
    _presolve_definitions(rewritten, eq_strs, unknowns, definitions; label = "")
        -> Union{Nothing, NamedTuple}

Resolve each `definitions:` entry for its OWN declared `defined_var`, before
the MTK structural analysis sees the stage.

Why: left to MTK, a definition such as
`Omega = w*eage*e*l` is eliminated in whichever direction MTK's variable order
breaks the tie, and that order follows the name-sorted terms. With the name
sorting after `l` (`Ω`), MTK inverted it as `l = Ω/(e*eage*w)` — 0/0 wherever
`eage = 0` (retirees) — and the stage solved for `Ω` instead of the
policy `l`. The model already says which variable a definition determines, so
Helix uses that.

A definition is resolved when its equation is explicit in the variable
(`v = expr` with `v` absent from `expr`, either side) or can be isolated
algebraically (`_try_extract_rhs`). Resolved definitions are ordered by their
dependencies on each other (`T_l` reads `Omega`), substituted into every other
equation, and handed back as sequential steps so the defined variables are
still computed (after the genuine solve and MTK's own steps). A definition
that cannot be isolated, or sits in a dependency cycle, is left to MTK and
said so in the strategy log.

Returns `nothing` when no definition is resolved (the stage is then compiled
exactly as before), else `(keep, eqs, steps, vars)`: the equation indices MTK
still sees, the equation list with the definitions substituted in (original
indexing), the definitions as `SequentialStep`s, and their variables.
"""
function _presolve_definitions(rewritten   :: Vector{String},
                               eq_strs     :: Vector{String},
                               unknowns    :: Vector{Symbol},
                               definitions :: Vector{Tuple{Symbol,String}};
                               label       :: String = "")
    isempty(definitions) && return nothing
    cand = Tuple{Symbol,Int,Any}[]            # (defined_var, eq index, RHS AST)
    for (v, s) in definitions
        v in unknowns || continue
        i = findfirst(==(s), eq_strs)
        if i === nothing || count(==(s), eq_strs) != 1
            _egm_log!("EGM ($(rpad(label, 8))): definition $v not matched in this " *
                      "stage's equations — left to the structural analysis")
            continue
        end
        parts = split(rewritten[i], "="; limit = 2)
        length(parts) == 2 || continue
        lhs = Meta.parse(strip(String(parts[1])))
        rhs = Meta.parse(strip(String(parts[2])))
        rhs_ast = if lhs === v && !_sym_in_ast(v, rhs)
            rhs
        elseif rhs === v && !_sym_in_ast(v, lhs)
            lhs
        else
            r = _try_extract_rhs(rewritten[i], v; ss_mode = true)
            r === nothing ? nothing : Meta.parse(r)
        end
        if rhs_ast === nothing
            _egm_log!("EGM ($(rpad(label, 8))): definition $v has no closed form " *
                      "in its own variable — left to the structural analysis")
            continue
        end
        push!(cand, (v, i, rhs_ast))
    end
    isempty(cand) && return nothing

    # Dependency order among the definitions (declaration order breaks ties);
    # members of a cycle are left to MTK.
    vars    = Symbol[c[1] for c in cand]
    deps    = Dict(c[1] => Set(w for w in vars if w !== c[1] && _sym_in_ast(w, c[3]))
                   for c in cand)
    ordered = Tuple{Symbol,Int,Any}[]
    placed  = Set{Symbol}()
    progress = true
    while progress && length(ordered) < length(cand)
        progress = false
        for c in cand
            c[1] in placed && continue
            if deps[c[1]] ⊆ placed
                push!(ordered, c); push!(placed, c[1]); progress = true
            end
        end
    end
    for c in cand
        c[1] in placed && continue
        _egm_log!("EGM ($(rpad(label, 8))): definition $(c[1]) is in a dependency " *
                  "cycle with other definitions — left to the structural analysis")
    end
    isempty(ordered) && return nothing

    resolved = Dict{Symbol,Any}()
    for (v, _, rhs) in ordered
        resolved[v] = _substitute_symbols(rhs, resolved)
    end
    def_idx = Set(c[2] for c in ordered)
    eqs = copy(rewritten)
    for j in eachindex(rewritten)
        j in def_idx && continue
        parts = split(rewritten[j], "="; limit = 2)
        length(parts) == 2 || continue
        lhs0 = Meta.parse(strip(String(parts[1])))
        rhs0 = Meta.parse(strip(String(parts[2])))
        # Equations that mention no definition stay byte-identical.
        any(v -> _sym_in_ast(v, lhs0) || _sym_in_ast(v, rhs0), keys(resolved)) || continue
        lhs = _substitute_symbols(lhs0, resolved)
        rhs = _substitute_symbols(rhs0, resolved)
        eqs[j] = string(lhs) * " = " * string(rhs)
    end
    keep  = Int[j for j in eachindex(rewritten) if !(j in def_idx)]
    steps = SequentialStep[SequentialStep(v, i, string(rhs)) for (v, i, rhs) in ordered]
    _egm_log!("EGM ($(rpad(label, 8))): solved before the structural analysis " *
              "(definitions and grid-check pins): " * join([c[1] for c in ordered], ", "))
    return (keep = keep, eqs = eqs, steps = steps, vars = Symbol[c[1] for c in ordered])
end


# ─────────────────────────────────────────────────────────────────────────────
# Grid evaluability check
#
# MTK eliminates symbolically: to substitute `v = rhs` it may divide by a
# coefficient it assumes is never zero, but a coefficient can be a grid value
# that IS zero on part of the state space (`eage` for retirees). Every
# MTK substitution is therefore evaluated at a reference point on the actual
# grid — parameter values, the steady-state pins/guesses (else 1.0), and every
# exogenous cell's attribute values crossed with three points of each
# endogenous grid. A substitution that turns non-finite where all its inputs
# are finite is flagged. For a flagged step Helix tries to solve the same
# equation for one of its other unknowns; if that orientation is finite on
# every cell, it is pinned (the same mechanism as `definitions:`) and the stage
# is re-derived. If no orientation is finite everywhere, the singularity is the
# model's own (e.g. an Euler equation at a terminal age) and the plan is kept.
# ─────────────────────────────────────────────────────────────────────────────

# Set by `compile_het_block` for the duration of one household compile; read by
# `_derive_stage_plan` (and folded into the plan-cache key). A ScopedValue so the
# branch-compile tasks inherit it.
const _STAGE_REF_ENV = ScopedValue{Union{Nothing,NamedTuple}}(nothing)

# The switch of the one-sided inverses (`_pow_checked`, EquationAnalysis.jl):
# `nothing` in every solve; a `StrictInverseLog` during the one pass at the
# converged steady state (`_ss_strict_inverse_check`). It reaches only the
# stage on the real grid (Stage 3), where each cell is solved on its own; the
# stage on the endogenous grid is left as it is, since its cells are knots of
# an interpolation and not households.
const _HET_STRICT = ScopedValue{Union{Nothing,StrictInverseLog}}(nothing)

"""
    _stage_ref_env(heterogeneity, params, ref_values) -> NamedTuple

The reference point for the grid check: `scalars` (parameters and the
steady-state pins/guesses in `ref_values`), `cells` (per-cell values of every
exogenous attribute and of each endogenous state and its `_egm_<s>_next/prev`
markers), `L` (the number of cells) and a `digest` for the plan-cache key.
Symbols found in neither default to 1.0 at evaluation.
"""
function _stage_ref_env(heterogeneity::NamedTuple, params::NamedTuple,
                        ref_values::AbstractDict)
    scalars = Dict{Symbol,Float64}()
    for (k, v) in pairs(params)
        v isa Real && (scalars[k] = Float64(v))
    end
    for (k, v) in ref_values
        v isa Real && isfinite(v) && (scalars[Symbol(k)] = Float64(v))
    end
    exog  = [(n, d) for (n, d) in pairs(heterogeneity) if d.dim_type == :exogenous]
    endog = [(n, d) for (n, d) in pairs(heterogeneity) if d.dim_type == :endogenous]
    n_e   = isempty(exog) ? 1 : prod(d.n for (_, d) in exog)
    three(g) = (m = length(g); unique(Float64[g[1], g[cld(m, 2)], g[m]]))
    endog_pts = [(n, three(d.grid)) for (n, d) in endog]
    n_x   = isempty(endog_pts) ? 1 : prod(length(p) for (_, p) in endog_pts)
    cells = Dict{Symbol,Vector{Float64}}()
    if !isempty(exog)
        ci = vec(collect(CartesianIndices(Tuple(d.n for (_, d) in exog))))
        for (k, (name, dim)) in enumerate(exog), (attr, grid) in pairs(dim_attr_grids(name, dim))
            per_e = Float64[grid[Tuple(idx)[k]] for idx in ci]
            cells[attr] = repeat(per_e, inner = n_x)          # endogenous points fastest
        end
    end
    if !isempty(endog_pts)
        cx = vec(collect(CartesianIndices(Tuple(length(p) for (_, p) in endog_pts))))
        for (k, (name, p)) in enumerate(endog_pts)
            v = repeat(Float64[p[Tuple(idx)[k]] for idx in cx], outer = n_e)
            cells[name] = v
            cells[Symbol("_egm_", name, "_next")] = v
            cells[Symbol("_egm_", name, "_prev")] = v
        end
    end
    digest = bytes2hex(sha256(repr((sort!(collect(scalars); by = first),
                                    sort!(collect(cells);   by = first)))))
    return (scalars = scalars, cells = cells, L = n_x * n_e, digest = digest)
end

const _REF_EVAL_FNS = (:+, :-, :*, :/, :^, ://, :exp, :log, :sqrt, :abs,
                       :min, :max, :sign, :log1p, :expm1)

# Evaluate an equation AST at one reference cell. Returns a Float64 (NaN when
# the arithmetic itself fails, e.g. a negative base to a fractional power), or
# `nothing` when the expression cannot be evaluated here (a user function, an
# unsupported node) — such a step is simply not checked.
function _ref_eval(ex, lookup)
    ex isa Real   && return Float64(ex)
    ex isa Symbol && return lookup(ex)
    (ex isa Expr && ex.head === :call && ex.args[1] isa Symbol &&
        ex.args[1] in _REF_EVAL_FNS) || return nothing
    args = Float64[]
    for a in ex.args[2:end]
        v = _ref_eval(a, lookup)
        v === nothing && return nothing
        push!(args, v)
    end
    return try
        Float64(getfield(Base, ex.args[1])(args...))
    catch
        NaN
    end
end

# `:ok` (finite wherever its inputs are), `:singular` (non-finite on some cell
# whose inputs are all finite) or `:unknown` (not evaluable); plus the values.
function _ref_classify(ast, env, extra)
    syms = Set{Symbol}()
    _collect_syms_ast!(ast, syms)
    getv(s, c) = haskey(extra, s)      ? extra[s][c] :
                 haskey(env.cells, s)  ? env.cells[s][c] :
                 get(env.scalars, s, 1.0)
    vals = Vector{Float64}(undef, env.L)
    status = :ok
    for c in 1:env.L
        v = _ref_eval(ast, s -> getv(s, c))
        v === nothing && return (:unknown, vals)
        vals[c] = v
        if !isfinite(v) && all(s -> isfinite(getv(s, c)), syms)
            status = :singular
        end
    end
    return (status, vals)
end

"""
    _grid_check_steps(steps, eqs, mtk_unknowns, env) -> Vector{Tuple{SequentialStep, Union{Symbol,Nothing}}}

Walk MTK's substitutions in order at the reference cells. Returns every
singular step with the unknown its equation should be solved for instead, or
`nothing` when no orientation is finite on every cell. A flagged step's
variable takes the neutral value 1.0 for the rest of the walk, so one bad step
does not flag the steps downstream of it.
"""
function _grid_check_steps(steps::Vector{SequentialStep}, eqs::Vector{String},
                           mtk_unknowns::Vector{Symbol}, env)
    extra   = Dict{Symbol,Vector{Float64}}()
    flagged = Tuple{SequentialStep, Union{Symbol,Nothing}}[]
    for st in steps
        status, vals = _ref_classify(Meta.parse(st.rhs_str), env, extra)
        if status === :singular
            extra[st.var] = fill(1.0, env.L)
            push!(flagged, (st, _grid_turnaround(st, eqs, mtk_unknowns, env, extra)))
        else
            extra[st.var] = status === :ok ? vals : fill(1.0, env.L)
        end
    end
    return flagged
end

# The first other unknown (declaration order) of the step's equation whose
# isolation is finite wherever its inputs are.
function _grid_turnaround(st::SequentialStep, eqs::Vector{String},
                          mtk_unknowns::Vector{Symbol}, env, extra)
    1 <= st.eq_idx <= length(eqs) || return nothing
    eq    = eqs[st.eq_idx]
    parts = split(eq, "="; limit = 2)
    length(parts) == 2 || return nothing
    lhs = Meta.parse(strip(String(parts[1])))
    rhs = Meta.parse(strip(String(parts[2])))
    for w in mtk_unknowns
        w === st.var && continue
        (_sym_in_ast(w, lhs) || _sym_in_ast(w, rhs)) || continue
        r = _try_extract_rhs(eq, w; ss_mode = true)
        r === nothing && continue
        status, _ = _ref_classify(Meta.parse(r), env, extra)
        status === :ok && return w
    end
    return nothing
end


"""
    _substitute_seq_steps_into_eqs(eq_strs, seq_steps, idxs) -> Vector{String}

For each equation index in `idxs`, parse the equation, substitute resolved
sequential RHSs (from `_resolve_seq_steps`) into both sides, and re-stringify.
Returns the substituted equation strings in the order of `idxs`.

After this step, every equation contains only genuine variables + MTK
parameters as free symbols — ready for `_detect_strategy`.
"""
function _substitute_seq_steps_into_eqs(eq_strs::Vector{String},
                                         seq_steps::Vector{SequentialStep},
                                         idxs::Vector{Int}) :: Vector{String}
    isempty(seq_steps) && return [eq_strs[i] for i in idxs]
    resolved = _resolve_seq_steps(seq_steps)
    out = String[]
    for i in idxs
        parts = split(eq_strs[i], "="; limit = 2)
        length(parts) == 2 ||
            helix_error(:HX_BUILD_EQ_MALFORMED; form = :het, eq = eq_strs[i])
        lhs = _substitute_symbols(Meta.parse(strip(String(parts[1]))), resolved)
        rhs = _substitute_symbols(Meta.parse(strip(String(parts[2]))), resolved)
        push!(out, string(lhs) * " = " * string(rhs))
    end
    return out
end


# ─────────────────────────────────────────────────────────────────────────────
# _mtk_compile_stage — one (stage × branch) compilation
#
# Split into two halves so the expensive symbolic derivation is separated from
# the cheap `@RuntimeGeneratedFunction` "cooking" of the code it produces:
#
#   _derive_stage_plan   — the ~331 s half: MTK structural analysis + Symbolics
#                          solves. Produces an `EGMStagePlan` (plain data:
#                          `Expr` recipes, no live closures). Deterministic
#                          function of its arguments (+ library versions) ⇒
#                          cacheable to disk and shippable across processes.
#   _materialize_stage   — the ~1 s half: `@RuntimeGeneratedFunction` every
#                          `Expr` recipe into the live `EGMStageReduction` the
#                          runtime consumes. World-age bound ⇒ always runs live.
#   _mtk_compile_stage   — thin wrapper = materialize ∘ derive. Unchanged
#                          signature/return type, so every caller is untouched.
#
# The `Expr`s are captured at birth (inside the leaf codegen helpers, before
# they are ever handed to RGF) rather than scraped back off a finished closure
# via `get_expression` — RGF runs `closures_to_opaque` on a body before storing
# it, so a scraped recipe can differ from the one that went in. Capturing at
# birth keeps the derive/materialize round-trip bit-identical to the old
# single-pass compile.
# ─────────────────────────────────────────────────────────────────────────────

"""
    _derive_stage_plan(stage, eq_strs, unknowns, knowns,
                        x_syms, θ_fields, endog_states, env_vars;
                        normalizer, param_vals, label, definitions) -> EGMStagePlan

The expensive half of one (stage × branch) compilation: derive the structural
plan and the `Expr` recipes for every per-block residual/Jacobian/analytic
function, but do NOT `@RuntimeGeneratedFunction` them (that is
`_materialize_stage`'s job). Pipeline:

1. **Pre-rewrite** every equation with `normalizer` so MTK sees only bare
   symbols (`_egm_a_prev`, `_egm_a_next`, `_egm_EVa`, `_egm_Va_new`).
   The `definitions` are then resolved for their own variables
   (`_presolve_definitions`) and kept out of the MTK analysis.
2. **MTK structural analysis** — call `_mtk_structural_analysis` in
   `ss_mode=true` with empty heterogeneity / sigma machinery (we're inside
   one het-agent block; there's nothing aggregate here). Returns
   `(genuine_vars, seq_steps, genuine_eq_indices)`. When `_STAGE_REF_ENV` is
   set, each MTK substitution is then evaluated on the grid; when one is
   singular there and another orientation of its equation is finite, the
   stage is re-derived with that orientation pinned as a definition.
3. **Resolve seq_steps recursively** so each sequential RHS is closed-form
   in `knowns` + `genuine_vars` only.
4. **Substitute** the resolved RHSs into every genuine equation. After this,
   the genuine equations have `genuine_vars` as their only free unknowns.
5. **SCC guard** — reject any irreducible block of size > 3. The
   `vectorized_newton!` LU fallback is not ForwardDiff-transparent for k>3
   (see EGMSolver.jl:90-100); silent wrong Jacobians are unacceptable.
6. **Strategy detection** — run `_detect_strategy` over the substituted
   genuine equations to pick `:analytic_joint` / `:triangular` / `:block`
   / `:joint` and produce per-strategy `Expr` recipes. Equations are already
   normalized; the stage's `normalizer` is passed through and leaves the
   bare `_egm_*` symbols unchanged.
7. **Package** as `EGMStagePlan`.

Caller is responsible for assembling `x_syms` (unknown → x-vector index) and
`θ_fields` (known → θ NamedTuple field name) consistent with `unknowns` /
`knowns`.
"""
function _derive_stage_plan(
    stage       :: Symbol,
    eq_strs     :: Vector{String},
    unknowns    :: Vector{Symbol},
    knowns      :: Set{Symbol},
    x_syms      :: Dict{Symbol,Int},
    θ_fields    :: Dict{Symbol,Symbol},
    endog_states :: Vector{Symbol},
    env_vars     :: Vector{Symbol};
    normalizer   :: Function          = _normalize_egm_ast,
    param_vals   :: Dict{Symbol,Any}  = Dict{Symbol,Any}(),
    label        :: String            = string(stage),
    definitions  :: Vector{Tuple{Symbol,String}} = Tuple{Symbol,String}[],
    _depth       :: Int               = 0,
) :: EGMStagePlan
    _t_step = time()   # search-cost trace: per-step boundaries (no-ops when the log is off)

    # ── Step 1: pre-rewrite ──────────────────────────────────────────────
    rewritten = [_prewrite_eq_with_normalizer(s, normalizer, endog_states, env_vars)
                 for s in eq_strs]
    _search_log!(:derive, :prewrite, length(eq_strs), length(unknowns),
                 time() - _t_step, true; what = label)
    _t_step = time()

    # ── Step 1½: definitions, resolved for their own declared variables ──
    # (`_presolve_definitions`). MTK then sees
    # the stage without them, so it cannot eliminate a definition in the
    # direction a name-order tie-break picks. `rewritten` becomes the list with
    # the definitions substituted in (original indexing) for Step 4.
    pre = _presolve_definitions(rewritten, eq_strs, unknowns, definitions; label = label)
    mtk_eqs      = pre === nothing ? rewritten : pre.eqs[pre.keep]
    mtk_unknowns = pre === nothing ? unknowns  : Symbol[u for u in unknowns if !(u in pre.vars)]
    pre === nothing || (rewritten = pre.eqs)

    # ── Step 2: MTK structural analysis ──────────────────────────────────
    # Empty het_keys / hh_agg_inputs / steady_params: this is a single
    # household block with no Σ(·) machinery and no STEADY() params. The
    # `ss_mode=true` is correct because the pre-rewrite has already
    # collapsed every (±k) lag/lead into a bare symbol.
    mtk_out = _mtk_structural_analysis(
        mtk_eqs,
        mtk_unknowns,
        Symbol[],                        # het_keys
        Symbol[],                        # hh_agg_inputs
        Symbol[],                        # steady_params
        knowns,
        true,                            # ss_mode
    )
    genuine_vars       = mtk_out.genuine_vars
    seq_steps          = mtk_out.seq_steps
    genuine_eq_indices = mtk_out.genuine_eq_indices
    if pre !== nothing
        # MTK indexed the reduced list; map back to the stage's equation list.
        genuine_eq_indices = Int[pre.keep[i] for i in genuine_eq_indices]
        seq_steps = SequentialStep[SequentialStep(st.var,
                        1 <= st.eq_idx <= length(pre.keep) ? pre.keep[st.eq_idx] : st.eq_idx,
                        st.rhs_str) for st in seq_steps]
    end

    # ── Step 2b: grid evaluability of MTK's substitutions ────────────────
    # See the block comment above `_STAGE_REF_ENV`. A substitution that is
    # singular on part of the grid gets its equation solved for another of its
    # unknowns when that orientation is finite everywhere; the stage is then
    # re-derived with that pairing pinned like a definition.
    ref_env = _STAGE_REF_ENV[]
    if ref_env !== nothing && !isempty(seq_steps) && _depth < 3
        forced = Tuple{Symbol,String}[]
        for (st, w) in _grid_check_steps(seq_steps, rewritten, mtk_unknowns, ref_env)
            if w === nothing
                _egm_log!("EGM ($(rpad(label, 8))): $(st.var) from equation $(st.eq_idx) is " *
                          "non-finite on part of the grid, and no other way of solving that " *
                          "equation is finite everywhere — kept")
            else
                _egm_log!("EGM ($(rpad(label, 8))): solving equation $(st.eq_idx) for " *
                          "$(st.var) divides by something that is zero on part of the grid — " *
                          "solved it for $w instead")
                push!(forced, (w, eq_strs[st.eq_idx]))
            end
        end
        if !isempty(forced)
            return _derive_stage_plan(stage, eq_strs, unknowns, knowns, x_syms, θ_fields,
                                      endog_states, env_vars;
                                      normalizer = normalizer, param_vals = param_vals,
                                      label = label,
                                      definitions = Tuple{Symbol,String}[definitions..., forced...],
                                      _depth = _depth + 1)
        end
    end

    # The definitions run after the genuine solve and MTK's own steps, whose
    # values their RHSs may read.
    pre === nothing || (seq_steps = SequentialStep[seq_steps..., pre.steps...])
    # F-12 chain-guard demotions are unexpected in the per-stage context (no Σ
    # scaffolding here, so MTK RHSs are normally kept verbatim and the guard is
    # inert). Surface any firing in the strategy log — the gold-log gate and
    # `_egm_strategy_log` diffing catch it — and let Step 5's SCC>3 error handle
    # any resulting Cramer-limit violation in the genuine block.
    isempty(mtk_out.f12_demoted_vars) ||
        _egm_log!("EGM $(label): F-12 chain guard demoted " *
                  "$(mtk_out.f12_demoted_vars) from sequential to Newton unknowns")
    _search_log!(:derive, :mtk_analysis, length(eq_strs), length(unknowns),
                 time() - _t_step, true; what = label)
    _t_step = time()

    # ── Step 3: resolve seq_steps recursively ──────────────────────────
    # Each `resolved[var]` is a closed-form AST in (knowns + genuine_vars).
    resolved = _resolve_seq_steps(seq_steps)

    # ── Step 4: substitute resolved RHSs into genuine equations ──────────
    substituted_genuine = if isempty(seq_steps)
        [rewritten[i] for i in genuine_eq_indices]
    else
        out = String[]
        for i in genuine_eq_indices
            parts = split(rewritten[i], "="; limit = 2)
            length(parts) == 2 ||
                helix_error(:HX_BUILD_EQ_MALFORMED; form = :het, eq = rewritten[i])
            lhs = _substitute_symbols(Meta.parse(strip(String(parts[1]))), resolved)
            rhs = _substitute_symbols(Meta.parse(strip(String(parts[2]))), resolved)
            push!(out, string(lhs) * " = " * string(rhs))
        end
        out
    end

    # ── Step 4½: bake concrete parameter values into the genuine equations ─
    # `param_vals` carries ONLY the fixed `known_params` (concrete `value:`s,
    # evaluated `"α*2"`-style expressions, and resolved `HETERO(...)` params) —
    # never `STEADY()` calibrated params, never `STEADY(var)` deferred params,
    # never aggregates, never variables (see `compile_het_block`, which is
    # called with `known_params`). `_full_param_simplify` chains three passes:
    #
    #   1. `_subst_params`               — fold params to literals
    #   2. `_simplify_sign_abs_int_pow`  — rewrite `sign(u)·abs(u)^n` /
    #                                       `abs(u)^n` for literal-int n
    #   3. `_simplify_expr`              — constant-fold `^0`, `^1`, `0·x`,
    #                                       `1·x`, all-numeric subexprs
    #
    # The integer-power sign/abs rewrite gives downstream MTK / Symbolics a
    # polynomial-equivalent residual where possible (e.g. `sign(d)·abs(d)^3`
    # collapses to `d^3`), which improves the chance of analytic sequential
    # decomposition vs. falling back to Newton. The constant-fold then collapses
    # `^0→1`, `^1→x`, and any constant arithmetic in exponents — which in turn
    # lets `_lift_sign_abs` (called at diff time inside `_diff_expr`) match
    # `sign(u)·(abs(u)/D)^q` with a *concrete* `q` and `_diff_expr` avoid the
    # spurious `0·∞ = NaN` Jacobian cells at the χ-adjustment-cost
    # no-adjustment kink (`q = χ2−1 = 1` once `χ2` is the literal 2; the
    # syntactic power rule on a symbolic `χ2` instead produces a
    # `(χ2−2)·(abs·)^(χ2−3)·…` term that evaluates to `0·∞` there). Done after
    # MTK's structural analysis (Step 2), so the genuine/sequential
    # decomposition is unaffected; runtime residuals are numerically unchanged
    # (literal `2` ≡ `θ.χ2`), the Jacobian only changes at those kink cells.
    if !isempty(param_vals) && !isempty(substituted_genuine)
        substituted_genuine = map(substituted_genuine) do s
            parts = split(s, "="; limit = 2)
            length(parts) == 2 || return s
            lhs = _full_param_simplify(Meta.parse(strip(String(parts[1]))), param_vals)
            rhs = _full_param_simplify(Meta.parse(strip(String(parts[2]))), param_vals)
            string(lhs) * " = " * string(rhs)
        end
    end

    _search_log!(:derive, :subst_fold, length(eq_strs), length(unknowns),
                 time() - _t_step, true; what = label)
    _t_step = time()

    # TEMP DIAGNOSTIC (jac-check) — capture the post-substitution genuine
    # equation strings (+ unknowns + ESV/env names) for the offline Jacobian
    # test. REMOVE with the rest of the jac-check scaffolding.
    if _debug_stage_eqs[] !== nothing
        push!(_debug_stage_eqs[], (
            stage               = stage,
            label               = label,
            unknowns            = copy(unknowns),
            genuine_vars        = copy(genuine_vars),
            genuine_eq_indices  = copy(genuine_eq_indices),
            substituted_genuine = copy(substituted_genuine),
            seq_steps           = copy(seq_steps),
            endog_states        = copy(endog_states),
            env_vars            = copy(env_vars),
        ))
    end

    # ── Step 4b: compile runtime evaluators for each seq_step ────────────
    # Compile from the *unresolved* RHS — codegen via `_transform_egm_expr`
    # maps earlier seq_vars to `x[earlier_idx]` and knowns to `θ.<field>`.
    # At runtime, evaluators run in MTK's topological order, so by the
    # time an evaluator reads `x[earlier_idx]` the prior evaluator has
    # already populated that slot. This mirrors how the aggregate-block
    # `_sequential_egm_solve!` chains scalar-Newton steps for
    # `:triangular` strategy, but without the Newton — values come from
    # closed-form evaluation. Required even when the genuine block is
    # empty (the seq_step values are the entire output).
    # Build the seq_step evaluator RECIPES here; `_materialize_stage` cooks them
    # into `@RuntimeGeneratedFunction`s at the tail of the compile.
    seq_step_exprs = Vector{Any}()
    for step in seq_steps
        haskey(x_syms, step.var) || continue
        rhs_ast   = Meta.parse(step.rhs_str)
        eval_code = _transform_egm_expr(rhs_ast, x_syms, θ_fields)
        eval_fn_expr = :(function(x, θ)
            TF   = eltype(x[1])
            _one = ones(TF, size(x[1], 1), size(x[1], 2))
            return ($(eval_code)) .* _one
        end)
        push!(seq_step_exprs,
              (idx       = x_syms[step.var],
               eval_expr = eval_fn_expr))
    end

    # ── Step 5: SCC guard (reject blocks > 3) ────────────────────────────
    # Build incidence over the substituted genuine block. Equations are
    # already normalized; pass an identity-normalizer that respects the
    # `_normalize_*_ast` 4-arg signature so `_build_incidence_matrix`'s
    # internal calls become a no-op on bare-symbol input.
    if !isempty(substituted_genuine) && !isempty(genuine_vars)
        A = _build_incidence_matrix(substituted_genuine, genuine_vars,
                                    endog_states, env_vars)
        blk = _find_block_order(A)
        if blk !== nothing
            for block in blk
                if length(block) > 3
                    block_unks = [genuine_vars[u] for (_, u) in block]
                    block_eqs  = [substituted_genuine[e] for (e, _) in block]
                    helix_error(:HX_BUILD_SCC; k = length(block),
                                unks = block_unks, eqs = block_eqs)
                end
            end
        end
        # If `blk === nothing`, _detect_strategy will fall through to :joint
        # (Anderson Acceleration). That's acceptable — slow but correct.
    end

    # ── Step 5b: build genuine-relative x_syms for the genuine block solver ─
    # `_detect_strategy` and the codegen helpers it dispatches to (
    # `_compile_scalar_resid_jac_fn`, `_compile_residual_fn`,
    # `_compile_jacobian_fn`, `_try_power_inversion`, `_try_symbolic_solve`)
    # all use `x_syms` to decide which variable lives at which `x[i]` slot.
    # The genuine block is a STRICT SUBSET of the full unknowns vector, and
    # the strategy's `block_order` returns `unk_idx` ∈ 1..length(genuine_vars).
    # If we compile against the full `x_syms`, those indices clash with the
    # full layout (e.g. unk_idx=3 means "3rd genuine var" but x_mats[3] is
    # a sequential variable's slot). The runtime would silently overwrite
    # the wrong slots and leave others uninitialised at their `ones(...)`
    # warmstart values. Fix: use a genuine-relative `x_syms_genuine` for
    # the genuine block compilation; runtime builds a length-N_genuine
    # sub-vector to feed it. The `genuine_to_full` mapping lets us copy
    # results back into the full x_mats afterwards.
    x_syms_genuine = Dict{Symbol,Int}(v => i for (i, v) in enumerate(genuine_vars))
    genuine_to_full = Int[x_syms[v] for v in genuine_vars]
    _search_log!(:derive, :seq_codegen_scc, length(eq_strs), length(unknowns),
                 time() - _t_step, true; what = label)
    _t_step = time()

    # ── Step 6: strategy detection ───────────────────────────────────────
    if isempty(substituted_genuine) || isempty(genuine_vars)
        # Every var was sequential. No numeric block to solve — runtime just
        # evaluates the seq_step evaluators and we're done.
        return EGMStagePlan(stage, unknowns, seq_steps, seq_step_exprs,
                            genuine_vars, genuine_eq_indices, genuine_to_full,
                            nothing, :sequential_only,
                            nothing, nothing, nothing,
                            nothing, nothing)
    end

    strategy, block_order, scalar_exprs, analytic_expr, block_exprs =
        _detect_strategy(substituted_genuine, genuine_vars,
                          x_syms_genuine, θ_fields, endog_states, env_vars;
                          normalizer = normalizer,
                          param_vals = param_vals,
                          label      = label)
    _search_log!(:derive, :detect_strategy, length(substituted_genuine),
                 length(genuine_vars), time() - _t_step, true; what = label)

    # Compile full-system resid/jac for the strategies that need them at
    # runtime. `:block` needs them because `_block_egm_solve!` slices
    # `R_full[eq_idxs]` and `J_full[eq_idxs, unk_idxs]` for any sub-block
    # whose `block_fns[k]` came back analytic-less (see EGMSolver.jl:469-481).
    # `:joint` runs `vectorized_newton!` over the whole substituted genuine
    # block as one Anderson/Newton solve. `:analytic_joint` and `:triangular`
    # never call them — leave nothing. Use x_syms_genuine so the codegen
    # produces indices into the genuine sub-vector at runtime.
    resid_expr = nothing
    jac_expr   = nothing
    if strategy === :block || strategy === :joint
        resid_expr = _compile_residual_fn(substituted_genuine,
                                          x_syms_genuine, θ_fields,
                                          endog_states, env_vars;
                                          normalizer = normalizer)
        jac_expr   = _compile_jacobian_fn(substituted_genuine, genuine_vars,
                                          x_syms_genuine, θ_fields,
                                          endog_states, env_vars;
                                          normalizer = normalizer)
    end

    return EGMStagePlan(stage, unknowns, seq_steps, seq_step_exprs,
                        genuine_vars, genuine_eq_indices, genuine_to_full,
                        block_order, strategy,
                        resid_expr, jac_expr, analytic_expr,
                        block_exprs, scalar_exprs)
end


# ─────────────────────────────────────────────────────────────────────────────
# _materialize_stage — the cheap half: cook an EGMStagePlan into a live
# EGMStageReduction by `@RuntimeGeneratedFunction`-ing every `Expr` recipe.
# Always runs live (RGF closures are world-age bound); a cache/process hit skips
# _derive_stage_plan and calls this on the rehydrated plan.
# ─────────────────────────────────────────────────────────────────────────────

# Cook one recipe (or pass `nothing` through untouched).
_cook(::Nothing) = nothing
_cook(e::Expr)   = @RuntimeGeneratedFunction(e)

"""
    _materialize_stage(plan::EGMStagePlan) -> EGMStageReduction

Turn a plain-data `EGMStagePlan` into the live `EGMStageReduction` the runtime
consumes. Every `Expr` recipe is `@RuntimeGeneratedFunction`-ed; every plain
field is carried through verbatim. The result is bit-identical to what the old
single-pass `_mtk_compile_stage` produced from the same inputs, because the
recipes were captured at birth (before RGF ever saw them) and RGF caches bodies
by content id (so re-cooking a recipe that was already validate-cooked in derive
is free and yields the same closure).
"""
function _materialize_stage(plan::EGMStagePlan) :: EGMStageReduction
    seq_step_eval_fns = Any[(idx = s.idx, eval_fn = _cook(s.eval_expr))
                            for s in plan.seq_step_exprs]

    block_fns = plan.block_exprs === nothing ? nothing :
                Any[_cook(e) for e in plan.block_exprs]

    scalar_fns = plan.scalar_exprs === nothing ? nothing :
                 Any[(resid_fn = _cook(sf.resid_expr),
                      jac_fn   = _cook(sf.jac_expr),
                      eval_fn  = _cook(sf.eval_expr))
                     for sf in plan.scalar_exprs]

    return EGMStageReduction(plan.stage, plan.unknowns, plan.seq_steps,
                             seq_step_eval_fns,
                             plan.genuine_vars, plan.genuine_eq_idxs,
                             plan.genuine_to_full,
                             plan.block_order, plan.solve_strategy,
                             _cook(plan.resid_expr), _cook(plan.jac_expr),
                             _cook(plan.analytic_expr),
                             block_fns, scalar_fns)
end


# ─────────────────────────────────────────────────────────────────────────────
# _mtk_compile_stage — thin wrapper (materialize ∘ derive). Unchanged signature
# and return type: every caller (N=1 fast path + branching path) is untouched.
# The derive/materialize seam is where the on-disk plan cache (PlanCache.jl)
# splices in, and where a future process-based parallel compile would — both
# cache/ship the plan, then materialize.
# ─────────────────────────────────────────────────────────────────────────────
function _mtk_compile_stage(
    stage       :: Symbol,
    eq_strs     :: Vector{String},
    unknowns    :: Vector{Symbol},
    knowns      :: Set{Symbol},
    x_syms      :: Dict{Symbol,Int},
    θ_fields    :: Dict{Symbol,Symbol},
    endog_states :: Vector{Symbol},
    env_vars     :: Vector{Symbol};
    normalizer   :: Function          = _normalize_egm_ast,
    param_vals   :: Dict{Symbol,Any}  = Dict{Symbol,Any}(),
    label        :: String            = string(stage),
    definitions  :: Vector{Tuple{Symbol,String}} = Tuple{Symbol,String}[],
) :: EGMStageReduction
    # `_maybe_cached_derive` (PlanCache.jl) transparently serves the plan from the
    # on-disk cache when enabled; otherwise it is a direct `_derive_stage_plan`
    # call. Materialize always runs live — RGF closures are world-age bound.
    # The `_SEARCH_CTX` rebind stamps this stage's label onto every search-cost trace record
    # emitted below here (inherited by `_try_symbolic_solve`'s spawned tasks too).
    plan = @with _SEARCH_CTX => (branch = _SEARCH_CTX[].branch, stage = String(label)) begin
        _maybe_cached_derive(stage, eq_strs, unknowns, knowns,
                             x_syms, θ_fields, endog_states, env_vars;
                             normalizer = normalizer,
                             param_vals = param_vals,
                             label      = label,
                             definitions = definitions)
    end
    return _materialize_stage(plan)
end


# ─────────────────────────────────────────────────────────────────────────────
# _resolve_block_basics — pre-compute data shared by all three stages
# ─────────────────────────────────────────────────────────────────────────────

"""
    _resolve_block_basics(block, params, param_names) -> NamedTuple

Pull every per-block quantity each stage needs (policy_var partition, lagrangian
syms, agg_vars, base θ_fields, comp-constraint bound) out into a single
NamedTuple so the per-stage compilers don't each re-derive them. The result
is consumed by `_compile_stage1_n1`, `_compile_stage2_meta_n1`, and
`_compile_stage3_n1`, and by the branching-path compilers.
"""
function _resolve_block_basics(block, params::NamedTuple, param_names::Set{Symbol})
    endog_state      = block.endog_state
    endog_policy_var = block.endog_policy_var
    exog_states      = block.exog_states
    env_var          = block.env_var

    eq_lagrangians   = Symbol[c[2] for c in block.eq_constraints]
    comp_lagrangians = Symbol[c[2] for c in block.comp_constraints]
    has_comp         = !isempty(block.comp_constraints)

    # Exclude *every* endogenous-state policy var, not just the back-compat scalar
    # ESV1 (`endog_policy_var`): for N≥2 the 2nd+ ESVs' policy vars are not free
    # Stage-1/Stage-3 Newton unknowns (their period-`t` choices are the EGM grid or
    # a pinned bound), so including them just seeds dangling, never-written x-vector
    # slots. (`endog_policy_vars` is re-derived a few lines below for the marker loop;
    # this guard mirrors that derivation so it works pre-definition.)
    _all_endog_pols  = hasfield(typeof(block), :endog_policy_vars) ?
                       block.endog_policy_vars : Symbol[endog_policy_var]
    unc_policy_vars  = Symbol[v for v in block.policy_vars if !(v in _all_endog_pols)]
    eq_constraint_strs = String[c[1] for c in block.eq_constraints]

    # `definitions:` — in-system intermediate equations (one unknown + one equation
    # each). Baked into `all_eq_strs` so Stage 1 and the aggregate-var extraction both
    # see them; the stage compilers add `definition_vars` to their unknown sets so the
    # system stays square. MTK tears them (separable → seq_step substituted away;
    # coupled → genuine Newton). Empty when the block declares none.
    definitions     = hasfield(typeof(block), :definitions) ? block.definitions :
                      Tuple{Symbol,String}[]
    definition_vars = Symbol[d[1] for d in definitions]
    definition_strs = String[d[2] for d in definitions]

    all_eq_strs        = String[block.focs..., eq_constraint_strs..., definition_strs...]

    # General-N ESV / env-var vectors, resolved BEFORE θ_fields_base setup
    # (the per-ESV marker registration below loops over them). ParsedHetBlock
    # today carries N=1 scalar fields plus length-1 vector mirrors; consume
    # the vectors here so the new compilers stay N-agnostic.
    endog_states      = hasfield(typeof(block), :endog_states)      ?
                        block.endog_states                          : [endog_state]
    endog_policy_vars = hasfield(typeof(block), :endog_policy_vars) ?
                        block.endog_policy_vars                     : [endog_policy_var]
    env_conds_vec     = hasfield(typeof(block), :env_conds)         ?
                        block.env_conds                             : [(env_var, block.env_cond)]
    env_vars          = Symbol[ec[1] for ec in env_conds_vec]
    env_cond_strs     = String[ec[2] for ec in env_conds_vec]

    # Definition vars are in-system unknowns (solved as seq_steps/genuine), NOT
    # aggregates — exclude them from agg extraction (they appear as LHS of the
    # definition equations now baked into `all_eq_strs`).
    all_lag_syms = Set{Symbol}([eq_lagrangians..., comp_lagrangians..., definition_vars...])
    agg_vars = _extract_aggregate_vars(all_eq_strs, block.policy_vars,
                                        endog_states, exog_states, param_names,
                                        env_vars, all_lag_syms)

    param_syms = collect(param_names)

    # Base θ_fields: shared by Stages 1 and 3, extended per stage. Marker
    # symbols are derived from the actual variable names (matches the
    # normalizers in `_normalize_egm_ast` / `_normalize_envelope_ast`).
    # For the canonical N=1 case (state=:a, env=:Va) the field names below
    # collapse to `:a_next` and `:EVa` — the legacy literals.
    θ_fields_base = Dict{Symbol,Symbol}()
    for p in param_syms;  θ_fields_base[p] = p;   end
    for av in agg_vars;   θ_fields_base[av] = av; end
    for s in exog_states; θ_fields_base[s] = s;   end
    for s in endog_policy_vars
        θ_fields_base[Symbol("_egm_", s, "_next")] = Symbol(s, "_next")
    end
    for v in env_vars
        θ_fields_base[Symbol("_egm_E", v)] = Symbol("E", v)
    end

    # Bound (numeric or symbolic — resolved at value_fn call time).
    bound_val = has_comp ? block.comp_constraints[1][3] : nothing

    # ── General-N comp-constraint metadata ──────────────────────────────────
    # For each comp_constraint k, parse the LHS to identify the pinned
    # variable and the bound. Branching machinery consumes these.
    M = length(block.comp_constraints)
    comp_lag_syms     = Symbol[c[2] for c in block.comp_constraints]
    comp_var_for_k    = Vector{Symbol}(undef, M)
    comp_bound_for_k  = Vector{Any}(undef, M)
    for k in 1:M
        var_k, bnd_k = _parse_comp_expr(block.comp_constraints[k])
        comp_var_for_k[k]   = var_k
        comp_bound_for_k[k] = bnd_k
    end

    # ── Comp-constraint validation ──────────────────────────────────────────
    # Every declared comp_constraint must target an ESV (an endog_policy_var).
    # Non-ESV comps (e.g. `c >= 0`) have no clean branching semantics in this
    # framework — they would either be redundant with the FOCs or break the
    # square-system invariant (see file-header design note D). Reject at
    # compile time with a message pointing at the offending YAML entry.
    for k in 1:M
        var_k = comp_var_for_k[k]
        if !(var_k in endog_policy_vars)
            μ_sym   = comp_lag_syms[k]
            expr_str = block.comp_constraints[k][1]
            helix_error(:HX_BUILD_COMP_NONESV; k, v = var_k,
                        policies = endog_policy_vars, expr = expr_str,
                        mult = μ_sym)
        end
    end

    # Concrete param values fed to `_detect_strategy` so its analytic shortcuts
    # (`_try_power_inversion`, `_try_symbolic_solve`) can substitute numeric
    # constants and find closed forms more aggressively.
    param_vals = Dict{Symbol,Any}(k => v for (k, v) in pairs(params))

    return (; endog_state, endog_policy_var, exog_states, env_var,
              eq_lagrangians, comp_lagrangians, has_comp,
              unc_policy_vars, eq_constraint_strs, all_eq_strs,
              agg_vars, param_syms, θ_fields_base, bound_val,
              param_vals,
              policy_vars = block.policy_vars,
              focs        = block.focs,
              env_cond    = block.env_cond,
              # general-N additions
              endog_states, endog_policy_vars, env_vars, env_cond_strs,
              comp_lag_syms, comp_var_for_k, comp_bound_for_k,
              # `definitions:` (in-system intermediate equations)
              definition_vars, definition_strs)
end


# ─────────────────────────────────────────────────────────────────────────────
# _compile_stage1_n1 — Stage 1 (unconstrained Newton on EGM grid)
# ─────────────────────────────────────────────────────────────────────────────

# The block's `definitions:` as (defined_var, equation) pairs, for
# `_presolve_definitions` (Step 1½ of `_derive_stage_plan`).
_stage_definitions(basics::NamedTuple) =
    Tuple{Symbol,String}[(v, d) for (v, d) in zip(basics.definition_vars, basics.definition_strs)]

"""
    _compile_stage1_n1(basics) -> (reduction::EGMStageReduction, x_syms, unknowns)

Stage 1 N=1 fast-path: solve FOCs ∪ eq_constraints ∪ definitions on the EGM grid.
- Unknowns: `[non_endog_policies..., eq_lagrangians..., definition_vars..., :_egm_a_prev]`
- Knowns  (in θ): params, agg vars, exog grids, `_egm_a_next = a_grid`,
  `_egm_EVa = E_Va`, comp_lagrangians = 0.

Equations are pre-rewritten through `_normalize_egm_ast` inside
`_mtk_compile_stage`, then handed to MTK with `ss_mode=true`. Returns the
`EGMStageReduction` plus the `x_syms` map (used by the value_fn closure
to warm-start Stage 3 unknowns from interpolated Stage 1 outputs).
"""
function _compile_stage1_n1(basics::NamedTuple)
    # `definition_vars` inserted BEFORE the `_egm_<state>_prev` unknown so the
    # endog-state unknown stays last (the closure reads `a_endog = x_stage1[end]`).
    # Their equations are already baked into `basics.all_eq_strs`.
    # The unknown's name is derived from the state name (matches what
    # `_normalize_egm_ast` emits); for the canonical state `a` it collapses to
    # the legacy `:_egm_a_prev`.
    unknowns = Symbol[basics.unc_policy_vars...,
                       basics.eq_lagrangians...,
                       basics.definition_vars...,
                       Symbol("_egm_", basics.endog_state, "_prev")]
    x_syms   = Dict{Symbol,Int}(v => i for (i, v) in enumerate(unknowns))

    θ_fields = copy(basics.θ_fields_base)
    for μ_sym in basics.comp_lagrangians;  θ_fields[μ_sym] = μ_sym;  end

    knowns = Set{Symbol}(keys(θ_fields))

    reduction = _mtk_compile_stage(:stage1, basics.all_eq_strs,
                                    unknowns, knowns,
                                    x_syms, θ_fields,
                                    [basics.endog_state], [basics.env_var];
                                    normalizer = _normalize_egm_ast,
                                    param_vals = basics.param_vals,
                                    label      = "stage1",
                                    definitions = _stage_definitions(basics))
    return (reduction = reduction, x_syms = x_syms, unknowns = unknowns)
end


# ─────────────────────────────────────────────────────────────────────────────
# _compile_stage2_meta_n1 — Stage 2 metadata (interpolation + clamp + recover)
# ─────────────────────────────────────────────────────────────────────────────

"""
    _compile_stage2_meta_n1(basics) -> NamedTuple

Stage 2 N=1 fast-path metadata. Stage 2 is **inversion +
clamp only** — pure column-by-column linear interpolation of Stage 1
outputs from the EGM grid back to the original `a_grid`, with the
savings policy clamped to `bound_val`. Stage 3 then re-solves the full
[non-endog FOCs ∪ envelope ∪ eq_constraints] system at the clamped
a_prime, which by construction reconciles c with the new a_prime via
the budget constraint (no surgical recovery needed).
"""
function _compile_stage2_meta_n1(basics::NamedTuple)
    return (; bound_val     = basics.bound_val,
              bound_var_sym = basics.endog_policy_var,
              has_comp      = basics.has_comp)
end


# ─────────────────────────────────────────────────────────────────────────────
# _compile_stage3_n1 — Stage 3 (envelope determination)
# ─────────────────────────────────────────────────────────────────────────────

"""
    _compile_stage3_n1(basics) -> EGMStageReduction

Stage 3 N=1 fast-path: recover policies + current-period envelope.

Equations: `[non-endog FOCs ∪ envelope_cond ∪ eq_constraints ∪ definitions]`.
The ESV FOC (asset FOC) is **dropped** and **swapped for the envelope
condition**. This keeps the system square (same equation count as Stage
1's `[all FOCs ∪ eq_constraints]`) while recovering `Va_new` instead of
`a_prev`.

Unknowns: `[non_endog_policies..., eq_lagrangians..., definition_vars..., :_egm_Va_new]`.

Knowns (in θ): params, agg vars, exog grids, `_egm_EVa`,
`a_next = a_prime` (clamped from Stage 2), `a_prev = a_grid` (state),
comp_lagrangians (= 0 in the fast-path collapse).

For OneAsset HANK:
- Equations: c-FOC, n-FOC, envelope (`Va = λ·(1+r)`), budget. (4 eqs)
- Unknowns: c, n, λ, Va_new. (4 unknowns)
- The a-FOC `β·Va(+1) + μx = λ` is dropped because it's a backward-
  iteration condition for the lagged envelope, NOT a current-period
  optimality condition. The current-period envelope is `Va = λ·(1+r)`.

Uses `_normalize_envelope_ast` so bare `Va` maps to the unknown
`:_egm_Va_new`. Pre-filters redundant rows so the compiled resid/jac
match the active equation count.
"""
function _compile_stage3_n1(basics::NamedTuple)
    # Equations: non-endog FOCs (skip the ESV FOC) + envelope + eq_constraints.
    non_endog_focs = String[foc for (foc, pv) in zip(basics.focs, basics.policy_vars)
                             if pv != basics.endog_policy_var && !isempty(foc)]
    env_cond_strs  = isempty(basics.env_cond) ? String[] : String[basics.env_cond]
    eq_strs_full   = String[non_endog_focs..., env_cond_strs...,
                            basics.eq_constraint_strs..., basics.definition_strs...]

    # Unknowns: non-ESV policies, eq-lagrangians, definition vars, Va_new.
    # Definition vars go BEFORE the envelope unknown so it stays last
    # (the closure reads `Va_new = x_stage3[va_idx]`). Symbol names are derived
    # from the block's state/env names (matching `_normalize_envelope_ast`);
    # for the canonical `a`/`Va` they collapse to the legacy literals.
    va_new_sym    = Symbol("_egm_", basics.env_var, "_new")
    a_prev_sym    = Symbol("_egm_", basics.endog_state, "_prev")
    n_pol         = length(basics.unc_policy_vars)
    n_eq_lag      = length(basics.eq_lagrangians)
    n_def         = length(basics.definition_vars)
    unknowns_norm = Symbol[basics.unc_policy_vars...,
                            basics.eq_lagrangians...,
                            basics.definition_vars...,
                            va_new_sym]
    va_idx        = n_pol + n_eq_lag + n_def + 1

    # Pre-filter equations whose normalized residual has zero incidence on any
    # unknown — defensive even though the swap-out of the ESV FOC for the
    # envelope keeps the system structurally square.
    A_full      = _build_step5_incidence_matrix(eq_strs_full, unknowns_norm,
                                                 [basics.endog_state], [basics.env_var])
    active_rows = [i for i in 1:size(A_full, 1) if any(@view A_full[i, :])]
    eq_strs     = eq_strs_full[active_rows]

    x_syms = Dict{Symbol,Int}()
    for (i, sym) in enumerate(basics.unc_policy_vars);  x_syms[sym] = i;                       end
    for (i, sym) in enumerate(basics.eq_lagrangians);   x_syms[sym] = n_pol + i;               end
    for (i, sym) in enumerate(basics.definition_vars);  x_syms[sym] = n_pol + n_eq_lag + i;    end
    x_syms[va_new_sym] = va_idx

    θ_fields = copy(basics.θ_fields_base)
    θ_fields[a_prev_sym] = Symbol(basics.endog_policy_var, "_prev") # state ESV at grid
    for μ_sym in basics.comp_lagrangians;  θ_fields[μ_sym] = μ_sym;  end

    knowns = Set{Symbol}(keys(θ_fields))

    return _mtk_compile_stage(:stage3, eq_strs,
                               unknowns_norm, knowns,
                               x_syms, θ_fields,
                               [basics.endog_state], [basics.env_var];
                               normalizer = _normalize_envelope_ast,
                               param_vals = basics.param_vals,
                               label      = "stage3",
                               definitions = _stage_definitions(basics))
end


# ─────────────────────────────────────────────────────────────────────────────
# _compile_branch_n1 — orchestrator for the N=1 fast-path single branch
# ─────────────────────────────────────────────────────────────────────────────

"""
    _compile_branch_n1(block, heterogeneity, params, param_names) -> EGMBranch

Compose Stages 1, 2-meta, and 3 into a single `EGMBranch` for the N=1
fast-path. `binding_pattern` is set to the all-zero BitVector of length
`length(block.comp_constraints)` — for N=1 we skip 2^M branching entirely
and absorb every comp-constraint via the Stage 2 clamp (see design note C
in the file header). The branch's outputs feed directly into
`compile_het_block`'s N=1 closure.

`_compile_branch` is the general version, taking an explicit
`binding_pattern`.
"""
function _compile_branch_n1(block,
                             ::NamedTuple,                  # heterogeneity (consumed at runtime via model.heterogeneity, unused at compile time)
                             params::NamedTuple,
                             param_names::Set{Symbol}) :: EGMBranch
    basics       = _resolve_block_basics(block, params, param_names)
    stage1_pack  = _compile_stage1_n1(basics)
    stage2_meta  = _compile_stage2_meta_n1(basics)
    stage3_red   = _compile_stage3_n1(basics)

    # `binding_pattern` is the all-zero BitVector for the N=1 fast path —
    # every comp-constraint is dispatched via the clamp, not via branch
    # enumeration. (The branching path uses real BitVector patterns.)
    binding_pattern = falses(length(block.comp_constraints))

    branch = EGMBranch(binding_pattern,
                        stage1_pack.reduction,
                        stage2_meta,
                        stage3_red,
                        Ref{Any}(nothing),    # stage1_cache
                        Ref{Any}(nothing))    # stage3_cache

    # Compile-time diagnostic: dump Stage 3's seq_steps + genuine_vars so we
    # can verify the equation-set change (drop ESV FOC, add envelope) actually
    # affected MTK's tearing. If `seq_vars` and `genuine_vars` are identical
    # to what we saw before the fix, the fix was a no-op for MTK's purposes.
    # The per-branch record is LOG-ONLY (HX-RUN-BUILD-BRANCH);
    # the screen shows the single ✓ closer at the compile call site.
    helix_print(:HX_RUN_BUILD_BRANCH;
                strategy = stage3_red.solve_strategy,
                seq = Tuple(s.var for s in stage3_red.seq_steps),
                genuine = Tuple(stage3_red.genuine_vars),
                rhs = Tuple(s.rhs_str for s in stage3_red.seq_steps))

    _debug_compiled_het[] = branch
    return branch
end


# ─────────────────────────────────────────────────────────────────────────────
# General-N stage compilers — branching path
# ─────────────────────────────────────────────────────────────────────────────
#
# These generalize `_compile_stage*_n1` to take a `BranchTopology` describing
# the per-branch partition of ESVs into free/pinned and Lagrangians into
# unknown/zero. The unknowns / θ-knowns sets are assembled from the topology;
# the equation list is invariant across branches.
#
# Today they assume N=1 in their handling of normalizer symbols (`:_egm_a_prev`,
# `:_egm_a_next`, `:_egm_EVa`, `:_egm_Va_new`) — these are the symbols emitted
# by `_normalize_egm_ast` / `_normalize_envelope_ast` for the single-ESV case.
# The branching logic, topology, and unknowns assembly already loop over ESVs
# and lift naturally to N>1 once the AST normalizers learn indexed symbols.
# ─────────────────────────────────────────────────────────────────────────────

"""
    _compile_stage1(basics, topology) -> (reduction, x_syms, unknowns)

Stage 1 (general-N): solve `all_eq_strs = [focs..., eq_constraint_strs..., definition_strs...]` on
either the EGM grid (slack ESVs) or the exog grid (pinned ESVs). Per branch:

- Unknowns =
    [unc_policy_vars...,
     eq_lagrangians...,
     definition_vars...,             # `definitions:` intermediates (one eq each,
                                     # already baked into `all_eq_strs`)
     binding_lag_unknowns...,        # μ_k for k where binding_pattern[k]=true
     free_egm_prev_syms...]          # _egm_<a_i>_prev for each free ESV i

- Knowns (θ_fields):
    base + [μ_k for slack k → 0]
         + [_egm_a_prev → :a_prev]   # iff at least one ESV is pinned in this branch
    Runtime θ.a_next is set to a_grid (free ESV) or bound (pinned ESV);
    runtime θ.a_prev is set to a_grid (state) for pinned ESVs, unused otherwise.

Square-system invariant: #free + #binding = N (since each binding comp pins
exactly one ESV and each ESV is pinned by at most one binding comp under our
restriction), so #unknowns = #non_ESV_pols + #eq_lags + #defs + N = #all_eqs. ✓
"""
function _compile_stage1(basics::NamedTuple, topology::BranchTopology)
    # Per-ESV marker for each free ESV, in `topology.free_esvs` order. The
    # order MUST match the runtime closure's `brt.free_egm_idx_stage1`
    # construction so ENGINE indexes the curvilinear coords correctly in
    # Stage 2 dispatch.
    free_egm_prev_syms = Symbol[]
    for i in topology.free_esvs
        push!(free_egm_prev_syms,
              Symbol("_egm_", basics.endog_policy_vars[i], "_prev"))
    end

    unknowns = Symbol[basics.unc_policy_vars...,
                       basics.eq_lagrangians...,
                       basics.definition_vars...,
                       topology.binding_lag_unknowns...,
                       free_egm_prev_syms...]
    x_syms   = Dict{Symbol,Int}(v => i for (i, v) in enumerate(unknowns))

    θ_fields = copy(basics.θ_fields_base)
    # Slack μ's go to θ as zero-knowns at runtime.
    for μ in topology.slack_lag_zeros;  θ_fields[μ] = μ;  end
    # Pinned ESVs: each pinned ESV's `_egm_<state>_prev` is the exog-grid
    # state (θ-known) — the binding-branch equations reference it. The N=1
    # case collapses to the single legacy `:_egm_a_prev => :a_prev` mapping.
    for i in topology.pinned_esvs
        s = basics.endog_policy_vars[i]
        θ_fields[Symbol("_egm_", s, "_prev")] = Symbol(s, "_prev")
    end

    knowns = Set{Symbol}(keys(θ_fields))

    reduction = _mtk_compile_stage(:stage1, basics.all_eq_strs,
                                    unknowns, knowns,
                                    x_syms, θ_fields,
                                    basics.endog_states, basics.env_vars;
                                    normalizer = _normalize_egm_ast,
                                    param_vals = basics.param_vals,
                                    label      = "stage1",
                                    definitions = _stage_definitions(basics))
    return (reduction = reduction, x_syms = x_syms, unknowns = unknowns)
end


"""
    _compile_stage2_meta(basics, topology) -> NamedTuple

Stage 2 metadata: per-ESV interpolation kernel selector. For each ESV i:
  - free   (i in topology.free_esvs):   kernel = :linear_interp; bound = nothing
  - pinned (i in topology.pinned_esvs): kernel = :no_op;         bound = pinned_bound_per_esv[i]

The runtime closure dispatches on `d_free` (the number of free ESVs in this
branch), which is the dimensionality of the Stage-2 interpolation:
  - d_free = 0  → no-op (all ESVs pinned; outputs = bounds).
  - d_free = 1  → stacked 1D linear interp via `_egm_interpolate!`.
  - d_free = 2  → ENGINE 2D (`_engine_2d!`, extrapolation=:flat).
  - d_free ≥ 3  → deferred (ENGINE n-D not yet implemented).
For N=1 every branch has d_free ∈ {0, 1}; ENGINE is only exercised at N≥2.
"""
function _compile_stage2_meta(basics::NamedTuple, topology::BranchTopology)
    N = length(basics.endog_policy_vars)
    esv_kernel = Vector{Symbol}(undef, N)
    esv_bound  = Vector{Any}(undef, N)
    for i in 1:N
        if i in topology.free_esvs
            esv_kernel[i] = :linear_interp
            esv_bound[i]  = nothing
        else
            esv_kernel[i] = :no_op
            esv_bound[i]  = topology.pinned_bound_per_esv[i]
        end
    end
    d_free = length(topology.free_esvs)
    return (; esv_kernel, esv_bound, d_free,
              free_esvs   = topology.free_esvs,
              pinned_esvs = topology.pinned_esvs)
end


"""
    _compile_stage3(basics, topology) -> EGMStageReduction

Stage 3 (general-N): solve [non-ESV FOCs ∪ envelope_conds ∪ eq_constraints ∪
definitions] on the exog grid for [non_ESV_policies, eq_lagrangians,
definition_vars, Va_new (one per ESV)].

The equation set is INVARIANT across branches — every ESV FOC is dropped and
replaced by an envelope condition for that ESV. What differs between branches
is only the runtime values of the θ-knowns:
  - θ.a_next      — Stage 2 output: interpolated for free ESVs, bound for pinned
  - θ.μ_k         — Stage 1 output for binding k; zero matrix for slack k

`_egm_EVa` is intentionally NOT registered as a θ-known when the block has no
`definitions:` — Stage 3 has no ESV FOC (the only equation that referenced
EVa), so the symbol never appears in the equation list. This is a cleanup pass
over the previous fast-path Stage 3 (which had it as a harmless extra known).
With `definitions:` present the E-knowns are kept (a definition may reference
`<env>(+1)`) and the runtime provides the matrices — fast-path parity.
"""
function _compile_stage3(basics::NamedTuple, topology::BranchTopology)
    N = length(basics.endog_policy_vars)

    # Equations: non-ESV FOCs + envelope_conds (one per ESV) + eq_constraints
    # + `definitions:` (same set as the N=1 fast path's Stage 3).
    non_endog_focs = String[foc for (foc, pv) in zip(basics.focs, basics.policy_vars)
                             if !(pv in basics.endog_policy_vars) && !isempty(foc)]
    env_cond_strs  = String[ec for ec in basics.env_cond_strs if !isempty(ec)]
    eq_strs_full   = String[non_endog_focs..., env_cond_strs...,
                            basics.eq_constraint_strs..., basics.definition_strs...]

    # Unknowns: non-ESV policies + eq_lagrangians + definition vars + per-ESV
    # envelope unknowns `_egm_<env>_new` (one per ESV's env_var). Definition vars
    # go BEFORE the envelope unknowns (fast-path convention); env order matches
    # `basics.env_vars`, which itself follows ESV order from the parser.
    n_pol         = length(basics.unc_policy_vars)
    n_eq_lag      = length(basics.eq_lagrangians)
    n_def         = length(basics.definition_vars)
    env_unknowns  = Symbol[Symbol("_egm_", basics.env_vars[i], "_new") for i in 1:N]
    unknowns_norm = Symbol[basics.unc_policy_vars...,
                            basics.eq_lagrangians...,
                            basics.definition_vars...,
                            env_unknowns...]
    va_idx_first  = n_pol + n_eq_lag + n_def + 1   # first envelope unknown index

    # Pre-filter equations whose normalized residual has zero incidence on any
    # unknown — defensive even though the swap-out of ESV FOCs for envelopes
    # keeps the system structurally square.
    A_full      = _build_step5_incidence_matrix(eq_strs_full, unknowns_norm,
                                                 basics.endog_states, basics.env_vars)
    active_rows = [i for i in 1:size(A_full, 1) if any(@view A_full[i, :])]
    eq_strs     = eq_strs_full[active_rows]

    # ── Step 1½: bake pinned-ESV bound values into the equation strings ─────
    # See `_apply_pin_substitution` (defined above) for full rationale; in
    # short, branches where ESV `a` is pinned (e.g. by `a >= 0` binding) have
    # envelope/FOC equations that still reference `a` as a free symbol. At
    # runtime Stage 2 supplies `θ.a_next = bound`, but symbol-level the
    # downstream symbolic-solve / MTK passes can't see that. Substituting the
    # literal bound NOW collapses χ-cost expressions to θ-known scalars,
    # which `_full_param_simplify` in `_mtk_compile_stage` then
    # folds further, and `solve_for` / `symbolic_solve` can invert in closed
    # form. No-op for the all-slack branch and for any model with no
    # comp_constraints.
    eq_strs = _apply_pin_substitution(eq_strs, topology, basics.endog_policy_vars)
    # The definitions as THIS stage sees them: the pin substitution re-prints
    # every equation, so `_presolve_definitions` must match against the same
    # re-printed strings (else the branch silently leaves them to MTK).
    stage_defs = Tuple{Symbol,String}[
        (v, only(_apply_pin_substitution([d], topology, basics.endog_policy_vars)))
        for (v, d) in _stage_definitions(basics)]

    x_syms = Dict{Symbol,Int}()
    for (i, sym) in enumerate(basics.unc_policy_vars);  x_syms[sym] = i;                       end
    for (i, sym) in enumerate(basics.eq_lagrangians);   x_syms[sym] = n_pol + i;               end
    for (i, sym) in enumerate(basics.definition_vars);  x_syms[sym] = n_pol + n_eq_lag + i;    end
    for i in 1:N
        x_syms[env_unknowns[i]] = va_idx_first + i - 1
    end

    θ_fields = copy(basics.θ_fields_base)
    # Each ESV's `_egm_<state>_prev` is the exog-grid state at Stage 3.
    for s in basics.endog_policy_vars
        θ_fields[Symbol("_egm_", s, "_prev")] = Symbol(s, "_prev")
    end
    # Stage 3 has no ESV FOC → drop every per-env_var EVa-style known — UNLESS the
    # block declares `definitions:`, which may legally reference `<env>(+1)` (the
    # fast path keeps EVa as a θ-known for the same reason); the runtime provides
    # the matching `E<env>` matrices in θ_stage3 only in that case.
    if n_def == 0
        for v in basics.env_vars
            delete!(θ_fields, Symbol("_egm_E", v))
        end
    end
    # All comp lagrangians are θ-knowns at Stage 3 (binding: Stage-1 output;
    # slack: zero matrix). Same θ field name, runtime values differ per branch.
    for μ_sym in basics.comp_lag_syms;  θ_fields[μ_sym] = μ_sym;  end

    knowns = Set{Symbol}(keys(θ_fields))

    return _mtk_compile_stage(:stage3, eq_strs,
                               unknowns_norm, knowns,
                               x_syms, θ_fields,
                               basics.endog_states, basics.env_vars;
                               normalizer = _normalize_envelope_ast,
                               param_vals = basics.param_vals,
                               label      = "stage3",
                               definitions = stage_defs)
end


# ─────────────────────────────────────────────────────────────────────────────
# _compile_branch — produce one EGMBranch from a binding pattern
# ─────────────────────────────────────────────────────────────────────────────

"""
    _compile_branch(block, basics, binding_pattern) -> Union{EGMBranch, Nothing}

Compile one (Stage 1, Stage 2 meta, Stage 3) triple under the given binding
pattern. Returns `nothing` if the resolved BranchTopology is not well-posed
(e.g. two binding comps targeting the same ESV with conflicting bounds) — the
caller filters out nothings before assembling the branches array.
"""
function _compile_branch(block,
                          basics::NamedTuple,
                          binding_pattern::BitVector) :: Union{EGMBranch, Nothing}
    topology = _resolve_branch_topology(basics, binding_pattern)
    topology.well_posed || return nothing

    stage1_pack = _compile_stage1(basics, topology)
    stage2_meta = _compile_stage2_meta(basics, topology)
    stage3_red  = _compile_stage3(basics, topology)

    return EGMBranch(binding_pattern,
                      stage1_pack.reduction,
                      stage2_meta,
                      stage3_red,
                      Ref{Any}(nothing),    # stage1_cache
                      Ref{Any}(nothing))    # stage3_cache
end


# ─────────────────────────────────────────────────────────────────────────────
# _solve_stage_reduction! — runtime strategy dispatch for one EGMStageReduction
# ─────────────────────────────────────────────────────────────────────────────

"""
    _solve_stage_reduction!(red::EGMStageReduction, x_mats, θ, ε; max_iter=30,
                            bounds_full=nothing)
        → (iters, max_r, status)

Dispatch on `red.solve_strategy` and run the matching solver from EGMSolver.jl
in place on `x_mats`. Pulls solver fields (resid/jac, block order, analytic
fn, scalar fns) from a single `EGMStageReduction` and switches on strategy
(`:analytic_joint`, `:triangular`, `:block`, `:joint`; `:sequential_only` has
no numeric block). Then runs the seq_step evaluators. `bounds_full` (box
bounds per full x-slot) is passed to the `:block` solver only. Used
identically for Stage 1 and Stage 3.
"""
function _solve_stage_reduction!(red::EGMStageReduction,
                                  x_mats::Vector{<:AbstractMatrix},
                                  θ::NamedTuple,
                                  ε::Float64;
                                  max_iter::Int = 30,
                                  bounds_full::Union{Nothing, AbstractVector} = nothing)
    # ── Step 1: solve the genuine block on a sub-vector ──────────────────
    # The genuine block was compiled against `x_syms_genuine` (indices
    # 1..length(genuine_vars)), so we feed it a sub-vector pulled from
    # x_mats at the genuine_to_full indices. After the solve, copy the
    # updated values back into x_mats.
    result = if red.solve_strategy === :sequential_only
        (0, zero(eltype(x_mats[1])), :converged)
    else
        x_genuine = Vector{eltype(x_mats)}(undef, length(red.genuine_to_full))
        for (i, full_idx) in enumerate(red.genuine_to_full)
            x_genuine[i] = x_mats[full_idx]
        end

        # TEMP DIAGNOSTIC (jac-check) — snapshot (red metadata, cold genuine
        # x-vector, θ) before the solve mutates x_genuine. Capped at 64 entries.
        # REMOVE with the rest of the jac-check scaffolding.
        if _debug_stage_solves[] !== nothing && length(_debug_stage_solves[]) < 64
            push!(_debug_stage_solves[], (
                stage        = red.stage,
                strategy     = red.solve_strategy,
                genuine_vars = red.genuine_vars,
                block_order  = red.block_order,
                x_in         = deepcopy(x_genuine),
                θ            = deepcopy(θ),
            ))
        end

        sub_result = if red.solve_strategy === :analytic_joint
            out = red.analytic_fn(x_genuine, θ)
            for i in eachindex(x_genuine);  x_genuine[i] = out[i];  end
            (0, zero(eltype(x_genuine[1])), :converged)
        elseif red.solve_strategy === :triangular
            _sequential_egm_solve!(x_genuine, red.block_order,
                                    red.scalar_fns, θ;
                                    ftol = ε, max_iter = max_iter)
        elseif red.solve_strategy === :block
            _block_egm_solve!(x_genuine, red.block_order,
                               red.resid_fn, red.jac_fn, θ;
                               block_fns = red.block_fns,
                               bounds_per_var = bounds_full === nothing ? nothing :
                                                bounds_full[red.genuine_to_full],
                               ftol = ε, max_iter = max_iter)
        else  # :joint
            _anderson_egm_solve!(x_genuine, red.resid_fn, θ;
                                  ftol = ε, max_iter = max_iter)
        end

        for (i, full_idx) in enumerate(red.genuine_to_full)
            x_mats[full_idx] = x_genuine[i]
        end
        sub_result
    end

    # ── Step 2: evaluate seq_step RHSs to populate sequential x slots ────
    # Each evaluator reads from full x_mats — earlier seq_vars and any
    # genuine vars referenced by its (unresolved) RHS. By the time we get
    # here, the genuine block's outputs are already in x_mats, so seq_evals
    # see consistent values.
    for sc in red.seq_step_eval_fns
        x_mats[sc.idx] = sc.eval_fn(x_mats, θ)
    end

    return result
end


# ─────────────────────────────────────────────────────────────────────────────
# Per-ESV grid broadcast helper
# ─────────────────────────────────────────────────────────────────────────────

"""
    _build_esv_broadcast_mat(grid, dim_sizes, axis, n_e, TF) -> Matrix{TF}

Build a `(prod(dim_sizes), n_e)` matrix where ESV `axis`'s grid value is
broadcast across the cell axis (column-major over the endog dims, then
exog). For N=1 this collapses to `TF.(repeat(grid, 1, n_e))` — byte-
identical to the singular `a_grid_mat`.

Construction: build an ND array of shape `(dim_sizes..., n_e)` and fill
via broadcast from a reshaped grid view (length `dim_sizes[axis]` along
`axis`, length 1 elsewhere). Then reshape to `(prod, n_e)` for the
solver's 2D contract.

Example (N=2, dim_sizes=[n_b, n_a]):
- `axis=1` (b varies fastest): `flat[k, ie] = grid[mod(k-1, n_b)+1]`.
- `axis=2` (a varies slower):  `flat[k, ie] = grid[div(k-1, n_b)+1]`.
"""
function _build_esv_broadcast_mat(grid::AbstractVector, dim_sizes::Vector{Int},
                                    axis::Int, n_e::Int, ::Type{TF}) where {TF}
    N = length(dim_sizes)
    @assert 1 <= axis <= N "axis $axis out of range for $N endog dims"
    reshape_dims = ntuple(k -> k == axis ? dim_sizes[axis] : 1, N + 1)
    g_reshaped   = reshape(TF.(grid), reshape_dims)
    target_shape = (dim_sizes..., n_e)
    result       = Array{TF}(undef, target_shape...)
    result      .= g_reshaped
    return reshape(result, prod(dim_sizes), n_e)
end

"""
    _build_endog_grid_mats(grids, dim_sizes, state_names, n_e, TF)
        -> NamedTuple{state_names}

Build the per-ESV broadcast matrices keyed by state name. Each entry is
a `(prod(dim_sizes), n_e)` matrix produced by `_build_esv_broadcast_mat`.
"""
function _build_endog_grid_mats(grids::Vector, dim_sizes::Vector{Int},
                                  state_names::Tuple{Vararg{Symbol}},
                                  n_e::Int, ::Type{TF}) where {TF}
    N = length(dim_sizes)
    @assert length(grids) == N == length(state_names) "grids/sizes/names length mismatch"
    return NamedTuple{state_names}(Tuple(
        _build_esv_broadcast_mat(grids[i], dim_sizes, i, n_e, TF) for i in 1:N))
end


# ─────────────────────────────────────────────────────────────────────────────
# Per-branch runtime executor — branching path
# ─────────────────────────────────────────────────────────────────────────────

# A marginal value must be positive and finite; where the "keep holdings" guess
# leaves no resources (non-positive consumption) use the largest valid value in
# that matrix (scarce resources = high marginal value). In place; returns `m`.
function _positive_finite!(m::AbstractMatrix)
    ok  = filter(v -> isfinite(v) && v > 0, m)
    cap = isempty(ok) ? one(eltype(m)) : maximum(ok)
    @inbounds for i in eachindex(m)
        (isfinite(m[i]) && m[i] > 0) || (m[i] = cap)
    end
    return m
end

"""
    _pin_expectation(EV, brt, ctx) -> Matrix

The expectation matrix `EV` (cells × exogenous states) as a branch with pinned
ESVs must read it. `EV` = E[V'] is indexed by TOMORROW's endogenous state. On a
free ESV axis the Stage-1 cell index is tomorrow's choice (the EGM trick), so
the cell's own entry is right; on a PINNED axis tomorrow's value is the bound
while the cell index is TODAY's state (`<state>_prev`) — so E[V'] must be read
at the bound, the same value for every cell along that axis. E.g. two-asset
branch [a free, b binds]: cell (b(-1) = b_i, a' = a_j) uses E[V'(b_min, a_j)],
not E[V'(b_i, a_j)] (shade-econ's liquid-constrained step: `W[:, 0:1, :]`).
A bound between gridpoints is read by linear interpolation along that axis;
a bound outside the grid is an error. No pinned ESV ⇒ `EV` unchanged.
"""
function _pin_expectation(EV::AbstractMatrix, brt, ctx)
    isempty(brt.pinned_esvs) && return EV
    dims = Tuple(ctx.endog_dim_sizes)
    n_e  = size(EV, 2)
    A    = reshape(EV, dims..., n_e)
    for i in brt.pinned_esvs
        bnd  = brt.pinned_bound_per_esv[i]
        bval = bnd isa Symbol ? Float64(getfield(ctx.params_local, bnd)) : Float64(bnd)
        g    = ctx.endog_grids[i]
        tol  = 1e-12 * max(1.0, abs(g[1]), abs(g[end]))
        (g[1] - tol <= bval <= g[end] + tol) ||
            error("_pin_expectation: the bound $bval of endogenous state $i lies outside its grid [$(g[1]), $(g[end])]")
        j  = clamp(searchsortedlast(g, bval), 1, length(g) - 1)
        w  = clamp((bval - g[j]) / (g[j + 1] - g[j]), 0.0, 1.0)
        sl = iszero(w) ? selectdim(A, i, j:j) :
                         (1 - w) .* selectdim(A, i, j:j) .+ w .* selectdim(A, i, j+1:j+1)
        A  = repeat(sl, ntuple(k -> k == i ? dims[i] : 1, length(dims) + 1)...)
    end
    return reshape(A, size(EV))
end

"""
    _branch_invalid_cells(x_stage1, brt, endog_dim_sizes, n_e) -> AbstractMatrix{Bool}

Cells (endogenous cells × exog, as `x_stage1`) where a branch's Stage-1 output is
unusable: every cell of an interpolation unit that holds a non-finite value in any
Stage-1 unknown, or whose free-ESV knots are not sorted along their axis. The unit
is a fibre (fixed pinned coordinates and exog index, the whole free axis) in a
branch with pinned ESVs and one free ESV, else the exog column — see
`_run_branch_runtime!`.
"""
function _branch_invalid_cells(x_stage1, brt, endog_dim_sizes, n_e)
    endog_nd_shape = (endog_dim_sizes..., n_e)
    bad_nd = fill(false, endog_nd_shape...)
    @inbounds for k in 1:brt.k_stage1
        m = x_stage1[k]
        for c in eachindex(m)
            isfinite(m[c]) || (bad_nd[c] = true)
        end
    end
    # Non-monotone free-ESV endogenous gridpoint (along its own axis) also
    # invalidates its unit — interpolation knots must be sorted. For N=1 this
    # reduces to "each exog column of a_endog is sorted"; for N≥2 it checks each
    # per-axis fibre at fixed other-endog coords and exog index.
    sel_buf = Vector{Any}(undef, brt.n_endog + 1)
    for (p, i_free) in enumerate(brt.free_egm_idx_stage1)
        endog_nd   = reshape(x_stage1[i_free], endog_nd_shape...)
        free_axis  = brt.free_esvs[p]
        other_dims = Tuple(d for d in 1:brt.n_endog if d != free_axis)
        for idx in Iterators.product((1:endog_dim_sizes[d] for d in other_dims)..., 1:n_e)
            for d in 1:brt.n_endog
                sel_buf[d] = d == free_axis ? Colon() : idx[findfirst(==(d), other_dims)]
            end
            sel_buf[brt.n_endog + 1] = idx[end]
            fibre = view(bad_nd, sel_buf...)
            any(fibre) && continue                 # already invalid; skip the work
            issorted(@view endog_nd[sel_buf...]) || (fibre .= true)
        end
    end
    if brt.d_free == 1 && !isempty(brt.pinned_esvs)
        bad_nd .= any(bad_nd; dims = brt.free_esvs[1])      # the whole fibre
    else
        for j in 1:n_e
            col = selectdim(bad_nd, brt.n_endog + 1, j)
            any(col) && (col .= true)                       # the whole column
        end
    end
    return reshape(bad_nd, :, n_e)
end

"""
    _pinned_prev_at(brt, ctx, s) -> NamedTuple

Every pinned ESV's `<state>_prev` Stage-1 θ-field at bound + s·(grid − bound):
s = 0 puts every cell on the bound row of each pinned axis, s = 1 is the real
grid. The path of the cold Stage-1 continuation in `_run_branch_runtime!`.
"""
function _pinned_prev_at(brt, ctx, s::Real)
    pairs = map(brt.pinned_esvs) do i
        bnd  = brt.pinned_bound_per_esv[i]
        bval = bnd isa Symbol ? Float64(getfield(ctx.params_local, bnd)) : Float64(bnd)
        g    = ctx.endog_grid_mats[i]
        Symbol(brt.endog_policy_vars[i], "_prev") => bval .+ s .* (g .- bval)
    end
    return NamedTuple{Tuple(first.(pairs))}(Tuple(last.(pairs)))
end

"""
    _run_branch_runtime!(branch, brt, ctx) -> NamedTuple

Run Stages 1 → 2 → 3 for ONE branch. Returns a per-branch result
NamedTuple keyed by `(env_vars..., policy_vars..., comp_lag_syms...,
:__extrap__)`, where `__extrap__` is the per-cell out-of-domain mask, or
`nothing` when every interpolation unit of the branch is invalid. Stage 4
(`_select_branch_outputs`) consumes this to do per-cell KKT-feasibility
selection across all 2^M branches.

`brt` is a per-branch runtime metadata bundle (built once at closure-build
time) that captures everything needed to dispatch correctly: which Stage 1
unknowns hold the EGM x-axis vs. binding μ's, which ESVs are free vs. pinned
in this branch, which slack μ's go to θ as zero matrices, etc. `ctx` holds
the call-time runtime state (TF, params, agg/exog values, E_V_per_env, grids, ε_egm).
"""
function _run_branch_runtime!(branch::EGMBranch, brt::NamedTuple, ctx::NamedTuple)
    TF     = ctx.TF
    n_a    = ctx.n_a
    n_e    = ctx.n_e

    stage1_red = branch.stage1
    stage3_red = branch.stage3

    # ── Stage 1 θ assembly ────────────────────────────────────────────────
    # Slack μ_k go to θ as zero matrices. Binding μ_k stay as Stage 1
    # unknowns and are NOT in θ. Per-ESV θ-fields (per-ESV grid broadcasts
    # from `ctx.endog_grid_mats[i]`, keyed by ESV index; for N=1 collapses to
    # the legacy singular `a_grid_mat`):
    #   `<state>_next` = ctx.endog_grid_mats[i] (free ESV) or bound (pinned).
    #   `<state>_prev` = ctx.endog_grid_mats[i] (only registered for pinned ESVs).
    # Per-env-var θ-field:
    #   `E<env>` = expected envelope value, one matrix per env_var from
    #              `ctx.E_V_per_env[v]` (2026-05-17).
    # For state=:a env=:Va these collapse to `:a_next`, `:a_prev`, `:EVa` —
    # the legacy literals — so N=1 parity holds.
    slack_zeros_nt = if isempty(brt.slack_lag_zeros)
        NamedTuple()
    else
        NamedTuple{Tuple(brt.slack_lag_zeros)}(
            ntuple(_ -> zeros(TF, n_a, n_e), length(brt.slack_lag_zeros)))
    end

    # Per-ESV `<state>_next` field. Free ESVs get the ESV's own grid broadcast
    # (`ctx.endog_grid_mats[i]`); pinned ESVs get a
    # constant-bound matrix. For N=1 this collapses to the legacy single
    # `a_grid_mat` since `endog_grid_mats[1]` is identical.
    a_next_pairs = Vector{Pair{Symbol, Matrix{TF}}}(undef, brt.n_endog)
    for i in 1:brt.n_endog
        s = brt.endog_policy_vars[i]
        if i in brt.pinned_esvs
            b_val = brt.pinned_bound_per_esv[i]
            b_num = b_val isa Symbol ? TF(getfield(ctx.params_local, b_val)) : TF(b_val)
            a_next_pairs[i] = Symbol(s, "_next") => fill(b_num, n_a, n_e)
        else
            a_next_pairs[i] = Symbol(s, "_next") => ctx.endog_grid_mats[i]
        end
    end
    a_next_nt = NamedTuple{Tuple(p.first for p in a_next_pairs)}(
                              Tuple(p.second for p in a_next_pairs))

    # Per-env-var `E<env>` field — each env_var gets its OWN E[V_next] matrix
    # from `ctx.E_V_per_env`, computed in the value_fn closure as
    # `value_next[v] · Π_exog'` per env_var. (Until 2026-05-17 this looked up
    # a single ctx.E_Va broadcast to every env_var slot, silently making
    # `E[Vb_next] ≡ E[Va_next]` for N≥2 — the absorbing-class bug.)
    # On a PINNED axis the cell index is today's state (`<state>_prev`), while
    # E[V'] is indexed by tomorrow's: read it at the bound there (free axes keep
    # the cell's own index — tomorrow's choice, the EGM trick).
    EVa_pairs = [Symbol("E", v) => _pin_expectation(TF.(ctx.E_V_per_env[v]), brt, ctx)
                 for v in brt.env_vars]
    EVa_nt    = NamedTuple{Tuple(p.first for p in EVa_pairs)}(
                              Tuple(p.second for p in EVa_pairs))

    # Per-pinned-ESV `<state>_prev` field (only when at least one ESV is pinned;
    # the binding-branch equations reference it as a known). Each pinned ESV
    # gets its OWN grid broadcast.
    a_prev_nt = if isempty(brt.pinned_esvs)
        NamedTuple()
    else
        a_prev_pairs = [Symbol(brt.endog_policy_vars[i], "_prev") => ctx.endog_grid_mats[i]
                        for i in brt.pinned_esvs]
        NamedTuple{Tuple(p.first for p in a_prev_pairs)}(
                       Tuple(p.second for p in a_prev_pairs))
    end

    θ_stage1 = merge(ctx.params_local, ctx.agg_nt, ctx.exog_nt,
                     EVa_nt, a_next_nt, a_prev_nt, slack_zeros_nt,
                     (__scope__ = ctx.uf_scope, __strict__ = nothing))

    # ── Stage 1 warm-start ────────────────────────────────────────────────
    # Warm: previous converged Stage-1 solution (cache). Cold: `ones`, except
    # each free ESV's *endogenous-gridpoint* slot is seeded with that ESV's grid
    # ("no-adjustment" guess `a_endog ≈ a_grid`). For branches whose Stage-1 is
    # iterative (the χ-cost FOC Newton), this is far closer to the solution than
    # `ones` *and* keeps the Newton out of the pole at `a_endog ≈ 0`, where the
    # rational FOC sign-flips and the iteration runs away to ±∞. On analytic
    # Stage-1 branches (e.g. one-asset CRRA) these slots are overwritten before
    # use, so this is a no-op there — no parity impact.
    cache = branch.stage1_cache
    warm  = cache[] !== nothing &&
            eltype(cache[][1]) == Float64 &&
            size(cache[][1]) == (n_a, n_e) &&
            length(cache[]) == brt.k_stage1
    x_stage1 = if warm
        [TF.(m) for m in cache[]]
    else
        x0 = [ones(TF, n_a, n_e) for _ in 1:brt.k_stage1]
        for p in eachindex(brt.free_esvs)
            x0[brt.free_egm_idx_stage1[p]] = copy(TF.(ctx.endog_grid_mats[brt.free_esvs[p]]))
        end
        x0
    end

    # ── Stage 1 solve ─────────────────────────────────────────────────────
    # Box each free ESV's endogenous gridpoint to [grid_min, grid_max + 1000·span]:
    #   • grid_min is the ESV's economic floor (a state can't fall below it) and
    #     keeps the χ-adjustment-cost FOC off its `(1+r)·a_prev + χ0 = 0` pole.
    #   • The endogenous gridpoint can legitimately overshoot grid_max (Stage 2
    #     flat-extrapolates) — but only by O(grid span); a runaway to 1e100+ is the
    #     Newton chasing a spurious "solution at infinity" on cells whose FOC has no
    #     interior root at the current (cold-start) E_Va: as `a_prev → ∞`,
    #     `λ = c^(-σ) → 0`, so the residual plateaus and Newton with a vanishing
    #     Jacobian diverges, unmasked by the *global* Armijo because those cells'
    #     residual is small once `a_prev` is huge. The cap (1000× the grid span past
    #     grid_max — vastly beyond any real solution) keeps `c`, `λ`, and the χ-cost
    #     ratio `d/D` finite; a hard `+∞` lets `a_prev` overflow to `Inf`, whereupon
    #     `d/D = Inf/Inf = NaN` poisons the analytic μ-blocks downstream. Capped cells
    #     get garbage-but-finite Stage-1 output that Stage 4's KKT branch selection
    #     discards (their μ comes out wrong-signed).
    # Every other Stage-1 unknown (policies, multipliers, eq-lagrangians) is left
    # unbounded — combined with the damped step inside `vectorized_newton!`, that is
    # enough to keep cold-start (`E_Va ≡ 1`, un-calibrated aggregates) iterations finite.
    bounds_stage1 = Tuple{Float64,Float64}[(-Inf, Inf) for _ in 1:brt.k_stage1]
    for (p, slot) in enumerate(brt.free_egm_idx_stage1)
        g_p   = ctx.endog_grids[brt.free_esvs[p]]
        g_lo  = Float64(minimum(g_p))
        g_hi  = Float64(maximum(g_p))
        g_cap = g_hi + 1000.0 * max(g_hi - g_lo, 1.0)
        bounds_stage1[slot] = (g_lo, g_cap)
    end
    # st1_status (:converged / :diverged) is intentionally ignored now: a solve
    # that "diverged" but left finite, monotone columns is still usable, and one
    # that converged may still have a non-finite column (leaky terminal age). The
    # per-column validity scan below is the authoritative usability test.
    _t_s1 = _sweep_now()
    # Cold start on a branch that pins at least one ESV and leaves at least one
    # free: the cold seed ("no adjustment", each free ESV's endogenous gridpoint =
    # its grid) is near the root only on the bound row of the pinned axes. There
    # `<state>_prev` = bound = `<state>_next`: the household neither adds to nor
    # draws down the pinned asset, so it has nothing to move into the free one.
    # Above that row it holds wealth in the pinned asset that must go somewhere,
    # and the free asset's root moves away from the seed — in the two-asset [0,1]
    # branch, toward the χ-cost pole, which a cold Newton from the seed never
    # reaches (2026-09-27). So walk there: solve with every pinned `<state>_prev`
    # at bound + s·(grid − bound) (`_pinned_prev_at`), s from 0 to 1, each solve
    # warm-started from the last. No pinned ESV: no axis to walk along. No free
    # ESV: no endogenous gridpoint to seed.
    # Adaptive step, from 1/8: a solve that ends above √ε_egm is undone and the
    # step halved (the line search is common to all cells, so one cell whose root
    # moved too far freezes the rest — a fixed 1/10 step froze at 1.6e2 on its
    # first step, 1/20 tracked the warm solution to 5e-10); a success doubles it.
    # √ε_egm, not ε_egm: an intermediate point only seeds the next step, and the
    # roundoff floor of these residuals (~1e-11) sits above ε_egm (~1e-13); the
    # solve below still runs to ε_egm. Below a 1/1024 step, stop and let that
    # solve take over from the last good point.
    if !warm && !isempty(brt.pinned_esvs) && !isempty(brt.free_esvs)
        s_ok, Δs = 0.0, 1.0 / 8       # last accepted point, next step (not `s`: a
        x_good   = nothing             # loop above binds `s` to a Symbol)
        for _ in 1:64
            s_try = x_good === nothing ? 0.0 : min(s_ok + Δs, 1.0)
            res_s = _solve_stage_reduction!(stage1_red, x_stage1,
                                            merge(θ_stage1, _pinned_prev_at(brt, ctx, s_try)),
                                            ctx.ε_egm; bounds_full = bounds_stage1)
            ok = res_s[3] === :converged && res_s[2] <= sqrt(ctx.ε_egm)
            if ok || x_good === nothing           # s = 0 is kept either way
                s_ok, x_good = s_try, [copy(m) for m in x_stage1]
                s_ok >= 1.0 && break
                ok && s_ok > 0 && (Δs *= 2)
            else
                for k in eachindex(x_stage1); x_stage1[k] = copy(x_good[k]); end
                Δs /= 2
                Δs < 1.0 / 1024 && break
            end
        end
    end
    _solve_stage_reduction!(stage1_red, x_stage1, θ_stage1, ctx.ε_egm;
                            bounds_full = bounds_stage1)
    _rec_sweep!(:stage1_solve, _t_s1)

    # ── Per-unit branch validity (replaces the former wholesale throw) ────────
    # A branch can fail to produce a usable Stage-1 solution on SOME exogenous
    # columns (or rows of a pinned axis) while staying well-posed on others. The canonical case is a leaky
    # (OLG) terminal age: the slack (unconstrained-Euler) branch inverts
    # c = (s·β·E[Va'])^(-1/σ) with E[Va']=0 on the terminal column ⇒ c=∞ ⇒
    # endogenous gridpoint = ∞ there, while the working-age columns are finite
    # and well-posed. Throwing wholesale (the old behaviour) discarded the GOOD
    # columns too and took down the entire value_fn. Instead we invalidate the
    # branch per interpolation unit (below) and let the per-cell KKT selector
    # fall back, at the invalid cells, to a branch that IS valid there (the
    # binding a'=a_min branch).
    #
    # Granularity is the INTERPOLATION UNIT, not the cell: the free-ESV
    # endogenous gridpoint is the interpolation KNOT axis, so one non-finite (or
    # non-monotone) knot corrupts every cell interpolated from it, and no cell of
    # that unit is trustworthy for this branch. The unit is
    #   • a FIBRE — fixed pinned coordinates and exog index, the whole free axis —
    #     in a mixed branch with one free ESV: Stage 2 interpolates each fibre on
    #     its own, so a bad knot in one row of the pinned axis says nothing about
    #     the others. (Two-asset [a free, b binds]: one b(-1) row near the χ-cost
    #     pole failing on a transition path used to drop its whole e-column —
    #     3,500 cells — and made the residual jump 25× between two nearby paths,
    #     2026-09-28.)
    #   • the exog COLUMN otherwise: N = 1 (the fibre IS the column), two free
    #     ESVs (one 2-D interpolation per column), no free ESV.
    # The KKT *selection* downstream stays per-cell — this layer only marks which
    # (branch, cell) pairs it may draw from. (This also subsumes the old
    # `:diverged` hard-bail: a divergence that leaves finite, monotone units is
    # usable — matching the design that "garbage-but-finite Stage-1 output is
    # discarded by KKT".)
    bad = _branch_invalid_cells(x_stage1, brt, ctx.endog_dim_sizes, n_e)

    # Every unit invalid ⇒ the branch is unusable everywhere; return `nothing`
    # so the KKT selector skips it (existing `br === nothing` path).
    if all(bad)
        helix_warn(:HX_SS_BRANCH_NOCOL; maxlog = 4,
                   pattern = collect(branch.binding_pattern))
        return nothing
    end

    # Sanitize invalid units so Stage 2 interpolation / Stage 3 solve run on
    # finite, monotone data (their outputs are overwritten with NaN at assembly,
    # so the sanitized values are immaterial — they only keep the numerics
    # finite). Knot axes (free-ESV endogenous gridpoints) reset to the ESV grid
    # (sorted along every unit); all other slots' non-finite cells → 1.0.
    if any(bad)
        free_slots = Set(brt.free_egm_idx_stage1)
        for k in 1:brt.k_stage1
            m = x_stage1[k]
            if k in free_slots
                p          = findfirst(==(k), brt.free_egm_idx_stage1)
                grid_bcast = ctx.endog_grid_mats[brt.free_esvs[p]]
                @inbounds for c in eachindex(m)
                    bad[c] && (m[c] = TF(grid_bcast[c]))
                end
            else
                @inbounds for c in eachindex(m)
                    (bad[c] && !isfinite(m[c])) && (m[c] = one(TF))
                end
            end
        end
    end
    cache[] = _cache_primal(x_stage1)

    _t_s2 = _sweep_now()
    # ── Stage 2: unified slice-and-stack interpolation dispatch ───────────
    # One ND reshape, then dispatch on `d_free`
    # using the same architectural pattern across all d_free ≤ 2 cases.
    # Per-branch contract: produce `a_prime_per_esv[i]` for each ESV i, plus
    # interpolated copies of every Stage 1 output (warm-starts for Stage 3).
    #
    # Architecture:
    #   1. Reshape each Stage-1 output to ND: (n_d1, n_d2, …, n_dN, n_e).
    #   2. Dispatch on d_free:
    #      d_free == 0 → ND copy (Stage 1 outputs already on exog grid since
    #                    Stage 1 used `_prev = grid` for every pinned ESV).
    #      d_free == 1 → permute free axis to position 1, batch-call
    #                    `_egm_interpolate!` over (pinned coords × exog)
    #                    columns, permute back. Free-ESV slot is replaced by
    #                    the free ESV's grid broadcast as the interp target.
    #      d_free == 2 → loop over (pinned coords × exog) slices, calling
    #                    `_engine_2d!` per slice. Free-ESV slots are replaced
    #                    by the 2D grid broadcasts of the free ESVs' grids.
    #      d_free ≥ 3  → ENGINE n-D, deferred.
    #   3. Reshape ND outputs back to (n_a, n_e) for Stage 3 consumption.
    #   4. Build `a_prime_per_esv`: free ESVs from interp output, pinned ESVs
    #      filled with the bound value.
    #
    # Naming: free axes are dim positions in `brt.free_esvs` (in original
    # ESV order); pinned axes in `brt.pinned_esvs`. Sliced free axes appear
    # in their original dim order, which is what `view(A, colons...)` returns.
    #
    # Performance: `permutedims` and `repeat` allocations are accepted for
    # correctness-first; refinement is later work.
    stage1_warmstart_for_stage3 = Vector{Matrix{TF}}(undef, brt.k_stage1)
    a_prime_per_esv             = Vector{Matrix{TF}}(undef, brt.n_endog)

    nd_shape    = (ctx.endog_dim_sizes..., n_e)
    x_stage1_nd = [reshape(m, nd_shape...) for m in x_stage1]
    out_nd      = Vector{Any}(undef, brt.k_stage1)
    # Per-cell OUT-OF-DOMAIN mask: true where Stage 2 had to `:flat`-extrapolate,
    # i.e. the query state lies outside this branch's Stage-1 knot hull, so this
    # branch has no solution there (canonically: a constrained household queried
    # on the unconstrained branch). Values stay finite (clamped) so the Stage-3
    # solve and its per-column finiteness scan are unaffected; the mask is read
    # ONLY by the per-cell KKT selector in `_select_branch_outputs`.
    extrap_nd   = fill(false, nd_shape...)   # Array{Bool}, not BitArray: the
    # `d_free == 1` path reassigns it from `permutedims`, and a consistent element
    # container keeps this local concretely typed.

    if brt.d_free == 0
        # All ESVs pinned. ND copy preserves the existing Float64-cast
        # semantics from Stage 1 (matches the legacy `copy(x_stage1[k])`).
        for k in 1:brt.k_stage1
            out_nd[k] = copy(x_stage1_nd[k])
        end

    elseif brt.d_free == 1
        # Permute free axis to position 1, batch-interp over all other
        # (pinned coords × exog) columns, then permute back.
        free_axis        = brt.free_esvs[1]
        free_idx         = brt.free_egm_idx_stage1[1]
        other_endog_axes = filter(d -> d != free_axis, 1:brt.n_endog)
        perm             = (free_axis, other_endog_axes..., brt.n_endog + 1)
        inv_perm         = invperm(perm)

        n_free  = ctx.endog_dim_sizes[free_axis]
        n_other = brt.n_endog == 1 ? n_e :
                  prod(ctx.endog_dim_sizes[d] for d in other_endog_axes) * n_e

        # Permute and flatten each Stage-1 output to (n_free, n_other).
        x_stacked = [reshape(permutedims(x_stage1_nd[k], perm), n_free, n_other)
                     for k in 1:brt.k_stage1]

        # Free ESV's grid as the interp target — broadcast to (n_free, n_other).
        free_grid       = TF.(ctx.endog_grids[free_axis])
        free_grid_bcast = repeat(free_grid, 1, n_other)

        # Substitute the free-ESV slot's input with the grid broadcast so the
        # interp recovers a_prime rather than a self-mapped identity.
        in_mats  = Vector{Matrix{TF}}(undef, brt.k_stage1)
        out_mats = Vector{Matrix{TF}}(undef, brt.k_stage1)
        for k in 1:brt.k_stage1
            in_mats[k]  = (k == free_idx) ? free_grid_bcast : x_stacked[k]
            out_mats[k] = Matrix{TF}(undef, n_free, n_other)
        end

        a_endog_perm = x_stacked[free_idx]
        _egm_interpolate!(out_mats, in_mats, a_endog_perm, free_grid)

        # Reshape and permute back to ND.
        permuted_shape = (n_free,
                          ntuple(j -> ctx.endog_dim_sizes[other_endog_axes[j]],
                                 length(other_endog_axes))...,
                          n_e)
        for k in 1:brt.k_stage1
            out_nd[k] = permutedims(reshape(out_mats[k], permuted_shape...), inv_perm)
        end

        # Out-of-domain mask: `_egm_interpolate!` clamps outside the knot range.
        ex_stacked = Matrix{Bool}(undef, n_free, n_other)
        @inbounds for c in 1:n_other, i in 1:n_free
            ex_stacked[i, c] = _engine_1d_extrapolated(view(a_endog_perm, :, c), free_grid[i])
        end
        extrap_nd = permutedims(reshape(ex_stacked, permuted_shape...), inv_perm)

    elseif brt.d_free == 2
        # Loop over (pinned coords × exog), call `_engine_2d!` per slice. We
        # pass `extrapolation=:flat` here for production economic-model use —
        # :slope (paper-canonical) lives behind the default of the standalone
        # ENGINE primitives in `ENGINE.jl` for benchmark fidelity.
        free_axes   = brt.free_esvs
        pinned_axes = brt.pinned_esvs
        free_idx_1  = brt.free_egm_idx_stage1[1]
        free_idx_2  = brt.free_egm_idx_stage1[2]

        free_grid_d1 = TF.(ctx.endog_grids[free_axes[1]])
        free_grid_d2 = TF.(ctx.endog_grids[free_axes[2]])
        n_free_d1    = length(free_grid_d1)
        n_free_d2    = length(free_grid_d2)

        # Pre-allocate ND output slots (we write into views per slice).
        for k in 1:brt.k_stage1
            out_nd[k] = Array{TF}(undef, nd_shape...)
        end

        # Function-value broadcasts for free-ESV slots (2D, matches free axes).
        a_grid_d1_bcast = repeat(free_grid_d1,  1, n_free_d2)
        a_grid_d2_bcast = repeat(free_grid_d2', n_free_d1, 1)

        # Iterate over (pinned-coords × exog). When `pinned_axes` is empty
        # (e.g. N=2 with both ESVs free), the pinned-ranges splat is empty
        # and we iterate over `1:n_e` only — matches the legacy N=2 path.
        pinned_ranges = (1:ctx.endog_dim_sizes[i] for i in pinned_axes)
        colons        = Vector{Any}(undef, brt.n_endog + 1)
        for slice_tuple in Iterators.product(pinned_ranges..., 1:n_e)
            e_idx         = slice_tuple[end]
            pinned_coords = slice_tuple[1:end-1]

            # Build the colons-vector: `:` at free axes, integer at pinned/exog.
            for d in 1:brt.n_endog
                if d in free_axes
                    colons[d] = (:)
                else
                    p_pos      = findfirst(==(d), pinned_axes)
                    colons[d]  = pinned_coords[p_pos]
                end
            end
            colons[brt.n_endog + 1] = e_idx

            x_grid_slice = view(x_stage1_nd[free_idx_1], colons...)
            y_grid_slice = view(x_stage1_nd[free_idx_2], colons...)

            # The rows must not cross (Vasudeva, 2026-11-30): when they do, the
            # row search of the interpolation brackets the wrong pair of rows
            # and returns a wrong value with no sign of it. The point is then a
            # bad trial point, as an unsorted endogenous grid is with one
            # endogenous state.
            if !_engine_2d_rows_ordered(x_grid_slice, y_grid_slice, free_grid_d1)
                helix_warn(:HX_HH_ROW_CROSSING; maxlog = 3)
                throw(NaNInValueFunction())
            end

            for k in 1:brt.k_stage1
                f_grid = if k == free_idx_1
                    a_grid_d1_bcast
                elseif k == free_idx_2
                    a_grid_d2_bcast
                else
                    view(x_stage1_nd[k], colons...)
                end
                out_view = view(out_nd[k], colons...)
                _t_ei = _sweep_now()
                _engine_2d!(out_view, x_grid_slice, y_grid_slice, f_grid,
                             free_grid_d1, free_grid_d2;
                             extrapolation = :flat)
                _rec_sweep!(:stage2_engine_interp, _t_ei)
            end

            # This is a FIFTH search-shaped traversal over the same grid
            # geometry and the same query points as the k_stage1 interpolation calls
            # above, run solely to return a Bool per cell. Timed separately so the
            # payoff of fusing it into `_engine_2d!` is a number, not a guess.
            _t_em = _sweep_now()
            _engine_2d_extrap_mask!(view(extrap_nd, colons...),
                                     x_grid_slice, y_grid_slice,
                                     free_grid_d1, free_grid_d2)
            _rec_sweep!(:stage2_engine_mask, _t_em)
        end

    else
        helix_error(:HX_SS_BRANCH_NDIM; d = brt.d_free)
    end

    _rec_sweep!(:stage2_total, _t_s2)

    # ── Stage 2 → Stage 3 hand-off ────────────────────────────────────────
    # Reshape ND outputs back to (n_a, n_e) flat layout. `permutedims` and
    # the d_free=0 copy both produce contiguous arrays, so reshape is safe.
    for k in 1:brt.k_stage1
        stage1_warmstart_for_stage3[k] = reshape(out_nd[k], n_a, n_e)
    end
    extrap_flat = reshape(extrap_nd, n_a, n_e)

    # `a_prime_per_esv`: free ESVs read from Stage 2 output at their Stage-1
    # free slot (`brt.free_egm_idx_stage1[free_pos]`); pinned ESVs are filled
    # with the bound value. For d_free=0 every ESV is pinned.
    for i in 1:brt.n_endog
        if i in brt.pinned_esvs
            b_val = brt.pinned_bound_per_esv[i]
            b_num = b_val isa Symbol ? TF(getfield(ctx.params_local, b_val)) : TF(b_val)
            a_prime_per_esv[i] = fill(b_num, n_a, n_e)
        else
            free_pos           = findfirst(==(i), brt.free_esvs)
            free_idx           = brt.free_egm_idx_stage1[free_pos]
            a_prime_per_esv[i] = stage1_warmstart_for_stage3[free_idx]
        end
    end

    # ── Stage 3 θ assembly ────────────────────────────────────────────────
    # μ_k for binding k: the Stage-2-INTERPOLATED matrix (= the current-state
    #         grid value), i.e. `stage1_warmstart_for_stage3[bμ_idx_stage1[r]]`,
    #         NOT the pre-Stage-2 `x_stage1[...]` (which is indexed by the free
    #         ESV's *next-period* value). Stage 1 solves μ_k exactly on the EGM
    #         grid; Stage 2 regrids it to the current-state grid along with the
    #         policies; Stage 3 then *consumes* it as a known θ-input (it doesn't
    #         re-solve μ — it has no ESV FOC) and passes it straight through to
    #         the per-branch result, where Stage 4's per-cell KKT-feasibility
    #         check reads it. The other current-state-indexed θ inputs below
    #         (`a_prime_per_esv` from Stage 2, `endog_grid_mats` for a_prev) must
    #         match a current-state-indexed μ. For N=1 (and any all-pinned, d_free=0
    #         branch) Stage 2 is the identity ⇒ this equals `x_stage1[...]` ⇒
    #         parity-safe; it only differs in branches with a re-gridded free axis
    #         alongside a binding constraint (e.g. TwoAsset's [b binds, a free]).
    # μ_k for slack k:   zero matrix.
    # a_next: for free ESV i, a_prime_per_esv[i] (Stage 2 interp).
    #         for pinned ESV i, fill bound — represented as the SAME a_prime
    #         (we stored bound matrix into a_prime_per_esv[i] above).
    # a_prev: ctx.endog_grid_mats[i] (state) for each ESV i — always.
    # EVa:    NOT registered as a θ-known in Stage 3 (Stage 3 has no ESV FOC).

    # μ NamedTuple. Build by walking comp_lag_syms; for each k decide whether to
    # source from the Stage-2-interpolated Stage-1 output (binding) or zero (slack).
    μ_pairs = Pair{Symbol, Matrix{TF}}[]
    for k in 1:brt.M
        μ_sym = brt.comp_lag_syms[k]
        if brt.binding_pattern[k]
            r = findfirst(==(μ_sym), brt.binding_lag_unknowns)
            push!(μ_pairs, μ_sym => stage1_warmstart_for_stage3[brt.bμ_idx_stage1[r]])
        else
            push!(μ_pairs, μ_sym => zeros(TF, n_a, n_e))
        end
    end
    μ_nt = NamedTuple{Tuple(p.first for p in μ_pairs)}(Tuple(p.second for p in μ_pairs))

    # Stage 3 θ: per-ESV `<state>_next` (= a_prime from Stage 2 / bound matrix)
    # and `<state>_prev` (= per-ESV grid broadcast from `ctx.endog_grid_mats[i]`
    # — current state always on the exog grid at Stage 3). For state=:a these
    # collapse to `:a_next` and `:a_prev` — the legacy literals — so N=1
    # parity holds.
    a_next_pairs_s3 = [Symbol(brt.endog_policy_vars[i], "_next") => a_prime_per_esv[i]
                       for i in 1:brt.n_endog]
    a_prev_pairs_s3 = [Symbol(brt.endog_policy_vars[i], "_prev") => ctx.endog_grid_mats[i]
                       for i in 1:brt.n_endog]
    a_next_nt_s3    = NamedTuple{Tuple(p.first for p in a_next_pairs_s3)}(
                                       Tuple(p.second for p in a_next_pairs_s3))
    a_prev_nt_s3    = NamedTuple{Tuple(p.first for p in a_prev_pairs_s3)}(
                                       Tuple(p.second for p in a_prev_pairs_s3))

    θ_stage3 = merge(ctx.params_local, ctx.agg_nt, ctx.exog_nt,
                      a_next_nt_s3, a_prev_nt_s3, μ_nt,
                      (__scope__ = ctx.uf_scope, __strict__ = ctx.strict))
    # `definitions:` may reference `<env>(+1)` — Stage 3 then keeps `_egm_E<v>`
    # as θ-knowns (see `_compile_stage3`), so provide the matching matrices.
    # Gated on n_def so no-defs models keep a byte-identical θ_stage3.
    brt.n_def > 0 && (θ_stage3 = merge(θ_stage3, EVa_nt))

    # ── Stage 3 warm-start ────────────────────────────────────────────────
    cache3 = branch.stage3_cache
    x_stage3 = if cache3[] !== nothing &&
                   eltype(cache3[][1]) == Float64 &&
                   size(cache3[][1]) == (n_a, n_e) &&
                   length(cache3[]) == brt.k_stage3
        [TF.(m) for m in cache3[]]
    else
        tmp = Vector{Matrix{TF}}(undef, brt.k_stage3)
        # Warm-start non-ESV policies and eq-lags from Stage 2 outputs.
        for (j, src) in enumerate(brt.pol_idx_stage1)
            tmp[j] = copy(stage1_warmstart_for_stage3[src])
        end
        for (j, src) in enumerate(brt.lag_idx_stage1)
            tmp[brt.n_pol + j] = copy(stage1_warmstart_for_stage3[src])
        end
        # Definition slots warm-started from their interpolated Stage-1 values
        # (mostly seq_steps — recomputed in Stage 3 — but must be initialized).
        for (j, src) in enumerate(brt.def_idx_stage1)
            tmp[brt.def_idx_stage3[j]] = copy(stage1_warmstart_for_stage3[src])
        end
        # Va_new(s): zeros.
        for vi in brt.va_idx_stage3
            tmp[vi] = zeros(TF, n_a, n_e)
        end
        tmp
    end

    # ── Stage 3 solve ─────────────────────────────────────────────────────
    _t_s3 = _sweep_now()
    _solve_stage_reduction!(stage3_red, x_stage3, θ_stage3, ctx.ε_egm)
    _rec_sweep!(:stage3_solve, _t_s3)
    _store_stage3_cache!(cache3, x_stage3)

    # ── Assemble per-branch result NamedTuple ─────────────────────────────
    # Keys: (env_vars..., policy_vars..., comp_lag_syms...).
    # env_vars[i]     = Stage 3 Va_new for ESV i (`x_stage3[brt.va_idx_stage3[i]]`).
    # policy_vars[pv] = a_prime_per_esv[i] if pv is ESV-i's policy
    #                   else x_stage3[pol_idx in stage3 unknowns]
    # comp_lag_syms[k]= matrix from μ_nt above.
    n_env = length(brt.va_idx_stage3)

    ret_keys  = brt.result_keys
    val_exprs = Vector{Any}(undef, length(ret_keys))
    for i in 1:n_env
        val_exprs[i] = x_stage3[brt.va_idx_stage3[i]]
    end
    for (off, pv) in enumerate(brt.policy_vars)
        val_exprs[n_env + off] =
            if pv in brt.endog_policy_vars
                i_esv = findfirst(==(pv), brt.endog_policy_vars)
                a_prime_per_esv[i_esv]
            else
                j = brt.pol_to_stage3_idx[pv]
                x_stage3[j]
            end
    end
    n_pre = n_env + length(brt.policy_vars)
    for (off, μ_sym) in enumerate(brt.comp_lag_syms)
        val_exprs[n_pre + off] = μ_nt[μ_sym]
    end

    # Mark the cells of invalid units as NaN across EVERY output (Stage 2 maps a
    # unit's knots onto the same cells: a fibre's pinned coordinates and exog
    # index are unchanged, its free axis becomes today's state). The per-cell KKT
    # selector treats non-finite cells as infeasible (its `isfinite` guard), so
    # it will never draw from a (branch, cell) pair we deemed unusable above —
    # it falls back per-cell to a branch that IS valid there. We NaN rather than
    # leave the sanitized fill so a downstream consumer can never mistake the
    # placeholder for a real policy value. Output slots may alias shared Stage-2
    # matrices (e.g. a_prime), so copy before writing to avoid cross-key bleed.
    if any(bad)
        extrap_flat[bad] .= true
        for v in 1:length(val_exprs)
            m = copy(val_exprs[v])
            @inbounds for c in eachindex(m)
                bad[c] && (m[c] = TF(NaN))
            end
            val_exprs[v] = m
        end
    end

    out_vals = Vector{Any}(undef, length(val_exprs) + 1)
    for v in 1:length(val_exprs); out_vals[v] = val_exprs[v]; end
    out_vals[end] = extrap_flat
    return NamedTuple{(ret_keys..., :__extrap__)}(Tuple(out_vals))
end


# ─────────────────────────────────────────────────────────────────────────────
# Stage 4 — per-cell KKT-feasibility selection across branches
# ─────────────────────────────────────────────────────────────────────────────

"""
    _select_branch_outputs(branch_results, branches, basics_rt; μ_tol, x_tol)
        -> NamedTuple{(env_vars..., policy_vars...)}

Stage 4: per-cell KKT-feasibility selection. Branching-path only — the
fast-path runs Stages 1–3 on a single slack branch and skips Stage 4 by
construction.

For each cell (i,j):
  Feasibility predicate F_b(i,j):
    For each comp-constraint k:
      if branch b binds k:    require μ_k^b[i,j]   ≥ -μ_tol
      else (slack):           require var_k^b[i,j] ≥ bound_k - x_tol
    Both values must be finite, and the cell must not be flagged as
    out-of-domain in the branch's `__extrap__` mask. A branch returned as
    `nothing` is infeasible everywhere.

  Pick branch b* with the FEWEST binding constraints among feasible
  (tie-break toward interior solutions). Fewer-binding == "more interior".

  Diagnostics:
    - cells where 0 branches feasible: log a warning at high frequency would
      spam, so we count and emit a single message; pick the smallest-violation
      branch as a fallback.
    - cells where ≥2 branches feasible: handled deterministically by the
      min-binding-count tie-break — boundary cells (μ=0 ∧ var=bound) are
      common and not worth logging.

Returns a NamedTuple with keys (env_vars..., policy_vars...) — the comp_lag
matrices are internal to selection and not exposed. There is one envelope
key per env_var.
"""
function _select_branch_outputs(branch_results::Vector,
                                  branches::Vector{EGMBranch},
                                  basics_rt::NamedTuple;
                                  μ_tol::Float64 = 1e-8,
                                  x_tol::Float64 = 1e-8)
    # Dimensions / output template must come from a SURVIVING branch.
    # `_run_branch_runtime!` returns `nothing` for any branch whose every exog
    # column was invalidated (non-finite or non-monotone Stage-1 knots) — the
    # canonical case being the interior/slack branch when the per-cell EGM Newton
    # diverges on a cold VFI start (ones() value guess). branch_results[1] is
    # frequently that discarded interior branch, so `branch_results[1][sym]` threw
    # `getindex(::Nothing, ::Symbol)` here BEFORE the per-branch `br === nothing`
    # guard below (and the `_fallback_min_violation_branch` path) ever ran. Take the
    # reference shape from the first non-nothing branch instead; only if EVERY branch
    # was discarded is the household step genuinely unusable — throw the idiomatic
    # NaNInValueFunction so the NaN-safe SS/transition machinery handles it (rather
    # than surfacing an opaque getindex MethodError masked as a 1e6 penalty).
    ref = findfirst(x -> x !== nothing, branch_results)
    ref === nothing && throw(NaNInValueFunction())
    n_a, n_e = size(branch_results[ref][basics_rt.env_vars[1]])
    B = length(branch_results)
    M = basics_rt.M

    # ── Function barriers for the per-cell inner loops ────────────────────────
    # `branch_results` is a `Vector{Any}` and the output keys are runtime Symbols,
    # so `branch_results[b][key]` is inferred as `Any`. Looping over cells with an
    # `Any` matrix makes EVERY `mat[i,j]` a dynamic dispatch: ~4 branches × 2
    # constraints × 10500 cells for the masks, plus a full pass per output key for
    # the assembly. Measured at 37% of a two-asset VFI sweep.
    #
    # Passing the matrix into a function specializes it on the concrete type ONCE
    # per (branch, constraint) instead of once per cell. Everything below is
    # bit-identical to the inline loops it replaces.

    @inline function _mask_binding!(m, μmat::AbstractMatrix, μ_tol)
        @inbounds for j in axes(m, 2), i in axes(m, 1)
            val = _primal_value(μmat[i, j])
            m[i, j] &= (isfinite(val) && val >= -μ_tol)
        end
        return m
    end

    @inline function _mask_slack!(m, vmat::AbstractMatrix, bound_k, x_tol)
        @inbounds for j in axes(m, 2), i in axes(m, 1)
            val = _primal_value(vmat[i, j])
            m[i, j] &= (isfinite(val) && val >= bound_k - x_tol)
        end
        return m
    end

    @inline function _mask_extrap!(m, exm::AbstractMatrix)
        @inbounds for j in axes(m, 2), i in axes(m, 1)
            m[i, j] &= !exm[i, j]
        end
        return m
    end

    function _assemble_key!(out::AbstractMatrix, mats::Vector{M}, chosen) where {M}
        @inbounds for j in axes(out, 2), i in axes(out, 1)
            out[i, j] = mats[chosen[i, j]][i, j]
        end
        return out
    end

    # Per-branch feasibility mask.
    feas = Array{Bool,3}(undef, n_a, n_e, B)
    nocol = String[]   # per call; the search's accept-point notice reads it
    for b in 1:B
        br = branch_results[b]
        if br === nothing
            feas[:, :, b] .= false
            push!(nocol, string(branches[b].binding_pattern))
            continue
        end
        pattern = branches[b].binding_pattern
        m = fill(true, n_a, n_e)     # Matrix{Bool}: BitMatrix element access is slow
        # Non-finite guard: a cell whose constrained variable / multiplier is
        # NaN or Inf for this branch is INFEASIBLE for it, never feasible. This
        # is what lets the selector skip (branch, column) pairs that
        # `_run_branch_runtime!` invalidated (NaN-filled) — e.g. the slack
        # branch on a leaky terminal age, where the Euler inversion blew up.
        # Without this guard `Inf >= bound` would read as "feasible" and the
        # selector could pick a garbage cell. (Latent bug independent of OLG.)
        for k in 1:M
            μ_sym   = basics_rt.comp_lag_syms[k]
            var_sym = basics_rt.comp_var_for_k[k]
            bound_k_raw = basics_rt.comp_bound_for_k[k]
            bound_k = bound_k_raw isa Symbol ?
                Float64(getfield(basics_rt.params_local, bound_k_raw)) :
                Float64(bound_k_raw)
            if pattern[k]
                # μ_k feasibility: ≥ 0 (within tolerance) AND finite.
                # ForwardDiff-safe: cast to primal Float64 only for the
                # comparison; we only use feasibility to pick branches.
                _mask_binding!(m, br[μ_sym], μ_tol)
            else
                _mask_slack!(m, br[var_sym], bound_k, x_tol)
            end
        end
        # OUT-OF-DOMAIN guard. `_run_branch_runtime!` reports, per cell, whether
        # Stage 2 had to `:flat`-extrapolate to answer for it — i.e. the query state
        # lies outside this branch's Stage-1 knot hull, so the branch has no
        # solution there. The KKT predicates above CANNOT catch this: Stage 2 clamps
        # each ESV to its bound, so the slack test `var_k >= bound_k` is satisfied
        # tautologically by the clamped value and the fabricated policy sails
        # through. Canonical case: a liquidity-constrained household queried on the
        # unconstrained branch — the branch returns a boundary knot's policy, which
        # misses the budget and can drive budget-recovered consumption negative.
        #
        # Strictly additive: inside the hull the interpolant is a convex combination
        # of knot choices, all of which satisfy their bounds, so the clamp never
        # binds there and the KKT tests retain their meaning.
        if haskey(br, :__extrap__)
            _mask_extrap!(m, br[:__extrap__])
        end
        feas[:, :, b] .= m
    end
    _nocol_stash!(nocol)

    # Tie-break: prefer fewer binding constraints (most interior).
    branch_order = sortperm(branches; by = b -> count(b.binding_pattern))

    chosen = Matrix{Int}(undef, n_a, n_e)
    fallback_cells = Tuple{Int, Int, Float64}[]   # (i_endog, j_exogflat, min violation)
    n_genuine = 0
    for j in 1:n_e, i in 1:n_a
        picked = 0
        for b in branch_order
            if feas[i, j, b]
                picked = b
                break
            end
        end
        if picked == 0
            picked, viol = _fallback_min_violation_branch(branch_results, branches,
                                                          basics_rt, i, j)
            push!(fallback_cells, (i, j, viol))
            viol > x_tol && (n_genuine += 1)
        end
        chosen[i, j] = picked
    end

    # Stash in the running search's state (`SearchState`): the most recent
    # call's flagged cells + their min KKT violations — at a converged SS this
    # reflects the converged policies. Set on EVERY call (an empty stash means
    # the last solve was clean) so the accept-point notice in find_ss
    # (HX-SS-KKT-AT-SS) reads this call, not an older one. Outside a search
    # nothing reads it, and nothing is written.
    _kkt_stash!(fallback_cells, n_genuine)
    if !isempty(fallback_cells)
        # HX-SS-KKT-FALLBACK is log-surfaced: this fires on EVERY branching-EGM
        # compile (≥ once per residual evaluation, hundreds of times per solve),
        # so the per-eval trace lives in the .helix log; the screen gets the
        # one notice that matters, at the accepted point.
        # viol ≤ x_tol ⇒ BENIGN boundary tie, not misspecification: a KKT-clean
        # branch existed but was vetoed only by the out-of-domain guard — the
        # cell sits exactly on a constraint kink, epsilon outside that branch's
        # knot hull (canonical case: a household at b = b_min whose hull starts
        # one knot-spacing above it). The fallback picks that branch (v = 0
        # wins, deterministically), and flat extrapolation over an
        # infinitesimal distance is numerically exact, so the selection is
        # right and no warning is warranted. Only genuine violations — no
        # branch fits by a finite margin, e.g. transient far-from-fixed-point
        # V early in a cold VFI — signal misspecification / tolerance trouble.
        if n_genuine > 0 && !get(basics_rt, :quiet_kkt, false)
            n_benign = length(fallback_cells) - n_genuine
            helix_warn(:HX_SS_KKT_FALLBACK; maxlog = 8,
                       n = n_genuine, n_benign)
        end
    end

    # Assemble final NamedTuple keyed by (env_vars..., policy_vars...).
    #
    # PERF: hoist the per-branch matrix out of the cell loop AND cross a function
    # barrier. Hoisting alone is not enough — `Vector{typeof(ref_mat)}` is built
    # from a runtime type, so the compiler still infers `Any` at this call site and
    # `mats[c][i,j]` stays a dynamic dispatch. `_assemble_key!` specializes on the
    # concrete matrix type once per key. Output is bit-identical.
    ret_keys = (basics_rt.env_vars..., basics_rt.policy_vars...)
    val_exprs = Vector{Any}(undef, length(ret_keys))
    n_br = length(branch_results)
    for (k, key) in enumerate(ret_keys)
        ref_mat = branch_results[ref][key]
        mats    = Vector{typeof(ref_mat)}(undef, n_br)
        @inbounds for b in 1:n_br
            br = branch_results[b]
            # Discarded branches are never `chosen` (their feas column is all false);
            # `ref_mat` is a type-stable placeholder that is never read.
            mats[b] = br === nothing ? ref_mat : br[key]
        end
        val_exprs[k] = _assemble_key!(similar(ref_mat), mats, chosen)
    end
    composed = NamedTuple{ret_keys}(Tuple(val_exprs))

    # TEMP DIAGNOSTIC (jac-check) — snapshot the Stage-4 branch-selection
    # inputs/outputs for the offline test. REMOVE with the rest of the
    # jac-check scaffolding.
    if _debug_branch_select[] !== nothing && length(_debug_branch_select[]) < 4
        push!(_debug_branch_select[], (
            branch_results   = deepcopy(branch_results),
            chosen           = copy(chosen),
            feas             = copy(feas),
            n_zero_cells     = length(fallback_cells),
            composed         = deepcopy(composed),
            binding_patterns = [collect(b.binding_pattern) for b in branches],
            M                = M,
            comp_lag_syms    = collect(basics_rt.comp_lag_syms),
            comp_var_for_k   = collect(basics_rt.comp_var_for_k),
            comp_bound_for_k = collect(basics_rt.comp_bound_for_k),
            params           = deepcopy(basics_rt.params_local),
            env_vars         = collect(basics_rt.env_vars),
            policy_vars      = collect(basics_rt.policy_vars),
            μ_tol            = μ_tol,
            x_tol            = x_tol,
        ))
    end

    return composed
end


"""
    _primal_value(x) -> Float64

Strip a ForwardDiff Dual to its primal Float64 value (no-op on Float64).
Used in the KKT-feasibility comparison so the boolean masks live in the
primal-only space — partial derivatives don't influence which branch is
picked at a cell.
"""
@inline _primal_value(x::Float64) = x
@inline _primal_value(x::Real) = Float64(ForwardDiff.value(x))


# The latest branching-EGM call's KKT-fallback cells (i_endog, j_exogflat, min
# violation), their genuine count, and the binding patterns it discarded live in
# the running search's `SearchState` (GeneralStructures.jl), not in globals: the
# accept-point notices read them after the ✓ closer, and a concurrent search
# must not reach them.

"""
    _fallback_min_violation_branch(branch_results, branches, basics_rt, i, j) -> (Int, Float64)

When no branch satisfies all KKT predicates at cell (i,j), pick the branch
with the smallest aggregate signed violation. Per-comp violation:
  binding k: max(-μ_k, 0)              — under-shooting μ ≥ 0
  slack   k: max(bound_k - var_k, 0)   — under-shooting var ≥ bound
Sum across comps; smaller is better. This is a robustness-only fallback —
the warning in `_select_branch_outputs` flags it for user attention.
"""
function _fallback_min_violation_branch(branch_results::Vector,
                                         branches::Vector{EGMBranch},
                                         basics_rt::NamedTuple,
                                         i::Int, j::Int) :: Tuple{Int, Float64}
    best_b = 1
    best_v = Inf
    for b in 1:length(branch_results)
        br = branch_results[b]
        br === nothing && continue
        v = 0.0
        pattern = branches[b].binding_pattern
        for k in 1:basics_rt.M
            μ_sym   = basics_rt.comp_lag_syms[k]
            var_sym = basics_rt.comp_var_for_k[k]
            bound_k_raw = basics_rt.comp_bound_for_k[k]
            bound_k = bound_k_raw isa Symbol ?
                Float64(getfield(basics_rt.params_local, bound_k_raw)) :
                Float64(bound_k_raw)
            if pattern[k]
                v += max(-_primal_value(br[μ_sym][i, j]), 0.0)
            else
                v += max(bound_k - _primal_value(br[var_sym][i, j]), 0.0)
            end
        end
        if v < best_v
            best_v = v
            best_b = b
        end
    end
    return (best_b, best_v)
end


# ─────────────────────────────────────────────────────────────────────────────
# Inline user functions in het-block equations
# ─────────────────────────────────────────────────────────────────────────────

"""
    _detect_het_user_functions(block, param_names) -> Set{Symbol}

Detect and register inline user runtime functions appearing in the
heterogeneity-block equations (FOCs, equality/comp-constraint residuals, env
conditions), so the shared `_ast_to_sym` proxy branch fires during
`_mtk_compile_stage` and MTK reduces *around* the opaque call (exactly as on the
aggregate path). Reuses the aggregate-block `detect_user_functions` /
`_register_user_fn` machinery, but with a HET-AWARE allowed-symbol set: het
equation args are policies / states / env vars / lagrangians / exog states /
aggregates — NOT the aggregate `var_names` the aggregate detector validates
against. Numeric literals and parameters remain legal args.

Returns the set of detected user-fn names. Empty ⇒ genuine no-op: nothing is
registered and the het compile is bit-identical to a block without user
functions. The proxy registry is the source of truth
consumed by later stages (`_transform_egm_expr` / `_diff_expr`), so this is
invoked once, before any stage runs MTK.
"""
function _detect_het_user_functions(block, param_names::Set{Symbol})::Set{Symbol}
    # ── Het equation strings (every place a user call may appear) ──────────
    env_conds_vec      = hasfield(typeof(block), :env_conds) ?
                         block.env_conds : [(block.env_var, block.env_cond)]
    eq_constraint_strs = String[c[1] for c in block.eq_constraints]
    comp_constraint_strs = String[c[1] for c in block.comp_constraints]
    env_cond_strs      = String[ec[2] for ec in env_conds_vec]
    # `definitions:` expressions are scanned too — a user fn may live in a definition
    # (e.g. the composite-return `R̃ = φ(a(-1))·… `).
    definitions        = hasfield(typeof(block), :definitions) ? block.definitions :
                         Tuple{Symbol,String}[]
    definition_strs    = String[d[2] for d in definitions]
    definition_vars    = Symbol[d[1] for d in definitions]
    eq_strings = String[block.focs...,
                        eq_constraint_strs...,
                        comp_constraint_strs...,
                        env_cond_strs...,
                        definition_strs...]

    # ── Het-aware allowed-symbol set (analogue of aggregate `var_names`) ────
    endog_states     = hasfield(typeof(block), :endog_states) ?
                       block.endog_states : Symbol[block.endog_state]
    env_vars         = Symbol[ec[1] for ec in env_conds_vec]
    eq_lagrangians   = Symbol[c[2] for c in block.eq_constraints]
    comp_lagrangians = Symbol[c[2] for c in block.comp_constraints]
    # Definition vars excluded from agg extraction (they're in-system unknowns, not
    # aggregates) — same rationale as in `_resolve_block_basics`.
    all_lag_syms     = Set{Symbol}([eq_lagrangians..., comp_lagrangians..., definition_vars...])
    # Aggregate vars referenced in het equations are legal args (e.g. r, w, Div).
    agg_vars = _extract_aggregate_vars(eq_strings, block.policy_vars,
                                       endog_states, block.exog_states, param_names,
                                       env_vars, all_lag_syms)

    # `agg_vars` is clean of function-call heads: `_extract_aggregate_vars` walks
    # only the ARGUMENTS of a non-lag/lead call `f(…)`, never the head, so a user-fn
    # name is not mis-collected as an aggregate. Thus the allowed-symbol set contains
    # only genuine variables, and `detect_user_functions` recognizes `f(…)` as a call.
    het_syms = Set{Symbol}()
    union!(het_syms, block.policy_vars, endog_states, block.exog_states,
           env_vars, eq_lagrangians, comp_lagrangians, agg_vars, definition_vars)

    user_fns, _ = detect_user_functions(eq_strings, het_syms, param_names)
    return user_fns
end


# ─────────────────────────────────────────────────────────────────────────────
# Public entry point — fast-path (N=1) and branching-path (N≥1) dispatch
# ─────────────────────────────────────────────────────────────────────────────

"""
    compile_het_block(block::ParsedHetBlock,
                      heterogeneity::NamedTuple,
                      params::NamedTuple,
                      param_names::Set{Symbol};
                      has_leaky::Bool,
                      force_branching::Bool = _force_branching[],
                      ref_values::AbstractDict = Dict{Symbol,Float64}())
        → (; value_fn, reset_warmstart!, snapshot_warmstart, restore_warmstart!,
             env_var_keys, initial_value)

Compile a heterogeneous-agent block via the MTK pipeline. Returns a
NamedTuple with six fields:
- `value_fn(value_next, xVals, model) -> NamedTuple{(env_vars..., policy_vars...)}`
  (the branching path also accepts a `slice` keyword)
- `reset_warmstart!() -> Nothing`
- `snapshot_warmstart()` / `restore_warmstart!(s)` — copy and restore the
  EGM warm-start caches (`restore_warmstart!(nothing)` resets them)
- `env_var_keys::Tuple{Vararg{Symbol}}` — the envelope-variable names in
  ESV order (length-1 for N=1, length-N for N≥2).
- `initial_value` — `nothing` on the fast path; on the branching path a
  function giving cold-start marginal values for the steady-state search
  (`nothing` when there is no all-slack branch).

Two compilation paths:
- Fast path (`force_branching = false`, N=1, no leaky dimension):
  Single branch (slack), Stage 2 linear interp + clamp at the
  comp-constraint bound, Stage 3 envelope. This is what KS / OneAsset run
  on today.
- Branching path (`force_branching = true`, or N≠1, or `has_leaky`):
  **N≥1.** Enumerates all 2^M
  binding patterns, compiles a separate (Stage 1, Stage 2 meta, Stage 3)
  per branch, runs every branch at runtime, and applies Stage 4 per-cell
  KKT-feasibility selection. For N=1 this reproduces the fast-path IRFs
  to ≤1e-8 (cell-wise outcomes are mathematically identical). Branches
  with d_free ≥ 3 free ESVs raise an error at runtime (ENGINE n-D
  interpolation is not implemented).

`ref_values`: steady-state pins/guesses for the reference point of the grid
evaluability check (`_stage_ref_env`).

The kwarg defaults to the global `_force_branching[]` Ref so driver
scripts can flip it before `build_model` without threading through
upstream signatures.

`has_leaky` (required): whether an exogenous dimension of the block leaks — the
block's stored regime (`HetSpace`, computed once when the model is built). A leaky
block always takes the branching path (see the routing comment in the body).
"""
function compile_het_block(block,
                            heterogeneity::NamedTuple,
                            params::NamedTuple,
                            param_names::Set{Symbol};
                            has_leaky::Bool,
                            force_branching::Bool = _force_branching[],
                            ref_values::AbstractDict = Dict{Symbol,Float64}())
    # The grid evaluability check's reference point is in scope for
    # every stage this compile derives, including the spawned branch tasks.
    env = _stage_ref_env(heterogeneity, params, ref_values)
    return @with _STAGE_REF_ENV => env _compile_het_block_impl(
        block, heterogeneity, params, param_names;
        has_leaky = has_leaky, force_branching = force_branching)
end

function _compile_het_block_impl(block,
                            heterogeneity::NamedTuple,
                            params::NamedTuple,
                            param_names::Set{Symbol};
                            has_leaky::Bool,
                            force_branching::Bool = _force_branching[])
    # Detect + register inline user functions in the het
    # equations BEFORE any stage runs MTK, so the shared `_ast_to_sym` proxy
    # branch sees them and reduces around the opaque call. No-op (empty registry,
    # bit-identical compile) when the block uses no user functions. Covers both
    # the fast and branching paths, since branching is reached only from here.
    #
    # `invokelatest`: detection resolves each candidate via `_lookup_fn`, which
    # gates on `isdefined(@__MODULE__, sym)`. The model's `function_file` was
    # `Base.include`d during this same `build_model_from_yaml` call, so its
    # bindings live at a NEWER world age than the one this function entered in —
    # invisible to a plain `isdefined` here. (The aggregate detector at the end of
    # `build_model_from_yaml` escapes this only because the per-block
    # `@register_symbolic` evals below bump the world first.) Running detection at
    # the latest world makes the freshly-included user functions resolvable.
    Base.invokelatest(_detect_het_user_functions, block, param_names)

    # Auto-route to the branching path for N≥2. The fast-path
    # closure below is still N=1-only by construction (single ESV, single
    # slack branch) and is kept as an optimization for that case. The
    # branching path (`_compile_het_block_branching`) accepts arbitrary N
    # and supports d_free ∈ {0, 1, 2} via the unified slice-and-stack Stage 2
    # dispatch (d_free ≥ 3 awaits ENGINE n-D).
    N_block = hasfield(typeof(block), :endog_states) ?
              length(getfield(block, :endog_states)) : 1

    # Leaky (Regime C / OLG) models MUST use the branching path. The fast path
    # runs a single slack (unconstrained-Euler) branch + clamp and has no
    # binding branch. At a leaky dim's terminal slice the continuation E[Va']=0
    # (the zero sub-stochastic transition row), so the slack-branch Euler
    # inversion gives c=∞ / a'=−∞ — non-finite, with no binding branch to
    # supply the correct corner (a'=a_min, consume cash-on-hand). The branching
    # path enumerates the binding branch and the per-cell KKT selection picks it
    # exactly at those cells (it is infeasible-then-discarded for the slack
    # branch there). `has_leaky` is the block's stored regime (HetSpace, computed
    # once from the transitions at the build point) — no API/flag.
    if force_branching || N_block != 1 || has_leaky
        return _compile_het_block_branching(block, heterogeneity, params, param_names)
    end

    branch = _compile_branch_n1(block, heterogeneity, params, param_names)

    # ── Closure-time bindings (compile-time, hoisted out of the hot path) ─
    endog_state      = block.endog_state
    endog_policy_var = block.endog_policy_var
    env_var          = block.env_var
    policy_vars      = block.policy_vars

    # θ field names derived from the variable names (matches the per-ESV
    # convention in `_resolve_block_basics`). For state=:a env=:Va these
    # collapse to the legacy literals `:a_next`, `:a_prev`, `:EVa`.
    a_next_field = Symbol(endog_policy_var, "_next")
    a_prev_field = Symbol(endog_policy_var, "_prev")
    EVa_field    = Symbol("E", env_var)

    stage1_red = branch.stage1
    stage2     = branch.stage2_meta
    stage3_red = branch.stage3

    eq_lagrangians   = Symbol[c[2] for c in block.eq_constraints]
    comp_lag_syms    = Tuple(c[2] for c in block.comp_constraints)
    unc_policy_vars  = Symbol[v for v in policy_vars if v != endog_policy_var]
    def_vars         = hasfield(typeof(block), :definitions) ?
                       Symbol[d[1] for d in block.definitions] : Symbol[]
    n_pol            = length(unc_policy_vars)
    n_lag            = length(eq_lagrangians)
    n_def            = length(def_vars)
    k_stage1         = length(stage1_red.unknowns)
    k_stage3         = length(stage3_red.unknowns)
    # Stage 3 unknowns = [pols..., lags..., definition_vars..., :_egm_Va_new]
    va_idx           = n_pol + n_lag + n_def + 1

    has_comp         = stage2.has_comp
    bound_val        = stage2.bound_val

    # Stage 1 unknown indices for warm-starting Stage 3 + θ assembly.
    stage1_x_syms = Dict{Symbol,Int}(v => i for (i, v) in enumerate(stage1_red.unknowns))
    policy_idx_in_stage1 = Tuple(stage1_x_syms[pv] for pv in unc_policy_vars)
    lag_idx_in_stage1    = Tuple(stage1_x_syms[lg] for lg in eq_lagrangians)
    def_idx_in_stage1    = Tuple(stage1_x_syms[dv] for dv in def_vars)

    # `agg_vars` are the same for all stages — derived from basics.
    basics_for_aggs = _resolve_block_basics(block, params, param_names)
    agg_vars        = Tuple(basics_for_aggs.agg_vars)

    # Caches live on the EGMBranch, so the closure references the Refs directly.
    stage1_cache = branch.stage1_cache
    stage3_cache = branch.stage3_cache

    # ── The value_fn closure (HOT PATH) ───────────────────────────────────
    value_fn = function(value_next::NamedTuple,
                         xVals::AbstractVector, model)
        params_local = model.params

        # Input is a per-env-var NamedTuple. N=1 fast-path
        # has length-1 NamedTuple keyed by `env_var`.
        value_next_mat = value_next[env_var]
        TF = promote_type(eltype(xVals), eltype(value_next_mat))

        # ── Unpack aggregate variables ────────────────────────────────────
        namedvars = NamedTuple{var_names(model)}(Tuple(xVals))
        agg_nt    = NamedTuple{agg_vars}(Tuple(namedvars[av] for av in agg_vars))

        # ── Grids ─────────────────────────────────────────────────────────
        a_grid = model.heterogeneity[endog_state].grid
        n_a    = length(a_grid)

        # The exog transition is evaluated at the live (possibly Dual) values: a
        # dynamic matrix whose entries reference model variables (labor search:
        # f, s) must carry ∂Π/∂variables into E[V'] — households' expectations of
        # future transitions are a first-order channel of the Jacobian
        # (2026-09-26). Static matrices ignore `vars_nt` and stay Float64.
        Π_exog = model.compiled_functions.exog_Π_fn(model.params, namedvars)
        n_e    = size(Π_exog, 1)
        E_Va   = value_next_mat * Π_exog'

        exog_nt = NamedTuple{Tuple(block.exog_states)}(
            Tuple(TF.(repeat(model.exog_grids[s]', n_a, 1)) for s in block.exog_states)
        )
        a_next_mat = TF.(repeat(a_grid, 1, n_e))    # Stage 1: a_next = grid (EGM)
        a_cur_mat  = TF.(repeat(a_grid, 1, n_e))    # Stage 3: a_prev = grid (state)

        bound_num = has_comp ? (
            bound_val isa Symbol ?
                TF(getfield(params_local, bound_val)) : TF(bound_val)
        ) : zero(TF)

        # ── Stage 1: unconstrained Newton on EGM grid ─────────────────────
        comp_zeros_nt = NamedTuple{comp_lag_syms}(
            ntuple(_ -> zero(TF), length(comp_lag_syms)))
        # θ_stage1 fields are name-derived (see closure-outer-scope
        # `EVa_field`, `a_next_field`). For state=:a env=:Va they're
        # `:EVa` and `:a_next` — the legacy literals.
        stage1_extras = NamedTuple{(EVa_field, a_next_field)}(
            (TF.(E_Va), a_next_mat))
        # `__scope__`: injected RuntimeScope (live params + heterogeneity) for any
        # inline user functions in the EGM equations. Harmless extra field
        # when the block has none — referenced only by user-fn codegen.
        θ_stage1 = merge(params_local, agg_nt, exog_nt,
                         stage1_extras,
                         comp_zeros_nt,
                         (__scope__ = RuntimeScope(params_local, model.heterogeneity,
                                                    _model_user_fns(model)),
                          __strict__ = nothing))

        # Float64-only warm-start cache (Dual safety per EGMSolver.jl L625-665).
        if stage1_cache[] !== nothing &&
                eltype(stage1_cache[][1]) == Float64 &&
                size(stage1_cache[][1]) == (n_a, n_e)
            x_stage1 = [TF.(m) for m in stage1_cache[]]
        else
            x_stage1 = [ones(TF, n_a, n_e) for _ in 1:k_stage1]
        end

        ε_egm = model.compspec.ε_egm
        _, _, st1_status = _solve_stage_reduction!(stage1_red, x_stage1,
                                                    θ_stage1, ε_egm)

        a_endog    = x_stage1[k_stage1]   # _egm_a_prev was the last unknown
        not_finite = !all(isfinite, a_endog)
        unsorted_j = not_finite ? Int[] :
                     [j for j in 1:n_e if !issorted(@view(a_endog[:, j]))]
        if st1_status === :diverged || not_finite || !isempty(unsorted_j)
            throw(NaNInValueFunction())
        end
        stage1_cache[] = _cache_primal(x_stage1)

        # ── Stage 2: interpolate ALL Stage 1 outputs from EGM grid → a_grid ─
        # Pure inversion (a', b')_endog → (a, b)_exog plus a clamp on the
        # savings policy. Every interpolated policy/lagrangian is a
        # *warm-start* for Stage 3 — Stage 3 re-solves the system at the
        # clamped a_prime and that's where authoritative values for c/n/λ/Va
        # come from.
        in_mats  = Vector{Matrix{TF}}(undef, k_stage1)
        out_mats = Vector{Matrix{TF}}(undef, k_stage1)
        for i in 1:(k_stage1 - 1)
            in_mats[i]  = x_stage1[i]
            out_mats[i] = Matrix{TF}(undef, n_a, n_e)
        end
        in_mats[k_stage1]  = a_next_mat   # a_grid as the y-axis → interpolates to a_prime
        out_mats[k_stage1] = Matrix{TF}(undef, n_a, n_e)

        _egm_interpolate!(out_mats, in_mats, a_endog, a_grid)
        a_prime = out_mats[k_stage1]
        has_comp && (a_prime = max.(a_prime, bound_num))

        # ── Stage 3: solve [non-endog FOCs ∪ envelope ∪ eq_constraints] ───
        # The ESV FOC is dropped, envelope condition takes its
        # place. Unknowns are [non-endog policies, eq_lagrangians, Va_new].
        # θ knowns: params, agg, exog, EVa (carried for compatibility with
        # any FOC that still references it pre-substitution), a_next = a_prime,
        # a_prev = a_grid, comp_lagrangians = 0 (fast-path collapse).
        # Field names are derived from variable names (see closure-outer-scope
        # `*_field` bindings); for state=:a env=:Va they collapse to legacy.
        stage3_extras = NamedTuple{(EVa_field, a_next_field, a_prev_field)}(
            (TF.(E_Va), a_prime, a_cur_mat))
        θ_stage3 = merge(params_local, agg_nt, exog_nt, stage3_extras,
                         (__scope__ = RuntimeScope(params_local, model.heterogeneity,
                                                    _model_user_fns(model)),
                          __strict__ = _HET_STRICT[]))
        for μ_sym in comp_lag_syms
            θ_stage3 = merge(θ_stage3,
                              NamedTuple{(μ_sym,)}((zeros(TF, n_a, n_e),)))
        end

        # Warm-start Stage 3 unknowns: policies + eq_lags from interpolated
        # Stage 1 outputs (close to fixed point); Va_new from zeros.
        # If a Float64 cache exists, prefer it.
        x_stage3 = if stage3_cache[] !== nothing &&
                       eltype(stage3_cache[][1]) == Float64 &&
                       size(stage3_cache[][1]) == (n_a, n_e)
            [TF.(m) for m in stage3_cache[]]
        else
            tmp = Vector{Matrix{TF}}(undef, k_stage3)
            for (i, src_i) in enumerate(policy_idx_in_stage1)
                tmp[i] = copy(out_mats[src_i])
            end
            for (i, src_i) in enumerate(lag_idx_in_stage1)
                tmp[n_pol + i] = copy(out_mats[src_i])
            end
            # Definition slots warm-started from their interpolated Stage-1 values
            # (mostly seq_steps — recomputed in Stage 3 — but must be initialized).
            for (i, src_i) in enumerate(def_idx_in_stage1)
                tmp[n_pol + n_lag + i] = copy(out_mats[src_i])
            end
            tmp[va_idx] = zeros(TF, n_a, n_e)
            tmp
        end

        _solve_stage_reduction!(stage3_red, x_stage3, θ_stage3, ε_egm)
        _store_stage3_cache!(stage3_cache, x_stage3)
        Va_new = x_stage3[va_idx]

        # ── Return NamedTuple{(env_var, policy_vars...)} ──────────────────
        # Non-endog policies come from Stage 3 (authoritative); the savings
        # policy comes from Stage 2's clamped interpolation. The envelope is
        # keyed by the env_var name (e.g. `:Va`); with several ESVs the
        # branching path returns one key per env_var.
        stage3_pol_idx = Dict{Symbol,Int}(pv => i for (i, pv) in enumerate(unc_policy_vars))
        ret_keys  = Tuple([env_var; policy_vars])
        val_exprs = Any[Va_new]
        for pv in policy_vars
            push!(val_exprs,
                  pv === endog_policy_var ? a_prime :
                                             x_stage3[stage3_pol_idx[pv]])
        end
        return NamedTuple{ret_keys}(Tuple(val_exprs))
    end

    reset_fn = () -> (stage1_cache[] = nothing;
                       stage3_cache[] = nothing;
                       nothing)

    # Snapshot / restore the EGM warm start. `reset_warmstart!` throws the warm
    # start away; these preserve it while still making a residual evaluation start
    # from a KNOWN state. The finite-difference steady-state Jacobian needs every
    # column probed from an identical warm start (otherwise `J` depends on the
    # order the columns are computed in — see `_fd_jacobian_columns!`), but it does
    # not need them probed COLD, and probing cold costs ~4x.
    #
    # Capture copies: `value_fn` stores the solved arrays into the cache by
    # reference, and a later call would otherwise mutate a snapshot in place.
    snapshot_fn = () -> (_snap_cache(stage1_cache[]), _snap_cache(stage3_cache[]))
    restore_fn  = function (s)
        s === nothing && return (reset_fn(); nothing)
        stage1_cache[] = _snap_cache(s[1])
        stage3_cache[] = _snap_cache(s[2])
        nothing
    end

    # The fast path keeps the V ≡ 1 cold start (no KKT selection to mislead).
    return (value_fn = value_fn, reset_warmstart! = reset_fn,
             snapshot_warmstart = snapshot_fn, restore_warmstart! = restore_fn,
             env_var_keys = (env_var,), initial_value = nothing)
end


"""Deep-enough copy of one stage cache (`nothing` or a `Vector{Matrix}`)."""
_snap_cache(c) = c === nothing ? nothing : [copy(m) for m in c]


# ─────────────────────────────────────────────────────────────────────────────
# _compile_branches — compile every binding pattern, in parallel when possible
# ─────────────────────────────────────────────────────────────────────────────

"""
    _compile_branches(block, basics, patterns) → Vector{EGMBranch}

Compile one EGM branch per binding pattern, dropping the ill-posed ones, and
return the survivors in `patterns` order. Runs the branches concurrently only
when `_PARALLEL_BRANCH_COMPILE[]` (opt-in, see `set_parallel_branch_compile!`)
and `nthreads() > 1`; the serial path is preserved exactly at one thread.

The branches are *mathematically* independent — same equations, different
(knowns, unknowns) partition, nothing flowing between them — and they dominate a
build (two-asset: 252 s of 345 s). Per-branch cost 66.0 / 28.2 / 118.3 / 39.6 s
puts the Amdahl cap at `Σ_b t_b / max_b t_b` = **2.13x**, set by imbalance, not
core count.

**We measure 1.25x, not 2.13x, and the gap is not scheduling.** `_compile_branch`
does not compute a value; it *generates code into the running process*. Every
branch calls one stateful compiler — `_mtk_compile_stage` → MTK
`structural_simplify`, then Symbolics, then `@RuntimeGeneratedFunction` — and
those mutate global tables. Both libraries are unsafe to enter concurrently, and
they fail differently: MTK races corrupt the *structure* (‖F₀‖ moves), while
Symbolics races silently lose *closed forms* (`analytic_joint` → `triangular`),
which every residual check passes straight through because Newton finds the same
root. `_LOCK_MTK` and `_LOCK_SYMBOLIC` serialize both; what still overlaps is the
AST pre-write, `_resolve_seq_steps` and RGF codegen, and that is the 1.25x.

Four things make this safe, and none is optional:

  * **Both library locks.** `set_parallel_branch_compile!(true)` forces them on.
    Locking only one is worse than locking neither: a lock re-phases everything it
    does not cover, so serializing Symbolics released all four branches into the
    unprotected MTK phase in lockstep (‖F₀‖ 17.18 vs 8.96).
  * **`_egm_strategy_log` order.** `_detect_strategy` writes one line per branch.
    Each branch gets its own sink (`_EGM_LOG_SINK`) and the buffers are spliced
    back in pattern order, so the log is bit-identical to the serial build and
    the strategy-log no-downgrade gate keeps its meaning. See `_egm_log!`.
  * **Exceptions.** `Threads.@threads` would wrap a throw in `TaskFailedException`,
    which defeats the by-type recovery elsewhere in Helix. Each task catches its
    own error; we then rethrow the ORIGINAL from the lowest-index branch, so a
    failing build reports the same exception it reports serially.
  * **The gate is the strategy log, never ‖F₀‖.** See `test/perf_invariants.jl`.

The clean fix is processes, not threads: separate address spaces share no method
table. That needs `Expr` trees on the wire, which `EGMStagePlan` provides.
"""
function _compile_branches(block, basics::NamedTuple, patterns)
    n = length(patterns)
    results = Vector{Union{EGMBranch,Nothing}}(undef, n)
    errors  = Vector{Any}(nothing, n)
    logs    = [String[] for _ in 1:n]
    times   = zeros(Float64, n)
    timing  = _BUILD_TIMING_ON[]

    _compile_one!(i, p) = begin
        t0 = timing ? time() : 0.0
        try
            # `_SEARCH_CTX`: stamp the branch pattern onto search-cost trace records (the
            # stage half is filled in by `_mtk_compile_stage`).
            results[i] = @with(_EGM_LOG_SINK => logs[i],
                               _SEARCH_CTX => (branch = string(Int.(p)), stage = ""),
                               _compile_branch(block, basics, p))
        catch e
            errors[i]  = e
            results[i] = nothing
        end
        timing && (times[i] = time() - t0)
    end

    if _PARALLEL_BRANCH_COMPILE[] && Threads.nthreads() > 1 && n > 1
        @sync for (i, p) in enumerate(patterns)
            Threads.@spawn _compile_one!(i, p)
        end
    else
        for (i, p) in enumerate(patterns)
            _compile_one!(i, p)
        end
    end

    # Deterministic failure: the lowest-index branch's ORIGINAL exception.
    for i in 1:n
        errors[i] === nothing || throw(errors[i])
    end

    # Splice the per-branch logs back in pattern order, into the caller's sink
    # when it has one (as the serial path's `_egm_log!` does), else the global log.
    let outer = _EGM_LOG_SINK[] === nothing ? _egm_strategy_log[] : _EGM_LOG_SINK[]
        for l in logs
            append!(outer, l)
        end
    end

    if timing
        empty!(_BUILD_BRANCH_TIMES)
        for (i, p) in enumerate(patterns)
            push!(_BUILD_BRANCH_TIMES, (copy(p), times[i], results[i] !== nothing))
        end
    end

    return EGMBranch[br for br in results if br !== nothing]
end


# ─────────────────────────────────────────────────────────────────────────────
# _compile_het_block_branching — full 2^M branching
# ─────────────────────────────────────────────────────────────────────────────

"""
    _compile_het_block_branching(block, het, params, names)
        → (; value_fn, reset_warmstart!, snapshot_warmstart, restore_warmstart!,
             env_var_keys, initial_value)

Branching path. Enumerates all 2^M binding patterns over the comp-
constraints, compiles a separate (Stage 1, Stage 2 meta, Stage 3) per branch,
and produces a `value_fn` closure that runs every well-posed branch at each
call and selects per-cell by KKT feasibility (`_select_branch_outputs`).

For N=1, M=1 (KS / OneAsset) this produces 2 branches: slack ([F]) and
binding ([T]). The selection rule, generalized for M>1, collapses to the
familiar "max with bound" behaviour at N=1, M=1 modulo solver tolerance —
which is the validation target.
"""
function _compile_het_block_branching(block,
                                       heterogeneity::NamedTuple,
                                       params::NamedTuple,
                                       param_names::Set{Symbol})
    basics = _resolve_block_basics(block, params, param_names)

    M = length(basics.comp_lag_syms)
    N = length(basics.endog_policy_vars)

    # ── Compile every well-posed branch ──────────────────────────────────
    patterns = _enumerate_binding_patterns(M)
    branches = _compile_branches(block, basics, patterns)
    isempty(branches) && helix_error(:HX_BUILD_NO_BRANCHES; M)

    # The branch count feeds the ✓ closer at the build call
    # site (_LAST_HET_BRANCHES); the pattern list is a log-only record. A quiet
    # build (the prewarm) prints no closer and must not overwrite the count a
    # visible build is about to print.
    _flow_quiet() || (_LAST_HET_BRANCHES[] = length(branches))
    _log_line("[HX-RUN-BUILD-HETCOMP] branching: compiled $(length(branches)) " *
              "branches; patterns $(Tuple(b.binding_pattern for b in branches))")

    # ── Per-branch runtime metadata bundles (closure-time, hoisted) ──────
    brts = NamedTuple[]
    for branch in branches
        topology = _resolve_branch_topology(basics, branch.binding_pattern)
        # topology.well_posed already true (else branch would have been skipped)

        stage1_x_syms = Dict{Symbol,Int}(v => i for (i, v) in enumerate(branch.stage1.unknowns))
        stage3_x_syms = Dict{Symbol,Int}(v => i for (i, v) in enumerate(branch.stage3.unknowns))

        pol_idx_stage1 = [stage1_x_syms[pv] for pv in basics.unc_policy_vars]
        lag_idx_stage1 = [stage1_x_syms[lg] for lg in basics.eq_lagrangians]
        bμ_idx_stage1  = [stage1_x_syms[μ]  for μ in topology.binding_lag_unknowns]
        # `free_egm_idx_stage1[i]` is the Stage-1 unknown slot holding the
        # endogenous coord `_egm_<state>_prev` for the i-th free ESV (in
        # `topology.free_esvs` order). The Stage-2 ENGINE call indexes into
        # `x_stage1` at these slots to recover the curvilinear grid coords.
        free_egm_idx_stage1 = Int[]
        for i in topology.free_esvs
            s = basics.endog_policy_vars[i]
            push!(free_egm_idx_stage1, stage1_x_syms[Symbol("_egm_", s, "_prev")])
        end

        pol_to_stage3_idx = Dict{Symbol,Int}(
            pv => stage3_x_syms[pv] for pv in basics.unc_policy_vars)
        # `va_idx_stage3[i]` is the Stage-3 unknown slot holding the
        # i-th ESV's envelope `_egm_<env>_new`, in `basics.env_vars` order
        # (which mirrors ESV order from the parser).
        va_idx_stage3 = Int[]
        for i in 1:N
            push!(va_idx_stage3,
                  stage3_x_syms[Symbol("_egm_", basics.env_vars[i], "_new")])
        end

        # `definitions:` slot maps (by-name, no positional assumptions): the
        # Stage-3 definition unknowns are warm-started from the Stage-2-
        # interpolated Stage-1 definition outputs, mirroring the fast path.
        def_idx_stage1 = Int[stage1_x_syms[dv] for dv in basics.definition_vars]
        def_idx_stage3 = Int[stage3_x_syms[dv] for dv in basics.definition_vars]

        n_pol = length(basics.unc_policy_vars)
        n_lag = length(basics.eq_lagrangians)

        # Result keys: (env_vars..., policy_vars..., comp_lag_syms...).
        # Selection consumes the comp_lag matrices for KKT feasibility;
        # final output drops them. One key per env_var (length 1 for N=1, length N for N≥2).
        result_keys = Tuple([basics.env_vars...; basics.policy_vars; basics.comp_lag_syms])

        push!(brts, (;
            binding_pattern         = branch.binding_pattern,
            free_esvs               = topology.free_esvs,
            pinned_esvs             = topology.pinned_esvs,
            pinned_bound_per_esv    = topology.pinned_bound_per_esv,
            slack_lag_zeros         = topology.slack_lag_zeros,
            binding_lag_unknowns    = topology.binding_lag_unknowns,
            comp_lag_syms           = basics.comp_lag_syms,
            M                       = M,
            n_pol                   = n_pol,
            n_lag                   = n_lag,
            n_endog                 = N,
            k_stage1                = length(branch.stage1.unknowns),
            k_stage3                = length(branch.stage3.unknowns),
            d_free                  = length(topology.free_esvs),
            pol_idx_stage1          = pol_idx_stage1,
            lag_idx_stage1          = lag_idx_stage1,
            bμ_idx_stage1           = bμ_idx_stage1,
            free_egm_idx_stage1     = free_egm_idx_stage1,
            va_idx_stage3           = va_idx_stage3,
            def_idx_stage1          = def_idx_stage1,
            def_idx_stage3          = def_idx_stage3,
            n_def                   = length(basics.definition_vars),
            pol_to_stage3_idx       = pol_to_stage3_idx,
            result_keys             = result_keys,
            policy_vars             = basics.policy_vars,
            endog_policy_vars       = basics.endog_policy_vars,
            env_vars                = basics.env_vars,
        ))
    end

    # ── Selection-time metadata (closure-build, runtime params filled later)
    basics_rt_template = (;
        M                = M,
        comp_lag_syms    = basics.comp_lag_syms,
        comp_var_for_k   = basics.comp_var_for_k,
        comp_bound_for_k = basics.comp_bound_for_k,
        policy_vars      = Tuple(basics.policy_vars),
        env_vars         = Tuple(basics.env_vars),
    )

    agg_vars         = Tuple(basics.agg_vars)
    # General-N capture: length-1 for N=1, length-N for N≥2.
    endog_states_outer = Tuple(basics.endog_states)
    env_vars_outer     = Tuple(basics.env_vars)
    branches_local     = branches
    brts_local         = brts

    _debug_compiled_het[] = (branches = branches_local, brts = brts_local,
                              basics_rt_template = basics_rt_template)

    # ── value_fn closure (HOT PATH) ──────────────────────────────────────
    # `slice` (OrderedBackward.jl): `nothing` for a whole-grid sweep (the
    # default everywhere), or `(cols = Vector{Int}, E_V = NamedTuple)` to solve
    # ONLY those joint-exogenous columns with a PRECOMPUTED expectation (the
    # ordered backward pass supplies each slice's E[V'] from already-solved
    # successor slices, so the Π_joint product is never formed). Every stage
    # downstream is shape-agnostic — the sliced ctx simply carries n_e =
    # length(cols) and column-subset exogenous attributes. Sliced calls run
    # Stage 4 quiet (`quiet_kkt`); the ordered driver aggregates and reports
    # KKT fallbacks once per pass. Warm-start note: all slices share one width
    # (n_e_joint / n_slices), so the per-branch stage caches naturally carry
    # the PREVIOUS slice's solution — adjacent-age policies are near-identical,
    # making that the best available seed; the whole-grid verification sweep
    # afterwards rewrites the caches at full width (its cold-vs-warm cost is
    # one sweep's Newton iterations, dwarfed by the ~J-sweep saving).
    value_fn = function(value_next::NamedTuple,
                         xVals::AbstractVector, model; slice = nothing)
        params_local = model.params

        # Input is a per-env-var NamedTuple keyed by
        # env_vars_outer. Compute one E[V_next] matrix per env_var (E_V = V · Π');
        # downstream (`_run_branch_runtime!` → `EVa_pairs`) looks up the right
        # matrix per env_var via `ctx.E_V_per_env[v]`. For N=1 this NT collapses
        # to a single entry and the comprehension at L1760 below recovers the
        # legacy behaviour.
        TF = promote_type(eltype(xVals),
                          (eltype(value_next[v]) for v in env_vars_outer)...)

        namedvars = NamedTuple{var_names(model)}(Tuple(xVals))
        agg_nt    = NamedTuple{agg_vars}(Tuple(namedvars[av] for av in agg_vars))

        # General-N endog-grid info: per-ESV 1D grids in ESV order, plus
        # per-axis sizes. `n_a` is the *total* cell count (prod over dims) —
        # matches `length(grid)` for N=1, generalizes for N≥2.
        endog_grids     = [model.heterogeneity[s].grid for s in endog_states_outer]
        endog_dim_sizes = [length(g) for g in endog_grids]
        n_a             = prod(endog_dim_sizes)

        local n_e, E_V_per_env, exog_nt, _t_ev
        if slice === nothing
            # Live (possibly Dual) values — see the N=1 value_fn: ∂Π/∂variables
            # is a first-order channel of the Jacobian for dynamic matrices.
            Π_exog = model.compiled_functions.exog_Π_fn(model.params, namedvars)
            n_e    = size(Π_exog, 1)
            _t_ev  = _sweep_now()          # serial: E[V] and the per-call ctx assembly
            E_V_per_env = NamedTuple{env_vars_outer}(
                Tuple(value_next[v] * Π_exog' for v in env_vars_outer))

            exog_nt = NamedTuple{Tuple(block.exog_states)}(
                Tuple(TF.(repeat(model.exog_grids[s]', n_a, 1)) for s in block.exog_states)
            )
        else
            # Sliced call (ordered backward pass): expectation precomputed by
            # the driver; exogenous attributes restricted to the slice columns.
            n_e    = length(slice.cols)
            _t_ev  = _sweep_now()
            E_V_per_env = NamedTuple{env_vars_outer}(
                Tuple(slice.E_V[v] for v in env_vars_outer))
            exog_nt = NamedTuple{Tuple(block.exog_states)}(
                Tuple(TF.(repeat(model.exog_grids[s][slice.cols]', n_a, 1))
                      for s in block.exog_states)
            )
        end

        # Per-ESV grid broadcasts. Each entry is a
        # `(prod(endog_dim_sizes), n_e)` matrix where ESV i's grid value is
        # broadcast across the cell axis (column-major over endog dims).
        # For N=1, `endog_grid_mats[1]` equals the legacy `a_grid_mat`.
        endog_grid_mats = _build_endog_grid_mats(endog_grids, endog_dim_sizes,
                                                  endog_states_outer, n_e, TF)
        ε_egm           = model.compspec.ε_egm

        # `uf_scope`: injected RuntimeScope (live params + heterogeneity) threaded
        # into each branch's stage θ for inline user functions in EGM equations
        # Built once per value_fn call.
        ctx = (; TF, n_a, n_e,
                  endog_grids, endog_dim_sizes, endog_grid_mats,
                  E_V_per_env, exog_nt, agg_nt, params_local, ε_egm,
                  uf_scope = RuntimeScope(params_local, model.heterogeneity,
                                           _model_user_fns(model)),
                  strict   = _HET_STRICT[])
        _rec_sweep!(:serial_expectation_ctx, _t_ev)

        # Run every branch.
        #
        # The loop is embarrassingly parallel (shared `ctx` is read-only;
        # each branch's warm-start Refs live on its own `EGMBranch`; writes go to
        # distinct `branch_results[b]`). But with B branches on ≥B threads the
        # parallel speedup is `Σ_b t_b / max_b t_b`, NOT B — so we record each
        # branch's time separately, because an imbalanced loop is barely threadable
        # regardless of core count.
        # THREAD SAFETY (verified): `ctx` is read-only; each branch's Stage-1/3
        # warm-start caches are `Ref` fields on its OWN `EGMBranch`, never shared;
        # writes go to distinct `branch_results[b]`. `@threads` needs no
        # restructuring. `:dynamic` (the default) rather than `:static` because the
        # branches are badly imbalanced — measured 10.5 / 1.6 / 6.2 / 2.9 s — so a
        # static split would strand the cheap branches.
        #
        # AMDAHL. With B branches on ≥B threads the parallel portion speeds up by
        # `Σ_b t_b / max_b t_b`, NOT by B. Measured spread = 2.01, so this is worth
        # ~1.94x on a sweep and no more, whatever the core count. It does NOT reduce
        # the NUMBER of sweeps: the VFI is a serial fixed point (λ = 0.9773).
        #
        # At `nthreads() == 1` `@threads` runs the loop inline, so this is a no-op
        # for the default configuration and for every N=1 model (which takes the
        # single-branch fast path and never reaches this code).
        # EXCEPTIONS. `_run_branch_runtime!` throws `NaNInValueFunction` (and the
        # EGM solve can throw `DomainError`). `NewtonRaphson.jl:598,648` recover from
        # exactly those two by type. Under `@threads` an exception escapes wrapped in
        # a `TaskFailedException`, those guards would fail, and a recoverable
        # backward-iteration failure would become a hard error. So we catch per
        # branch and rethrow the ORIGINAL, from the lowest-index failing branch (for
        # determinism), on the main task after the loop.
        branch_results = Vector{Any}(undef, length(branches_local))
        _t_bl = _sweep_now()
        if Threads.nthreads() > 1 && length(branches_local) > 1
            branch_errs = Vector{Any}(nothing, length(branches_local))
            Threads.@threads for b in eachindex(branches_local)
                _t_b = _sweep_now()
                try
                    branch_results[b] = _run_branch_runtime!(branches_local[b],
                                                              brts_local[b], ctx)
                catch e
                    branch_errs[b]    = e
                    branch_results[b] = nothing
                end
                _rec_sweep!(Symbol("branch_", b), _t_b)
            end
            for e in branch_errs
                e === nothing || throw(e)
            end
        else
            for b in eachindex(branches_local)
                _t_b = _sweep_now()
                branch_results[b] = _run_branch_runtime!(branches_local[b],
                                                          brts_local[b],
                                                          ctx)
                _rec_sweep!(Symbol("branch_", b), _t_b)
            end
        end
        _rec_sweep!(:branch_loop_total, _t_bl)

        # Stage 4: per-cell KKT-feasibility selection. Sliced calls run quiet —
        # the ordered driver aggregates fallbacks across slices and warns once.
        basics_rt = merge(basics_rt_template,
                          (params_local = params_local,
                           quiet_kkt    = slice !== nothing))
        _t_sel = _sweep_now()          # serial: per-cell KKT branch selection
        out = _select_branch_outputs(branch_results, branches_local, basics_rt)
        _rec_sweep!(:serial_select_branch, _t_sel)
        return out
    end

    # Cold-start marginal values for the steady-state search, in place of V ≡ 1.
    # "Keep holdings, consume income": every ESV's next-period choice equals its
    # current state, constraints slack, the remaining policies from the budget
    # and FOCs, and the envelope conditions evaluated there — i.e. Stage 3 of the
    # all-slack branch with `<state>_next = <state>_prev`. Generic (the model's
    # own equations) and concave in wealth. V ≡ 1 says an extra unit of any
    # asset is worth the same at every wealth; on the two-asset model the KKT
    # selection then fell back in thousands of cells and the iteration settled
    # on a degenerate fixed point with no KKT-feasible branch anywhere (A = 0).
    b_slack = findfirst(br -> !any(br.binding_pattern), branches_local)
    init_fn = b_slack === nothing ? nothing : function (xVals::AbstractVector, model)
        TF   = eltype(xVals)
        brt  = brts_local[b_slack]
        prms = model.params
        namedvars = NamedTuple{var_names(model)}(Tuple(xVals))
        agg_nt    = NamedTuple{agg_vars}(Tuple(namedvars[av] for av in agg_vars))
        grids     = [model.heterogeneity[s].grid for s in endog_states_outer]
        sizes     = [length(g) for g in grids]
        n_a       = prod(sizes)
        n_e       = size(model.compiled_functions.exog_Π_fn(prms, namedvars), 1)
        exog_nt   = NamedTuple{Tuple(block.exog_states)}(
            Tuple(TF.(repeat(model.exog_grids[s]', n_a, 1)) for s in block.exog_states))
        gmats     = _build_endog_grid_mats(grids, sizes, endog_states_outer, n_e, TF)
        esv       = brt.endog_policy_vars
        stay_nt   = NamedTuple{Tuple(Symbol(v, "_next") for v in esv)}(Tuple(gmats))
        prev_nt   = NamedTuple{Tuple(Symbol(v, "_prev") for v in esv)}(Tuple(gmats))
        μ_nt      = NamedTuple{Tuple(brt.comp_lag_syms)}(
            Tuple(zeros(TF, n_a, n_e) for _ in brt.comp_lag_syms))
        θ = merge(prms, agg_nt, exog_nt, stay_nt, prev_nt, μ_nt,
                  (__scope__ = RuntimeScope(prms, model.heterogeneity, _model_user_fns(model)),
                   __strict__ = nothing))
        # A definition may read <env>(+1): give it the cold expectation.
        brt.n_def > 0 && (θ = merge(θ, NamedTuple{Tuple(Symbol("E", v) for v in brt.env_vars)}(
                                           Tuple(ones(TF, n_a, n_e) for _ in brt.env_vars))))
        x = [ones(TF, n_a, n_e) for _ in 1:brt.k_stage3]
        for vi in brt.va_idx_stage3
            x[vi] = zeros(TF, n_a, n_e)
        end
        _solve_stage_reduction!(branches_local[b_slack].stage3, x, θ, model.compspec.ε_egm)
        return NamedTuple{env_vars_outer}(
            Tuple(_positive_finite!(x[vi]) for vi in brt.va_idx_stage3))
    end

    reset_fn = function ()
        for br in branches_local
            br.stage1_cache[] = nothing
            br.stage3_cache[] = nothing
        end
        nothing
    end

    # Per-branch snapshot / restore of the EGM warm start. See the N=1 path above
    # for why this exists (deterministic FD Jacobian columns without going cold).
    snapshot_fn = () -> [(_snap_cache(br.stage1_cache[]), _snap_cache(br.stage3_cache[]))
                         for br in branches_local]
    restore_fn  = function (s)
        s === nothing && return (reset_fn(); nothing)
        length(s) == length(branches_local) ||
            error("restore_warmstart!: snapshot has $(length(s)) branches, " *
                  "block has $(length(branches_local))")
        for (br, sb) in zip(branches_local, s)
            br.stage1_cache[] = _snap_cache(sb[1])
            br.stage3_cache[] = _snap_cache(sb[2])
        end
        nothing
    end

    return (value_fn = value_fn, reset_warmstart! = reset_fn,
             snapshot_warmstart = snapshot_fn, restore_warmstart! = restore_fn,
             env_var_keys = env_vars_outer, initial_value = init_fn)
end
