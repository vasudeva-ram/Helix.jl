# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ReductionExperiments.jl
#
# Diagnostic harness for inspecting transition-reduction output without rebuilding
# the model. Operates on a pre-built `ModelSpec` so iteration is fast even for
# TwoAsset (whose full build is ~8 min, dominated by EGM compilation). The
# companion `build_reduction_inputs` builder bypasses that compilation entirely
# when only the reduction needs inspection.
#
# Diagnostic-only. The varied `force_genuine` policies are surfaced as a single
# parameterised driver so future work on optimal-reduction (e.g. auto-detected
# solved blocks) has a place to hang
# additional inspection passes without rewriting from scratch.

import Logging
using Logging: AbstractLogger, with_logger, current_logger


# ─────────────────────────────────────────────────────────────────────────────
# Lightweight build path — bypass EGM + residual compilation.
# ─────────────────────────────────────────────────────────────────────────────

"""
    build_reduction_inputs(yaml_path) -> ModelSpec

Parse a YAML model file into a `ModelSpec` populated with everything the
reduction harness needs (`variables`, `equations`, `hh_agg_inputs`, the param
dicts) while skipping the expensive EGM + residual compilation. For TwoAsset
this turns a ~8 min build into ~10s.

The returned spec carries `nothing` stubs in `compiled_functions.value_fn /
main_residuals_fn` and `nothing` for `ss_structure_*`, so
it is suitable for `build_transition_reduction*` / `compare_reductions` only —
it cannot be passed to `find_ss`, `get_jacobian`, or any runtime path.
"""
build_reduction_inputs(yaml_path::AbstractString) =
    build_model_from_yaml(String(yaml_path); skip_compilation = true)


# ─────────────────────────────────────────────────────────────────────────────
# Build-phase timing harness — attribute wall-clock across parse / MTK reduction
# / EGM compile / residual compile. The goal
# is to confirm which lever (reduction depth vs EGM-compile) the TwoAsset ~8-min
# build actually loads, so the OpaqueBlock work targets the right one.
# ─────────────────────────────────────────────────────────────────────────────

"""
    time_build(yaml_path; full=true, model_name=basename(path)) -> NamedTuple

Build a model with per-phase timing on and print an attribution table. The two
instrumented phases (`egm_compile`, `residual_compile`) are timed
inside `build_model_from_yaml`; the leftover (`parse_other`) is `total` minus their
sum — YAML parse, param/SS eval, aux-var setup, struct assembly, etc. The table
also has an `mtk_reduction` row, which the build no longer records, so it prints 0.

`full=false` runs the reduction-only (`skip_compilation=true`) path, in which the
EGM and residual phases are skipped (their callees are bypassed) so the table
isolates the parse. Returns `(; model_name, total, phases, spec)`
where `phases` is the per-label `Dict` plus the inferred `:parse_other`.
"""
function time_build(yaml_path::AbstractString;
                    full::Bool = true,
                    model_name::AbstractString = basename(String(yaml_path)))
    empty!(_BUILD_TIMINGS)
    prev = _BUILD_TIMING_ON[]
    _BUILD_TIMING_ON[] = true
    t0 = time()
    spec = try
        build_model_from_yaml(String(yaml_path); skip_compilation = !full)
    finally
        _BUILD_TIMING_ON[] = prev
    end
    total   = time() - t0
    phases  = copy(_BUILD_TIMINGS)
    recorded = sum(values(phases); init = 0.0)
    phases[:parse_other] = max(total - recorded, 0.0)

    _print_build_timing(model_name, total, phases; full = full)
    # When the search-cost trace is on, print its aggregation right after the
    # phase table so one `time_build` call delivers the full attribution.
    _SEARCH_LOG_ON[] && search_report()
    return (; model_name, total, phases, spec)
end

