# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# HelixMain.jl — High-level API: build_model, solve_model, and step-by-step API
#
# One-shot entry points:
#   build_model(yaml_path)   → ModelSpec
#   solve_model(spec)        → SolvedModel  (dispatches on spec.method)
#
# Step-by-step entry points (for benchmarking / partial runs):
#   get_steady_state(spec)             → SteadyStateResult
#   get_jacobian(ss_result)            → SparseMatrixCSC
#   solve_transition(ss_result, J)     → SolvedModel   (perfect-foresight Newton)
#   solve_perturbation(ss_result, J)   → SolvedModel   (first-order linear IRFs)
#
# `solve_model` runs the full pipeline:
#   YAML parse → steady states → Jacobian → (Newton-Raphson | LU back-solves) → post-process


# ─────────────────────────────────────────────────────────────────────────────
# Internal helpers
# ─────────────────────────────────────────────────────────────────────────────

"""
    _map_solver(s::Symbol) -> Symbol

Maps `ModelSpec` solver symbols to the internal symbols used by
`NewtonRaphsonHANK`. `:adaptive_richardson` → `:richardson`; others pass through.
"""
_map_solver(s::Symbol) = s === :adaptive_richardson ? :richardson : s


# (_print_model_summary is retired — the banner now prints from
# inside build_model_from_yaml at the pre-compile point; see SolveFlow's
# _print_build_banner. The EGM strategy lines it used to print go to the
# solve log at the compile ✓ point in ModelParser.)


# ─────────────────────────────────────────────────────────────────────────────
# Public API
# ─────────────────────────────────────────────────────────────────────────────

"""
    build_model(yaml_path::String) -> ModelSpec

High-level entry point: parses a YAML model file and returns a `ModelSpec`
ready to pass to `solve_model`.

## Steps

1. Calls `build_model_from_yaml(yaml_path)` to compile the full `ModelSpec`.
2. The model banner prints first (census, instantly), then the het-block
   compile pre-line/✓.

## Usage

```julia
spec  = build_model("tutorials/krusell_smith/KrusellSmith-Tutorial.yaml")
solved = solve_model(spec)
```
"""
build_model(yaml_path::String) = _stop_on_interrupt(() -> _build_model(yaml_path))

function _build_model(yaml_path::String)
    _stage_reset!()
    _log_start_for_yaml!(yaml_path)
    ok = false
    try
        t0 = _stage_begin(:model_setup)
        # The banner prints from INSIDE build_model_from_yaml at the pre-compile
        # point (banner-first) — census instantly, compile after.
        spec = build_model_from_yaml(yaml_path)
        _stage_end(:model_setup, t0)
        _log_mark_build!(spec)   # this spec's first solve continues the build's log
        ok = true
        return spec
    finally
        # Lifecycle rule: the log closes at the run boundary. The pending-build
        # mark (+ _SPEC_LOG_PATHS) carries the resume; a throw ends the run.
        ok ? _log_suspend!() : _log_close!()
    end
end


"""
    SteadyStateResult

Output of `get_steady_state`. Bundles everything downstream steps need.

Fields:
- `ss_initial`  — initial `SteadyState`
- `ss_ending`   — ending `SteadyState` (identical to `ss_initial` for transitory shocks)
- `model`       — fully concrete `SequenceModel` (all params resolved, no NaN)
- `spec`        — the original `ModelSpec` (kept for bounds / solver metadata)
- `diagnostics` — `NamedTuple (; initial, ending)` of [`SSDiagnostics`](@ref) captured
  at each SS solve. Check `.initial.converged`; feed to `ss_svd` for an SVD analysis
  of the point `find_ss` actually reached (converged or floored).
"""
struct SteadyStateResult
    ss_initial  :: SteadyState
    ss_ending   :: SteadyState
    model       :: SequenceModel
    spec        :: ModelSpec
    diagnostics :: NamedTuple
end


