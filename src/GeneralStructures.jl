# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# GeneralStructures.jl — model-agnostic infrastructure for the sequence-space solver.
#
# 1. HeterogeneityDimension, SteadyStateSpec structs.
# 2. Variable, ComputationalSpec, SequenceModel structs + helper accessors.
# 3. Sequence-space assembly helpers: generate_exog_paths, assemble_full_xMat.
# 4. Time-shift operators: shift_lag, shift_lead (used by compiled equations).
# 5. (retired 2026-11-01: Enzyme activity rules — Helix no longer uses Enzyme.)
# 6. Linear algebra utilities: JVP.
#
# Note: Grid construction primitives (make_DoubleExponentialGrid,
# get_RouwenhorstDiscretization, double_exponential, rouwenhorst_discretization)
# have moved to HelperFunctions.jl.


# ─────────────────────────────────────────────────────────────────────────────
# 1. Imports
# ─────────────────────────────────────────────────────────────────────────────

using LinearAlgebra, SparseArrays, DataFrames, UnPack, NLsolve, Interpolations
using ForwardDiff, IterativeSolvers


# ─────────────────────────────────────────────────────────────────────────────
# 1b. Build-phase timing instrumentation (diagnostic).
#
# Off by default → zero overhead in normal builds. When `_BUILD_TIMING_ON[]` is
# set, the expensive callees inside `build_model_from_yaml` (MTK reduction, EGM
# compile, residual compile) accumulate wall-clock into `_BUILD_TIMINGS`, keyed
# by phase. The `time_build` harness (ReductionExperiments.jl) toggles the flag,
# measures the total externally, and infers the parse/other remainder. The point
# is to attribute the TwoAsset ~8-min build across phases so reduction-depth work
# and speed work target the right lever.
# ─────────────────────────────────────────────────────────────────────────────

const _BUILD_TIMINGS   = Dict{Symbol,Float64}()
const _BUILD_TIMING_ON = Ref(false)

"""Accumulate `time() - t0` against `label` iff build-timing is on. Returns nothing."""
@inline function _rec_phase!(label::Symbol, t0::Float64)
    if _BUILD_TIMING_ON[]
        _BUILD_TIMINGS[label] = get(_BUILD_TIMINGS, label, 0.0) + (time() - t0)
    end
    return nothing
end

# Per-branch EGM compile cost, in `_enumerate_binding_patterns` order. The EGM
# branch compile is ~73% of the two-asset build, and parallelizing its `for p in
# patterns` loop can speed it up by at most `Σ_b t_b / max_b t_b` — so that ratio,
# not the core count, decides whether the parallel branch compile is worth
# attempting. Nothing else
# records it: `_BUILD_TIMINGS[:egm_compile]` is the sum, which is exactly the
# number that cannot answer the question.
#
# Entries are `(pattern, seconds, kept)`; `kept=false` marks a branch that
# `_compile_branch` rejected as ill-posed (it still costs time to discover that).
const _BUILD_BRANCH_TIMES = Vector{Tuple{BitVector,Float64,Bool}}()

# Master switch for the parallel branch compile.
#
# ⚠ DEFAULT OFF — opt-in. Correct only with BOTH `_LOCK_MTK` and `_LOCK_SYMBOLIC`
# held, and even then the residual concurrency includes `@RuntimeGeneratedFunction`,
# whose own cache lock its authors describe as deadlock-prone under contention.
# Measured on two-asset (nt=4): build 348.9 s → 282.1 s (1.24x), compiled model
# bit-identical to serial. Turn on with `set_parallel_branch_compile!(true)`.
#
# Leaving this OFF while `nthreads() > 1` is also the CONTROL that separated two
# very different causes of a changed compiled model:
#
#   parallel=off, nthreads>1  → model UNCHANGED  ⇒ thread COUNT is innocent;
#       blame concurrent entry into the compiler. (This is what we measured: the
#       nt=4 serial-loop build reproduced the nt=1 strategy log exactly, with an
#       identical list of swallowed symbolic failures.)
#
#   parallel=off, nthreads>1  → model CHANGED    ⇒ would have meant a bug
#       predating the parallel branch compile, firing for anyone building
#       under `julia -t 8`.
#
# `_try_symbolic_solve` spawns a task whether or not we thread the branch loop,
# so this distinction was not academic.
const _PARALLEL_BRANCH_COMPILE = Ref(false)

# Which shared-state region gets serialized during a parallel branch compile.
# `_compile_branch` enters TWO non-thread-safe libraries, not one:
#   • Symbolics  — `_try_symbolic_solve` / `_try_substitution_chain`
#   • MTK        — `_mtk_compile_stage` → `_mtk_structural_analysis` (indirect,
#                  through SSAnalyzer; HBC has no `using ModelingToolkit` line,
#                  which is how this was missed)
# Independent switches so the two can be attributed separately: locking only
# Symbolics left MTK concurrent and produced a WORSE model than no lock at all
# (‖F₀‖ 17.18 vs 8.96), because serializing one phase widens the overlap of the
# other. Defaults on; flipped only by the attribution experiments.
const _LOCK_SYMBOLIC = Ref(true)
const _LOCK_MTK      = Ref(true)

"""Run `f()` holding `lk` iff `on[]`; otherwise run it bare. Zero cost when off."""
@inline function _maybe_lock(f::Function, lk::ReentrantLock, on::Ref{Bool})
    on[] || return f()
    return @lock lk f()
end

"""
    set_parallel_branch_compile!(on::Bool) -> Bool

Compile the `2^M` EGM binding-pattern branches concurrently. Off by default.

Measured on two-asset at `nthreads=4`: build 348.9 s → 282.1 s (**1.24x**), with a
compiled model bit-identical to the serial one — same surviving branches, same
per-stage `solve_strategy`, same `_egm_strategy_log`, `‖F₀‖ = 8.959031`.

The branch compiles are mathematically independent, but they all call ONE stateful
code generator. Both MTK and Symbolics are unsafe to enter concurrently, and they
fail differently:

  * **MTK** races corrupt the *structure* (which equations are genuine). This moves
    `‖F₀‖` — 17.18 vs 8.96 — so a residual check catches it.
  * **Symbolics** races silently lose *closed forms*: an `analytic_joint` Stage 1
    degrades to `triangular`, or `1 analytic, 1 Newton` to `0 analytic, 2 Newton`.
    Newton converges to the same root, so **`‖F₀‖` is bit-identical and every
    residual check passes** while every later solve runs slower. Only
    `_egm_strategy_log` sees it.

Enabling parallelism therefore forces both locks on; you cannot opt out of them.
Refusing to disable them is the point — without them this is the silent loss of
closed forms described above, dressed up as a build speedup.
"""
function set_parallel_branch_compile!(on::Bool)
    if on
        _LOCK_MTK[]      = true
        _LOCK_SYMBOLIC[] = true
    end
    _PARALLEL_BRANCH_COMPILE[] = on
    return on
end


# ─────────────────────────────────────────────────────────────────────────────
# 1c. VFI iteration-count probe (diagnostic).
#
# Same opt-in idiom as `_BUILD_TIMING_ON` above: off by default → zero overhead
# on the hot path. When on, the household VFI in `get_xVals` (SteadyState.jl)
# records how many sweeps the last call took and the tolerance it reached. This
# lets `Profiling.jl` measure iters-to-converge — and hence the contraction
# modulus λ — without duplicating the loop, and lets us see when a VFI silently
# hits its 10_000-iteration cap (today that is invisible: `tol_vfi` is just left
# large and the value cache is quietly not written).
# ─────────────────────────────────────────────────────────────────────────────

const _VFI_PROBE_ON = Ref(false)
const _VFI_ITERS    = Ref(0)      # sweeps taken by the most recent VFI
const _VFI_TOL      = Ref(Inf)    # tol_vfi reached by the most recent VFI
const _VFI_HIT_CAP  = Ref(false)  # did the most recent VFI exhaust its iteration cap?

# ─────────────────────────────────────────────────────────────────────────────
# 1d. Per-sweep breakdown (diagnostic).
#
# One VFI sweep costs ~50 ms on two-asset and there are 707 of them per residual
# eval. Nothing in the repo could say where inside a sweep that 50 ms goes, so
# the payoff of fusing ENGINE's redundant binary searches and the Amdahl
# cap on threading the branch loop were both guesses.
#
# Amdahl needs two numbers this records: the serial fraction `s` of a sweep, and
# the branch-time spread `max_b t_b / Σ_b t_b` — with B branches on ≥B threads the
# parallel portion speeds up by `Σ_b t_b / max_b t_b`, NOT by B, so an imbalanced
# branch loop is nearly unthreadable no matter how many cores.
#
# Off by default. When off, `_sweep_now()` does not even call `time()`.
# ─────────────────────────────────────────────────────────────────────────────