# Fixed display order; unrecorded phases (e.g. under skip_compilation) print 0.
const _BUILD_PHASE_ORDER = (:parse_other, :mtk_reduction, :egm_compile, :residual_compile)
const _BUILD_PHASE_LABEL = Dict(
    :parse_other      => "parse + other",
    :mtk_reduction    => "MTK reduction",
    :egm_compile      => "EGM compile",
    :residual_compile => "residual compile",
)

function _print_build_timing(model_name, total, phases; full::Bool = true)
    println("\n", "═"^58)
    println("  build timing — ", model_name, full ? "" : "  (reduction-only)")
    println("═"^58)
    for k in _BUILD_PHASE_ORDER
        secs = get(phases, k, 0.0)
        pct  = total > 0 ? 100 * secs / total : 0.0
        @printf("  %-18s %8.2f s   %5.1f%%\n", _BUILD_PHASE_LABEL[k], secs, pct)
    end
    println("  ", "─"^54)
    @printf("  %-18s %8.2f s   %5.1f%%\n", "total", total, 100.0)
    println("═"^58, "\n")
    return nothing
end


# ─────────────────────────────────────────────────────────────────────────────
# Logger that captures @warn messages matching a pattern into a vector while
# forwarding everything else to the parent logger.
# ─────────────────────────────────────────────────────────────────────────────

struct _CapturingLogger <: AbstractLogger
    parent  :: AbstractLogger
    msgs    :: Vector{String}
    pattern :: Regex
end

Logging.min_enabled_level(l::_CapturingLogger) = Logging.min_enabled_level(l.parent)
Logging.shouldlog(l::_CapturingLogger, lvl, m, g, id) = Logging.shouldlog(l.parent, lvl, m, g, id)
Logging.catch_exceptions(l::_CapturingLogger) = Logging.catch_exceptions(l.parent)

function Logging.handle_message(l::_CapturingLogger, lvl, msg, _module, group, id,
                                 file, line; kwargs...)
    if lvl >= Logging.Warn && occursin(l.pattern, string(msg))
        push!(l.msgs, string(msg))
        return nothing  # suppress — keeps comparison output clean
    end
    return Logging.handle_message(l.parent, lvl, msg, _module, group, id, file, line; kwargs...)
end


# ─────────────────────────────────────────────────────────────────────────────
# Pre-MTK forced-genuine policy selection.
#
# Returns (forced_vars, forced_eqs) such that forced_vars become MTK knowns and
# their matched equations are withheld from MTK as residuals.
# ─────────────────────────────────────────────────────────────────────────────

function _select_forced_genuine(eq_strs    :: Vector{String},
                                 endog_keys :: Vector{Symbol},
                                 hh_set     :: Set{Symbol},
                                 policy     :: Symbol)
    if policy === :none
        return (Symbol[], Int[])
    end

    n_e = length(endog_keys)
    A   = Bool[ _try_extract_rhs(eq_strs[e], endog_keys[v]) !== nothing
                for e in 1:length(eq_strs), v in 1:n_e ]
    var_to_eq, _ = _max_bipartite_match(A)

    forced_vars = Symbol[]
    forced_eqs  = Int[]
    for v in 1:n_e
        e = var_to_eq[v]
        e == 0 && continue
        eqtxt = eq_strs[e]
        _has_time_shift(eqtxt) || continue
        keep = if policy === :hh_link
            (endog_keys[v] in hh_set) || _references_sigma(eqtxt)
        elseif policy === :all_dynamic
            true
        else
            error("_select_forced_genuine: unknown policy :$policy " *
                  "(expected one of :none, :hh_link, :all_dynamic)")
        end
        keep || continue
        push!(forced_vars, endog_keys[v])
        push!(forced_eqs,  e)
    end
    return (forced_vars, forced_eqs)
end


# ─────────────────────────────────────────────────────────────────────────────
# Experimental transition-reduction driver.
# ─────────────────────────────────────────────────────────────────────────────