# ── The starting path of the perfect-foresight solve (2026-09-17) ─────────────
# The perturbation solve always runs. If the user asked only for it, the
# pipeline stops there (`solve_model`'s perturbation branch); otherwise its
# path — the first-order response to every shock and, between different steady
# states, the first-order transition, all composed by linearity — is handed to
# the Newton driver as `x_0`, and Newton takes it from there. There is no other
# starting path: the ramp constructor and the driver's own first-order first
# step were removed the day this landed (user ruling 2026-09-17), because the
# step the driver took itself had drifted from the perturbation path in two
# ways — the raw residual at the shocked path rather than a linearization of
# the shock (JVPs since 2026-10-30), and an unverified
# relaxed-pivot factorization that returned garbage on the NK2 tutorial model at T = 300.
# `solve_transition(spec, solved)` reuses an existing perturbation solve.
function _transition_x0(ss::SteadyStateResult, J::SparseMatrixCSC,
                        tr::Union{TransitionReduction, Nothing},
                        warm_start::Union{Nothing, SolvedModel})
    mod = ss.model
    pert = if warm_start !== nothing && haskey(warm_start.diagnostics, :n_lu_solves)
        warm_start
    else
        solve_perturbation(ss, J; as_starting_path = true)
    end
    search_keys = tr === nothing ? collect(vars_of_type(mod, :endogenous)) : tr.genuine_var_keys
    T1 = mod.compspec.T - 1
    n  = length(search_keys)
    x0 = Vector{Float64}(undef, n * T1)
    for t in 1:T1, (j, k) in enumerate(search_keys)
        x0[(t - 1) * n + j] = pert.sequences[k][t]
    end
    # ‖ΔF₀‖ (the size of the shock's impulse in the equations) is for the log only.
    _log_line("(starting path: joint ‖ΔF₀‖ = $(_fmt_norm(pert.diagnostics.residual_norm_joint)))")
    helix_print(:HX_RUN_TR_X0_PERT; level = 1,
                n = pert.diagnostics.n_lu_solves,
                pl = pert.diagnostics.n_lu_solves == 1 ? "" : "s",
                t = pert.diagnostics.elapsed)
    return x0
end


"""
    get_steady_state(spec::ModelSpec; ss_reduction=nothing, strict=false,
                     prefetch=true, use=nothing) -> SteadyStateResult

Step 1 of the step-by-step API. Finds the initial and ending steady states and
returns a `SteadyStateResult` ready to pass to `get_jacobian` or
`solve_transition`.

`strict=false` (default) **never throws** on non-convergence: it returns a result
whose `.diagnostics.initial.converged` is `false` and whose steady state is the
floored least-squares point (NOT valid — inspect it via `ss_svd(result)`).
`strict=true` restores fail-fast (errors if a steady state is not found).

`ss_reduction`: `nothing` (default) uses the model's `solution.ss_reduction`;
`true` or `false` overrides it for this call. `prefetch=true` lets a threaded
session prepare later work in the background during the initial search.
`use`: an earlier `SteadyStateResult` or `SolvedModel` whose steady states are
checked against this model and taken instead of searched (the counterpart of
the YAML `use:` entry).

## Usage

```julia
spec   = build_model("MyModel.yaml")
ss     = get_steady_state(spec)
ss.diagnostics.initial.converged || @warn "no steady state — inspecting the floor"
J      = get_jacobian(ss)
solved = solve_transition(ss, J)
```
"""
function get_steady_state(@nospecialize(spec::ModelSpec);
                          ss_reduction::Union{Nothing,Bool}=nothing,
                          strict::Bool=false, prefetch::Bool=true,
                          use::Union{Nothing, SteadyStateResult, SolvedModel}=nothing
                          ) :: Union{SteadyStateResult, Nothing}
    # Thin non-specializing shell — same entry barrier as solve_model (see
    # there): the pre-line prints before the impl's compile, which the
    # dynamic dispatch below triggers.
    _entry_preline!()
    return _stop_on_interrupt(() -> _get_steady_state_impl(spec, ss_reduction, strict, prefetch, use))
end