const _SWEEP_PROBE_ON = Ref(false)
const _SWEEP_TIMINGS  = Dict{Symbol,Float64}()
const _SWEEP_COUNTS   = Dict{Symbol,Int}()

"""Timestamp iff the sweep probe is on, else `0.0` (and no syscall)."""
@inline _sweep_now() = _SWEEP_PROBE_ON[] ? time() : 0.0

# The branch loop may run under `Threads.@threads`, and `Dict` is not
# thread-safe. The lock is taken only when the probe is armed, so the production
# path pays nothing for it.
const _SWEEP_LOCK = ReentrantLock()

"""Accumulate `time() - t0` and a call count against `label` iff the probe is on."""
@inline function _rec_sweep!(label::Symbol, t0::Float64)
    _SWEEP_PROBE_ON[] || return nothing
    Δ = time() - t0
    lock(_SWEEP_LOCK) do
        _SWEEP_TIMINGS[label] = get(_SWEEP_TIMINGS, label, 0.0) + Δ
        _SWEEP_COUNTS[label]  = get(_SWEEP_COUNTS,  label, 0)   + 1
    end
    return nothing
end

"""Clear the accumulators. Call before the sweeps you want to attribute."""
function reset_sweep_timings!()
    empty!(_SWEEP_TIMINGS); empty!(_SWEEP_COUNTS); nothing
end


# Diagnostic override of `ε_vfi`. `nothing` ⇒ use `compspec.ε_vfi` (production).
# Used ONLY by the ε_vfi sweep in `Profiling.jl` to measure the contraction
# modulus; never set in production. Deliberately NOT a YAML knob — ε_vfi is
# coupled to the FD step δ and must not be loosened independently.
const _VFI_EPS_OVERRIDE = Ref{Union{Nothing,Float64}}(nothing)

# ε_vfi ladder: the SS solver may REQUEST a looser inner tolerance for residual
# evals that only need derivative-grade (FD Jacobian columns, column-scale
# probe) or linesearch-grade (early Newton trials) accuracy. 0.0 ⇒ no request
# (full tolerance). A request can only LOOSEN — `get_xVals` takes
# max(effective ε_vfi, request) — and `find_ss` derives every request from the
# δ-coupling guard (inner noise ≪ FD response), so a loose Jacobian is
# still derivative-accurate. Convergence is never DECLARED off a loose eval:
# `find_ss` re-evaluates at full tolerance before accepting ‖F‖ < ε_ss.
#
# The request belongs to ONE search: `find_ss` binds its own `SearchState` for
# its whole run, and a household solve reads the state of the search it runs
# under (none outside a search ⇒ full tolerance). It used to be a single
# process-wide `Ref`, so two searches running at once — the background
# prewarm's synthetic model beside a user's model — set each other's
# tolerance mid-flight, including the full-tolerance re-evaluation the
# acceptance test relies on. Measured 2026-09-25: the website's Krusell-Smith
# steady state moved in its last bits whenever the prewarm overlapped it, and
# was bit-identical to the single-threaded run with the prewarm off.

"""
    SearchState

What belongs to ONE steady-state search. `find_ss`
binds a fresh one in `_SEARCH_STATE` for its whole run; a household solve reads
and writes the state of the search it runs under. Another search running at the
same time — the prewarm, the prefetch worker — has its own.

- `eps_request`: the ε_vfi ladder request (0.0 = full tolerance).
- `kkt_fallbacks`, `kkt_genuine`, `branch_nocol`: the latest household solve's
  KKT-fallback cells, how many are genuine violations, and the binding patterns
  it discarded. The accept-point notices (`HX-SS-KKT-AT-SS`,
  `HX-SS-NOCOL-AT-SS`) read them after the final full-tolerance evaluation.
  They used to be process-wide `Ref`s, so a concurrent search could add or hide
  those notices on another model's run.
"""
mutable struct SearchState
    eps_request   :: Float64
    kkt_fallbacks :: Vector{Tuple{Int,Int,Float64}}
    kkt_genuine   :: Int
    branch_nocol  :: Vector{String}
end
SearchState() = SearchState(0.0, Tuple{Int,Int,Float64}[], 0, String[])

const _SEARCH_STATE = Base.ScopedValues.ScopedValue{Union{Nothing,SearchState}}(nothing)

"""The ε_vfi ladder request of the steady-state search this task runs under (0.0 outside one)."""
@inline function _vfi_eps_request()
    st = _SEARCH_STATE[]
    return st === nothing ? 0.0 : st.eps_request
end

"""Set the running search's ε_vfi ladder request. Only `find_ss` sets it, inside its own scope."""
function _vfi_eps_request!(x::Real)
    st = _SEARCH_STATE[]
    st === nothing &&
        error("internal: ε_vfi ladder request set outside a steady-state search " *
              "(it would leak to every later household solve)")
    st.eps_request = x
    return nothing
end

"""
Record a household solve's KKT fallbacks in the running search's state; a no-op
outside a search (nothing reads them there).
"""
function _kkt_stash!(fallbacks::Vector{Tuple{Int,Int,Float64}}, n_genuine::Int)
    st = _SEARCH_STATE[]
    st === nothing && return nothing
    st.kkt_fallbacks = fallbacks
    st.kkt_genuine   = n_genuine
    return nothing
end

"""The running search's latest KKT-fallback cells (a copy; empty outside a search)."""
function _kkt_fallbacks_now()
    st = _SEARCH_STATE[]
    return st === nothing ? Tuple{Int,Int,Float64}[] : copy(st.kkt_fallbacks)
end

"""Record the binding patterns a household solve discarded (no-op outside a search)."""
function _nocol_stash!(patterns::Vector{String})
    st = _SEARCH_STATE[]
    st === nothing && return nothing
    st.branch_nocol = patterns
    return nothing
end

"""Record the outcome of one VFI solve iff the probe is on. Returns nothing."""
@inline function _rec_vfi!(iters::Int, tol::Float64, hit_cap::Bool)
    if _VFI_PROBE_ON[]
        _VFI_ITERS[]   = iters
        _VFI_TOL[]     = tol
        _VFI_HIT_CAP[] = hit_cap
    end
    return nothing
end


# ─────────────────────────────────────────────────────────────────────────────
# 2. Heterogeneity dimensions
# ─────────────────────────────────────────────────────────────────────────────

"""
    HHAggregate

A named scalar aggregate produced by the household block from a Σ(·) over the
discretized distribution and household-level expressions. Declared in YAML
under the agent block's `aggregates:` with the form

```yaml
aggregates:
  - aggregate_var: A
    expression: "A = Σ(a)"
```

The aggregate's name is `aggregate_var`, which must equal the LHS of `expression`; a description
(if any) is supplied at the matching `aggregate_block.endogenous_vars:` declaration
entry, where descriptions for all aggregate-block variables live.

Aggregate-block equations reference the aggregate by its `name` (no `Σ(·)`
needed at the aggregate level), and SS calibration can pin the aggregate via
`steady_states.<phase>.fixed:`. The aggregate's actual value at runtime is
computed by evaluating `rhs_str` element-wise on the HH state grid against
current policies + params, then dotting with the distribution.

Fields:
- `name::Symbol`         — the aggregate's name (LHS of `expression`).
- `rhs_str::String`      — the contents of `Σ(…)` from `expression`, e.g.
                           `"a"` for `A = Σ(a)`, or `"e * c^(-σ)"` for
                           `U_marg = Σ(e * c^(-σ))`.

The struct carries no evaluator: the parser rewrites each aggregate into a
`Σ(·)` equation over a policy or a synthesized household variable
(`_synthesize_from_hh_aggregates`), which the existing compile pipeline handles.
"""
struct HHAggregate
    name    :: Symbol
    rhs_str :: String
end


"""
    is_rank(x) -> Bool

True when `x` (a `ModelSpec` or `SequenceModel`) carries no heterogeneity
dimensions, i.e. it is a representative-agent model. Empty `heterogeneity`
NamedTuple is the canonical encoding of "no household block".
"""
is_rank(x) = isempty(x.heterogeneity)