"""
    build_transition_reduction_exp(spec; force_genuine=:hh_link,
                                          capture_warnings=true) -> NamedTuple

Parameterised variant of the former MTK-based `build_transition_reduction`
(the production reduction is now the quotient-graph one) for inspecting the effect
of pre-MTK force-genuine policies on the reduction. Returns a NamedTuple rather
than a `TransitionReduction` so callers can attach diagnostic fields (`forced_vars`,
captured `warnings`) without coupling to the production type.

# Parameters
- `force_genuine :: Symbol`:
    - `:hh_link` (the rule of the former MTK-based production reduction): force a var genuine when its
      matched equation has a lead/lag AND the var is either an `hh_agg_input`
      or its eq references `Σ`.
    - `:none`: no pre-MTK force-genuining. MTK decides everything.
    - `:all_dynamic`: force any var whose matched equation has a lead/lag.
      Over-strict; useful as an upper-bound diagnostic.

- `capture_warnings :: Bool`: capture `Symbolics`'s `ia_solve` "cannot be
  solved" warnings into the returned `warnings` vector instead of stderr.

# Returns
NamedTuple with fields:
- `genuine_var_keys   :: Vector{Symbol}`
- `genuine_eq_indices :: Vector{Int}`
- `sequential_steps   :: Vector{SequentialStep}`
- `forced_vars        :: Vector{Symbol}` — vars forced before MTK
- `n_g, n_seq, n_e    :: Int`
- `warnings           :: Vector{String}` — captured ia_solve warnings, if any
- `force_genuine`     — knob echoed back for labelling
"""
function build_transition_reduction_exp(spec::ModelSpec;
                                         force_genuine    :: Symbol = :hh_link,
                                         capture_warnings :: Bool   = true)
    endog_keys = collect(Symbol, vars_of_type(spec, :endogenous))
    het_keys   = collect(Symbol, vars_of_type(spec, :heterogeneous))
    eq_strs    = String[eq.text for eq in spec.equations]
    n_e        = length(endog_keys)
    hh_set     = Set{Symbol}(spec.hh_agg_inputs)

    known_syms = Set{Symbol}(keys(spec.known_params)) ∪
                 Set{Symbol}(collect(Symbol, vars_of_type(spec, :exogenous))) ∪
                 Set{Symbol}(keys(spec.unknown_params)) ∪
                 Set{Symbol}(keys(spec.deferred_params))

    forced_vars, forced_eqs = _select_forced_genuine(eq_strs, endog_keys, hh_set,
                                                       force_genuine)
    forced_set   = Set{Symbol}(forced_vars)
    residual_set = Set{Int}(forced_eqs)

    # Build the eq subset MTK sees (everything not pre-claimed as a forced residual)
    keep_eq      = [e for e in 1:length(eq_strs) if e ∉ residual_set]
    eq_strs_red  = eq_strs[keep_eq]
    endog_red    = [k for k in endog_keys if k ∉ forced_set]
    known_red    = known_syms ∪ forced_set

    # Capture Symbolics ia_solve warnings, leave everything else alone.
    warnings = String[]
    mtk_result = if capture_warnings
        logger = _CapturingLogger(current_logger(), warnings,
                                   r"cannot be solved with the methods available")
        with_logger(logger) do
            _mtk_structural_analysis(eq_strs_red, endog_red, het_keys,
                                      spec.hh_agg_inputs, Symbol[], known_red, false)
        end
    else
        _mtk_structural_analysis(eq_strs_red, endog_red, het_keys,
                                  spec.hh_agg_inputs, Symbol[], known_red, false)
    end

    # Recombine pre-forced + MTK output. Map MTK reduced-eq indices back to original.
    genuine = vcat(forced_vars, collect(Symbol, mtk_result.genuine_vars))
    geneqs  = vcat(forced_eqs,  Int[keep_eq[i] for i in mtk_result.genuine_eq_indices])
    seq     = SequentialStep[SequentialStep(s.var, keep_eq[s.eq_idx], s.rhs_str)
                             for s in mtk_result.seq_steps]

    pos     = Dict(k => i for (i, k) in enumerate(endog_keys))
    genuine = sort(genuine; by = k -> get(pos, k, typemax(Int)))
    geneqs  = sort(geneqs)

    return (
        genuine_var_keys   = genuine,
        genuine_eq_indices = geneqs,
        sequential_steps   = seq,
        forced_vars        = forced_vars,
        n_g                = length(genuine),
        n_seq              = length(seq),
        n_e                = n_e,
        warnings           = warnings,
        force_genuine      = force_genuine,
    )