function _get_steady_state_impl(spec::ModelSpec, ss_reduction, strict, prefetch, use)
    _entry_preline_done!()
    _stage_reset!()
    _log_continue_or_start!(spec, spec.name)
    ok = false
    try
        ss_initial, ss_ending, mod, diag =
            get_SteadyStates(spec; ss_reduction=ss_reduction, strict=strict,
                             prefetch=prefetch, use=_use_payloads(use))
        ok = true
        return SteadyStateResult(ss_initial, ss_ending, mod, spec, diag)
    finally
        # Step boundary: suspend so get_jacobian/solve_transition of the SAME
        # run resume this log; post-run emissions never log (lifecycle rule).
        ok ? _log_suspend!(spec) : _log_close!()
    end
end

# The programmatic counterpart of the YAML `use:` entry: hand an earlier run's
# steady states (a SteadyStateResult or SolvedModel — both carry the full
# SteadyState objects including the value function, plus the resolved params)
# directly to the solve. find_ss verifies each against the current model's
# residual exactly like a loaded file, and stops if it does not check out.
_use_payloads(::Nothing) = nothing
_use_payloads(r::SteadyStateResult) =
    (initial = _use_payload(r.ss_initial, r.model.params;
                            egm = _initial_warmstart_of(r.ss_initial, r.ss_ending, r.model)),
     ending  = _use_payload(r.ss_ending,  r.model.params; egm = _ss_warmstart_of(r.model)))
_use_payloads(s::SolvedModel) =
    (initial = _use_payload(s.steady_states.initial.state, s.model.params;
                            egm = _initial_warmstart_of(s.steady_states.initial.state,
                                                        s.steady_states.ending.state, s.model)),
     ending  = _use_payload(s.steady_states.ending.state,  s.model.params;
                            egm = _ss_warmstart_of(s.model)))


"""
    get_jacobian(ss::SteadyStateResult) -> SparseMatrixCSC{Float64,Int}

Step 2 of the step-by-step API. Computes the steady-state sequence-space
Jacobian from a `SteadyStateResult`.

## Usage

```julia
J = get_jacobian(ss)
```
"""
get_jacobian(ss::SteadyStateResult) :: Union{SparseMatrixCSC{Float64,Int}, Nothing} =
    _stop_on_interrupt(() -> _get_jacobian(ss))

function _get_jacobian(ss::SteadyStateResult) :: SparseMatrixCSC{Float64,Int}
    _log_resume!(ss.spec)    # next step of the same run: reopen its log (append)
    ok = false
    try
        t0 = _stage_begin(:jacobian)
        _flow_quiet() || (_JAC_COMPILE_SECONDS[] = 0.0)
        # Join-don't-race: a household Jacobian never compiles in parallel with
        # the warm-up. A model without a household block has nothing to share
        # with it (its Jacobian is the direct block), and the transition
        # reduction's Symbolics work takes `_SYMBOLIC_LOCK` like every other
        # entry (8aca601), so it does not wait (cold RBC beside the prewarm
        # 136 → 52 s, 2026-10-31).
        joins = !is_rank(ss.spec)
        joins && _prewarm_inflight() && _join_prewarm!()
        tr = build_transition_reduction(ss.spec)
        tr = _tr_pivot_guard_at_ss!(ss.spec, tr, ss.ss_ending, ss.model)
        _print_jacobian_stage_block(tr, ss.spec)
        _restore_ss_warmstart!(ss.model)   # canonical cache state for J̄: the find_ss state
        J = if !isempty(tr.sequential_steps)
            getSteadyStateJacobianReduced(ss.ss_ending, ss.model, tr)
        else
            getSteadyStateJacobian(ss.ss_ending, ss.model)
        end
        dt = _stage_end(:jacobian, t0)
        _print_jacobian_closer(dt)
        ok = true
        return J
    finally
        ok ? _log_suspend!(ss.spec) : _log_close!()
    end
end