"""
    SteadyStateSpec{F, G, LB, UB, FP}

Specification for a single steady state of the model.

Fields:
- `fixed::F`: model **variables** pinned to known values for this SS (e.g.
  exogenous `Z = 1.0`, a target `r = 0.04`); keys are model-variable names.
- `guesses::G`: initial guesses for the free endogenous variables and any
  `STEADY()` parameters that the LM steady-state solver will search over.
- `lower_bounds::LB`: lower bounds for each entry in `guesses` (default `-Inf`).
- `upper_bounds::UB`: upper bounds for each entry in `guesses` (default `+Inf`).
- `fixed_params::FP`: `STEADY()` **parameters** pinned for this SS — values
  resolved from the YAML `fixed:` block (a literal, or an expression over other
  `fixed:` entries / known params, e.g. `α: (r + δ)*K/mc`). A `STEADY()` param
  that appears here is treated as a concrete known: merged into `full_params`,
  dropped from the LM unknowns, no `guesses:` entry required. (May differ
  between the `initial` and `ending` specs.)
- `use`: `nothing`, or `(path, which)` from the YAML `use:` entry — a
  pre-computed steady state to verify and accept instead of searching.
  `path` is absolute (resolved against the YAML dir); `which` is `nothing`
  (use the same label as this spec: initial→initial, ending→ending) or an
  explicit `:initial`/`:ending` selector for two-steady-state stores
  (`use: runA.helix, ending`). Read-only: `find_ss` never writes it, and a
  provided steady state that fails verification STOPS the solve — see
  `save_steady_state` for producing these files.

Type parameters capture exact NamedTuple types so that `SequenceModel` can be
fully concrete.  Bounds are stored as `Float64` NamedTuples with the same keys
as `guesses`.
"""
struct SteadyStateSpec{F, G, LB, UB, FP}
    fixed        :: F    # NamedTuple of pinned model-VARIABLE values, e.g. (Z = 1.0,)
    guesses      :: G    # NamedTuple of initial guesses,   e.g. (r = 0.04, w = 1.7)
    lower_bounds :: LB   # NamedTuple{same keys as guesses}, Float64
    upper_bounds :: UB   # NamedTuple{same keys as guesses}, Float64
    fixed_params :: FP   # NamedTuple of pinned STEADY()-PARAMETER values
    use          :: Union{Nothing, Tuple{String, Union{Nothing, Symbol}}}
                         # (abs path, selector) from the YAML `use:` entry, or
                         # nothing. Read-only verify-and-accept; see docstring.
end

"""
    SteadyStateSpec(fixed, guesses)

Convenience constructor with no bounds (all `-Inf` / `+Inf`) and no pinned
`STEADY()` parameters.
"""
function SteadyStateSpec(fixed::F, guesses::G) where {F, G}
    gkeys = keys(guesses)
    lb    = NamedTuple{gkeys}(Tuple(fill(-Inf, length(gkeys))))
    ub    = NamedTuple{gkeys}(Tuple(fill(+Inf, length(gkeys))))
    return SteadyStateSpec(fixed, guesses, lb, ub, NamedTuple(), nothing)
end


"""
    SSDiagnostics

Everything needed to interrogate a steady-state solve *at the point `find_ss`
actually reached* — whether it converged or floored on a non-convergent
least-squares minimum. Captured by `find_ss` and carried on
[`SteadyStateResult`](@ref)`.diagnostics`, so SVD / sensitivity / homotopy tools
(`ss_svd`, `fd_jacobian`, `svd_null_report`) can consume the *same* residual the
solver minimized, with **no re-solving and no residual duplication**.

Fields (all in `find_ss`'s **model coordinates**, i.e. unscaled by `col_scale`):
- `residual :: Function` — NaN-safe, reproducible residual `p -> Vector{Float64}`.
  Reproducible because it resets the household VFI warm-start to the floored
  point's value function before each call, so a finite-difference Jacobian
  (`fd_jacobian`) is a consistent linearization at `point`, independent of call
  order (see `find_ss`).
- `point :: Vector{Float64}` — the floored/converged search vector (LM-endog vars
  followed by free `STEADY()` params).
- `resid :: Vector{Float64}`, `resid_norm :: Float64` — residual at `point`.
- `unknowns :: Vector{Symbol}` — column labels (one per `point` entry).
- `eq_indices :: Vector{Int}` — 1-based indices into `spec.equations` for the
  residual rows; `eq_labels :: Vector{String}` — short human-readable row labels.
- `converged :: Bool` — did the solver reach `‖F‖ < ε_ss`? (`false` ⇒ `point` is a
  floored least-squares minimizer, NOT a valid steady state).
- `col_scale :: Vector{Float64}` — the solver's diagonal column equilibration,
  for reference (the search ran in `col_scale .* p` coordinates).
- `kkt_fallbacks :: Vector{Tuple{Int,Int,Float64}}` — the household solve at
  `point`: every cell with no KKT-feasible branch, as (endogenous index, joint
  exogenous column, minimum violation). Empty when the solve was clean or the
  model has no occasionally binding constraint. `HX-SS-KKT-AT-SS` points here.
"""
struct SSDiagnostics
    residual   :: Function
    point      :: Vector{Float64}
    resid      :: Vector{Float64}
    resid_norm :: Float64
    unknowns   :: Vector{Symbol}
    eq_indices :: Vector{Int}
    eq_labels  :: Vector{String}
    converged  :: Bool
    col_scale  :: Vector{Float64}
    kkt_fallbacks :: Vector{Tuple{Int,Int,Float64}}
end

# Short human-readable label for equation `i` (1-based into `spec.equations`).
# Shared by `find_ss` (SSDiagnostics row labels) and the SVD reporters.
function _equation_label(spec, i::Int)
    (1 <= i <= length(spec.equations)) || return "eq$i"
    s = spec.equations[i].text
    return "eq$i " * (length(s) > 34 ? first(s, 33) * "…" : s)
end


# ─────────────────────────────────────────────────────────────────────────────
# OpaqueBlock — a black-box node in the equation DAG
# (defined here as the durable data model; the household instance is built in
#  SSAnalyzer.jl, the user-runtime-function instance in ModelParser.jl.)
# ─────────────────────────────────────────────────────────────────────────────

"""
    InputRef

One input to an [`OpaqueBlock`]: a variable name plus a time displacement. The
displacement is part of the block's signature — it decides the block's reduction
and solver path (e.g. a het block's continuation value enters as a `(+1)`-shifted
value input rather than as ambient scope). `shift == 0` for a contemporaneous read.
"""
struct InputRef
    name  :: Symbol
    shift :: Int
end
InputRef(name::Symbol) = InputRef(name, 0)

"""
    OutputSpec

One output of an [`OpaqueBlock`]: a name plus a declared shape tag (`:scalar`,
`:tvector`, `:matrix`, …) validated at parse time and verified on the first
runtime call. The household Σ-aggregate produces a single `:scalar` output.
"""
struct OutputSpec
    name  :: Symbol
    shape :: Symbol
end

"""
    DiffStrategy

How an [`OpaqueBlock`]'s derivative is obtained. `ad_through` for user-declared
blocks (the user keeps them AD-clean) and for the household block (the household
Jacobian differentiates it by its own construction); `ift` for a Helix-synthesized
solver block whose residual Helix knows, so it differentiates via the
implicit-function theorem. No block is built with `ift` at present. `ift` is never
user-facing.
"""
@enum DiffStrategy ad_through ift

"""
    OpaqueBlock

A black-box node in the post-parse equation DAG: MTK sees only its
`@register_symbolic` shell (a registered symbol + a definition equation) and
reduces *around* it, never trying to invert it. One representation unifies three
features that differ only in who declares the block and how its derivative is
obtained:

- `name`      — the registered symbol, e.g. `:HH_a`, `:SB_π`, `:user_integral`
- `inputs`    — variables (with time-shifts) and params the block reads
- `outputs`   — output names + declared shapes
- `evaluator` — runtime `(scope, input_values) -> outputs`. For `:household`
                origin this is the symbolic-registration
                stub (the real EGM solve lives in ForwardIteration).
- `diff`      — `ad_through` (every block built today) or `ift` (not yet used)
- `origin`    — `:household` or `:user_runtime` (the two origins built today)
"""
struct OpaqueBlock
    name      :: Symbol
    inputs    :: Vector{InputRef}
    outputs   :: Vector{OutputSpec}
    evaluator :: Function
    diff      :: DiffStrategy
    origin    :: Symbol
end