end


# ─────────────────────────────────────────────────────────────────────────────
# Side-by-side comparison printer.
# ─────────────────────────────────────────────────────────────────────────────

"""
    compare_reductions(spec; variants=DEFAULT_REDUCTION_VARIANTS,
                              model_name="(model)")

Run a list of reduction variants on the same `ModelSpec` and print a compact
comparison: n_g, genuine vars, sequential vars, residual equation indices, and
the number of captured `ia_solve` warnings.

Each variant is a NamedTuple `(label::String, force_genuine::Symbol)`.

# Default variants
- baseline:  the former MTK-based production rule (`:hh_link`)
- no_force:  drop the HH-link force-genuine rule entirely
- all_dyn:   over-strict upper bound (force every dynamic var genuine)
"""
function compare_reductions(spec::ModelSpec;
                             variants = DEFAULT_REDUCTION_VARIANTS,
                             model_name :: String = "(model)")
    println()
    println("═"^85)
    println("  Reduction Comparison: $model_name  (n_endog = $(length(vars_of_type(spec, :endogenous))))")
    println("═"^85)

    results = NamedTuple[]
    for v in variants
        r = build_transition_reduction_exp(spec; force_genuine = v.force_genuine)
        push!(results, (label = v.label, result = r))
    end

    for (i, (; label, result)) in enumerate(results)
        println()
        knobs = "force_genuine=:$(result.force_genuine)"
        println("[$i] $label  ($knobs)")
        println("    n_g = $(result.n_g)   n_seq = $(result.n_seq)   " *
                "(of $(result.n_e) endogenous)")
        println("    Genuine vars : ", isempty(result.genuine_var_keys) ? "—" :
                                       join(result.genuine_var_keys, ", "))
        println("    Residual eqs : ", isempty(result.genuine_eq_indices) ? "—" :
                                       join(result.genuine_eq_indices, ", "))
        println("    Sequential   : ", isempty(result.sequential_steps) ? "—" :
                                       join([s.var for s in result.sequential_steps], ", "))
        if !isempty(result.forced_vars)
            println("    Pre-forced   : ", join(result.forced_vars, ", "))
        end
        if !isempty(result.warnings)
            println("    ⚠ Captured $(length(result.warnings)) `ia_solve` warning(s) " *
                    "during MTK pass")
        end
    end
    println()
    println("═"^85)
    return results
end

const DEFAULT_REDUCTION_VARIANTS = (
    (label = "baseline",  force_genuine = :hh_link),
    (label = "no_force",  force_genuine = :none),
    (label = "all_dyn",   force_genuine = :all_dynamic),
)


# ─────────────────────────────────────────────────────────────────────────────
# Detail printer — drill into a single result's equations.
# ─────────────────────────────────────────────────────────────────────────────