"""
    solve_transition(ss::SteadyStateResult,
                     J::SparseMatrixCSC) -> SolvedModel
    solve_transition(spec::ModelSpec, solved::SolvedModel) -> SolvedModel

Step 3 of the step-by-step API. Runs the Newton-Raphson transition-path solve
given pre-computed steady states and Jacobian.

The second form continues from an earlier solve — typically a perturbation
solve — to the full nonlinear (perfect-foresight) transition without
recomputing anything: the steady states, the household warm start, the
Jacobian AND (when `solved` is a perturbation solve) the perturbation path are
taken from `solved`, and Newton starts
from that path (see `_transition_x0`). The first form computes the
perturbation path itself before starting Newton — it is the only starting
path there is. `spec` is the model the solve came from (`solve_transition`
needs the transition reduction and the per-variable bounds, which live on the
spec).

Keywords: `λ_tikhonov = :auto`, `null_dirs = :auto`, `strict_rank = false` and
`max_iter = 100` pass to `NewtonRaphsonHANK`. `warm_start` (set by the second
form) is an earlier perturbation solve whose path becomes the starting path.

## Usage

```julia
solved = solve_transition(ss, J)

pert   = solve_model(spec)                # solution.method: perturbation
nonlin = solve_transition(spec, pert)     # nonlinear path, nothing re-solved
```
"""
solve_transition(ss::SteadyStateResult, J::SparseMatrixCSC; kwargs...) :: Union{SolvedModel, Nothing} =
    _stop_on_interrupt(() -> _solve_transition(ss, J; kwargs...))

function _solve_transition(ss::SteadyStateResult,
                          J::SparseMatrixCSC;
                          λ_tikhonov::Union{Float64,Symbol} = :auto,
                          null_dirs::Union{Symbol,Nothing,AbstractMatrix} = :auto,
                          strict_rank::Bool = false,
                          max_iter::Int = 100,
                          warm_start::Union{Nothing, SolvedModel} = nothing) :: SolvedModel
    @unpack ss_initial, ss_ending, model, spec = ss

    _log_resume!(spec)   # final step of the run; the log closes when it ends
    try

    t_stage = _stage_begin(:transition_solve)

    exog_paths = generate_exog_paths(model, model.compspec.T - 1)
    check_exog_terminal_consistency(exog_paths, ss_ending)

    # The reduction summary prints in the Jacobian stage, where the
    # reduction is derived and consumed; here TR (memoised) only shapes x0.
    tr     = build_transition_reduction(spec)
    has_tr = !isempty(tr.sequential_steps)
    search_keys = has_tr ? tr.genuine_var_keys : vars_of_type(model, :endogenous)

    lb_search  = Float64[get(spec.ss_initial.lower_bounds, k, -Inf) for k in search_keys]
    ub_search  = Float64[get(spec.ss_initial.upper_bounds, k, +Inf) for k in search_keys]
    has_bounds = any(isfinite, lb_search) || any(isfinite, ub_search)

    _print_transition_stage_block(spec, length(search_keys), has_tr)
    x0 = _transition_x0(ss, J, has_tr ? tr : nothing, warm_start)
    t0 = time()
    result = NewtonRaphsonHANK(x0, J, exog_paths, model, ss_initial, ss_ending;
                               solver = _map_solver(spec.solver),
                               tr     = has_tr ? tr : nothing,
                               λ_tikhonov = λ_tikhonov,
                               null_dirs = null_dirs,
                               strict_rank = strict_rank,
                               max_iter = max_iter,
                               lb     = has_bounds ? lb_search : nothing,
                               ub     = has_bounds ? ub_search : nothing)
    elapsed = round(time() - t0, digits=1)

    _emit_transition_closers(result, elapsed, spec.compspec.ε)
    _stage_end(:transition_solve, t_stage)
    result.converged && _flow_println("Model solved.")

    x_sol_full = has_tr ?
        expand_x_full(result.x, exog_paths, model, tr, ss_initial, ss_ending) :
        result.x
    return _build_solved_model(merge(result, (x = x_sol_full,)),
                               exog_paths, model, ss_initial, ss_ending, J)

    finally
        _log_close!()   # run over (returned or threw): post-run is not the log's business
    end
end

function solve_transition(spec::ModelSpec, solved::SolvedModel; kwargs...) :: Union{SolvedModel, Nothing}
    ss = SteadyStateResult(solved.steady_states.initial.state,
                           solved.steady_states.ending.state,
                           solved.model, spec, solved.diagnostics)
    return solve_transition(ss, solved.jacobian; warm_start = solved, kwargs...)
end