"""
    RuntimeScope{P, H, U}

Ambient, read-only scope handed to a user-declared inline function (an
[`OpaqueBlock`] of `:user_runtime` origin) as its **leading argument**. It lets a
user function read calibration values and heterogeneity grids by name without
declaring them as inputs — the differentiated inputs (model variables, with
time-shifts) are still passed explicitly as the remaining positional arguments.

Fields:
- `params` — the **live, per-iteration** parameter NamedTuple. This is the
  parameter object actually in use during the current solve step (the merged
  `full_params` during steady-state finding; `model.params` during a transition).
  It is **not** `model.params` captured at build time, which would be stale for a
  `STEADY()` parameter under search. Accessed as `scope.params.<name>`.
- `heterogeneity` — the model's `HeterogeneityDimension` NamedTuple, carrying each
  dimension's grid (`scope.heterogeneity.<dim>.grid`). Empty `NamedTuple()` for a
  representative-agent model.
- `ufns` — the model's own table of user functions (name → function), filled
  at build time from the model's function file (see [`ModelNamespace`](@ref)).
  Helix reads a user function's body from here, never by its name in a module,
  so a model runs the functions it was built with. User functions themselves
  have no need to read it. An empty `NamedTuple()` when the caller has no table
  to hand on (the aggregate residual, which calls its functions from a typed
  `NamedTuple` of its own — see `compile_residuals`).

The variable-dependent exogenous transition is deliberately **not** carried here:
a function whose output depends on a
variable only through the transition would hide that dependence from the
structural reducer. Functions that need it must take the driving variables as
explicit inputs.
"""
struct RuntimeScope{P, H, U}
    params        :: P
    heterogeneity :: H
    ufns          :: U
end
# No table: an empty NamedTuple, a singleton with no memory, so this scope
# looks exactly like the two-field scope it had before the table existed (a
# property Enzyme, which differentiated the aggregate residual until
# 2026-11-01, relied on).
RuntimeScope(params, heterogeneity) = RuntimeScope(params, heterogeneity, NamedTuple())
RuntimeScope(params) = RuntimeScope(params, NamedTuple())

"""
    ModelNamespace

Where one build's user functions live. `mod` is a fresh module that the
model's `function_file` was included into (empty when there is none); `fns`
is the model's table of the user functions its equations call, filled while
the build runs and stored on the model (`compiled_functions.user_fns`).

A fresh module per build is what keeps models apart: a function file
included into Helix itself made every user function a function of Helix,
known by its name, so a later build that defined the same name replaced the
body for every model built before it.
"""
struct ModelNamespace
    mod  :: Module
    fns  :: Dict{Symbol, Function}
    file :: Union{Nothing, String}
end

"""
The namespace of the build in progress (`nothing` outside a build). Bound by
`build_model_from_yaml` for the length of the call; read by the name lookups
and the "is `f` a user function?" checks of code generation. A scoped value,
so a build running at the same time (the prewarm) keeps its own.
"""
const _BUILD_NS = Base.ScopedValues.ScopedValue{Union{Nothing, ModelNamespace}}(nothing)

"""
    _model_user_fns(model) -> Dict{Symbol, Function} (or an empty NamedTuple)

A built model's table of user functions. A model object made during a build,
before its `compiled_functions` carry the table, gets the table of the build in
progress; a model with neither, an empty `NamedTuple()`.
"""
function _model_user_fns(model)
    cf = model.compiled_functions
    hasproperty(cf, :user_fns) && return cf.user_fns
    ns = _BUILD_NS[]
    return ns === nothing ? NamedTuple() : ns.fns
end

"""
    _ufn(scope::RuntimeScope, name::Symbol) -> Function

The body of the user function `name`, from the model's own table.
"""
function _ufn(scope::RuntimeScope, name::Symbol)
    f = get(scope.ufns, name, nothing)
    f === nothing && error("internal: user function `$name` is not in this model's " *
                           "function table (a RuntimeScope built without the model's table?)")
    return f
end

"""
    _build_user_fn(name::Symbol) -> Union{Nothing, Function}

Code generation's "is `name` a user function?" check: the function, if the build
in progress has registered `name` as one of its user functions.
"""
function _build_user_fn(name::Symbol)
    ns = _BUILD_NS[]
    ns === nothing && return nothing
    return get(ns.fns, name, nothing)
end


# ─────────────────────────────────────────────────────────────────────────────
# SSStructure — compile-time steady-state reduction plan
# (defined here so ModelSpec can carry it as a typed field; analysis logic
#  lives in SSAnalyzer.jl which is included later)
# ─────────────────────────────────────────────────────────────────────────────

"""
    SequentialStep

One variable that can be computed analytically in topological order during
steady-state finding, without entering the LM solver or the HH block.

Fields:
- `var`     — variable name (Symbol)
- `eq_idx`  — 1-based index into `spec.equations`
- `rhs_str` — RHS expression string; evaluates to the variable's SS value
"""
struct SequentialStep
    var     :: Symbol
    eq_idx  :: Int
    rhs_str :: String
end


"""
    SSStructure

Compile-time structural decomposition of the steady-state system. Built once
by `analyze_ss_structure` at `build_model` time and stored on `ModelSpec`.
Used by `SSAssembler` / `find_ss` to organize each LM iteration.

Fields:
- `pinned_vals`       — variables held at known values (from `ss_spec.fixed`)
- `sequential_steps`  — variables resolved analytically in topological order
- `hh_output_vars`    — Σ-aggregated variable names (HH block outputs)
- `lm_endog_vars`     — free endogenous vars that must be searched by LM
- `lm_eq_indices`     — 1-based equation indices used as LM residuals
- `steady_param_keys` — STEADY() parameter names (always in LM search vector)
- `tall_dropped`      — 1-based indices of the equations set aside from the
  reduction of a tall system (HX-SS-TALL-DROP); empty when the system was
  square. They are also in `lm_eq_indices`. `find_ss` searches the square part
  first, checks them at its point, and searches every row by least squares
  only if they do not hold (`_find_ss_phases`).
"""
struct SSStructure
    pinned_vals       :: Dict{Symbol, Float64}
    sequential_steps  :: Vector{SequentialStep}
    hh_output_vars    :: Vector{Symbol}
    lm_endog_vars     :: Vector{Symbol}
    lm_eq_indices     :: Vector{Int}
    steady_param_keys :: Vector{Symbol}
    tall_dropped      :: Vector{Int}
end

# Structures with no tall-system drop (the unreduced structure, every square model).
SSStructure(pinned_vals, sequential_steps, hh_output_vars, lm_endog_vars,
            lm_eq_indices, steady_param_keys) =
    SSStructure(pinned_vals, sequential_steps, hh_output_vars, lm_endog_vars,
                lm_eq_indices, steady_param_keys, Int[])



"""
    TransitionReduction

Compile-time structural decomposition of the transition-path equation system.
Built by `build_transition_reduction` (QuotientReductionIntegration.jl) via the
shift-weighted quotient-graph classifier: time shifts are integer edge weights on a
one-period dependency multigraph; cycle-sign analysis separates sequential
substitutions, one-directional recursions, and genuinely simultaneous blocks, and a
max-flow vertex cut through the household's dense node picks the outer unknowns.
Two-boundary (mixed-sign) blocks are dissolved via pivots or kept genuine — a
variable coupled across both a lead and a lag is never sequentialized, so the lazy
runtime resolver (`expand_x_full`) always terminates.

Fields:
- `genuine_var_keys`   — endogenous variables that must be searched over (not algebraically
                         determinable period-by-period); ordered to match `xMat` row layout
- `genuine_eq_indices` — 1-based indices into `model.equations` of the residuals that
                         drive the Newton search (one per genuine variable)
- `sequential_steps`   — variables computable analytically at each period given the genuine
                         unknowns, in topological evaluation order
"""
struct TransitionReduction
    genuine_var_keys   :: Vector{Symbol}
    genuine_eq_indices :: Vector{Int}
    sequential_steps   :: Vector{SequentialStep}
end


# ─────────────────────────────────────────────────────────────────────────────
# 3. Model structures
# ─────────────────────────────────────────────────────────────────────────────

"""
    Variable{Q}

Describes a single variable of the model. Carries metadata (name, type,
description) and — for exogenous variables — the sequence generator function.

Type parameter:
- `Q`: type of `seq_fn` (`typeof(exogenousZ)` for exogenous; `Nothing` otherwise)

Fields:
- `name::Symbol`: variable identifier, e.g. `:KD`, `:Z`, `:I`
- `var_type::Symbol`: one of `:endogenous`, `:exogenous`, `:heterogeneous`,
  or `:heterogeneous_policy`
  - `:endogenous`            — free variable in the Newton search; part of xMat
  - `:exogenous`             — pinned by `ss_initial.fixed`; path from `seq_fn`; part of xMat
  - `:heterogeneous`         — aggregated from the household distribution; part of xMat
                               (appears as `Σ(var)` in aggregate equations)
  - `:heterogeneous_policy`  — household policy function (n_a × n_e matrix per period);
                               returned by `value_fn` but NOT aggregated into xMat
- `description::String`: human-readable label (used in plots, summaries)
- `seq_fn::Q`: for `:exogenous` variables, a path generator `(T::Int) → Vector`;
  `nothing` for all other variable types
"""
struct Variable{Q}
    name::Symbol
    var_type::Symbol
    description::String
    seq_fn::Q
end