"""
    inspect_reduction_detail(spec, result)

Pretty-print a single experimental result: residual equations (from
`spec.equations`) and sequential steps with their source equations and
MTK-derived `rhs_str`.
"""
function inspect_reduction_detail(spec::ModelSpec, result)
    println()
    println("─"^85)
    println("Detail: force_genuine=:$(result.force_genuine)   " *
            "→   n_g=$(result.n_g), n_seq=$(result.n_seq)")
    println("─"^85)

    println("Residual equations (Newton solves these):")
    if isempty(result.genuine_eq_indices)
        println("  —")
    else
        for i in result.genuine_eq_indices
            println("  [$i] ", spec.equations[i].text)
        end
    end

    println()
    println("Sequential steps (var ← eq):")
    if isempty(result.sequential_steps)
        println("  —")
    else
        for s in result.sequential_steps
            println("  $(s.var)  ← eq [$(s.eq_idx)]: ", spec.equations[s.eq_idx].text)
            println("             rhs_str: ", s.rhs_str)
        end
    end

    if !isempty(result.warnings)
        println()
        println("Captured warnings during MTK pass:")
        for w in result.warnings
            println("  ⚠ ", w)
        end
    end
    println("─"^85)
    return nothing
end


# ─────────────────────────────────────────────────────────────────────────────
# Solved-block detection — DIAGNOSTIC ONLY.
#
# Runs the candidacy → bipartite-match → SOLO/JOINT classification INDEPENDENTLY
# of MTK and REPORTS what auto-solved blocks would form. No solver, no wrapping,
# no change to the production reduction — confirms the detection picks the right
# blocks (NKPC-p → SOLO, K–Q → JOINT) before any runtime machinery is built.
#
# Structural, NOT heuristic (see the force-genuine note below):
#  (b) The household is a forward-looking OPAQUE operator. Its declared inputs
#      (`hh_agg_inputs`) can't be sequentialised → they are the irreducible CORE.
#      Its outputs (the `X = Σ(…)` aggregates) are produced by the block → knowns
#      for the GE detection. This REPLACES the old force-HH-link string heuristic.
#  (c) Any remaining cycle with no external driver (no core ref, no unknown input)
#      IS the core (e.g. RANK's forward-looking {Y,i,π}), not a peelable block.
#
# Written model-agnostic over (eq_strs, unknowns, knowns) so the same probe can
# later point at the household-FOC equations.
# ─────────────────────────────────────────────────────────────────────────────

"""
    SolvedBlock

One detected auto-solved block. `kind` ∈ (`:solo`, `:joint`).
`eqs` are 1-based indices into the equation list passed to the core detector;
`unknowns` are the block's own unknown(s); `inputs` are other endogenous *unknown*
vars it reads (resolved elsewhere); `solver` is the guessed internal-solver path
from the unknowns' time-shift signature: `:per_period_1d`,
`:backward_recursion`, `:forward_recursion`, or `:tridiagonal_bvp`.
"""
struct SolvedBlock
    kind     :: Symbol
    eqs      :: Vector{Int}
    unknowns :: Vector{Symbol}
    inputs   :: Vector{Symbol}
    solver   :: Symbol
end

"""
    SolvedBlockReport

Result of [`detect_solved_blocks`]. `blocks` = the peelable SOLO/JOINT candidates.
`core_vars` = the irreducible outer-Newton unknowns = declared core (household
opaque inputs) ∪ any autonomous cycle (c). `core_residuals` = equations that pin
the declared core (expected, one per core var). `overdetermined` = unmatched
equations with no unowned variable AND no core reference (a malformed-model signal).
`n_transparent` = matched equations MTK can sequentialise.
"""
struct SolvedBlockReport
    n_eqs          :: Int
    n_unknowns     :: Int
    n_transparent  :: Int
    blocks         :: Vector{SolvedBlock}
    core_vars      :: Vector{Symbol}
    core_residuals :: Vector{Int}
    overdetermined :: Vector{Int}
end

# Self lead/lag signature of `var` across `eq_strs`: (has_self_lead, has_self_lag).
function _self_shift_signature(var::Symbol, eq_strs)
    vs   = string(var)
    lead = Regex("\\Q$vs\\E\\s*\\(\\s*\\+")
    lag  = Regex("\\Q$vs\\E\\s*\\(\\s*-")
    return any(e -> occursin(lead, e), eq_strs), any(e -> occursin(lag, e), eq_strs)
end