"""
    solve_model(spec::ModelSpec) -> SolvedModel | SteadyStateResult

High-level entry point: runs the full solution pipeline and returns a `SolvedModel`.

## Steps

1. Compute initial and ending steady states via `get_SteadyStates`
   (returns a fully concrete `SequenceModel`).
2. Generate exogenous paths via `generate_exog_paths`.
3. Compute the steady-state Jacobian via `getSteadyStateJacobian` (ending SS).
4. Run the perturbation solve; for `method: perturbation` that is the answer,
   otherwise its path is the starting path of step 5 (`_transition_x0`).
5. Solve the model via `NewtonRaphsonHANK` (dispatches on `spec.solver`).
6. Assemble and return a `SolvedModel`.

## Arguments

- `spec::ModelSpec`: compiled model spec from `build_model`.
- `prefetch`, `use`: as in `get_steady_state`.
- `λ_tikhonov = :auto`, `null_dirs = :auto`, `strict_rank = false`: pass to
  `NewtonRaphsonHANK` (perfect foresight only).

## Returns

A `SolvedModel` containing the solved transition path, policy sequences, steady
states, Jacobian, and convergence metadata.

If a steady state does not converge, the pipeline STOPS after the steady-state
stage (HX-SS-SOLVE-STOPPED) and returns the [`SteadyStateResult`](@ref) instead
— the same diagnostic object `get_steady_state` produces (best point reached +
diagnostics), so the failure can be inspected directly (`ss_svd(result)`,
`result.diagnostics`) without re-running the search. Transition paths and IRFs
around a non-steady point would be meaningless, so no Jacobian is computed.

Ctrl+C stops the solve: one line is printed and `solve_model` returns `nothing`.
The same holds for `build_model`, `get_steady_state`, `get_jacobian` and
`solve_transition`.
"""
function solve_model(@nospecialize(spec::ModelSpec);
                     λ_tikhonov::Union{Float64,Symbol} = :auto,
                     null_dirs::Union{Symbol,Nothing,AbstractMatrix} = :auto,
                     strict_rank::Bool = false,
                     prefetch::Bool = true,
                     use::Union{Nothing, SteadyStateResult, SolvedModel} = nothing
                     ) :: Union{SolvedModel, SteadyStateResult, Nothing}
    # Thin non-specializing shell (2026-08-17). Until 2026-11-02 ModelSpec was
    # a NEW concrete type for every model (its type parameters carried the
    # model's names), so the first solve of each model paid inference +
    # codegen of the whole solve chain BEFORE any body statement ran — no
    # print can cover that from inside the specialized code. ModelSpec now has
    # no type parameters: the impl compiles once
    # per process (never, with the package image), and what a new model still
    # compiles happens inside it. The shell stays: @nospecialize keeps it
    # generic (compiled once, milliseconds); the pre-line prints; the impl's
    # first act closes it with the real elapsed time (≈0 s once compiled).
    _entry_preline!()
    return _stop_on_interrupt(() -> _solve_model_impl(spec, λ_tikhonov, null_dirs, strict_rank, prefetch, use))
end