"""
    Variable(name, var_type, description)

Convenience constructor for the variables that are not exogenous (no `seq_fn`).
Produces `Variable{Nothing}`.
"""
Variable(name::Symbol, var_type::Symbol, description::String) =
    Variable(name, var_type, description, nothing)


"""
    Equation

Wraps a single equilibrium equation string with a type tag.

Fields:
- `text::String`: the equation string, e.g. `"r + δ = α * Z * KS(-1)^(α-1)"`
- `eq_type::Symbol`: `:equilibrium` for main equilibrium constraints (the only
  current value; reserved for future types such as `:market_clearing`)

`model.equations` contains the equilibrium equations of the model.
"""
struct Equation
    text    :: String
    eq_type :: Symbol
end


"""
    var_names(model::SequenceModel) -> Tuple{Vararg{Symbol}}

Returns the ordered tuple of **main** aggregate variable names — those that
occupy rows in `xMat` (`:endogenous`, `:heterogeneous`, `:exogenous`).
The policy-only variables (`:heterogeneous_policy`) are excluded.

This is the xMat row-index mapping used throughout the solver. To access all
variable names, use `keys(model.variables)`.
"""
var_names(model) =
    Tuple(k for (k, v) in pairs(model.variables)
          if v.var_type !== :heterogeneous_policy)


"""
    vars_of_type(model::SequenceModel, t::Symbol) -> Tuple{Vararg{Symbol}}

Returns the names of all variables whose `var_type` equals `t`.
Valid values: `:endogenous`, `:exogenous`, `:heterogeneous`,
`:heterogeneous_policy`.
"""
vars_of_type(model, t::Symbol) =
    Tuple(k for (k, v) in pairs(model.variables) if v.var_type == t)


"""
    policy_var_names(model::SequenceModel) -> Tuple{Vararg{Symbol}}

Returns the names of all variables returned by the EGM `value_fn`: both
`:heterogeneous` (aggregated into xMat) and `:heterogeneous_policy` (pure
policy functions, not in xMat). This is the set of keys the compiled EGM
function must return (in addition to the envelope keys), and the set that
`BackwardIteration` collects policy matrix sequences for.
"""
policy_var_names(model) =
    Tuple(k for (k, v) in pairs(model.variables)
          if v.var_type ∈ (:heterogeneous, :heterogeneous_policy))


"""
    ComputationalSpec

Fixed computational parameters required by every model. These define the
solver's discretization of the sequence-space problem and are always present
regardless of the economic model being solved.

Fields:
- `T::Int`: number of transition periods (sequence length); the economy is at
  `ss_initial` at t=0 and at `ss_ending` at t=T. The Newton search covers the
  T-1 intermediate periods t=1,...,T-1.
- `ε::Float64`: master convergence tolerance set by the user in the YAML.
  All derived tolerances below are computed from this value at parse time.
- `n_v::Int`: total number of aggregate variables across all types
  (endogenous + heterogeneous + exogenous); equals the number of rows in the
  full `xMat` passed to the compiled residuals function.
- `n_endog::Int`: number of `:endogenous` variables only. The Newton search
  vector has dimension `n_endog × (T-1)`.
- `max_lag::Int`: maximum lag depth across all compiled equations (e.g. 1 for
  `KS(-1)`, 3 for `KS(-3)`). The padded xMat prepends `max_lag` copies of the
  initial SS column so that `shift_lag` always reads the correct boundary.
- `max_lead::Int`: maximum lead depth across all compiled equations. Appends
  `max_lead` copies of the ending SS column for `shift_lead` boundary.

## Derived tolerance hierarchy (all computed from `ε` at parse time)

The hierarchy ensures each inner solver is tighter than its enclosing outer
solver, so inner noise never prevents outer convergence:

    outer NR / SS LM  :  ε              (e.g. 1e-8)
    inner y-iteration :  ε_inner = √ε  (e.g. 1e-4)  ← Eisenstat-Walker inexact Newton
    VFI policy loop   :  ε_vfi   = ε/10⁴            (e.g. 1e-12)
    EGM Newton        :  ε_egm   = ε/10⁵            (e.g. 1e-13)

The ε/10⁴ gap between ε and ε_vfi is load-bearing: the SS residual is evaluated
through the VFI, so its noise floor is ≈ C·ε_vfi/(1−λ) with λ ≈ 0.977 and
measured C up to ~13 (KS). At the historical ε/100 the floor sat above ε itself
(KS stalled at 5.75e-8 vs ε = 1e-8) — masked earlier by drifting FD columns
accidentally over-converging the value function.

(A historical note here described a runtime-adaptive `ε_vfi` via
`SSAssembler.vfi_tol` — no such mechanism exists in the code; `ε_vfi` is the
fixed floor above.)
"""
struct ComputationalSpec
    T       :: Int
    ε       :: Float64
    n_v     :: Int
    n_endog :: Int
    max_lag :: Int
    max_lead :: Int
    ε_vfi   :: Float64   # VFI policy-loop convergence floor  = ε / 10⁴
    ε_egm   :: Float64   # EGM inner Newton convergence floor = ε / 10⁵
    ε_inner :: Float64   # y-iteration / GMRES inner tol      = √ε
    reduce_ss :: Bool    # if false, skip the SS sequential-substitution reduction
                         # (every equation a residual, every sequential variable an
                         # LM unknown). Set via YAML `solution.ss_reduction: false`;
                         # the `ss_reduction=` kwarg on get_steady_state / find_ss
                         # overrides per call. Default true.
    reduce_transition :: Bool  # if false, skip the MTK transition reduction entirely
                               # (full-endogenous Newton + non-reduced Jacobian). Set via
                               # YAML `solution.transition_reduction: false`. Default true.
    vfi_accel :: Bool    # safeguarded Anderson acceleration of the SS household VFI
                         # (VFIAcceleration.jl). YAML `solution.vfi_acceleration`.
                         # Default true (since 2026-07-11); the
                         # session override `set_vfi_accel!` beats this either way.
    ordered_backward :: Symbol  # :auto | :on | :off — ordered (slice-by-slice)
                         # backward induction over a nilpotent exogenous dim in the
                         # SS household solve (OrderedBackward.jl). :auto applies it when the
                         # structural eligibility test passes; :off only logs that
                         # it would apply. YAML `solution.ordered_backward`.
    jbi_mode :: Symbol   # :ad | :fd_secant — how the backward Jacobian (JBI) is
                         # built. :ad (default): ForwardDiff Duals through
                         # BackwardIteration — exact selected-branch derivatives.
                         # :fd_secant: central finite differences at shock scale,
                         # for models whose SS sits on a constraint-kink manifold
                         # where the on-kink AD derivative is unrepresentative of
                         # the shocked neighborhood the transition solver
                         # traverses. YAML `solution.jbi_mode`; session override
                         # HELIX_JBI_MODE. See getIntdJacobians.
    jbi_fd_h :: Float64  # relative step for :fd_secant — per-input central step
                         # h_i = jbi_fd_h · max(|x_ss,i|, 1). The default 2.5e-3
                         # is DEFINED as the shock scale (a 25bp rate shock), not
                         # a truncation-optimal FD step: the secant over that
                         # neighborhood IS the object wanted. YAML
                         # `solution.jbi_fd_h`; session override HELIX_JBI_FD_H.
end


"""
    GridlessAgent

What the Results views need to know about an agent without a grid (TANK's
household): the parser expands such an agent into one copy of each of its
variables per type (`c__R`, `c__K`, …) and keeps this record of the types, so
the steady-state figures can rebuild the population from those copies.

Fields:
- `name`: the agent's `agent_name`.
- `states`: its endogenous states (no grid), e.g. `[:b]`.
- `dims`: its exogenous dimensions, e.g. `[:is_R]`.
- `labels`: one label per type (the joint state), e.g. `["R", "K"]`; the copy of
  variable `v` for type `ℓ` is named `Symbol(v, "__", ℓ)`.
- `weights`: the population share of each type (`equilibrium_distribution`).
- `attrs`: each exogenous dimension's value for each type, e.g. `is_R => [1, 0]`.
- `policies`: the agent's policies, e.g. `[:c, :b, :n]`.
"""
struct GridlessAgent
    name     :: String
    states   :: Vector{Symbol}
    dims     :: Vector{Symbol}
    labels   :: Vector{String}
    weights  :: Vector{Float64}
    attrs    :: Dict{Symbol, Vector{Float64}}
    policies :: Vector{Symbol}
end