# Solver-path guess from the block unknowns' self-shift signature.
function _classify_block_solver(unknowns::Vector{Symbol}, block_eqs::Vector{String})::Symbol
    any_lead = false; any_lag = false
    for u in unknowns
        hl, hg = _self_shift_signature(u, block_eqs)
        any_lead |= hl; any_lag |= hg
    end
    any_lead && any_lag && return :tridiagonal_bvp
    any_lead && return :backward_recursion
    any_lag  && return :forward_recursion
    return :per_period_1d
end

# Offset-0 presence: unknown `v` counts as present in equation `i` only where it
# appears CONTEMPORANEOUSLY (offset 0). Lag/lead occurrences (`v(-1)`, `v(+1)`)
# are flat knowns in the transition reduction — they must not make `v` matchable
# to that equation. (collect_vars over-counts; collect_vars_with_offsets does not.)
function _presence0(eq_strs::Vector{String}, unknowns::Vector{Symbol})::Matrix{Bool}
    n_eq = length(eq_strs); n_var = length(unknowns)
    idx  = Dict(v => j for (j, v) in enumerate(unknowns))
    P = fill(false, n_eq, n_var)
    for (i, e) in enumerate(eq_strs)
        for (v, offs) in collect_vars_with_offsets(e, unknowns)
            (0 in offs && haskey(idx, v)) && (P[i, idx[v]] = true)
        end
    end
    return P
end