function _solve_model_impl(spec::ModelSpec, λ_tikhonov, null_dirs, strict_rank,
                           prefetch, use)
    _entry_preline_done!()
    # One stage-event log per top-level entry. The SS stages print inside get_SteadyStates.
    # `use`: an earlier run's steady states, verified-and-accepted instead of
    # searched (see get_steady_state).
    _stage_reset!()
    _log_continue_or_start!(spec, spec.name)
    try

    ss_initial, ss_ending, mod, ss_diag = get_SteadyStates(spec; prefetch=prefetch,
                                                           use=_use_payloads(use))

    ss_result = SteadyStateResult(ss_initial, ss_ending, mod, spec, ss_diag)
    if !(ss_diag.initial.converged && ss_diag.ending.converged)
        # The stop is enacted by control flow, delivered as a warning
        # (severity stops_solve; severity and mechanism are independent
        # axes — settled 2026-08-13): the caller keeps the floored point
        # + diagnostics in hand instead of an exception or a meaningless
        # linearization.
        helix_warn(:HX_SS_SOLVE_STOPPED)
        return ss_result
    end

    # The end of every exogenous path against the ending steady state, under
    # both methods and before the Jacobian (Vasudeva, 2026-12-02). A model read
    # from a file was checked at the parse (`_check_exog_paths`); this is the
    # check for a steady state provided with `use:` and for a model built by
    # hand. Before, the perturbation branch returned without it.
    exog_paths = generate_exog_paths(mod, mod.compspec.T - 1)
    check_exog_terminal_consistency(exog_paths, ss_ending)

    # ── Stage: Jacobian ───────────────────────────────────────────────────────
    t0 = _stage_begin(:jacobian)
    _flow_quiet() || (_JAC_COMPILE_SECONDS[] = 0.0)
    # Join-don't-race. A model without a household
    # block does not wait (see get_jacobian).
    joins = !is_rank(spec)
    joins && _prewarm_inflight() && _join_prewarm!()
    tr     = build_transition_reduction(spec)
    tr     = _tr_pivot_guard_at_ss!(spec, tr, ss_ending, mod)
    has_tr = !isempty(tr.sequential_steps)
    _print_jacobian_stage_block(tr, spec)
    _restore_ss_warmstart!(mod)   # canonical cache state for J̄: the find_ss state
    J = has_tr ? getSteadyStateJacobianReduced(ss_ending, mod, tr) :
                 getSteadyStateJacobian(ss_ending, mod)
    dt = _stage_end(:jacobian, t0)
    _print_jacobian_closer(dt)

    # ── Stage: Transition solve ───────────────────────────────────────────────
    # Perturbation dispatch: no Newton-Raphson, single-LU back-solves.
    if spec.method === :perturbation
        t0 = _stage_begin(:transition_solve)
        _print_transition_stage_block(spec,
            has_tr ? length(tr.genuine_var_keys) : spec.compspec.n_endog, has_tr)
        solved = solve_perturbation(ss_result, J)
        _stage_end(:transition_solve, t0)
        _flow_println("Model solved.")
        _print_solve_summary()
        return solved
    end

    t_stage = _stage_begin(:transition_solve)

    search_keys = has_tr ? tr.genuine_var_keys : vars_of_type(mod, :endogenous)

    # Extract per-variable bounds from the SS guesses block. Variables in
    # fixed: that also appear in guesses: (with bounds) are included here;
    # their bounds are ignored for the SS LM search but used for Newton.
    # Variables absent from guesses: default to (-Inf, +Inf).
    lb_search  = Float64[get(spec.ss_initial.lower_bounds, k, -Inf) for k in search_keys]
    ub_search  = Float64[get(spec.ss_initial.upper_bounds, k, +Inf) for k in search_keys]
    has_bounds = any(isfinite, lb_search) || any(isfinite, ub_search)

    _print_transition_stage_block(spec, length(search_keys), has_tr)
    flush(stdout)
    x0 = _transition_x0(ss_result, J, has_tr ? tr : nothing, nothing)
    t0 = time()
    result = NewtonRaphsonHANK(x0, J, exog_paths, mod, ss_initial, ss_ending;
                               solver = _map_solver(spec.solver),
                               tr     = has_tr ? tr : nothing,
                               λ_tikhonov = λ_tikhonov,
                               null_dirs = null_dirs,
                               strict_rank = strict_rank,
                               lb     = has_bounds ? lb_search : nothing,
                               ub     = has_bounds ? ub_search : nothing)
    elapsed = round(time() - t0, digits=1)

    _emit_transition_closers(result, elapsed, spec.compspec.ε)
    _stage_end(:transition_solve, t_stage)
    result.converged && _flow_println("Model solved.")
    _print_solve_summary()
    flush(stdout)

    x_sol_full = has_tr ?
        expand_x_full(result.x, exog_paths, mod, tr, ss_initial, ss_ending) :
        result.x
    return _build_solved_model(merge(result, (x = x_sol_full,)),
                               exog_paths, mod, ss_initial, ss_ending, J)

    finally
        _log_close!()   # one-shot entry point: every exit ends the run
    end
end