"""
    ModelRecord

What the model file says about its names, kept for the results (the
steady-state values table, the default paths, the units, the gridless
figures). Nothing in it is read by the solver. Built by `model_record` from the
file as written, before it is lowered; an empty record (`ModelRecord()`) is
valid and makes the results fall back to plain names.

Fields:
- `order`: the names the file determines, in the order it writes them.
- `owner`: name → the agent that determines it (its `agent_name`), `"Markets"`,
  or `"Exogenous variables"`.
- `role`: name → `:policy`, `:multiplier`, `:definition`, `:aggregate`,
  `:clearing`, `:exogenous`, `:envelope`, or `:agent` (a variable of an agent on
  a grid).
- `description`: name → the description the file gives it.
- `params`: the parameters the file gives without a number, in file order:
  `(name, written, kind, description)` with `kind` one of `:steady` (`STEADY()`),
  `:steady_var` (`STEADY(x)`), `:hetero` (`HETERO(…)`), `:expression`.
- `fixed_initial`, `fixed_ending`: the names in each steady state's `fixed:`.
- `one_plus`: names the file writes as `1 + x` or `1 - x` (rates: their changes
  are read in percentage points).
- `dim_description`: dimension name → its description.
- `gridless`: the agents without a grid (filled in by the parser).
"""
struct ModelRecord
    order           :: Vector{Symbol}
    owner           :: Dict{Symbol, String}
    role            :: Dict{Symbol, Symbol}
    description     :: Dict{Symbol, String}
    params          :: Vector{@NamedTuple{name::Symbol, written::String, kind::Symbol, description::String}}
    fixed_initial   :: Vector{Symbol}
    fixed_ending    :: Vector{Symbol}
    one_plus        :: Vector{Symbol}
    dim_description :: Dict{Symbol, String}
    gridless        :: Vector{GridlessAgent}
end
ModelRecord() = ModelRecord(Symbol[], Dict{Symbol,String}(), Dict{Symbol,Symbol}(),
                            Dict{Symbol,String}(),
                            @NamedTuple{name::Symbol, written::String, kind::Symbol, description::String}[],
                            Symbol[], Symbol[], Symbol[], Dict{Symbol,String}(), GridlessAgent[])


"""
    SequenceModel

Concrete, fully-resolved model ready for the sequence-space solver. Born at the
end of `get_SteadyStates` once all parameters are known. Contains no NaN values,
no steady-state specs, and no solution metadata — only what the solver needs.

No type parameters (2026-11-02): the NamedTuple
fields carry the model's names in their types, so parameterizing the struct on
them made every model a new type and recompiled the machinery for each. The
fields are declared `NamedTuple`; code that needs their concrete types (the
generated bodies, `RuntimeScope`) gets them at its own call.

Fields:
- `variables`: NamedTuple of `Variable` objects for all variables.
  Main variable order defines the row ordering of `xMat`. Use `var_names(model)`
  for main variable names; `keys(model.variables)` for all, policies included.
- `equations`: tuple of `Equation` objects for main equilibrium constraints.
- `compspec`: `ComputationalSpec` — T, ε, n_v, n_endog, max_lag, max_lead.
- `params`: fully concrete NamedTuple of economic parameters — guaranteed no NaN.
- `compiled_functions`: NamedTuple, with among its keys:
  - `:main_residuals_fn` — `(xMat, params) -> Vector`; drives Newton search.
  - `:value_fn` — `(value_next, xVals, model) -> NamedTuple`; drives EGM.
- `heterogeneity`: NamedTuple of `HeterogeneityDimension` objects.
- `space`: the block's `HetSpace` — layout, the regime of each dimension (stored once
  when the model is built), the entry rule and the frozen-marginal forcing specs.
  `HetSpace()` for a representative-agent model.
- `Λ_exog`: time-invariant exogenous Kronecker factor (sparse matrix, full state space).
- `Π_exog_joint`: joint exogenous transition matrix (dense, row-stochastic). For K exog
  dims with sizes n_e1, …, n_eK this is `kron(Π_K, …, kron(Π_2, Π_1))` of size
  `(n_e_joint × n_e_joint)` where `n_e_joint = n_e1 * … * n_eK`. Used by the EGM to
  compute `E_Va = value_next * Π_exog_joint'`. A 1×1 identity when there are no
  exogenous dimensions.
- `exog_grids`: `Dict{Symbol, Vector{Float64}}` mapping each exogenous dimension name to
  a length-`n_e_joint` vector of grid values, where index `k` gives the value of that
  dimension when the joint exogenous state is `k`. Pre-computed at parse time via
  `CartesianIndices` decomposition. Used in the EGM to build conformable `(n_a × n_e_joint)`
  grid matrices for each exogenous variable referenced in the household block equations.
  Empty dict when there are no exogenous dimensions.
- `record`: the [`ModelRecord`](@ref) of the model file (results only).
"""
struct SequenceModel
    variables          :: NamedTuple
    equations          :: Tuple{Vararg{Equation}}
    compspec           :: ComputationalSpec
    params             :: NamedTuple
    compiled_functions :: NamedTuple
    heterogeneity      :: NamedTuple
    space              :: HetSpace
    Λ_exog             :: SparseMatrixCSC{Float64,Int}
    Π_exog_joint       :: Matrix{Float64}
    exog_grids         :: Dict{Symbol, Vector{Float64}}
    record             :: ModelRecord
end
# Without a record (tests, hand-built models): an empty one.
SequenceModel(variables, equations, compspec, params, compiled_functions,
              heterogeneity, space, Λ_exog, Π_exog_joint, exog_grids) =
    SequenceModel(variables, equations, compspec, params, compiled_functions,
                  heterogeneity, space, Λ_exog, Π_exog_joint, exog_grids, ModelRecord())


"""
    ModelSpec

Parsed model specification — the output of `build_model` and the input to
`solve_model`. Carries everything needed to find steady states and then hand
off a clean `SequenceModel` to the Newton-Raphson solver.

Replaces the old two-object `(SequenceModel, SolutionType)` pair. All
parameter types are separated by knowability at parse time: `known_params`
are concrete scalars, while `unknown_params` and `deferred_params` describe
parameters whose values depend on the steady-state solution.

No type parameters, for the reason given under `SequenceModel`.

Fields:
- `variables`, `equations`, `compspec`, `compiled_functions`, `heterogeneity`,
  `space`, `Λ_exog`, `Π_exog_joint`, `exog_grids`: same semantics as `SequenceModel`.
- `known_params`: NamedTuple — every entry is a `Float64`. No NaN.
- `unknown_params`: Dict mapping parameter name → `(guess, lb, ub)` for params
  declared as `STEADY()` in the YAML. These are added to the LM search vector
  during steady-state finding.
- `deferred_params`: Dict mapping parameter name → variable name for params
  declared as `STEADY(var_name)`. Resolved to `ss.vars[var_name]` after the
  initial steady state is found.
- `ss_initial`, `ss_ending`: `SteadyStateSpec` for each steady state.
  `ss_ending === ss_initial` when only one SS is specified (transitory shock).
- `method::Symbol`: `:perturbation` (default) or `:perfect_foresight`.
- `solver::Symbol`: `:gmres` (default), `:adaptive_richardson`, `:chord`, or `:lm`.
- `ss_solver::Symbol`: algorithm for the steady-state root-find —
  `:newton` (default), `:lm`, `:broyden`, or `:anderson`.
- `order::Int`: perturbation order (always `1` for now).
- `name::String`: human-readable model name from the top-level `name:` in the YAML.
- `block_name::String`: household block label from the block's `agent_name:` in the YAML.
"""
struct ModelSpec
    variables            :: NamedTuple
    equations            :: Tuple{Vararg{Equation}}
    compspec             :: ComputationalSpec
    known_params         :: NamedTuple
    unknown_params       :: Dict{Symbol, @NamedTuple{guess::Float64, lb::Float64, ub::Float64}}
    deferred_params      :: Dict{Symbol, Symbol}
    compiled_functions   :: NamedTuple
    ss_initial           :: SteadyStateSpec
    ss_ending            :: SteadyStateSpec
    heterogeneity        :: NamedTuple
    space                :: HetSpace
    Λ_exog               :: SparseMatrixCSC{Float64, Int}
    Π_exog_joint         :: Matrix{Float64}
    exog_grids           :: Dict{Symbol, Vector{Float64}}
    method               :: Symbol
    solver               :: Symbol
    ss_solver            :: Symbol
    order                :: Int
    name                 :: String
    block_name           :: String
    ss_structure_initial :: Union{SSStructure, Nothing}
    ss_structure_ending  :: Union{SSStructure, Nothing}
    hh_agg_inputs        :: Vector{Symbol}   # aggregate vars the HH block depends on (e.g. [r, w, Div, Tax])
    hh_aggregates        :: Vector{HHAggregate}   # named Σ(·) outputs from the block's `aggregates:`
    record               :: ModelRecord           # what the file says about its names (results only)