"""
    detect_solved_blocks(eq_strs, unknowns, knowns; core_seed=Symbol[]) -> SolvedBlockReport

Core detector (hybrid: hand-written matching/coarse split + Graphs.jl SCC through
`find_block_order`). With the household core already declared (b), matches the GE
unknowns to equations on offset-0 PRESENCE, then:

- **coarse**: unmatched equations → core residuals (excess equations that pin the
  declared core); unmatched unknowns → additional core; the matched (eq, unknown)
  pairs form the well-determined square part.
- **fine**: block-lower-triangular SCC of the square part (`find_block_order`).
  Each diagonal block is classified by CANDIDACY (`_try_extract_rhs`): 1×1
  invertible → transparent (MTK sequentialises); 1×1 not invertible → SOLO;
  k×k → JOINT (e.g. K–Q).
- rule (c): a block with no `core_seed` reference and no unknown inputs (any
  offset) is reclassified as core (an autonomous cycle, e.g. RANK).

`core_seed` are the declared core vars (household opaque inputs); knowns here,
flagged so equations pinning them read as core residuals, not errors.
"""
function detect_solved_blocks(eq_strs::Vector{String},
                              unknowns::Vector{Symbol},
                              knowns::Set{Symbol};
                              core_seed::Vector{Symbol} = Symbol[])::SolvedBlockReport
    n_eq  = length(eq_strs)
    n_var = length(unknowns)

    P    = _presence0(eq_strs, unknowns)                       # offset-0 (matching/BLT)
    Pall = build_symbol_incidence(eq_strs, unknowns)           # any-offset (inputs / (c))
    Pc   = isempty(core_seed) ? fill(false, n_eq, 0) :
           build_symbol_incidence(eq_strs, core_seed)          # any-offset core refs
    inputs_of(eqs, own) =
        [v for v in unique(reduce(vcat, ([unknowns[j] for j in 1:n_var if Pall[e, j]] for e in eqs);
                                  init = Symbol[])) if v ∉ own]
    refs_core(i) = any(@view Pc[i, :])

    # 1. Maximum bipartite match on offset-0 presence. With the household core
    #    already declared (b), the GE system is over-determined by exactly the
    #    core-residual count: every GE unknown matches an equation, the excess
    #    equations are the residuals that pin the declared core. The matched
    #    (eq, unknown) pairs form the well-determined SQUARE part directly — no
    #    over-determined reachability peel (that would engulf the whole connected
    #    component). The fragmentation fix is the SCC on this square, not the peel.
    var_to_eq, eq_to_var = _max_bipartite_match(P)
    matched_vars = [j for j in 1:n_var if var_to_eq[j] != 0]
    square_vars  = matched_vars
    square_eqs   = [var_to_eq[j] for j in matched_vars]   # aligned: square_eqs[k] ↔ square_vars[k]
    unmatched_vars = [j for j in 1:n_var if var_to_eq[j] == 0]   # under-determined → core
    unmatched_eqs  = [i for i in 1:n_eq  if eq_to_var[i] == 0]   # → core residuals / over-det

    blocks   = SolvedBlock[]
    core_res = Int[]
    overdet  = Int[]
    n_transparent = 0

    # 3. Fine decomposition of the square part via Graphs SCC, classified by candidacy.
    if !isempty(square_eqs) && length(square_eqs) == length(square_vars)
        order = find_block_order(Matrix{Bool}(P[square_eqs, square_vars]))
        if order === nothing
            cvs = [unknowns[j] for j in square_vars]
            push!(blocks, SolvedBlock(:joint, sort(square_eqs), sort(cvs),
                                      inputs_of(square_eqs, cvs),
                                      _classify_block_solver(cvs, [eq_strs[e] for e in square_eqs])))
        else
            for blk in order
                ges = [square_eqs[el]            for (el, _)  in blk]
                gvs = [unknowns[square_vars[vl]] for (_,  vl) in blk]
                ins = inputs_of(ges, gvs)
                if length(blk) == 1
                    e1, v1 = only(ges), only(gvs)
                    if _try_extract_rhs(eq_strs[e1], v1) !== nothing
                        n_transparent += 1                           # closed-form sequential
                    else
                        push!(blocks, SolvedBlock(:solo, [e1], [v1], ins,
                                                  _classify_block_solver([v1], [eq_strs[e1]])))
                    end
                else
                    push!(blocks, SolvedBlock(:joint, sort(ges), sort(gvs), ins,
                                              _classify_block_solver(gvs, [eq_strs[e] for e in ges])))
                end
            end
        end
    end

    # 4. (c) Reclassify autonomous blocks (no core ref, no unknown input) as core.
    autonomous     = Symbol[]
    autonomous_eqs = Int[]
    keep = SolvedBlock[]
    for b in blocks
        if !any(refs_core(e) for e in b.eqs) && isempty(b.inputs)
            append!(autonomous, b.unknowns); append!(autonomous_eqs, b.eqs)
        else
            push!(keep, b)
        end
    end
    blocks = keep

    # 5. Unmatched equations: core residuals (reference the core seed or an
    #    under-determined unknown) vs genuine over-determination.
    for e in unmatched_eqs
        (refs_core(e) || any(P[e, j] for j in unmatched_vars)) ?
            push!(core_res, e) : push!(overdet, e)
    end
    append!(core_res, autonomous_eqs)

    # 6. Core = declared seed ∪ under-determined unknowns ∪ autonomous cycles.
    core_vars = vcat(core_seed, [unknowns[j] for j in unmatched_vars], autonomous)

    return SolvedBlockReport(n_eq, n_var, n_transparent, blocks,
                             core_vars, sort(unique(core_res)), sort(overdet))
end