"""
    _build_solved_model(result, exog_paths, mod, ss_initial, ss_ending, J) -> SolvedModel

Internal: assembles a `SolvedModel` from raw Newton-Raphson output.

Runs `BackwardIteration` and `ForwardIteration` once on the converged solution to
recover policy sequences and heterogeneous aggregates. Packages everything into
`SolvedModel`.
"""
function _build_solved_model(result,
                              exog_paths :: NamedTuple,
                              mod        :: SequenceModel,
                              ss_initial,
                              ss_ending,
                              J          :: SparseMatrixCSC)
    @unpack T, n_endog = mod.compspec

    x_sol = result.x

    # ── Backward + Forward pass on converged solution ─────────────────────────
    # Skipped entirely for representative-agent models (no household block).
    if is_rank(mod)
        policy_seqs = NamedTuple()
        agg_seqs    = NamedTuple()
        D_seqs      = Vector{Vector{Float64}}()
    else
        endog_keys_v  = collect(vars_of_type(mod, :endogenous))
        exog_keys_v   = collect(vars_of_type(mod, :exogenous))
        all_vars_tup  = Tuple(Symbol[endog_keys_v; exog_keys_v])
        n_endog_local = length(endog_keys_v)
        n_exog_local  = length(exog_keys_v)
        Λ_exog_seqs   = [
            begin
                endog_vals = ntuple(j -> x_sol[(t - 1) * n_endog_local + j], n_endog_local)
                exog_vals  = ntuple(j -> exog_paths[exog_keys_v[j]][t], n_exog_local)
                vars_nt    = NamedTuple{all_vars_tup}((endog_vals..., exog_vals...))
                mod.compiled_functions.exog_Λ_fn(mod.params, vars_nt)
            end
            for t in 1:T - 1
        ]
        policy_seqs       = BackwardIteration(x_sol, exog_paths, mod, ss_ending)
        agg_seqs, D_seqs  = ForwardIteration(policy_seqs, mod, ss_initial, Λ_exog_seqs)
    end

    # ── Sequences: endogenous, exogenous ───────────────────────────────────────
    # Het-block variables (`c`, `b`, … and the synthesized `_hh_agg_*`) are NOT
    # stored (user ruling 2026-08-18): their aggregated content lives in the
    # Σ-defined aggregate variables (`C = Σ(c)`, …) already present among the
    # endogenous rows — one name per series, no `c`-vs-`C` ambiguity.
    endog_keys = vars_of_type(mod, :endogenous)

    xMat_endog = reshape(x_sol, n_endog, T - 1)
    endog_seqs = NamedTuple{endog_keys}(
        Tuple(xMat_endog[j, :] for j in 1:n_endog)
    )

    # merge: endogenous → exogenous
    sequences = merge(endog_seqs, exog_paths)

    # ── Steady-state NamedTuples ───────────────────────────────────────────────
    # `state` carries the full SteadyState (policies, Λ, D) so the SS explorers
    # can run off a SolvedModel directly. Persistence (Results.jl) extracts
    # `vars` explicitly, so the extra key never reaches disk.
    steady_states = (
        initial = (vars = ss_initial.vars, state = ss_initial),
        ending  = (vars = ss_ending.vars,  state = ss_ending),
    )

    diagnostics = (
        converged      = result.converged,
        n_iterations   = result.n_iterations,
        final_residual = result.final_residual,
    )

    # IRFs: deviations from the initial SS (the baseline the economy starts at).
    # For transitory shocks ss_initial == ss_ending, so this matches the standard
    # impulse-response convention. For permanent shocks the IRF asymptotes to
    # ss_ending - ss_initial, which represents the long-run change.
    ss_full_initial = NamedTuple(ss_initial.vars)
    irf_pairs = Pair{Symbol, Vector{Float64}}[]
    for k in keys(sequences)
        haskey(ss_full_initial, k) || continue
        push!(irf_pairs, k => sequences[k] .- Float64(ss_full_initial[k]))
    end
    irfs = (; irf_pairs...)

    return SolvedModel(
        sequences,
        irfs,
        policy_seqs,
        D_seqs,
        steady_states,
        J,
        mod,
        diagnostics,
        :perfect_foresight,
    )
end