end
# Without a record (tests, hand-built specs): an empty one.
ModelSpec(variables, equations, compspec, known_params, unknown_params, deferred_params,
          compiled_functions, ss_initial, ss_ending, heterogeneity, space, Λ_exog, Π_exog_joint,
          exog_grids, method, solver, ss_solver, order, name, block_name,
          ss_structure_initial, ss_structure_ending, hh_agg_inputs, hh_aggregates) =
    ModelSpec(variables, equations, compspec, known_params, unknown_params, deferred_params,
              compiled_functions, ss_initial, ss_ending, heterogeneity, space, Λ_exog, Π_exog_joint,
              exog_grids, method, solver, ss_solver, order, name, block_name,
              ss_structure_initial, ss_structure_ending, hh_agg_inputs, hh_aggregates,
              ModelRecord())


"""
    SolvedModel

Complete output of `solve_model`. Contains the solved transition path, IRFs,
policy sequences, steady-state values, the Jacobian, the underlying model, and
solver diagnostics.

Fields:
- `sequences::NamedTuple`: flat NamedTuple of `Vector{Float64}` of length `T-1`,
  keyed by variable name `Symbol`. Includes all endogenous and exogenous
  variables. Het-block variables (`c`, `b`, …) are NOT stored: their
  aggregated paths live in the Σ-defined aggregate variables (`C = Σ(c)`, …),
  one name per series. No SS padding — periods 1 to T-1 only. Variable
  metadata (description, type) is accessible via `solved.model.variables`.
    - Perfect foresight: the solved transition path.
    - Perturbation: the *joint* response to all shocked exogs simultaneously
      (sum of per-shock IRFs by linearity).
- `irfs::NamedTuple`: the impulse responses, under both methods a *flat*
  NamedTuple keyed by variable `Symbol`: `sequences[k] .- initial[k]`, the
  deviation of the path from the INITIAL steady state, for every variable
  that has a steady-state value. Under perturbation it is the joint response
  to all the shocks. (Until 2026-12-15 a perturbation solve held here the
  responses nested by shock, which are now `irfs_by_shock`.)
- `irfs_by_shock::NamedTuple`: under perturbation, one entry for each shock,
  keyed by the exogenous variable; each entry has the shape of `irfs` and is
  the response to that shock, as a deviation from the initial steady state.
  A shock is an exogenous variable whose path differs from its initial
  steady-state value in some period. With one shock the entry equals `irfs`.
  With several shocks and one steady state the entries sum to `irfs`. With
  several shocks and two different steady states, an entry is the path on
  which that variable follows its own path and every other exogenous variable
  is at its ending value from period 1; each entry then contains the whole
  move between the steady states, and the entries do not sum to `irfs`
  (Vasudeva, 2026-12-15). Empty under perfect foresight, where the path is
  not a sum of responses.
- `policies::NamedTuple`: one `Vector{Matrix{Float64}}` of length `T-1` per
  heterogeneous variable, keyed by variable name. Each matrix is the policy grid
  (e.g. wealth next period) at that transition period. Empty for perturbation.
- `distributions::Vector{Vector{Float64}}`: length T-1 sequence of household
  distribution vectors. `distributions[t]` is the distribution over the
  discretized state space at the BEGINNING of period `t` (`distributions[1] =
  ss_initial.D`), dated with `policies[·][t]` — see the ForwardIteration
  docstring for the pairing convention. Length of each vector equals
  `n_total(model.heterogeneity)` (e.g. 1400 for KS with 200 wealth points × 7
  productivity states). Each vector sums to 1.0. Populated under both solution
  methods.
- `steady_states::NamedTuple`: `(initial = …, ending = …)`, each the
  [`SteadyState`] itself (`vars`, `policies`, transition matrix `Λ`,
  stationary distribution `D`, `marg_value`), under the same two names as on
  a [`SteadyStateResult`]. Until 2026-12-14 each was a NamedTuple
  `(vars = …, state = …)` around the `SteadyState`.
- `jacobian::SparseMatrixCSC{Float64,Int}`: steady-state Jacobian (ending SS).
- `model::SequenceModel`: the underlying model (grid, parameters, equations).
- `diagnostics::NamedTuple`: solver-specific metadata.
    - Perfect foresight: `(converged, n_iterations, final_residual)`.
    - Perturbation: `(residual_norms, residual_norm_joint, linear_solve_residual,
      elapsed, shocked_exogs, n_lu_solves, steady_state_change)`.
- `method::Symbol`: the method that solved the model, `:perturbation` or
  `:perfect_foresight`. Set by the solve; `save_results` records it. Until
  2026-12-07 the method was inferred from the shape of `irfs`.
"""
struct SolvedModel
    sequences      :: NamedTuple
    irfs           :: NamedTuple
    irfs_by_shock  :: NamedTuple
    policies       :: NamedTuple
    distributions  :: Vector{Vector{Float64}}
    steady_states  :: NamedTuple
    jacobian       :: SparseMatrixCSC{Float64, Int}
    model          :: SequenceModel
    diagnostics    :: NamedTuple
    method         :: Symbol
end


"""
    NaNInValueFunction

Thrown by the compiled EGM `value_fn` when NaN is detected in the endogenous
grid knots (`a_endog`) or when the endogenous grid is non-monotone before the
interpolation step. Propagates through `BackwardIteration` and
ForwardDiff differentiation up to `NewtonRaphsonHANK`, which catches it
and returns `(x, y)` for inspection.
"""
struct NaNInValueFunction <: Exception end


"""
    Σ(x)

Identity function used in aggregate-block equations to signal cross-sectional
aggregation. Writing `"KS = Σ(a)"` in the YAML makes it visually clear that
`a` is a distribution-weighted aggregate, while the function itself is a no-op
at runtime — the aggregated value is already in the corresponding `xMat` row
(populated by `ForwardIteration`).
"""
Σ(x) = x


# ─────────────────────────────────────────────────────────────────────────────
# 4. Sequence-space assembly helpers
# ─────────────────────────────────────────────────────────────────────────────

"""
    generate_exog_paths(model::SequenceModel, T::Int) -> NamedTuple

Calls the `seq_fn` of every `:exogenous` variable in `model` to generate a
length-`T` path for each. Returns a NamedTuple keyed by the exogenous variable
names, e.g. `(Z = [1.0, 0.98, ...],)`.

`T` should equal `model.compspec.T - 1` (the number of transition periods).

Raises an error for any exogenous variable that lacks a `seq_fn`.
"""
function generate_exog_paths(model::SequenceModel, T::Int)
    exog_keys = vars_of_type(model, :exogenous)
    paths = map(exog_keys) do key
        var = model.variables[key]
        isnothing(var.seq_fn) &&
            helix_error(:HX_TR_EXOG_NOSEQ; key)
        Base.invokelatest(var.seq_fn, T)
    end
    return NamedTuple{exog_keys}(paths)
end


"""
    check_exog_terminal_consistency(exog_paths, ss_ending; rtol = 1e-6, atol = 1e-8)

Asserts `path[end] ≈ ss_ending.vars[key]` for every exogenous path. The
transition stack pads the terminal boundary columns with the ENDING-SS values
(`assemble_full_xMat`), so a path whose last entry differs from the ending SS
produces a hybrid experiment: the solver converges cleanly on "path values
through T−1, anticipated jump to the ending-SS value at the horizon" —
internally consistent residuals, no warning, wrong economics for the intended
permanent experiment (hit live 2026-07-24 with a ψ_k path against a mismatched
YAML ending SS; hit again 2026-07-28 with τ_c_P ≡ 0 against `fixed: τ_c_P:
0.21`, where the contradiction stalled Newton at ‖f‖ ≈ 1.9).

Always a stop, naming the variable and both values. Until 2026-12-02 a keyword,
`allow_terminal_mismatch = true`, turned the stop into a warning for a
deliberate jump at the horizon; Vasudeva removed it ("an error always").
"""
function check_exog_terminal_consistency(exog_paths::NamedTuple, ss_ending;
                                         rtol::Real = 1e-6, atol::Real = 1e-8)
    for key in keys(exog_paths)
        path = exog_paths[key]
        haskey(ss_ending.vars, key) || continue
        ssval = ss_ending.vars[key]
        isapprox(path[end], ssval; rtol = rtol, atol = atol) && continue
        helix_error(:HX_TR_EXOG_TERMINAL; key, got = path[end], ss = ssval)
    end
    return nothing
end