"""
    detect_solved_blocks(spec::ModelSpec; model_name, verbose=true)
    detect_solved_blocks(yaml_path::AbstractString; kwargs...)

Driver (structural, NO force-genuine heuristic). Represents the household opaque
block: its declared inputs (`hh_agg_inputs`) seed the core; its `X = Σ(…)` outputs
are knowns; the `Σ`-definition equations are dropped from the GE detection. The
`yaml_path` form builds a fast reduction-only spec (no EGM compile).
"""
function detect_solved_blocks(spec::ModelSpec;
                              model_name::AbstractString = "(model)",
                              verbose::Bool = true)::SolvedBlockReport
    endog_keys = collect(Symbol, vars_of_type(spec, :endogenous))
    eq_all     = String[eq.text for eq in spec.equations]
    known_base = Set{Symbol}(keys(spec.known_params)) ∪
                 Set{Symbol}(collect(Symbol, vars_of_type(spec, :exogenous))) ∪
                 Set{Symbol}(keys(spec.unknown_params)) ∪
                 Set{Symbol}(keys(spec.deferred_params))

    # (b) Household opaque block. Inputs → core seed; Σ-aggregate outputs → knowns.
    core_seed = collect(Symbol, spec.hh_agg_inputs)
    agg_out   = Symbol[]
    sigma_eq  = Set{Int}()
    for (i, e) in enumerate(eq_all)
        occursin("Σ(", e) || continue
        lhs = Symbol(strip(split(e, "="; limit = 2)[1]))
        if lhs in endog_keys
            push!(agg_out, lhs); push!(sigma_eq, i)
        end
    end

    knowns   = known_base ∪ Set(core_seed) ∪ Set(agg_out)
    unknowns = [k for k in endog_keys if k ∉ core_seed && k ∉ agg_out]
    ge_eqs   = [eq_all[i] for i in 1:length(eq_all) if i ∉ sigma_eq]

    report = detect_solved_blocks(ge_eqs, unknowns, knowns; core_seed = core_seed)
    verbose && _print_solved_block_report(report, ge_eqs; model_name = model_name,
                                          core_seed = core_seed, agg_out = agg_out)
    return report
end

detect_solved_blocks(yaml_path::AbstractString; kwargs...) =
    detect_solved_blocks(build_reduction_inputs(yaml_path);
                         model_name = basename(String(yaml_path)), kwargs...)

function _print_solved_block_report(r::SolvedBlockReport, eq_strs::Vector{String};
                                    model_name::AbstractString = "(model)",
                                    core_seed::Vector{Symbol} = Symbol[],
                                    agg_out::Vector{Symbol} = Symbol[])
    solos  = [b for b in r.blocks if b.kind == :solo]
    joints = [b for b in r.blocks if b.kind == :joint]
    n_block_unknowns = sum(length(b.unknowns) for b in r.blocks; init = 0)

    println("\n", "═"^74)
    println("  solved-block detection — ", model_name, "   (DIAGNOSTIC, structural)")
    println("═"^74)
    @printf("  GE equations: %d   GE unknowns: %d   transparent (→ MTK): %d\n",
            r.n_eqs, r.n_unknowns, r.n_transparent)
    isempty(core_seed) || println("  household opaque inputs (core seed): ", join(core_seed, ", "))
    isempty(agg_out)   || println("  household opaque outputs (knowns):   ", join(agg_out, ", "))
    println("  ", "─"^70)

    println("  SOLO blocks: ", length(solos))
    for b in solos
        println("    • ", only(b.unknowns), "  via eq [", only(b.eqs), "]  solver = ", b.solver)
        println("        inputs: ", isempty(b.inputs) ? "—" : join(b.inputs, ", "))
        println("        eq: ", eq_strs[only(b.eqs)])
    end
    println("  JOINT blocks: ", length(joints))
    for b in joints
        println("    • {", join(b.unknowns, ", "), "}  via eqs ", b.eqs, "  solver = ", b.solver)
        println("        inputs: ", isempty(b.inputs) ? "—" : join(b.inputs, ", "))
    end
    isempty(r.core_residuals) ||
        println("  core-residual eqs (pin the core): ", r.core_residuals)
    isempty(r.overdetermined) ||
        println("  ⚠ OVER-DETERMINED equations (no unowned var, no core ref): ", r.overdetermined)

    println("  ", "─"^70)
    @printf("  would peel %d block(s), %d block-unknown(s) out of the Newton vector\n",
            length(r.blocks), n_block_unknowns)
    println("  IRREDUCIBLE CORE (outer-Newton unknowns): ", length(r.core_vars))
    println("      ", isempty(r.core_vars) ? "—" : join(r.core_vars, ", "))
    println("═"^74, "\n")
    return nothing
end