"""
    assemble_full_xMat(xVec_endog, agg_seqs, exog_paths, model,
                       ss_start, ss_end) -> Matrix

Assembles the padded `n_v × T_pad` matrix required by the compiled residuals
function, where `T_pad = (T-1) + max_lag + max_lead`.

## Column layout

| Columns           | Content                                        |
|-------------------|------------------------------------------------|
| `1:max_lag`       | Initial SS boundary — all rows = `ss_start.vars` |
| `max_lag+1:max_lag+T-1` | Transition path (T-1 periods)          |
| `max_lag+T:T_pad` | Ending SS boundary — all rows = `ss_end.vars`  |

## Row layout (matches `var_names(model)` ordering)

Within the transition columns, rows are filled from three sources:
- `:endogenous` rows — from `xVec_endog` reshaped to `(n_endog × T-1)`
- `:heterogeneous` rows — from `agg_seqs[varname][t]` (forward-iteration aggregates)
- `:exogenous` rows — from `exog_paths[varname][t]`

## AD compatibility

The forward implementation uses standard `setindex!` mutation (fast, clear).
ForwardDiff (getDirectJacobian, JBI, the JFI residual factor) runs the forward
body directly.

SS boundary columns are assigned from `Float64` values (with zero derivatives),
so gradients flow only through `xVec_endog` and `agg_seqs`. Gradients for
`exog_paths`, `model`, `ss_start`, and `ss_end` are always zero.

`ss_start` and `ss_end` are expected to have a `.vars::NamedTuple` field
keyed by `var_names(model)` (satisfied by the `SteadyState` struct).

# Do NOT rewrite this function to be mutation-free — mutation-free versions of
# similar functions were tested previously and were significantly slower.
"""
function assemble_full_xMat(xVec_endog::AbstractVector,
                             agg_seqs::NamedTuple,
                             exog_paths::NamedTuple,
                             model::SequenceModel,
                             ss_start,
                             ss_end)
    @unpack T, n_v, n_endog, max_lag, max_lead = model.compspec
    T_pad = (T - 1) + max_lag + max_lead

    TF   = eltype(xVec_endog)
    xMat = zeros(TF, n_v, T_pad)

    all_keys   = var_names(model)
    endog_keys = vars_of_type(model, :endogenous)
    het_keys   = vars_of_type(model, :heterogeneous)
    exog_keys  = vars_of_type(model, :exogenous)

    endog_rows = [findfirst(==(k), all_keys) for k in endog_keys]
    het_rows   = [findfirst(==(k), all_keys) for k in het_keys]
    exog_rows  = [findfirst(==(k), all_keys) for k in exog_keys]

    for col in 1:max_lag
        for row in 1:n_v
            xMat[row, col] = ss_start.vars[all_keys[row]]
        end
    end

    for col in (max_lag + T):T_pad
        for row in 1:n_v
            xMat[row, col] = ss_end.vars[all_keys[row]]
        end
    end

    xMat_endog = reshape(xVec_endog, n_endog, T - 1)
    for t in 1:T-1
        col = max_lag + t
        for (j, row) in enumerate(endog_rows)
            xMat[row, col] = xMat_endog[j, t]
        end
        for (j, key) in enumerate(het_keys)
            xMat[het_rows[j], col] = agg_seqs[key][t]
        end
        for (j, key) in enumerate(exog_keys)
            xMat[exog_rows[j], col] = exog_paths[key][t]
        end
    end

    return xMat
end


"""
    assemble_full_xMat(xVec_endog, agg_seqs_flat, exog_seqs_flat,
                       endog_rows, het_rows, exog_rows, model, ss_start, ss_end)

Flat-matrix overload, used by the household Jacobian's JFI and Λ terms.
Accepts aggregated sequences and exogenous sequences as plain `Matrix`
(row = variable, col = period), plus pre-computed integer row indices. (The
plain-`Matrix` arguments and the linear indexing of `xVec_endog` were chosen
when Enzyme differentiated this function, until 2026-11-01.)

- `agg_seqs_flat[j, t]`  = aggregated value for het variable j at period t
- `exog_seqs_flat[j, t]` = exogenous path value for exog variable j at period t
- `endog_rows`, `het_rows`, `exog_rows` = row indices in xMat for each variable group
"""
function assemble_full_xMat(xVec_endog::AbstractVector,
                             agg_seqs_flat::AbstractMatrix,
                             exog_seqs_flat::AbstractMatrix,
                             endog_rows::Vector{Int},
                             het_rows::Vector{Int},
                             exog_rows::Vector{Int},
                             model::SequenceModel,
                             ss_start,
                             ss_end)
    @unpack T, n_v, n_endog, max_lag, max_lead = model.compspec
    T_pad = (T - 1) + max_lag + max_lead

    all_keys = var_names(model)
    TF   = eltype(xVec_endog)
    xMat = zeros(TF, n_v, T_pad)

    for col in 1:max_lag
        for row in 1:n_v
            xMat[row, col] = ss_start.vars[all_keys[row]]
        end
    end

    for col in (max_lag + T):T_pad
        for row in 1:n_v
            xMat[row, col] = ss_end.vars[all_keys[row]]
        end
    end

    # Index xVec_endog with linear arithmetic (no reshape; a choice made for
    # Enzyme, which crashed on reshaping a constant argument).
    for t in 1:T-1
        col = max_lag + t
        for (j, row) in enumerate(endog_rows)
            xMat[row, col] = xVec_endog[(t - 1) * n_endog + j]
        end
        for (j, row) in enumerate(het_rows)
            xMat[row, col] = agg_seqs_flat[j, t]
        end
        for (j, row) in enumerate(exog_rows)
            xMat[row, col] = exog_seqs_flat[j, t]
        end
    end

    return xMat
end


# ─────────────────────────────────────────────────────────────────────────────
# 6. Time-shift operators
# ─────────────────────────────────────────────────────────────────────────────

"""
    shift_lag(x::AbstractVector, i::Int) -> AbstractVector

Shifts a time-series vector `x` backward by `i` periods. The first `i` entries
are filled with `x[1]` (steady-state boundary condition). Used by compiled
equations for lag notation: `KS(-1)` compiles to `shift_lag(xMat[2, :], 1)`.
"""
function shift_lag(x::AbstractVector, i::Int)
    return vcat(fill(x[1], i), x[1:end-i])
end


"""
    shift_lead(x::AbstractVector, i::Int) -> AbstractVector

Shifts a time-series vector `x` forward by `i` periods. The last `i` entries
are filled with `x[end]` (terminal steady-state boundary condition). Used by
compiled equations for lead notation: `C(+1)` compiles to `shift_lead(xMat[k, :], 1)`.
"""
function shift_lead(x::AbstractVector, i::Int)
    return vcat(x[i+1:end], fill(x[end], i))
end


# ─────────────────────────────────────────────────────────────────────────────
# 7. Linear algebra utilities
# ─────────────────────────────────────────────────────────────────────────────

"""
    JVP(func::Function, primal::AbstractVector, tangent::AbstractVector) -> SparseVector

Computes the Jacobian-vector product (JVP) of `func` at point `primal` in
direction `tangent` using forward-mode automatic differentiation (ForwardDiff).
Returns `J(primal) * tangent` as a sparse vector.

This is the core operation of the Newton-Raphson transition solve, where
directional derivatives are computed without forming the full Jacobian.
"""
function JVP(func::Function,
    primal::AbstractVector,
    tangent::AbstractVector)

    g(t) = func(primal + t * tangent)
    res = ForwardDiff.derivative(g, 0.0)

    return sparse(res)
end


"""
    _restore_ss_warmstart!(mod) -> Bool

Reinstate the household warm start that `find_ss` recorded at the (ending)
steady state (`mod.compiled_functions.ss_warmstart[]`), returning `true` when
one was available. Every consumer that evaluates the model off the steady
state — `get_jacobian`, `solve_perturbation`, `NewtonRaphsonHANK` — starts from
this state rather than from a reset.

**Why not reset.** On two-asset, the household block's per-cell inner solves
(the χ-cost FOC Newton, the KKT branches) are seeded from the Stage-1/Stage-3
caches. Reset, those seeds are `ones` / the no-adjustment grid guess, and the
next *shocked-path* evaluation lands on wrong roots: same x, same process,
‖F‖ 2.7e-3 with the find_ss state vs 2.9e4 after a reset, with 9655 of
10,500 cells in the KKT fallback. A steady-state evaluation from cold does
NOT regenerate the find_ss state either (the cold-seeded solve settles into a
different, fragile configuration). The find_ss state is the only known-good
one, so it is recorded once and reinstated — never re-derived. Measured
2026-08-28; this is what
let the two-asset nonlinear transition converge for the first time.
"""
function _restore_ss_warmstart!(mod)
    cf = mod.compiled_functions
    hasproperty(cf, :ss_warmstart) || return false
    snap = cf.ss_warmstart[]
    snap === nothing && return false
    cf.restore_egm_warmstart!(snap)
    return true
end
