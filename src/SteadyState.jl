# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# Description: This file contains the functions to obtain the steady state of the model.
# Uses a modified Newton-Raphson method with the Moore-Penrose pseudoinverse.



"""
    SteadyState

Stores the steady-state solution of the model. Contains the steady-state
values of all aggregate variables, the household policy functions, the
transition matrix, and the stationary distribution over household states.

Fields:
- `vars`: NamedTuple of steady-state variable values, keyed by `var_names(model)`
   (e.g., `(Y=1.0, KS=3.5, r=0.02, w=0.9, Z=1.0)`)
- `policies`: NamedTuple of policy matrices, one per `:heterogeneous` or
   `:heterogeneous_policy` variable (e.g., `(KD = Matrix{Float64},)`)
- `Λ`: column-stochastic joint transition matrix (endogenous × exogenous Kronecker)
- `D`: stationary distribution vector (length `n_endog_states * n_exog_states`)
- `marg_value`: the converged marginal values, one matrix per envelope variable
   (`nothing` for a representative-agent model)

For a representative-agent model `policies` is empty, `Λ` is the 1×1 identity
and `D` is empty.
"""
struct SteadyState{VT}
    vars::NamedTuple
    policies::NamedTuple
    Λ::SparseMatrixCSC{Float64,Int64}
    D::Vector{Float64}
    marg_value::VT  # NamedTuple keyed by env_var name(s), one
                 # `(n_a × n_e)` matrix per envelope. Singular for N=1
                 # (e.g. `(Va = mat,)`), length-N for N≥2. `nothing` for RA.
end


"""
    SSAssembler

Encapsulates variable-role logic and padded-matrix assembly for the steady-state
Newton solve. Carries an `SSStructure` (the compile-time structural decomposition)
so that `find_ss` can pass only the irreducible unknowns to the LM solver.

## Variable roles
- **Pinned** (`ss_structure.pinned_vals`): held at known values; never in the LM vector.
- **Sequential** (`ss_structure.sequential_steps`): computed analytically in topological
  order at each LM iteration; never in the LM vector.
- **LM endogenous** (`lm_endog_keys`): free endogenous vars that cannot be resolved
  analytically; these are the first `n_lm_endog` entries of the LM search vector.
- **Heterogeneous**: computed by inner VFI inside `get_xVals`; never in the LM vector.
- **Unknown params** (`unknown_param_keys`): `STEADY()` params appended after the LM
  endogenous vars in the search vector.

## Calling convention

    asm(lm_endog_p, current_unknown_vals) -> Matrix

Returns an `n_v × T_pad` matrix (all columns identical at SS) ready for the
compiled residuals function.
"""
struct SSAssembler
    spec               :: ModelSpec
    ss_spec            :: SteadyStateSpec   # for this solve
    ss_structure       :: SSStructure
    all_keys           :: Tuple{Vararg{Symbol}}
    lm_endog_keys      :: Tuple{Vararg{Symbol}}   # free endog vars in the LM search
    n_lm_endog         :: Int
    unknown_param_keys :: Tuple{Vararg{Symbol}}   # STEADY() params
    endog_dim_keys     :: Tuple{Vararg{Symbol}}                  # endogenous heterogeneity dim names, canonical order (dim 1 fastest)
    endog_dims         :: Tuple{Vararg{HeterogeneityDimension}}
    n_endog            :: Int                                    # ∏ d.n over endogenous dims (flattened cell count per exog state)
    n_exog             :: Int
    env_var_keys       :: Tuple{Vararg{Symbol}}   # envelope-variable names
    value_cache        :: Ref{Any}
    ordered_state      :: Ref{Any}   # once-per-solve announcement memo for the
                                     # ordered backward pass (OrderedBackward.jl):
                                     # nothing → not yet announced
end


"""
    SSAssembler(spec::ModelSpec, ss_spec::SteadyStateSpec; ss_structure=nothing) -> SSAssembler

Builds the assembler. The structural decomposition (sequential variables,
irreducible LM core, LM residual equations) is `ss_structure` when given, else
the structure stored on `spec` for this steady state; when neither exists,
`analyze_ss_structure` computes it.
"""
function SSAssembler(spec::ModelSpec, ss_spec; ss_structure=nothing)
    # Use the pre-computed structure stored on ModelSpec (built at parse time).
    # Fall back to on-demand analysis only if the field is somehow Nothing.
    # An explicit `ss_structure` override (e.g. the unreduced structure from
    # `find_ss(...; ss_reduction=false)`) takes precedence over the stored one.
    ss_structure = if ss_structure !== nothing
        ss_structure
    elseif ss_spec === spec.ss_initial
        spec.ss_structure_initial !== nothing ?
            spec.ss_structure_initial : analyze_ss_structure(spec, ss_spec)
    else
        spec.ss_structure_ending !== nothing ?
            spec.ss_structure_ending : analyze_ss_structure(spec, ss_spec)
    end

    all_keys           = var_names(spec)
    lm_endog_keys      = Tuple(ss_structure.lm_endog_vars)
    # Only the *free* STEADY() params are LM unknowns — ones pinned in this SS spec's
    # `fixed:` block were dropped by `analyze_ss_structure` (they're concrete knowns,
    # carried via `ss_spec.fixed_params`). `ss_structure.steady_param_keys` is that set.
    unknown_param_keys = Tuple(ss_structure.steady_param_keys)

    endog_pairs = [(n, d) for (n, d) in pairs(spec.heterogeneity) if d.dim_type == :endogenous]
    exog_dims   = [(n, d) for (n, d) in pairs(spec.heterogeneity) if d.dim_type == :exogenous]
    isempty(endog_pairs) &&
        error("SSAssembler: model has no endogenous heterogeneity dimension " *
              "(representative-agent models use RankSSAssembler)")
    # Canonical order = NamedTuple order in spec.heterogeneity; dim 1 varies fastest
    # in the flattened endogenous-state index (matches the EGM block's cell layout).
    endog_dim_keys = Tuple(first.(endog_pairs))
    endog_dim_objs = Tuple(last.(endog_pairs))
    n_endog        = prod(d.n for d in endog_dim_objs)
    n_exog         = isempty(exog_dims) ? 1 : prod(d.n for (_, d) in exog_dims)

    env_var_keys = spec.compiled_functions.env_var_keys

    return SSAssembler(spec, ss_spec, ss_structure, all_keys,
                       lm_endog_keys, length(lm_endog_keys),
                       unknown_param_keys, endog_dim_keys, endog_dim_objs, n_endog, n_exog,
                       env_var_keys,
                       Ref{Any}(nothing), Ref{Any}(nothing))
end


# ── The ulp floor on the policy convergence gate ─────────────────────────────
# ε_vfi is an ABSOLUTE tolerance on max |Δpolicy|, but policies are floats: at
# the top of a wide grid one ulp can exceed the gate (two-asset: eps(4000) =
# 4.55e-13, so ε_vfi = 1e-12 is 2.2 ulps there). Terminal Picard dynamics
# generically end in a limit cycle QUANTIZED IN ULPS of the policy magnitude —
# measured 2-ulp AND 3-ulp cycles at the identical parameter point, selected
# only by warm-start micro-state (2026-07-13 cap-hit forensics) — so a gate
# below ~3 ulps of the grid max makes convergence a coin flip. Floor the gate
# at _VFI_ULP_FLOOR_K ulps of the largest endogenous grid extent: an exact
# no-op wherever the YAML tolerance is honestly representable, the
# representability limit where it is not. (The gate's UPPER bound — outer
# residual honesty, noise floor ≈ C·ε_vfi/(1−λ) with C ≈ 13 — is the other
# side of the tolerance sandwich.)
const _VFI_ULP_FLOOR_K = 4

function _effective_ε_vfi(asm::SSAssembler)
    gmax = 0.0
    for d in asm.endog_dims
        isempty(d.grid) && continue
        gmax = max(gmax, maximum(abs, d.grid))
    end
    return max(asm.spec.compspec.ε_vfi, _VFI_ULP_FLOOR_K * eps(gmax))
end

"""
    _cold_value(model, xVals, env_keys, n_endog, n_exog, TF) -> NamedTuple

The household block's marginal values for a COLD start of the steady-state
VFI — one `(∏ endog dim sizes) × n_exog` matrix per envelope variable. Blocks
on the branching path supply a guess from their own equations
(`compiled_functions.initial_value_fn`: "keep holdings, consume income",
concave in wealth); every other block starts from ones. See
`initial_value` in HeterogeneousBlockCompiler.jl for why V ≡ 1 is not safe
where KKT branches are selected.
"""
function _cold_value(model, xVals, env_keys, n_endog, n_exog, ::Type{TF}) where TF
    f = get(model.compiled_functions, :initial_value_fn, nothing)
    if f !== nothing
        v = f(xVals, model)
        return NamedTuple{env_keys}(Tuple(TF.(v[k]) for k in env_keys))
    end
    return NamedTuple{env_keys}(Tuple(ones(TF, n_endog, n_exog) for _ in env_keys))
end

"""
    _ss_household_solve!(asm, tmp_model, xVals, xVals_nt, Λ_exog, value, ε_vfi;
                         stall_window = 0)
        -> (result_nt, converged_value, D, stalled::Bool)

One steady-state household solve from marginal values `value` and the block's
current stage caches: the VFI (ordered backward pass, safeguarded Anderson, or
the historical Picard loop), the warm-start cache write, the Young's-lottery
transition and the stationary distribution. Part of `get_xVals`, which may call
it twice (the cold retry).

`stall_window > 0` (a warm start that the cold retry can replace) lets the
accelerated VFI stop early once it has stopped converging, far from its gate
(see `_vfi_accelerated!`); `stalled` reports that it did.
"""
function _ss_household_solve!(asm::SSAssembler, tmp_model, xVals, xVals_nt, Λ_exog,
                              value, ε_vfi; stall_window::Int = 0)
    @unpack spec, endog_dim_keys, endog_dims, n_exog = asm
    env_keys    = asm.env_var_keys
    full_params = tmp_model.params
    _t_vfi  = _sweep_now()
    vfi_cap = 10_000
    local result_nt, n_iters, tol_vfi
    stall   = Ref((false, NaN))     # (stopped converging?, best ‖G(V)−V‖∞)
    # Ordered backward pass (OrderedBackward.jl): exact one-pass backward
    # induction over a nilpotent (strict-lifecycle) exogenous dim, replacing
    # the Picard/Anderson fixed point when the model is structurally eligible.
    # On verification failure the pass's assembly still warm-starts the
    # production path below.
    _ordered_done = false
    _ordered = _try_ordered_vfi(spec.compspec, spec.heterogeneity, tmp_model,
                                full_params, xVals_nt, xVals,
                                env_keys, asm.endog_dim_keys, ε_vfi;
                                announce = asm.ordered_state,
                                block = spec.block_name)
    if _ordered !== nothing
        if _ordered[4]
            result_nt, n_iters, tol_vfi = _ordered[1], _ordered[2], _ordered[3]
            _ordered_done = true
        else
            value = NamedTuple{env_keys}(
                Tuple(Float64.(_ordered[1][k]) for k in env_keys))
        end
    end
    if _ordered_done
        # nothing further — verified ordered result in hand
    elseif _vfi_accel_enabled(asm)
        # Safeguarded Anderson (VFIAcceleration.jl). Same call budget, same
        # policy criterion, dual exit gate; returns a genuine value_fn output.
        # The snapshot/restore closures make candidate rejection a TRUE
        # rollback: value_fn's per-branch EGM stage caches are hidden mutable
        # state, and a rejected candidate must leave no trace in them.
        _gcall = v -> (r = tmp_model.compiled_functions.value_fn(v, xVals, tmp_model);
                       _ss_hb_poke!();   # heartbeat fallback: one sweep
                       r)
        result_nt, n_iters, tol_vfi =
            _vfi_accelerated!(_gcall, value, env_keys, endog_dim_keys, ε_vfi, vfi_cap;
                              snapshot_state  = spec.compiled_functions.snapshot_egm_warmstart,
                              restore_state!  = spec.compiled_functions.restore_egm_warmstart!,
                              stall_window, stall_out = stall)
    else
        # ── The historical Picard loop, VERBATIM — the off path must stay
        #    bit-identical to pre-accelerator Helix (structural guarantee). ──
        result_nt   = tmp_model.compiled_functions.value_fn(value, xVals, tmp_model)
        # Converge on all endogenous-state policies (one per ESV; one for N=1).
        policy_prev = map(k -> result_nt[k], endog_dim_keys)
        tol_vfi     = Inf
        n_iters     = 0
        for _ in 1:vfi_cap
            n_iters    += 1
            value       = NamedTuple{env_keys}(Tuple(result_nt[k] for k in env_keys))
            result_nt   = tmp_model.compiled_functions.value_fn(value, xVals, tmp_model)
            _ss_hb_poke!()   # heartbeat fallback: one sweep
            policy_new  = map(k -> result_nt[k], endog_dim_keys)
            tol_vfi     = maximum(maximum(abs.(pn .- pp)) for (pn, pp) in zip(policy_new, policy_prev))
            policy_prev = policy_new
            tol_vfi < ε_vfi && break
        end
    end
    # In ordered mode `tol_vfi` is the verification-sweep residual ‖G(V)−V‖∞ —
    # already gated inside _vfi_ordered! (max(ε_vfi, 1e-11): the floor sits
    # above EGM inner noise, which ε_vfi need not). A verified ordered result
    # is converged by construction: no budget warning, cache write allowed.
    _vfi_ok = _ordered_done || (tol_vfi < ε_vfi)
    _rec_vfi!(n_iters, tol_vfi, !_vfi_ok)
    stalled = stall[][1]
    if stalled
        # Not a budget hit: the solve stopped early because the cold retry in
        # `get_xVals` will replace it (HX-SS-HH-STALL-RETRY says so there).
        _log_line("INFO  household VFI stopped converging after $n_iters sweeps " *
                  "(best ‖G(V)−V‖∞ = $(stall[][2]), ε_vfi = $ε_vfi)")
    elseif !_vfi_ok
        # Never silent again: one of these burned 10,000 sweeps (175 s, 37% of a
        # two-asset SS solve) invisibly before the 2026-07-13 attribution run.
        # The eval's result is still used, but the warm-start cache will NOT be
        # updated, so the NEXT eval re-solves from a stale state too.
        # Displayed at most three times in one solve (terminal and Monitor);
        # the log records every occurrence with the diagnostic values.
        _log_line("INFO  HX-SS-VFI-BUDGET detail: n_iters = $n_iters, tol_vfi = $tol_vfi, ε_vfi = $ε_vfi")
        helix_warn(:HX_SS_VFI_BUDGET; maxlog = 3, cap = vfi_cap)
    end
    converged_value = NamedTuple{env_keys}(Tuple(result_nt[k] for k in env_keys))
    if _vfi_ok && all(all(isfinite, m) for m in values(converged_value))
        asm.value_cache[] = converged_value
    end
    _rec_sweep!(:res_vfi_backward, _t_vfi)

    _t_young = _sweep_now()
    Λ_endog = make_endogenous_transition([result_nt[k] for k in endog_dim_keys],
                                         collect(endog_dims), n_exog)
    _rec_sweep!(:res_young_lottery, _t_young)

    # Dispatch the SS distribution on dimension structure (see `stationary_distribution`
    # in ForwardIteration.jl): all-derived markov → classic invariant_dist
    # (bit-identical to before); any specified ν_d → marginal-forcing fixed-point;
    # any :olg dim → rebalance fixed-point. Non-derivable cases need a fixed point
    # because no eigenvector solve recovers the joint SS distribution directly.
    _t_dist = _sweep_now()
    D = stationary_distribution(Λ_exog, Λ_endog, spec.space, full_params, xVals_nt)
    _rec_sweep!(:res_forward_dist, _t_dist)
    return result_nt, converged_value, D, stalled
end

"""
    get_xVals(asm::SSAssembler, lm_endog_p, current_unknown_vals::NamedTuple)
        -> (xVals::Vector{Float64}, ss_value)

Returns the full length-`n_v` aggregate variable vector for the current LM iterate,
plus the converged steady-state marginal values (a NamedTuple with one matrix per
envelope variable).

### Evaluation order

1. **Pinned values** — written as constants from `ss_structure.pinned_vals`.
2. **LM endogenous vars** — written from `lm_endog_p` (current LM iterate).
3. **Sequential steps** — evaluated analytically in topological order via
   `eval_sequential!`. Steps may depend on pinned values, LM endog values, or
   earlier sequential values. All arithmetic is Float64 (SS Jacobian uses finite
   differences, not ForwardDiff).
4. **HH block (VFI)** — EGM inner loop with the now-complete `xVals`. Converges to
   policy functions; distribution computed from the converged policy.
5. **Σ-aggregated vars** — filled from HH block output moments.
"""
function get_xVals(asm::SSAssembler, lm_endog_p::AbstractVector,
                   current_unknown_vals::NamedTuple)
    @unpack spec, ss_structure, all_keys, lm_endog_keys,
            endog_dim_keys, endog_dims, n_endog, n_exog = asm
    n_v   = spec.compspec.n_v
    xVals = zeros(Float64, n_v)

    # Section probes (`res_*`): attribute one residual eval across its five
    # phases — scalar prelude, VFI backward pass, Young's-lottery transition,
    # invariant distribution, Σ-aggregation. Same zero-cost-when-off contract
    # as the sweep probes (`_sweep_now()` skips the syscall when disarmed).
    _t_pre = _sweep_now()

    # ── 1. Pinned values ──────────────────────────────────────────────────────
    for (sym, val) in ss_structure.pinned_vals
        idx = findfirst(==(sym), all_keys)
        idx !== nothing && (xVals[idx] = val)
    end

    # ── 2. LM endogenous vars ─────────────────────────────────────────────────
    for (i, k) in enumerate(lm_endog_keys)
        xVals[findfirst(==(k), all_keys)] = Float64(lm_endog_p[i])
    end

    # ── 3. Sequential steps ───────────────────────────────────────────────────
    # Build a Float64 value dict: pinned + LM endog + exog (SS values) + params.
    # `full_params` = known_params ⊕ STEADY()-params pinned in this SS spec's `fixed:`
    # block (concrete knowns) ⊕ the current LM iterate for the *free* STEADY() params.
    full_params = merge(spec.known_params, asm.ss_spec.fixed_params, current_unknown_vals)
    vals = Dict{Symbol, Float64}(ss_structure.pinned_vals)
    for (i, k) in enumerate(lm_endog_keys)
        vals[k] = Float64(lm_endog_p[i])
    end
    # Exog variables at SS — at long-run mean (= 0 by convention; xVals is
    # zeros-initialized and no step writes exog rows). A user-pinned exog
    # (e.g. `ε_i: 0.0` in `fixed:`) is already in `vals` via pinned_vals; skip it.
    for k in vars_of_type(spec, :exogenous)
        haskey(vals, k) && continue
        idx = findfirst(==(k), all_keys)
        idx === nothing || (vals[k] = xVals[idx])
    end
    eval_sequential!(vals, ss_structure.sequential_steps, full_params;
                     deferred_params = spec.deferred_params,
                     heterogeneity   = spec.heterogeneity,
                     user_fns        = _model_user_fns(spec))

    # Write sequential results into xVals
    for step in ss_structure.sequential_steps
        idx = findfirst(==(step.var), all_keys)
        idx !== nothing && (xVals[idx] = vals[step.var])
    end

    # Bind STEADY(var) deferred params (now resolvable from `vals`) into `full_params`
    # so the per-iteration Λ_exog and the HH block see them. (They are normally only
    # used by aggregate equations the LM checks — but a Taylor-rule reference param
    # could in principle appear in a dynamic exog trans_fn.)
    if !isempty(spec.deferred_params)
        for (p, v) in spec.deferred_params
            haskey(vals, p) || helix_error(:HX_SS_STEADY_UNRESOLVED; v = v)
        end
        full_params = merge(full_params,
            NamedTuple{Tuple(keys(spec.deferred_params))}(
                Tuple(vals[p] for p in keys(spec.deferred_params))))
    end

    # ── Compute per-iteration Λ_exog from current aggregate variable values ──
    # After steps 1-3, xVals contains the best current estimate for all
    # non-HH aggregate variables (pinned, LM endog, sequential).  For static
    # models exog_Λ_fn is a constant closure and this is effectively free.
    xVals_nt = NamedTuple{all_keys}(Tuple(xVals))
    Λ_exog   = spec.compiled_functions.exog_Λ_fn(full_params, xVals_nt)
    _rec_sweep!(:res_scalar_prelude, _t_pre)

    # ── 4 & 5. HH block (VFI) + Σ-aggregation ────────────────────────────────
    het_keys = vars_of_type(spec, :heterogeneous)

    TF       = Float64
    env_keys = asm.env_var_keys
    tmp_model = SequenceModel(spec.variables, spec.equations, spec.compspec,
                              full_params, spec.compiled_functions,
                              spec.heterogeneity, spec.space, spec.Λ_exog,
                              spec.Π_exog_joint, spec.exog_grids, spec.record)

    # Per-env-var marginal value as a NamedTuple. Cache also
    # stores a NamedTuple. Cold start: `_cold_value` (the household block's
    # "keep holdings" guess on the branching path, else ones per env_var).
    value = if asm.value_cache[] !== nothing
        cached = asm.value_cache[]
        NamedTuple{env_keys}(Tuple(TF.(cached[k]) for k in env_keys))
    else
        _cold_value(tmp_model, xVals, env_keys, n_endog, n_exog, TF)
    end

    ε_vfi = _effective_ε_vfi(asm)     # YAML ε_vfi (ε/10⁴ cascade) with the ulp floor
    # Ladder: the SS solver may request a looser tolerance for derivative- or
    # linesearch-grade evals (see SearchState). Requests only ever loosen.
    _eps_req = _vfi_eps_request()
    _eps_req > ε_vfi && (ε_vfi = _eps_req)
    # Diagnostic-only override (Profiling.jl's ε_vfi sweep). `nothing` in
    # production. Applied LAST: the sweep measures exactly the ε it sets.
    _eps_ovr = _VFI_EPS_OVERRIDE[]
    _eps_ovr === nothing || (ε_vfi = _eps_ovr)

    # The household solve, from the warm start the previous evaluation left.
    # Branching blocks only: if it ends with a real share of households given no
    # KKT-feasible choice, the warm start was the problem or the point is bad.
    # Retry once from a fully cold start (the block's "keep holdings" V, empty
    # stage caches, so each mixed branch's Stage 1 walks its pinned axes out from
    # the bound); if that fails too, the point is bad — its residual stands, but
    # the next evaluation starts from where this one did, not from the wreckage.
    # Before this, one degenerate trial point seeded every later evaluation: the
    # two-asset calibration's line search, backtracking toward a point whose
    # residual had been 1.02, got 15.44 there (2026-09-27).
    # A warm solve that simply stops converging is retried the same way. The
    # warm start is more than V: every branch's Stage 1 starts from its own
    # cached solution, and where a Stage-1 system has more than one root, the
    # root found depends on that cache. Both two-asset calibration searches hit
    # such a point next to their solution (2026-09-28): from the previous
    # evaluation's caches the iteration locked into an exact period-3 cycle and
    # ran all 10,000 sweeps; cold, the point converged in ~340.
    snap_in = get(spec.compiled_functions, :initial_value_fn, nothing) === nothing ?
              nothing : _warmstart_snapshot(spec, asm)
    # A warm start the cold retry can replace may also stop early once it has
    # stopped converging (see `_ss_solve_with_cold_retry!`); every other solve
    # keeps the full budget.
    stall_window = (snap_in !== nothing && !_warmstart_is_cold(snap_in)) ?
                   _VFI_STALL_WINDOW : 0
    result_nt, converged_value, D, _ = _ss_solve_with_cold_retry!(
        () -> _ss_household_solve!(asm, tmp_model, xVals, xVals_nt, Λ_exog, value, ε_vfi;
                                   stall_window),
        () -> _ss_household_solve!(asm, tmp_model, xVals, xVals_nt, Λ_exog,
                  _cold_value(tmp_model, xVals, env_keys, n_endog, n_exog, TF), ε_vfi),
        D -> _kkt_fallback_share(_kkt_fallbacks_now(), D, n_exog),
        snap -> _warmstart_restore!(spec, asm, snap),
        snap_in; stalled = out -> out[4])

    _t_agg = _sweep_now()
    for varname in het_keys
        xVals[findfirst(==(varname), all_keys)] = dot(vec(result_nt[varname]), D)
    end
    _rec_sweep!(:res_aggregation, _t_agg)

    return xVals, converged_value
end


"""
    (asm::SSAssembler)(lm_endog_p, current_unknown_vals::NamedTuple) -> Matrix

Assembles the padded `n_v × T_pad` matrix. All columns identical (SS convention).
"""
function (asm::SSAssembler)(lm_endog_p::AbstractVector, current_unknown_vals::NamedTuple)
    @unpack spec = asm
    @unpack n_v, max_lag, max_lead = spec.compspec
    T_pad = 1 + max_lag + max_lead
    xVals, _ = get_xVals(asm, lm_endog_p, current_unknown_vals)
    return reshape(repeat(xVals, T_pad), n_v, T_pad)
end


# ── An exception at a trial point of the search ──────────────────────────────
# The search evaluates the residual at points that may lie outside the model's
# domain (a negative consumption, a singular inner system), and counts such a
# point as a bad one: the residual becomes a 1e6 penalty and the search moves
# away. That is right for a bad point and wrong for a programming or scope
# error, which throws at every point: until 2026-11-29 a `MethodError` or a
# missing field came out as ‖F‖ = √n·1e6, "singular Jacobian at the initial
# guess" and HX-SS-NOCONV, and nothing named the exception. Every catch around
# a residual evaluation calls `_ss_bad_point!` first: it lets a stop through,
# turns an error that no trial point can cause into HX-SS-RESIDUAL-THREW, and
# returns for everything else (the penalty applies).

"The residual threw an error that is not a property of the trial point (HX-SS-RESIDUAL-THREW)."
struct SSResidualError <: Exception
    text::String
end
Base.showerror(io::IO, e::SSResidualError) = print(io, e.text)

# The exception a task or composite wrapper carries (a throw inside a threaded
# region arrives wrapped).
_root_exception(e) =
    e isa TaskFailedException ? _root_exception(e.task.result) :
    e isa CompositeException && !isempty(e.exceptions) ? _root_exception(first(e.exceptions)) :
    e isa LoadError ? _root_exception(e.error) : e

# Errors that no value of the unknowns can cause: a name that does not exist, a
# function called with arguments it has no method for, a field that is not there,
# arrays whose sizes do not agree. (`DimensionMismatch` was missing until
# 2026-12-12: a function called on a whole grid matrix threw it at every point,
# each throw became the penalty, and HX-SS-NOCONV sent the user to the guesses.)
_is_programming_error(e) =
    e isa Union{UndefVarError, MethodError, FieldError, UndefKeywordError, TypeError,
                KeyError, StackOverflowError, OutOfMemoryError, DimensionMismatch}

function _ss_bad_point!(e)
    _is_cancelled(e) && rethrow()
    root = _root_exception(e)
    root isa SSResidualError && throw(root)
    if _is_programming_error(root)
        err = first(sprint(showerror, root), 600)
        id  = :HX_SS_RESIDUAL_THREW
        _log_line("ERROR " * helix_msg(id; err))
        _feed_registry!(:error, id; err)
        throw(SSResidualError(_display_text(id, "error"; wrap = false, err)))
    end
    _ss_debug_bad_point(root)
    return nothing
end

# HELIX_DEBUG_BAD_POINT=1 prints what made a trial point a bad one: the
# exception with its backtrace, or the non-finite residual. Without it the
# penalty says nothing about its cause (2026-12-05: a search that
# took the penalty on Linux and not on the Mac).
_ss_debug_on() = get(ENV, "HELIX_DEBUG_BAD_POINT", "") == "1"
function _ss_debug_bad_point(root)
    _ss_debug_on() || return nothing
    println(stderr, "BADPOINT exception: ", first(sprint(showerror, root, catch_backtrace()), 6000))
    return nothing
end
function _ss_debug_nonfinite(r, where::String)
    _ss_debug_on() || return nothing
    println(stderr, "BADPOINT non-finite residual (", where, "): ", r)
    return nothing
end

"""
    _report_search_unknowns(asm, spec, ss_spec, label, p_end, lb, ub)

After a search that did not converge (HX-SS-NOCONV): name the unknowns the search
was solving for, which of them had no guess (such a variable starts at 1) or no
bounds, and which ended on a bound (HX-SS-NOCONV-UNKNOWNS; Vasudeva, 2026-11-29).
The unknowns are those the steady-state reduction left to the search, then the
`STEADY()` parameters it solves for; `p_end`, `lb` and `ub` are in the search's
own (scaled) coordinates, in that order.
"""
function _report_search_unknowns(asm, spec, ss_spec, label, p_end, lb, ub)
    keys_e = collect(Symbol, asm.lm_endog_keys)
    names  = vcat(keys_e, collect(Symbol, asm.unknown_param_keys))
    (isempty(names) || length(p_end) != length(names)) && return nothing
    tick(v)  = join(("`$k`" for k in v), ", ")
    noguess  = Symbol[k for k in keys_e if !haskey(ss_spec.guesses, k)]
    nobounds = Symbol[names[i] for i in eachindex(names) if !isfinite(lb[i]) && !isfinite(ub[i])]
    near(x, b) = isfinite(b) && abs(x - b) <= 1e-8 * max(1.0, abs(b))
    atbound  = Symbol[names[i] for i in eachindex(names) if near(p_end[i], lb[i]) || near(p_end[i], ub[i])]
    helix_warn(:HX_SS_NOCONV_UNKNOWNS; label, n = length(names), pl = _pl(length(names)),
               names = tick(names),
               noguess  = isempty(noguess)  ? :none : :some, noguess_names  = tick(noguess),
               nobounds = isempty(nobounds) ? :none : :some, nobounds_names = tick(nobounds),
               atbound  = isempty(atbound)  ? :none : :some, atbound_names  = tick(atbound))
    return nothing
end

# ── The search monitor: one flow for every method (Vasudeva, 2026-11-30) ─────
# Every evaluation of F in a search, by any method, is reported to one monitor,
# and the monitor alone decides four things:
#   1. convergence: the search ends at the first point with ‖F‖ < ε, measured
#      at the full policy tolerance. A method's own stopping rule can end its
#      stage; it never declares convergence;
#   2. the best iterate: the point inside the bounds with the smallest ‖F‖. A
#      hand-over starts from it;
#   3. stop requests: the stop flag is read at every evaluation;
#   4. grinding: a stage whose best ‖F‖ has fallen by less than `factor` over
#      its last `window` evaluations ends.
# The chain of a steady-state search is: the chosen method, then
# Levenberg–Marquardt from the best iterate, then Levenberg–Marquardt from the
# guesses, then stop. The third stage exists because the best iterate of a
# method that failed is not always a good place to start: on the NK2
# calibration Newton leaves the guesses (‖F‖ = 1.1) for a region where ‖F‖ = 1.0,
# LM crawls from there (‖F‖ = 0.5 after 149 iterations), and LM from the
# guesses converges in 7. It is skipped when the best iterate is the guesses.
# A stage that has a successor is held to `_GRIND_FACTOR`; the last stage to
# the lenient `_GRIND_FACTOR_LAST`, because ending it ends the search
# (Krusell–Smith: LM crawled from 5.8e-3 to 3.2e-3 in 20 iterations and then
# converged). Progress is measured within a stage. Perfect foresight uses the same test on
# its own iterations (`_TR_GRIND_WINDOW`).
const _GRIND_WINDOW      = 50
const _GRIND_FACTOR      = 0.5
const _GRIND_FACTOR_LAST = 0.99
const _TR_GRIND_WINDOW   = 20

# The trust radius Levenberg–Marquardt starts with. LeastSquaresOptim's own
# default is 10, which damps the first step heavily: on the two-asset tutorial
# Newton goes from ‖F‖ = 12 to 8.7e-6 in one step, and LM with radius 10 went
# 12 → 2.7 → 0.4, drifted for 20 iterations along a weakly identified direction,
# and stopped unconverged. With 1e8 the first step is the Newton step, and the
# radius shrinks (by 2, 4, 8, … per rejected step) only when a step is rejected.
# 1e4 was tested and is not enough (Vasudeva, 2026-12-01).
const _LM_TRUST_RADIUS_0 = 1e8

mutable struct SearchMonitor
    best_norm :: Float64
    best_x    :: Vector{Float64}
    trail     :: Vector{Float64}   # the stage's own best ‖F‖ after each of its evaluations
    window    :: Int
    factor    :: Float64
end
SearchMonitor(; window = _GRIND_WINDOW, factor = _GRIND_FACTOR) =
    SearchMonitor(Inf, Float64[], Float64[], window, factor)

"A new stage: the best iterate is kept, the record of progress starts again."
function _search_stage!(m::SearchMonitor; window = _GRIND_WINDOW, factor = _GRIND_FACTOR)
    empty!(m.trail); m.window = window; m.factor = factor
    return m
end

"One evaluation. `x === nothing` for a trial point outside the bounds: it counts as an evaluation without progress."
function _search_note!(m::SearchMonitor, x, nF::Real)
    ok = x !== nothing && isfinite(nF)
    if ok && nF < m.best_norm
        m.best_norm = nF
        m.best_x    = copy(x)
    end
    # Progress is the stage's own: a stage that starts again from the guesses
    # is not held to the best ‖F‖ of the stage before it.
    prev = isempty(m.trail) ? Inf : m.trail[end]
    push!(m.trail, ok ? min(prev, nF) : prev)
    return nothing
end

_search_grinding(m::SearchMonitor) =
    length(m.trail) > m.window && !(m.trail[end] < m.factor * m.trail[end - m.window])

"Thrown by the monitor at the first point with ‖F‖ < ε at the full policy tolerance."
struct SSConverged <: Exception
    p::Vector{Float64}
end
"Thrown by the monitor when a stage grinds."
struct SSGrind <: Exception end


# ─────────────────────────────────────────────────────────────────────────────
# RankSSAssembler — representative-agent (no household block) variant of
# SSAssembler. Drops the endogenous heterogeneity dimension, exogenous size,
# and VFI value cache; `get_xVals` skips sections 4–5 (VFI + Σ-aggregation).
# ─────────────────────────────────────────────────────────────────────────────

struct RankSSAssembler
    spec               :: ModelSpec
    ss_spec            :: SteadyStateSpec
    ss_structure       :: SSStructure
    all_keys           :: Tuple{Vararg{Symbol}}
    lm_endog_keys      :: Tuple{Vararg{Symbol}}
    n_lm_endog         :: Int
    unknown_param_keys :: Tuple{Vararg{Symbol}}
end


function RankSSAssembler(spec::ModelSpec, ss_spec; ss_structure=nothing)
    ss_structure = if ss_structure !== nothing
        ss_structure
    elseif ss_spec === spec.ss_initial
        spec.ss_structure_initial !== nothing ?
            spec.ss_structure_initial : analyze_ss_structure(spec, ss_spec)
    else
        spec.ss_structure_ending !== nothing ?
            spec.ss_structure_ending : analyze_ss_structure(spec, ss_spec)
    end

    all_keys           = var_names(spec)
    lm_endog_keys      = Tuple(ss_structure.lm_endog_vars)
    unknown_param_keys = Tuple(ss_structure.steady_param_keys)   # free STEADY() params only

    return RankSSAssembler(spec, ss_spec, ss_structure, all_keys,
                           lm_endog_keys, length(lm_endog_keys),
                           unknown_param_keys)
end


function get_xVals(asm::RankSSAssembler, lm_endog_p::AbstractVector,
                   current_unknown_vals::NamedTuple)
    @unpack spec, ss_structure, all_keys, lm_endog_keys = asm
    n_v   = spec.compspec.n_v
    xVals = zeros(Float64, n_v)

    # 1. Pinned values
    for (sym, val) in ss_structure.pinned_vals
        idx = findfirst(==(sym), all_keys)
        idx !== nothing && (xVals[idx] = val)
    end

    # 2. LM endogenous vars
    for (i, k) in enumerate(lm_endog_keys)
        xVals[findfirst(==(k), all_keys)] = Float64(lm_endog_p[i])
    end

    # 3. Sequential steps
    full_params = merge(spec.known_params, asm.ss_spec.fixed_params, current_unknown_vals)
    vals = Dict{Symbol, Float64}(ss_structure.pinned_vals)
    for (i, k) in enumerate(lm_endog_keys)
        vals[k] = Float64(lm_endog_p[i])
    end
    # Exog variables at SS — at long-run mean (= 0 by convention; xVals is
    # zeros-initialized and no step writes exog rows). A user-pinned exog
    # (e.g. `ε_i: 0.0` in `fixed:`) is already in `vals` via pinned_vals; skip it.
    for k in vars_of_type(spec, :exogenous)
        haskey(vals, k) && continue
        idx = findfirst(==(k), all_keys)
        idx === nothing || (vals[k] = xVals[idx])
    end
    eval_sequential!(vals, ss_structure.sequential_steps, full_params;
                     deferred_params = spec.deferred_params,
                     heterogeneity   = spec.heterogeneity,
                     user_fns        = _model_user_fns(spec))

    for step in ss_structure.sequential_steps
        idx = findfirst(==(step.var), all_keys)
        idx !== nothing && (xVals[idx] = vals[step.var])
    end

    # No VFI, no Σ-aggregation in RA.
    return xVals, nothing
end


function (asm::RankSSAssembler)(lm_endog_p::AbstractVector, current_unknown_vals::NamedTuple)
    @unpack spec = asm
    @unpack n_v, max_lag, max_lead = spec.compspec
    T_pad = 1 + max_lag + max_lead
    xVals, _ = get_xVals(asm, lm_endog_p, current_unknown_vals)
    return reshape(repeat(xVals, T_pad), n_v, T_pad)
end


"""
    _resolve_deferred_params(deferred, vars_nt::NamedTuple) -> NamedTuple

Resolve `STEADY(var)` parameters: for each `param ⇒ var` in `deferred`, look up
`var`'s value in `vars_nt` (the SS variable values, as a NamedTuple) and return a
NamedTuple `(param = vars_nt[var], …)`. Empty NamedTuple if `deferred` is empty.
Used to fold deferred params into `full_params` for the aggregate-residual call
(and into the finalized params after the solve).
"""
function _resolve_deferred_params(deferred::AbstractDict{Symbol,Symbol}, vars_nt::NamedTuple)
    isempty(deferred) && return NamedTuple()
    for v in values(deferred)
        haskey(vars_nt, v) ||
            helix_error(:HX_SS_STEADY_UNKNOWN; v = v, list = join(keys(vars_nt), ", "))
    end
    pkeys = Tuple(keys(deferred))
    return NamedTuple{pkeys}(Tuple(Float64(vars_nt[deferred[p]]) for p in pkeys))
end


"""
    _warmstart_snapshot(spec, asm) -> snap
    _warmstart_restore!(spec, asm, snap) -> nothing

Capture / reinstate the *entire* household warm-start state — the VFI's
`value_cache` and the per-branch EGM Stage-1/Stage-3 caches — so that a residual
evaluation starts from a *known* point rather than from wherever the previous
evaluation happened to leave things.

`RankSSAssembler` has no VFI, hence no `value_cache`; RANK and hand-written-EGM
models supply no-op snapshot/restore closures.

**Why this exists.** `find_ss` calls `reset_egm_warmstart!` once, at the top of
each search, and `asm.value_cache[]` then persists across every residual evaluation. The
`n` columns of the finite-difference Jacobian are therefore assembled across
*drifting* warm starts: column `j` begins from whatever state column `j−1` left.

The symptom is not run-to-run noise — replaying the same cold start replays the
same sequence and yields a bit-identical `J`. The symptom is that **`J` depends on
the order its columns are computed in.** Measured before this fix:

    one-asset   ‖J_forward − J_reverse‖∞ = 7.56e-3   (rel 1.68e-06)
    two-asset   ‖J_forward − J_reverse‖∞ = 9.41e-5   (rel 1.62e-07)

Newton tolerates that, because it rebuilds `J` every step and the magnitude sits
at the FD truncation error. **Broyden does not**: it takes one seed Jacobian and
rides rank-1 secant updates on it forever.

Determinism does **not** require probing *cold*, only probing from the *same*
state. Clearing the EGM caches with `reset_egm_warmstart!` would also be
deterministic, but it makes every probe column re-solve its inner EGM Newton from
scratch — measured at ~4x the cost on one-asset. So we snapshot and reinstate them
instead, via the `snapshot_egm_warmstart` / `restore_egm_warmstart!` closures the
het-block compiler now exposes.
"""
_warmstart_snapshot(spec, asm) =
    (asm isa SSAssembler ? asm.value_cache[] : nothing,
     spec.compiled_functions.snapshot_egm_warmstart())

function _warmstart_restore!(spec, asm, snap)
    if snap === nothing                       # "go fully cold"
        spec.compiled_functions.reset_egm_warmstart!()
        asm isa SSAssembler && (asm.value_cache[] = nothing)
        return nothing
    end
    value_snap, egm_snap = snap
    spec.compiled_functions.restore_egm_warmstart!(egm_snap)
    asm isa SSAssembler && (asm.value_cache[] = value_snap)
    return nothing
end


# Share of the stationary distribution the accepted point hands to the KKT
# fallback, above which the steady state is refused (HX-SS-KKT-FALLBACK-MASS).
const _KKT_FALLBACK_MASS_LIMIT = 0.01

"""
    _kkt_fallback_mass_guard(fallbacks, D, n_exog, label)

Refuse a converged steady state whose household solve gives a real share of
households no KKT-feasible choice. `fallbacks` are the accepted point's cells
`(i_endog, j_exog, violation)`; boundary ties (violation ≤ 1e-8, the
selector's `x_tol`) are benign and not counted. `D` is the stationary
distribution over cells, endogenous index fastest. A degenerate household fixed
point (the two-asset model from a V ≡ 1 start: every cell a fallback, nobody
holding the illiquid asset) was accepted with only a notice before this.
"""
function _kkt_fallback_mass_guard(fallbacks, D::AbstractVector, n_exog::Int, label)
    share = _kkt_fallback_share(fallbacks, D, n_exog)
    share > _KKT_FALLBACK_MASS_LIMIT && helix_error(:HX_SS_KKT_FALLBACK_MASS;
        share = round(100 * share, sigdigits = 3),
        n     = count(c -> c[3] > 1e-8, fallbacks),
        limit = round(100 * _KKT_FALLBACK_MASS_LIMIT, sigdigits = 3),
        label = isempty(string(label)) ? "" : " ($label)")
    return nothing
end

# Share of households at the last point of a grid above which Helix says so.
const _TOP_OF_GRID_SHARE = 1e-3

"""
    _ss_top_of_grid_notice(D, endog_dim_keys, endog_dims, n_exog, label) -> Nothing

At the accepted steady state: for each endogenous state with a grid, the share
of the distribution on the grid's last point. Above `_TOP_OF_GRID_SHARE` it is
reported (HX-SS-GRID-TOP): households held at the end of the grid make the
result depend on where the grid ends (students' final projects, 2026-12-09: 19%
of the mass on the last point, "Converged").
"""
function _ss_top_of_grid_notice(D, endog_dim_keys, endog_dims, n_exog, label)
    sizes = Int[length(d.grid) for d in endog_dims]
    (isempty(sizes) || prod(sizes) * n_exog != length(D)) && return nothing
    A   = reshape(D, sizes..., n_exog)
    tot = sum(D)
    for (i, k) in enumerate(endog_dim_keys)
        sizes[i] > 1 || continue
        share = sum(selectdim(A, i, sizes[i])) / tot
        share > _TOP_OF_GRID_SHARE &&
            helix_warn(:HX_SS_GRID_TOP; state = k, label,
                       share = round(100 * share, sigdigits = 3),
                       top   = round(Float64(endog_dims[i].grid[end]), sigdigits = 6))
    end
    return nothing
end

"""
    _ss_even_power_notice(spec, result, vars, params, D, asm, label) -> Nothing

At the accepted steady state: for each term that sits under an even power in an
equation the agent's block solves by Newton (`even_power_terms`, noted by the
compile), the share of households at grid points where the term is negative.
Such an equation has a root on each side of the term's zero, both valid, and
Newton takes the nearer one; when households are on the negative side Helix
says so (HX-SS-AGENT-ROOTS) and leaves the judgement to the user. A term that
cannot be evaluated from the policies, the states, the aggregates and the
parameters (it holds a multiplier, a user function) is not looked at.
"""
function _ss_even_power_notice(spec, result, vars, params, D, asm, label)
    cf = spec.compiled_functions
    (hasproperty(cf, :even_power_terms) && !isempty(cf.even_power_terms)) || return nothing
    sizes = Int[length(d.grid) for d in asm.endog_dims]
    n_a   = prod(sizes); n_e = asm.n_exog
    n_a * n_e == length(D) || return nothing
    cart  = CartesianIndices(Tuple(sizes))
    dimof = Dict{Symbol,Int}(k => i for (i, k) in enumerate(asm.endog_dim_keys))
    tot   = sum(D)
    for (term, eq) in cf.even_power_terms
        ast = try Meta.parse(term) catch; continue end
        mass = 0.0; n = 0; evaluable = true
        for j in 1:n_e, i in 1:n_a
            c = i + (j - 1) * n_a
            function lookup(sym::Symbol)
                str = String(sym)
                m = match(r"^_egm_(.+)_(next|prev)$", str)
                if m !== nothing
                    k = Symbol(m.captures[1])
                    m.captures[2] == "next" && return haskey(result, k) ? Float64(result[k][c]) : nothing
                    return haskey(dimof, k) ? Float64(asm.endog_dims[dimof[k]].grid[cart[i][dimof[k]]]) : nothing
                end
                haskey(result, sym) && length(result[sym]) == length(D) && return Float64(result[sym][c])
                haskey(spec.exog_grids, sym) && length(spec.exog_grids[sym]) == n_e &&
                    return Float64(spec.exog_grids[sym][j])
                haskey(vars, sym)   && return Float64(vars[sym])
                haskey(params, sym) && params[sym] isa Real && return Float64(params[sym])
                return nothing
            end
            v = _ref_eval(ast, lookup)
            v === nothing && (evaluable = false; break)
            if v < 0
                n += 1; mass += D[c]
            end
        end
        evaluable || continue
        share = mass / tot
        share > _STRICT_INVERSE_MASS_FLOOR &&
            helix_warn(:HX_SS_AGENT_ROOTS; label, eq, n, term = _pretty_egm_names(term),
                       share = round(100 * share, sigdigits = 3))
    end
    return nothing
end

# Share of households above which a failed one-sided inverse stops the solve.
# The test on each cell is the sign of a number, so there is no tolerance to
# allow for; the floor only keeps cells that hold no households out of it.
const _STRICT_INVERSE_MASS_FLOOR = 1e-8

"""
    _ss_strict_inverse_check(spec, model, ss_value, xVals, result, D, label) -> Nothing

The check, at the accepted steady state, of the inverses that hold on one side
only (`_pow_checked`, EquationAnalysis.jl): `sqrt(x) = y` solved as `x = y^2`
satisfies the equation the user wrote only where `y ≥ 0`. During the search
these formulas are the plain powers. Here the agent's block is solved once more
at the accepted point with the condition enforced: a cell where it fails comes
back non-finite, or on another branch. If such cells hold households, the
accepted point is not a steady state of the model as written, and the solve
stops (HX-SS-INVERSE-INVALID) with the equation and the share of households.

The pass changes nothing that a later stage reads: the agent's warm-start state
and the search's record of fallback cells are put back as they were. A model
whose agent has no such formula pays one evaluation of the agent's block.
"""
function _ss_strict_inverse_check(spec, model, ss_value, xVals, result, D, label)
    cf   = spec.compiled_functions
    snap = hasproperty(cf, :snapshot_egm_warmstart) ? cf.snapshot_egm_warmstart() : nothing
    st   = _SEARCH_STATE[]
    kept = st === nothing ? nothing :
           (st.kkt_fallbacks, st.kkt_genuine, copy(st.branch_nocol))
    log  = StrictInverseLog()
    strict = try
        with(_HET_STRICT => log) do
            model.compiled_functions.value_fn(ss_value, xVals, model)
        end
    catch err
        _is_cancelled(err) && rethrow()
        nothing             # the block has no solution at all with the condition enforced
    finally
        snap === nothing || cf.restore_egm_warmstart!(snap)
        if kept !== nothing
            st.kkt_fallbacks, st.kkt_genuine = kept[1], kept[2]
            empty!(st.branch_nocol); append!(st.branch_nocol, kept[3])
        end
    end
    isempty(log.eqs) && return nothing

    bad = strict === nothing ? trues(length(D)) : falses(length(D))
    if strict !== nothing
        for k in keys(result)
            haskey(strict, k) || continue
            a, b = result[k], strict[k]
            size(a) == size(b) && length(a) == length(D) || continue
            @inbounds for c in eachindex(a)
                (isfinite(b[c]) && abs(b[c] - a[c]) <= 1e-6 * (1 + abs(a[c]))) || (bad[c] = true)
            end
        end
    end
    share = sum(@view D[bad]) / sum(D)
    eqs   = join(sort!(collect(log.eqs)), "; ")
    _log_line("INFO  one-sided inverse at the accepted steady state$(isempty(string(label)) ? "" : " ($label)"): " *
              "$(count(bad)) cell(s), share of households $(share); $eqs")
    share > _STRICT_INVERSE_MASS_FLOOR || return nothing
    helix_error(:HX_SS_INVERSE_INVALID;
                share = round(100 * share, sigdigits = 3), n = count(bad), eqs,
                where = strict === nothing ? :everywhere : :cells,
                label = isempty(string(label)) ? "" : " ($label)")
end

"""
    _kkt_fallback_share(fallbacks, D, n_exog) -> Float64

Share of the distribution `D` (endogenous index fastest) on genuine KKT-fallback
cells — violation above the selector's `x_tol` (1e-8); boundary ties don't count.
"""
function _kkt_fallback_share(fallbacks, D::AbstractVector, n_exog::Int)
    isempty(fallbacks) && return 0.0
    n_a  = length(D) ÷ n_exog
    mass = 0.0
    for (i, j, viol) in fallbacks
        viol > 1e-8 && (mass += D[i + (j - 1) * n_a])
    end
    return mass / sum(D)
end

"""Is this `_warmstart_snapshot` fully cold — no marginal values, every stage cache empty?"""
_warmstart_is_cold(snap) = snap[1] === nothing && _all_nothing(snap[2])
_all_nothing(x) = x === nothing ||
                  ((x isa Tuple || x isa AbstractVector) && all(_all_nothing, x))

# Accepted sweeps without a 10% gain in the best residual, far from the gate,
# after which a warm-started steady-state household solve stops and the cold
# retry takes over (see `_vfi_accelerated!`'s `stall_window`).
const _VFI_STALL_WINDOW = 200

"""
    _ss_solve_with_cold_retry!(solve_warm, solve_cold, share_of, restore!, snap_in;
                               stalled = out -> false)
        -> (result_nt, converged_value, D, …)

The steady-state household solve with its cold retry (see `get_xVals`).
`solve_warm()` solves from the current warm start; if `snap_in` (the warm start
this evaluation began from; `nothing` = not a branching block) is set, the point
is re-solved by `solve_cold()` after `restore!(nothing)` (go cold) when either
- `share_of(D)` — the distribution's share on genuine KKT-fallback cells —
  exceeds `_KKT_FALLBACK_MASS_LIMIT` (HX-SS-HH-COLD-RETRY), or
- `stalled(out)`: the warm solve stopped converging (HX-SS-HH-STALL-RETRY),
unless `snap_in` was cold already. If the share is still over the limit,
`restore!(snap_in)` puts the entry warm start back. Returns the last solve's
output either way.
"""
function _ss_solve_with_cold_retry!(solve_warm, solve_cold, share_of, restore!, snap_in;
                                    stalled = out -> false)
    out = solve_warm()
    snap_in === nothing && return out
    share = share_of(out[3])
    stall = stalled(out)
    (share > _KKT_FALLBACK_MASS_LIMIT || stall) || return out
    if !_warmstart_is_cold(snap_in)
        if share > _KKT_FALLBACK_MASS_LIMIT
            helix_warn(:HX_SS_HH_COLD_RETRY; share = round(100 * share, sigdigits = 3))
        else
            helix_warn(:HX_SS_HH_STALL_RETRY; window = _VFI_STALL_WINDOW)
        end
        restore!(nothing)
        out   = solve_cold()
        share = share_of(out[3])
    end
    if share > _KKT_FALLBACK_MASS_LIMIT
        helix_warn(:HX_SS_HH_ROLLBACK; share = round(100 * share, sigdigits = 3))
        restore!(snap_in)
    end
    return out
end

"""
The one KKT-fallback notice the screen gets (HX-SS-KKT-AT-SS): the per-eval
HX-SS-KKT-FALLBACK trace is log-surfaced (it fires on every household solve of
a search and drowned the set-up phase — Vasudeva, 2026-08-18). Called right
after the ✓ closer: the final full-tolerance residual eval ran at the accepted
point, so the stash reflects the accepted policies. It also reports the binding
patterns the household solve discarded at that point (HX-SS-NOCOL-AT-SS).
"""
function _kkt_at_ss_notice!()
    st = _SEARCH_STATE[]
    st === nothing && return nothing        # only a search has an accepted point
    n = st.kkt_genuine
    n > 0 && helix_warn(:HX_SS_KKT_AT_SS; n, n_benign = length(st.kkt_fallbacks) - n)
    pats = st.branch_nocol
    isempty(pats) || helix_warn(:HX_SS_NOCOL_AT_SS; n = length(pats),
                                patterns = join(pats, ", "))
    return nothing
end

"""
    _fd_jacobian_columns!(J, F, f0, p, δ, spec, asm; guard_norm=nothing,
                          order=eachindex(p)) -> J

Forward-difference Jacobian columns of `F` at `p`, each column evaluated from the
*same* warm-start state — the one captured immediately after `f0 = F(p)`.

This makes `J` invariant to the order the columns are computed in, which the
previous inline loops were not (see [`_warmstart_snapshot`](@ref)).

`guard_norm` (when given, the norm of `f0`) rejects a probe whose residual is
non-finite or has blown up past `100·(‖f0‖+1)`, substituting `f0` so the column
goes to zero rather than to garbage — preserving the existing behaviour of `g!`.

`order` permutes which column is computed when. Production never sets it; it
exists so tests can assert the property this function is here to provide —
`J(order=1:n) == J(order=n:-1:1)`, exactly.
"""
function _fd_jacobian_columns!(J, F, f0, p, δ, spec, asm;
                               guard_norm = nothing, order = eachindex(p))
    snap = _warmstart_snapshot(spec, asm)
    for i in order
        _warmstart_restore!(spec, asm, snap)
        p_hi  = copy(p); p_hi[i] += δ
        f_hi  = try F(p_hi) catch e; _ss_bad_point!(e); f0 end
        if guard_norm !== nothing
            nh = norm(f_hi)
            (!isfinite(nh) || nh > 100.0 * (guard_norm + 1.0)) && (f_hi = f0)
        else
            all(isfinite, f_hi) || (f_hi = f0)
        end
        J[:, i] .= (f_hi .- f0) ./ δ
        _ss_hb_poke!()   # heartbeat fallback: one column = one household solve
    end
    # Leave the warm start where the base evaluation put it, not where the last
    # probe column did, so the NEXT residual eval is also order-independent.
    _warmstart_restore!(spec, asm, snap)
    return J
end


"""
    _ss_probe_setup(spec, ss_spec, label; ss_reduction=true, ss_structure=nothing,
                    p_start=nothing) -> NamedTuple

Build everything `find_ss` needs *before* it picks a solver: the assembler, the
reduced structure, the initial guess `p0`, the bounds, the shared FD step `δ`, and
the residual closure `resid` in MODEL coordinates.

`ss_structure` is a structure the caller already derived, used in place of the
stored one (with `ss_reduction=false`, its unreduced form is used). `p_start`, in
the layout of `p0` and in model coordinates, replaces the guesses as the start
point (before clamping to the bounds).

Factored out of `find_ss` so that profiling/benchmark code can drive the *exact same*
residual — one FD Jacobian, one Newton step — without calling `find_ss` (whose
`iterations=300` has no knob) and without duplicating the closure, which would
silently drift from the real one. `find_ss` is the only production caller;
`Profiling.jl` is the other.

NOTE: this does **not** call `reset_egm_warmstart!` — the caller owns warm-start
lifecycle, because `find_ss` resets once per solve while the profiler needs to
control the warm-start state per residual eval.
"""
function _ss_probe_setup(spec::ModelSpec, ss_spec, label::String;
                         ss_reduction::Bool = true,
                         ss_structure::Union{SSStructure,Nothing} = nothing,
                         p_start::Union{Nothing,AbstractVector} = nothing)
    ss_struct_override = ss_structure   # the caller's structure (already derived)
    if !ss_reduction
        reduced = ss_structure !== nothing ? ss_structure :
                  (ss_spec === spec.ss_initial ? spec.ss_structure_initial :
                                                 spec.ss_structure_ending)
        reduced === nothing && (reduced = analyze_ss_structure(spec, ss_spec))
        ss_struct_override = unreduced_ss_structure(reduced, length(spec.equations))
        helix_info(:HX_SS_NOREDUCE; label,
            n = length(ss_struct_override.lm_endog_vars) +
                length(ss_struct_override.steady_param_keys),
            m = length(spec.equations))
    end

    asm              = is_rank(spec) ?
                         RankSSAssembler(spec, ss_spec; ss_structure=ss_struct_override) :
                         SSAssembler(spec, ss_spec; ss_structure=ss_struct_override)
    ss_structure     = asm.ss_structure
    n_lm_endog       = asm.n_lm_endog
    n_free_params    = length(asm.unknown_param_keys)
    ε_ss             = spec.compspec.ε   # single source of truth from YAML
    n_lm_resid       = length(ss_structure.lm_eq_indices)

    # ── Build initial guess vector: [lm_endog_guesses..., param_guesses...] ───
    p0_endog  = Float64[get(ss_spec.guesses, k, 1.0) for k in asm.lm_endog_keys]
    p0_params = Float64[spec.unknown_params[k].guess  for k in asm.unknown_param_keys]
    p0        = vcat(p0_endog, p0_params)
    # A start point in the same layout (search unknowns, then free STEADY()
    # parameters), in model coordinates: phase 2 of a tall search starts where
    # phase 1 ended (`_find_ss_phases`).
    if p_start !== nothing
        length(p_start) == length(p0) ||
            throw(ArgumentError("p_start has length $(length(p_start)), expected $(length(p0))"))
        p0 = Float64.(p_start)
    end

    # ── Bounds ────────────────────────────────────────────────────────────────
    lb_vec = vcat(
        Float64[get(ss_spec.lower_bounds, k, -Inf) for k in asm.lm_endog_keys],
        Float64[spec.unknown_params[k].lb           for k in asm.unknown_param_keys],
    )
    ub_vec = vcat(
        Float64[get(ss_spec.upper_bounds, k, +Inf) for k in asm.lm_endog_keys],
        Float64[spec.unknown_params[k].ub           for k in asm.unknown_param_keys],
    )
    p0 = clamp.(p0, lb_vec, ub_vec)

    # ── Residual function: evaluate only the LM residuals ────────────────────
    δ = cbrt(eps(Float64))   # shared FD step (column-scaling probe + Jacobian g!)
    has_deferred = !isempty(spec.deferred_params)
    # Residual in MODEL coordinates. The solver runs in *scaled* coordinates
    # `y = scale .* p` (see the column-scaling block in `find_ss`); `F_raw` there
    # wraps this to unscale on entry, so every downstream closure (FD Jacobian, both
    # stall detectors, bounds, warm-starts) operates in y-space transparently.
    function _resid_orig(p)
        lm_endog_p = @view p[1:n_lm_endog]
        upkeys     = asm.unknown_param_keys
        current_unknown_vals = NamedTuple{upkeys}(
            Tuple(p[n_lm_endog + j] for j in 1:n_free_params))
        xMat        = asm(lm_endog_p, current_unknown_vals)
        full_params = merge(spec.known_params, ss_spec.fixed_params, current_unknown_vals)
        if has_deferred
            # Bind STEADY(var) params to their target variables' SS values from xMat.
            xMat_nt     = NamedTuple{asm.all_keys}(Tuple(@view xMat[:, 1]))
            full_params = merge(full_params, _resolve_deferred_params(spec.deferred_params, xMat_nt))
        end
        all_resid   = spec.compiled_functions.main_residuals_fn(xMat, full_params)
        return all_resid[ss_structure.lm_eq_indices]
    end

    return (; asm, ss_structure, n_lm_endog, n_free_params, n_lm_resid,
              ε_ss, p0, lb_vec, ub_vec, δ, resid = _resid_orig)
end


# ── SS wall-clock attribution (HELIX_SS_TIMING=1) ────────────────────────────
# Every call to the residual closure is logged as (phase-tag, start, duration);
# find_ss prints one line per eval plus an aggregate table, so a full solve's
# wall time is attributable to counted solver evals vs uncounted work (column-
# scale probe, per-iteration FD Jacobians, final checks, post-solve extraction).
# Tags are set at call sites via `_SS_TIMING_TAG` (evals are strictly serial).
# Zero behaviour change; dormant unless the env var is set.
const _SS_TIMING_TAG = Ref{Symbol}(:untagged)
const _SS_TIMING_LOG = Vector{Tuple{Symbol, Float64, Float64}}()
_ss_timing_on() = get(ENV, "HELIX_SS_TIMING", "0") == "1"

function _ss_timing_summary(label::String, t_ss0::Float64)
    _ss_timing_on() || return
    println("  [ss-timing:$label] ── residual-eval attribution ──")
    total = 0.0
    for tag in unique(t[1] for t in _SS_TIMING_LOG)
        ds = [d for (tg, _, d) in _SS_TIMING_LOG if tg === tag]
        println("  [ss-timing:$label]   $(rpad(tag, 16)) n=$(lpad(length(ds), 3))  " *
                "total=$(lpad(round(sum(ds), digits=2), 8)) s  " *
                "max=$(round(maximum(ds), digits=2)) s")
        total += sum(ds)
    end
    println("  [ss-timing:$label]   ALL EVALS: n=$(length(_SS_TIMING_LOG))  " *
            "total=$(round(total, digits=2)) s;  find_ss elapsed " *
            "$(round(time() - t_ss0, digits=2)) s")
end

# ── Provided steady state (`use:` / the programmatic `use=` kwarg) ───────────
# A fully separate path from the search: the ENTIRE provided point is taken
# as-is — every variable (including exogenous levels) and the solved STEADY()
# params — the household block is re-solved once at those prices (verifying
# household consistency; the saved value function seeds it, so warm), and ALL
# equations are evaluated at the point. `‖F‖ < ε` accepts; failure STOPS the
# solve. No reduction, no pins, no sequential recomputation, no probe, no
# solver: a steady state is the full point x with F_ss(x) = 0, so that is
# what gets verified. Loading/saving live in Results.jl (`_load_use_ss`,
# `save_steady_state`); the YAML parser enforces that `use:` excludes
# `fixed:`/`guesses:` (the programmatic `use=` route simply ignores them).
# Parameters remain MODEL DEFINITION: known params come from the current
# YAML — a calibration change makes the point fail verification, and the
# disagreement is named (HX-SS-USE-MISMATCH) before the stop.

# Heterogeneity dimensions as the household solve needs them (mirrors the
# SSAssembler constructor's derivation, without the structural analysis).
function _het_dims(spec::ModelSpec)
    endog_pairs = [(n, d) for (n, d) in pairs(spec.heterogeneity) if d.dim_type == :endogenous]
    exog_dims   = [(n, d) for (n, d) in pairs(spec.heterogeneity) if d.dim_type == :exogenous]
    endog_dim_keys = Tuple(first.(endog_pairs))
    endog_dims     = Tuple(last.(endog_pairs))
    n_endog        = prod(d.n for d in endog_dims)
    n_exog         = isempty(exog_dims) ? 1 : prod(d.n for (_, d) in exog_dims)
    return endog_dim_keys, endog_dims, n_endog, n_exog, spec.compiled_functions.env_var_keys
end

# The provided converged envelope as a VFI starting value, or `nothing` when
# not applicable (no value block, shape mismatch against the current grids,
# or non-finite entries — the latter two report HX-SS-USE-GRID and the
# verification simply runs cold; the point decides acceptance either way).
function _use_ss_value_seed(pl, env_keys, n_endog, n_exog, label)
    pl.value === nothing && return nothing
    want = (n_endog, n_exog)
    ok = all(env_keys) do k
        haskey(pl.value, k) && size(pl.value[k]) == want && all(isfinite, pl.value[k])
    end
    if !ok
        got = join(("$k: " * (haskey(pl.value, k) ? string(size(pl.value[k])) : "missing")
                    for k in env_keys), ", ")
        helix_info(:HX_SS_USE_GRID; label, src = pl.origin, got, want = string(want))
        return nothing
    end
    return NamedTuple{env_keys}(Tuple(Matrix{Float64}(pl.value[k]) for k in env_keys))
end

# Evaluate ALL equations at a full point. Re-solves the household block at the
# point's prices (from `value0`; converges to ε_vfi with the production
# accel/Picard machinery and the budget warning) and overwrites the het rows
# with the recomputed Σ-aggregates, so household consistency is part of the
# verification. `het_ctx === nothing` for RANK. Returns the residual vector
# plus everything the accept path needs to assemble the SteadyState.
function _full_point_residuals(spec::ModelSpec, xVals_in::Vector{Float64},
                               full_params, het_ctx, value0)
    all_keys = var_names(spec)
    n_v      = spec.compspec.n_v
    T_pad    = 1 + spec.compspec.max_lag + spec.compspec.max_lead
    xVals    = copy(xVals_in)
    n_eq     = length(spec.equations)

    result_nt = nothing; Λ_exog = nothing; Λ_endog = nothing
    D = Float64[]; converged_value = nothing
    if het_ctx !== nothing
        endog_dim_keys, endog_dims, n_endog, n_exog, env_keys = het_ctx
        vars_nt = NamedTuple{all_keys}(Tuple(xVals))
        Λ_exog  = spec.compiled_functions.exog_Λ_fn(full_params, vars_nt)
        tmp_model = SequenceModel(spec.variables, spec.equations, spec.compspec,
                                  full_params, spec.compiled_functions,
                                  spec.heterogeneity, spec.space, spec.Λ_exog,
                                  spec.Π_exog_joint, spec.exog_grids, spec.record)
        gmax = 0.0
        for d in endog_dims
            isempty(d.grid) || (gmax = max(gmax, maximum(abs, d.grid)))
        end
        ε_vfi   = max(spec.compspec.ε_vfi, _VFI_ULP_FLOOR_K * eps(gmax))
        vfi_cap = 10_000
        value   = value0 === nothing ?
                  _cold_value(tmp_model, xVals, env_keys, n_endog, n_exog, Float64) :
                  value0
        accel = let o = _VFI_ACCEL_OVERRIDE[]
            o === nothing ? spec.compspec.vfi_accel : o
        end
        local n_iters, tol_vfi
        # Ordered backward pass — same dispatch as get_xVals (announcements
        # suppressed: these are verification-grade evals).
        _fp_ordered_done = false
        _fp_ordered = _try_ordered_vfi(spec.compspec, spec.heterogeneity,
                                       tmp_model, full_params, vars_nt, xVals,
                                       env_keys, endog_dim_keys, ε_vfi;
                                       announce = nothing)
        if _fp_ordered !== nothing
            if _fp_ordered[4]
                result_nt, n_iters, tol_vfi =
                    _fp_ordered[1], _fp_ordered[2], _fp_ordered[3]
                _fp_ordered_done = true
            else
                value = NamedTuple{env_keys}(
                    Tuple(Float64.(_fp_ordered[1][k]) for k in env_keys))
            end
        end
        if _fp_ordered_done
            # verified ordered result in hand
        elseif accel
            _gcall = v -> (r = tmp_model.compiled_functions.value_fn(v, xVals, tmp_model);
                       _ss_hb_poke!();   # heartbeat fallback: one sweep
                       r)
            result_nt, n_iters, tol_vfi =
                _vfi_accelerated!(_gcall, value, env_keys, endog_dim_keys, ε_vfi, vfi_cap;
                                  snapshot_state  = spec.compiled_functions.snapshot_egm_warmstart,
                                  restore_state!  = spec.compiled_functions.restore_egm_warmstart!)
        else
            result_nt   = tmp_model.compiled_functions.value_fn(value, xVals, tmp_model)
            policy_prev = map(k -> result_nt[k], endog_dim_keys)
            tol_vfi     = Inf
            n_iters     = 0
            for _ in 1:vfi_cap
                n_iters    += 1
                value       = NamedTuple{env_keys}(Tuple(result_nt[k] for k in env_keys))
                result_nt   = tmp_model.compiled_functions.value_fn(value, xVals, tmp_model)
                policy_new  = map(k -> result_nt[k], endog_dim_keys)
                tol_vfi     = maximum(maximum(abs.(pn .- pp)) for (pn, pp) in zip(policy_new, policy_prev))
                policy_prev = policy_new
                tol_vfi < ε_vfi && break
            end
        end
        _fp_vfi_ok = _fp_ordered_done || (tol_vfi < ε_vfi)
        _rec_vfi!(n_iters, tol_vfi, !_fp_vfi_ok)
        if !_fp_vfi_ok
            # Displayed at most three times in one solve (terminal and Monitor);
            # the log records every occurrence with the diagnostic values.
            _log_line("INFO  HX-SS-VFI-BUDGET detail: n_iters = $n_iters, tol_vfi = $tol_vfi, ε_vfi = $ε_vfi")
            helix_warn(:HX_SS_VFI_BUDGET; maxlog = 3, cap = vfi_cap)
        end
        converged_value = NamedTuple{env_keys}(Tuple(result_nt[k] for k in env_keys))
        Λ_endog = make_endogenous_transition([result_nt[k] for k in endog_dim_keys],
                                             collect(endog_dims), n_exog)
        D = stationary_distribution(Λ_exog, Λ_endog, spec.space, full_params, vars_nt)
        for varname in vars_of_type(spec, :heterogeneous)
            idx = findfirst(==(varname), all_keys)
            idx === nothing || (xVals[idx] = dot(vec(result_nt[varname]), D))
        end
    end

    xMat  = reshape(repeat(xVals, T_pad), n_v, T_pad)
    resid = try
        r = spec.compiled_functions.main_residuals_fn(xMat, full_params)
        all(isfinite, r) ? Vector{Float64}(r) : (_ss_debug_nonfinite(r, "full point"); fill(1e6, n_eq))
    catch e
        _ss_bad_point!(e)
        fill(1e6, n_eq)
    end
    return (; resid, xVals, result_nt, Λ_exog, Λ_endog, D, converged_value)
end

"""
    _find_ss_provided(spec, label, pl)
        -> (SteadyState, unknown_param_vals, SSDiagnostics)

`find_ss`'s early path for a provided steady state (`use:` / `use=`).
Verify-and-accept on the FULL point, stop-on-failure; see the section
comment above. `pl` is the `(; vars, params, value, origin, path, sel)` payload,
with `egm` (the stored household warm start) and `saved` when the store has them.
Deliberately takes NO `ss_spec`: `fixed:`/`guesses:` play no role here.
"""
function _find_ss_provided(spec::ModelSpec, label::String, pl)
    t0       = time()
    ε_ss     = spec.compspec.ε
    all_keys = var_names(spec)
    n_eq     = length(spec.equations)

    # The full point is required: every model variable, every free STEADY() param.
    missing_vars = [k for k in all_keys if !haskey(pl.vars, k)]
    up_keys      = Tuple(sort!(collect(keys(spec.unknown_params))))
    missing_ps   = [k for k in up_keys if !haskey(pl.params, k)]
    if !isempty(missing_vars) || !isempty(missing_ps)
        detail = String[]
        isempty(missing_vars) ||
            push!(detail, "Missing steady-state variables: " * join(missing_vars, ", "))
        isempty(missing_ps) ||
            push!(detail, "Missing parameters: " * join(missing_ps, ", "))
        helix_error(:HX_SS_USE_INCOMPLETE; label,
                    path = something(pl.path, pl.origin),
                    detail = join(detail, "\n"))
    end

    xVals   = Float64[pl.vars[k] for k in all_keys]
    vars_nt = NamedTuple{all_keys}(Tuple(xVals))
    unknown_param_vals = NamedTuple{up_keys}(Tuple(Float64(pl.params[k]) for k in up_keys))
    full_params = merge(spec.known_params, unknown_param_vals,
                        _resolve_deferred_params(spec.deferred_params, vars_nt))

    het_ctx = is_rank(spec) ? nothing : _het_dims(spec)
    seed    = het_ctx === nothing ? nothing :
              _use_ss_value_seed(pl, het_ctx[5], het_ctx[3], het_ctx[4], label)
    # Screen: short and plain — the store's basename, plus the
    # selected label only when a selector crossed labels. The log keeps the
    # full location and the seed status on a log-only detail line.
    if pl.path === nothing
        _flow_println("  Using steady state point provided in memory.")
    elseif hasproperty(pl, :saved)
        _flow_println("  Using saved steady state `$(pl.saved)`.")
    else
        cross = pl.sel !== nothing && pl.sel !== Symbol(label)
        _flow_println("  Using steady state point provided in `$(basename(pl.path))`" *
                      (cross ? " ($(pl.sel) steady state)." : "."))
    end
    _log_line("      store: $(pl.origin)" *
              (seed === nothing ? "" : "  [value function seeded]"))

    _ss_timing_on() && empty!(_SS_TIMING_LOG)
    _SS_TIMING_TAG[] = :use_check
    # A store written by save_steady_state carries the household warm start
    # find_ss recorded; reinstating it lets the verification (and everything
    # after it) start from the known-good state instead of a cold solve.
    egm_snap = hasproperty(pl, :egm) ? pl.egm : nothing
    egm_snap === nothing || spec.compiled_functions.restore_egm_warmstart!(egm_snap)
    t_ev = time()
    ev   = _full_point_residuals(spec, xVals, full_params, het_ctx, seed)
    fn   = norm(ev.resid)
    # Verified point: this is the steady state the run proceeds from, so its
    # household warm start is the one downstream consumers reinstate.
    fn < ε_ss && het_ctx !== nothing && hasproperty(spec.compiled_functions, :ss_warmstart) &&
        (spec.compiled_functions.ss_warmstart[] =
             spec.compiled_functions.snapshot_egm_warmstart())
    _ss_timing_on() && push!(_SS_TIMING_LOG, (:use_check, t_ev, time() - t_ev))

    if !(fn < ε_ss)
        # Name what `use:` does NOT import before stopping: known parameter
        # values come from the current YAML, so a calibration change is the
        # invisible-in-x way a provided point stops verifying.
        mism = String[]
        for (k, v) in pairs(spec.known_params)
            pv = get(pl.params, k, nothing)
            (pv === nothing || isapprox(pv, v; rtol = 1e-8, atol = 1e-12)) && continue
            push!(mism, "$k: provided $(pv), model has $(v)")
        end
        isempty(mism) ||
            helix_info(:HX_SS_USE_MISMATCH; label, src = pl.origin,
                       list = join(mism, ";  "))
        helix_error(:HX_SS_USE_REJECT; label, src = pl.origin,
                    norm = _fmt_norm(fn), tol = ε_ss)
    end
    helix_print(:HX_RUN_SS_USE_OK; norm = _fmt_norm(fn),
                t = round(time() - t0, digits = 1))
    _flow_quiet() || println()   # gap after the closer

    # ── Diagnostics: the full-system residual at the provided point ──────────
    # Same spirit as the unreduced search vector: the free coordinates are the
    # endogenous vars + free STEADY() params; exog rows stay at the provided
    # levels; het rows are recomputed (warm, from the converged envelope).
    endog_keys = vars_of_type(spec, :endogenous)
    endog_rows = Int[findfirst(==(k), all_keys) for k in endog_keys]
    n_pe       = length(endog_keys)
    xv_final   = ev.xVals                    # het rows = recomputed aggregates
    value_diag = ev.converged_value
    resid_diag = function (pp)
        try
            xv = copy(xVals)
            for (i, r) in enumerate(endog_rows)
                xv[r] = pp[i]
            end
            upv   = NamedTuple{up_keys}(Tuple(pp[n_pe + j] for j in 1:length(up_keys)))
            xv_nt = NamedTuple{all_keys}(Tuple(xv))
            fp    = merge(spec.known_params, upv,
                          _resolve_deferred_params(spec.deferred_params, xv_nt))
            return _full_point_residuals(spec, xv, fp, het_ctx, value_diag).resid
        catch e
            _ss_bad_point!(e)               # a stop or a programming error is not a bad point
            return fill(1e6, n_eq)
        end
    end
    point = vcat(Float64[xv_final[r] for r in endog_rows],
                 Float64[unknown_param_vals[k] for k in up_keys])
    diagnostics = SSDiagnostics(
        resid_diag, point, ev.resid, fn,
        Symbol[collect(endog_keys); collect(up_keys)],
        collect(1:n_eq),
        String[_equation_label(spec, i) for i in 1:n_eq],
        true, ones(length(point)), _kkt_fallbacks_now())
    _ss_timing_summary(label, t0)

    vars_final = NamedTuple{all_keys}(Tuple(xv_final))
    if het_ctx === nothing
        return SteadyState(vars_final, NamedTuple(),
                           sparse(1.0I, 1, 1), Float64[], nothing),
               unknown_param_vals, diagnostics
    end
    tmp_model = SequenceModel(spec.variables, spec.equations, spec.compspec,
                              full_params, spec.compiled_functions,
                              spec.heterogeneity, spec.space, spec.Λ_exog,
                              spec.Π_exog_joint, spec.exog_grids, spec.record)
    all_policy_keys = policy_var_names(tmp_model)
    policies = NamedTuple{all_policy_keys}(Tuple(ev.result_nt[k] for k in all_policy_keys))
    return SteadyState(vars_final, policies, ev.Λ_exog * ev.Λ_endog, ev.D,
                       ev.converged_value),
           unknown_param_vals, diagnostics
end


# `find_ss` gives each search its OWN `SearchState` (the ε_vfi ladder request
# and the accept-point KKT notices): another search running at the same time
# (the background prewarm, the prefetch worker) can no longer set this one's
# inner tolerance or its notices.
"""
    find_ss(spec, ss_spec, label; ss_reduction=nothing, strict=false,
            ss_structure=nothing, use_override=nothing)
        -> (SteadyState, NamedTuple, SSDiagnostics)

Finds a single steady state over the irreducible system identified by
`SSAnalyzer.analyze_ss_structure`. The search vector contains only the variables
that cannot be resolved analytically (LM endogenous vars + STEADY() params); all
other variables are computed sequentially at each iteration.

Returns `(SteadyState, unknown_param_vals, diagnostics)`:
- `unknown_param_vals` — NamedTuple of the solved STEADY() param values (empty if none).
- `diagnostics :: SSDiagnostics` — the residual closure, floored/converged point,
  labels, and `converged` flag captured at the point the solver reached (see
  [`SSDiagnostics`](@ref)). Populated whether or not the solve converged.

`strict` controls non-convergence handling: `strict=false` (default) **never
throws** — it warns and returns the floored least-squares point (NOT a valid
steady state; check `diagnostics.converged`). `strict=true` restores fail-fast:
it errors if `‖F‖ ≥ ε_ss`. (Extra return values are ignored by
`ss, upv = find_ss(...)` destructuring, so 2-value call sites are unaffected.)

`ss_reduction` (`nothing` = the model's `reduce_ss` setting) chooses between the
reduced and the full square system; `ss_structure` is a structure the caller
already derived. A provided steady state (`use:` in `ss_spec`, or the
`use_override` payload) is verified instead of searched for
(`_find_ss_provided`).
"""
function find_ss(spec::ModelSpec, ss_spec, label::String;
                 ss_reduction::Union{Nothing,Bool}=nothing, strict::Bool=false,
                 ss_structure::Union{SSStructure,Nothing}=nothing,
                 use_override = nothing)
    return with(_SEARCH_STATE => SearchState()) do
        _find_ss_phases(spec, ss_spec, label; ss_reduction, strict, ss_structure,
                        use_override)
    end
end

# ── Tall systems: two phases (the NK2 calibration, 2026-11-01) ───────
# Over-pinning sets k equations aside from the reduction (HX-SS-TALL-DROP); they
# are not dropped from the steady state, so a converged search must satisfy them.
#   Phase 1 solves the SQUARE reduced system H(U_g) = 0, exactly as for any model
#   (Newton by default), and then evaluates the set-aside equations at the point
#   it found. They hold whenever the kept equations determine the steady state,
#   which is the normal case; the search is then done, at the old cost.
#   Phase 2 runs only when they do not hold: the kept system has another root
#   there, or is singular (a set-aside equation carried information). It searches
#   H̃(U_g) = [H(U_g); F_D(M(U_g))], every equation, by least squares (LM), from
#   phase 1's point. Measured on the NK2 calibration: least squares on H̃ from the
#   default guesses stalls against the bounds, while the square system converges
#   from the same guesses — hence square first, and H̃ from a point near the answer.
# Phase 2 starts from phase 1's point within ONE find_ss call; it never starts
# from a previous solve (the no-state-bleeding rule).
function _find_ss_phases(spec::ModelSpec, ss_spec, label::String;
                         ss_reduction, strict, ss_structure, use_override)
    reduce = something(ss_reduction, spec.compspec.reduce_ss)
    plain() = _find_ss_search(spec, ss_spec, label; ss_reduction, strict,
                              ss_structure, use_override)
    (!reduce || use_override !== nothing || ss_spec.use !== nothing) && return plain()
    # Not `something(ss_structure, _stored_ss_structure(…))`: a function's
    # arguments are evaluated first, so that form derived the structure again
    # (and printed HX-SS-TALL-DROP again) even when the caller passed it.
    st = ss_structure !== nothing ? ss_structure : _stored_ss_structure(spec, ss_spec)
    isempty(st.tall_dropped) && return plain()

    sq  = SSStructure(st.pinned_vals, st.sequential_steps, st.hh_output_vars,
                      st.lm_endog_vars, setdiff(st.lm_eq_indices, st.tall_dropped),
                      st.steady_param_keys)
    # Phase 1 is not final when it fails: phase 2 follows, so it neither stops
    # (`strict`) nor reports HX-SS-NOCONV; phase 2 does both if it fails too.
    out = _find_ss_search(spec, ss_spec, label; ss_reduction, strict = false,
                          ss_structure = sq, use_override, report_noconv = false)
    ss1, upv1, d1 = out
    if d1.converged
        unmet = _set_aside_unmet(spec, ss_spec, ss1, upv1, st.tall_dropped)
        isempty(unmet) && return out
        helix_info(:HX_SS_TALL_RESOLVE; label, why = :unmet,
                   list = join(("$(_equation_label(spec, i)) (residual $(_fmt_norm(abs(r))))"
                                for (i, r) in unmet), "; "))
    else
        # A consistent over-pinned system that the square search cannot solve is
        # usually one whose kept equations are singular at the steady state — the
        # case the extra rows of phase 2 repair. An inconsistent one fails again,
        # quickly, from a point where no descent is left.
        helix_info(:HX_SS_TALL_RESOLVE; label, why = :noconv, list = "")
    end
    return _find_ss_search(spec, ss_spec, label; ss_reduction, strict,
                           ss_structure = st, use_override, p_start = d1.point)
end

# The structure `SSAssembler` would use when none is passed (the one stored at
# build, or derived now).
function _stored_ss_structure(spec::ModelSpec, ss_spec)
    st = ss_spec === spec.ss_initial ? spec.ss_structure_initial : spec.ss_structure_ending
    return st !== nothing ? st : analyze_ss_structure(spec, ss_spec)
end

# The set-aside equations that do not hold at a solved point: every model
# equation is evaluated at the full point (the household block's aggregates are
# already in `ss.vars`), with the same tolerance the search applies to its own
# residuals.
function _set_aside_unmet(spec::ModelSpec, ss_spec, ss, upv, idx::Vector{Int})
    isempty(ss.vars) && return [(i, NaN) for i in idx]
    xVals = Float64[ss.vars[k] for k in var_names(spec)]
    fp    = merge(spec.known_params, ss_spec.fixed_params, upv,
                  _resolve_deferred_params(spec.deferred_params, ss.vars))
    T_pad = 1 + spec.compspec.max_lag + spec.compspec.max_lead
    xMat  = reshape(repeat(xVals, T_pad), spec.compspec.n_v, T_pad)
    r     = spec.compiled_functions.main_residuals_fn(xMat, fp)
    return Tuple{Int,Float64}[(i, Float64(r[i])) for i in idx
                              if !(abs(r[i]) < spec.compspec.ε)]
end

function _find_ss_search(spec::ModelSpec, ss_spec, label::String;
                         ss_reduction::Union{Nothing,Bool}, strict::Bool,
                         ss_structure::Union{SSStructure,Nothing}, use_override,
                         p_start::Union{Nothing,AbstractVector} = nothing,
                         report_noconv::Bool = true)
    # YAML `solution.ss_reduction` sets the model's default; an explicit kwarg
    # overrides per call (explicit beats config).
    ss_reduction = something(ss_reduction, spec.compspec.reduce_ss)
    t_ss0 = time()
    # Reset EGM warm-start caches so stale solutions from a prior find_ss call
    # don't poison Newton when aggregate variables restart from initial guesses.
    spec.compiled_functions.reset_egm_warmstart!()

    # ── Provided steady state (`use:` / the programmatic `use=` kwarg) ────────
    # Fully separate early path: verify the ENTIRE provided point against ALL
    # equations and accept or stop (see `_find_ss_provided`). The search
    # machinery below never runs and is untouched by the feature.
    use_payload = use_override
    if use_payload === nothing && ss_spec.use !== nothing
        loc, which = ss_spec.use
        use_payload = if loc == SAVED_USE
            _load_saved_ss(spec, Symbol(label))   # stops itself when none fits
        else
            try
                _load_use_ss(loc, Symbol(label), which)
            catch err
                helix_error(:HX_SS_USE_BADFILE; label, path = loc,
                            err = sprint(showerror, err))
            end
        end
    end
    use_payload === nothing ||
        return _find_ss_provided(spec, label, use_payload)

    # `ss_reduction=false` solves the full square system directly (every
    # sequential variable promoted to an LM unknown, every equation a residual),
    # bypassing the MTK structural reduction. Useful for checking whether the
    # reduction — not the model — is the source of a convergence problem.
    #
    # `ss_structure` is the structure the caller derived to print the reduction
    # summary before the search; passing it here avoids a second derivation.
    #
    # Assembler / guess / bounds / FD step / residual closure all come from
    # `_ss_probe_setup`, which `Profiling.jl` also calls so that benchmarks drive
    # the identical residual.
    setup            = _ss_probe_setup(spec, ss_spec, label;
                                       ss_reduction=ss_reduction,
                                       ss_structure=ss_structure,
                                       p_start=p_start)
    asm              = setup.asm
    ss_structure     = setup.ss_structure
    n_lm_endog       = setup.n_lm_endog
    n_free_params    = setup.n_free_params
    ε_ss             = setup.ε_ss
    n_lm_resid       = setup.n_lm_resid
    p0               = setup.p0
    lb_vec           = setup.lb_vec
    ub_vec           = setup.ub_vec
    δ                = setup.δ
    _resid_orig      = setup.resid

    if _ss_timing_on()
        empty!(_SS_TIMING_LOG)
        println("  [ss-timing:$label] setup (_ss_probe_setup): " *
                "$(round(time() - t_ss0, digits=2)) s")
        let inner = _resid_orig
            _resid_orig = function (pp)
                t0 = time()
                try
                    return inner(pp)
                finally
                    dt = time() - t0
                    push!(_SS_TIMING_LOG, (_SS_TIMING_TAG[], t0, dt))
                    vfi = _VFI_PROBE_ON[] ?
                        "  sweeps=$(_VFI_ITERS[]) tol=$(round(_VFI_TOL[], sigdigits=3)) cap_hit=$(_VFI_HIT_CAP[])" : ""
                    println("  [ss-timing:$label] eval $(_SS_TIMING_TAG[]): " *
                            "$(round(dt, digits=3)) s (t+$(round(t0 - t_ss0, digits=1)))" *
                            "  p=$(round.(pp, sigdigits=8))" * vfi)
                end
            end
        end
    end

    # ── ε_vfi ladder: per-phase inner-tolerance requests ──────────────────────
    # Residual evals serve three purposes with different accuracy needs:
    # FD Jacobian columns and the column-scale probe need DERIVATIVE-grade
    # accuracy (a few % column error is harmless under BackTracking); early
    # Newton trials need LINESEARCH-grade accuracy (‖F‖ to ~3 digits); only
    # near-convergence and reported evals need the full gate. Sweeps scale
    # with decades-of-convergence demanded, so loose evals are directly
    # cheaper. Guards: requests only ever loosen (get_xVals takes max);
    # ε_req_J embeds the δ-coupling bound — inner noise (≈1000·ε,
    # conservative for λ up to ~0.98) ≤ 2% of the FD response (≈ δ in scaled
    # coordinates) — and convergence is never declared off a loose eval
    # (full-tolerance verification re-eval in f_nlsolve! below).
    ε_vfi_eff = asm isa SSAssembler ? _effective_ε_vfi(asm) : 0.0
    ε_req_J   = max(ε_vfi_eff, min(0.02 * δ / 1000.0, 1e-9))
    nF_best   = Ref(Inf)

    # ── Squareness check on the reduced system ────────────────────────────────
    n_unknowns = n_lm_endog + n_free_params
    # A tall system by design: phase 2 of `_find_ss_phases`, whose extra rows are
    # exactly the equations set aside from the reduction. HX-SS-TALL-DROP and
    # HX-SS-TALL-RESOLVE have already said so, and that this search is least
    # squares, so HX-SS-OVERDET and HX-SS-SOLVER-NONSQUARE would only repeat it.
    n_set_aside  = length(ss_structure.tall_dropped)
    planned_tall = n_set_aside > 0 && n_lm_resid - n_unknowns == n_set_aside
    if n_unknowns > n_lm_resid
        helix_error(:HX_SS_UNDERDET; n = n_unknowns, a = n_lm_endog,
                    b = n_free_params, m = n_lm_resid)
    elseif n_unknowns < n_lm_resid && !planned_tall
        helix_info(:HX_SS_OVERDET; label, n = n_unknowns, m = n_lm_resid)
    end

    # ── Auto-select Levenberg-Marquardt for non-square systems ────────────────
    # Broyden / Newton / Anderson (NLsolve) require a SQUARE system: their FD
    # Jacobian and step solve assume n_residuals == n_unknowns, so a tall (or wide)
    # system makes `g!` write mismatched-length columns and throws DimensionMismatch.
    # Only LM minimises ‖F‖² for a non-square system. When the structural analysis
    # falls back to an unreduced/least-squares plan (Layer B) — or the user simply
    # over-pins `fixed:` — the system is non-square, but the user shouldn't have to
    # know that and hand-set `ss_solver: lm`. Override transparently here.
    effective_solver = spec.ss_solver
    if n_unknowns != n_lm_resid && spec.ss_solver ∈ (:broyden, :newton, :anderson)
        planned_tall ||
            helix_info(:HX_SS_SOLVER_NONSQUARE; label, n = n_unknowns, m = n_lm_resid,
                       solver = spec.ss_solver)
        effective_solver = :lm
    end

    # The `solver:` line is the ONE place the solver and target tolerance are
    # named — the search lines below carry only ‖F‖ and time.
    # Printed HERE, before the column-scaling probe (2026-08-17 reorder): the
    # effective solver is decided just above, and the probe's ~n expensive
    # residual evals used to run silently BEFORE this line appeared.
    # The search's header (2026-11-21): its set-up line, rows and closer are its sub-lines.
    _flow_println("  Solver: $(_solver_display(effective_solver)), until ‖F‖ ≤ $(ε_ss)")

    # ── Solver-side diagonal column scaling (variable equilibration) ──────────
    # Precondition the unknowns so no Jacobian column is more sensitive than unit
    # norm. Hyper-stiff directions (e.g. the Aiyagari ∂(asset demand)/∂r, whose
    # column norm can hit 1e5) otherwise dominate cond(J) and shrink the LM step
    # below x_tol long before the residual is solved. We probe the column norms
    # of the FD Jacobian at p0 and set  scale_j = max(‖J0[:,j]‖, 1):
    #   • stiff columns (norm ≫ 1) are tamed to unit sensitivity;
    #   • slack / already-O(1) columns are left untouched (scale = 1), so this is
    #     an exact NO-OP on well-scaled systems (no behaviour change, no regression);
    #   • we never UP-scale a slack column, so a near-null direction is not amplified.
    # The solver then works in  y = scale .* p  (F_raw below unscales on entry).
    # Column scaling leaves residual VALUES unchanged ⇒ the ‖F‖ < ε_ss convergence
    # test, ftol, and both stall detectors are unaffected; only the step coordinates
    # change. The result is unscaled back to model coordinates after the solve.
    # Pre-line/✓ around the probe: its 1 + n residual evals are each a full
    # inner household solve (the first from a cold warm-start cache plus the
    # compiled-EGM first-call JIT) — the stage's second silent stretch
    # (2026-08-17; wording Vasudeva's).
    _t_setup = time()
    _compile_preline("Setting up steady-state solver"; level = 1)
    col_scale = ones(n_unknowns)
    _SS_TIMING_TAG[] = :probe_f0
    _vfi_eps_request!(ε_req_J)    # probe only needs column MAGNITUDES
    let f0 = (try _resid_orig(p0) catch e; _ss_bad_point!(e); fill(1e6, n_lm_resid) end)
        J0 = zeros(n_lm_resid, n_unknowns)
        _SS_TIMING_TAG[] = :probe_cols
        _fd_jacobian_columns!(J0, _resid_orig, f0, p0, δ, spec, asm)
        for j in 1:n_unknowns
            cn = norm(@view J0[:, j])
            col_scale[j] = isfinite(cn) ? max(cn, 1.0) : 1.0
        end
    end
    _vfi_eps_request!(0.0)
    _compile_preline_done()
    _flow_println("✓ Solver set-up complete  ($(round(time() - _t_setup, digits = 1)) s)"; level = 1)
    p0     = p0 .* col_scale
    lb_vec = lb_vec .* col_scale      # scale > 0 ⇒ order preserved; ±Inf·scale = ±Inf
    ub_vec = ub_vec .* col_scale
    F_raw(y) = _resid_orig(y ./ col_scale)   # solver runs in y-space; unscale on entry

    # The household's cached state as the solver finds it, after the set-up probe:
    # the Levenberg–Marquardt fallback starts from this same state (below), so a
    # fallback is the computation that `ss_solver: lm` would have run.
    ws_start = _warmstart_snapshot(spec, asm)

    # A trial point that throws is a bad point: the residual becomes the 1e6
    # penalty, and the household's cached state goes back to what it was before
    # the evaluation. Until 2026-11-29 a throw left the Stage 1 and Stage 3 caches
    # partly overwritten by the failed solve, and the next evaluation started
    # from them.
    function F_safe(p)
        ws = _warmstart_snapshot(spec, asm)
        try
            return F_raw(p)
        catch e
            _ss_bad_point!(e)
            _warmstart_restore!(spec, asm, ws)
            return fill(1e6, n_lm_resid)
        end
    end

    has_bounds = any(isfinite, lb_vec) || any(isfinite, ub_vec)

    # ── FD Jacobian (shared by Broyden init and LM fallback) ─────────────────
    # Broyden computes this once at startup; all subsequent steps use rank-1
    # secant updates (1 VFI call each) instead of recomputing (n+1 VFI calls).
    # (FD step δ defined above, shared with the column-scaling probe.)

    # The search's rows and live line (SolveFlow, "The search heartbeat"): a
    # row per iteration for the solvers that report iterations (`newton`,
    # `lm`), a timed check row otherwise (`broyden`, `anderson`). Ticks from
    # BOTH solver phases; the raw per-eval trace goes to the log via
    # HX-RUN-SS-EVAL / -LM-ITER.
    hb = SearchHeartbeat()
    hb.mode = effective_solver in (:newton, :lm) ? :iter : :check
    hb.thin = effective_solver === :lm   # LM's rows thin after 20 (up to 300 iterations)
    # Where the latest Jacobian was asked for: the search's last row printed
    # there, and a final row prints only if the search moved after it.
    # Display only (2026-11-21).
    last_J_y = Ref(Float64[])

    function g!(J, p)
        _cancel_check!()
        _SS_TIMING_TAG[] = :newton_J_base
        _vfi_eps_request!(ε_req_J)    # derivative-grade: base + columns
        fp  = F_safe(p)
        nfp = norm(fp)
        # NLsolve asks for one Jacobian per iteration, at the point the
        # iteration starts from, and for the first one BEFORE its first
        # residual evaluation (NLSolversBase's value_jacobian!! calls j!, then
        # f!). So this call starts the search's live state when nothing has
        # yet, then prints the row of the iteration that just ended (`iter 0`
        # at the start) (2026-11-21). `broyden` asks once, at the start, and
        # prints `:check` rows instead: no row here.
        hb.started || _heartbeat!(hb, nfp)
        _ss_iter!(hb, nfp)
        last_J_y[] = copy(p)
        _SS_TIMING_TAG[] = :newton_J_cols
        _fd_jacobian_columns!(J, F_raw, fp, p, δ, spec, asm; guard_norm = nfp)
    end

    # ── Solver helpers ────────────────────────────────────────────────────────
    # Penalty-wrapped residual for NLsolve methods (broyden/newton/anderson):
    # returns a scaled residual proportional to the box violation when p drifts
    # outside [lb, ub], so the secant update learns to avoid infeasible regions.
    # NOTE: NLsolve calls `f!` ~2–3× per outer Broyden iteration (full step +
    # line-search probes), so `eval` here is residual evaluations, not outer
    # iterations.
    call_count   = Ref(0)
    solver_name  = string(spec.ss_solver)
    mon          = SearchMonitor()
    # What the monitor does with one evaluation, for every method: it keeps the
    # best iterate, ends the search at ‖F‖ < ε (full policy tolerance only),
    # and ends a stage that grinds.
    function _seen!(p, nF, full::Bool)
        _search_note!(mon, p, nF)
        full && nF < ε_ss && throw(SSConverged(copy(p)))
        _search_grinding(mon) && throw(SSGrind())
        return nothing
    end
    function f_nlsolve!(r, p)
        _cancel_check!()   # every evaluation is a stop point, whatever the method
        _SS_TIMING_TAG[] = :newton_f
        if has_bounds
            viol = norm(p .- clamp.(p, lb_vec, ub_vec))
            if viol > 1e-12
                @. r = 1e4 * (p - clamp(p, lb_vec, ub_vec))
                _search_note!(mon, nothing, Inf)
                _search_grinding(mon) && throw(SSGrind())
                return
            end
        end
        # Ladder: linesearch-grade forcing from the best ‖F‖ seen so far
        # (noise ≈ 0.1% of ‖F‖). Eval 1 runs at FULL tolerance — it prints the
        # canonical ‖F₀‖ invariant and anchors the forcing sequence.
        req = call_count[] == 0 ? 0.0 :
              max(ε_vfi_eff, min(nF_best[] * 1e-6, 1e-9))
        _vfi_eps_request!(req)
        val = F_safe(p)
        call_count[] += 1
        nF = norm(val)
        # Convergence is never declared off a loose eval: anything approaching
        # the outer gate is re-measured at full tolerance (warm, so cheap).
        full = !(req > ε_vfi_eff)
        if !full && nF < 100 * ε_ss
            _SS_TIMING_TAG[] = :newton_f_verify
            _vfi_eps_request!(0.0)
            val  = F_safe(p)
            nF   = norm(val)
            full = true
        end
        nF < nF_best[] && (nF_best[] = nF)
        helix_print(:HX_RUN_SS_EVAL; label, solver = solver_name,
                    n = call_count[], norm = nF)
        _heartbeat!(hb, nF)
        copyto!(r, val)
        _seen!(p, nF, full)
    end

    lm_ground = Ref(false)   # the last LM stage was ended by the grind guard
    function run_lm!(p_start)
        lm_iter = Ref(0)
        function g_lm!(J, p_)
            _cancel_check!()
            _SS_TIMING_TAG[] = :lm_J_base
            _vfi_eps_request!(ε_req_J)    # derivative-grade: base + columns
            fp      = F_safe(p_)
            fp_norm = norm(fp)
            _SS_TIMING_TAG[] = :lm_J_cols
            lm_iter[] += 1
            helix_print(:HX_RUN_SS_LM_ITER; label, n = lm_iter[], norm = fp_norm)
            _heartbeat!(hb, fp_norm)
            _ss_iter!(hb, fp_norm)   # one Jacobian per accepted LM step: its row (2026-11-21)
            last_J_y[] = copy(p_)
            _fd_jacobian_columns!(J, F_raw, fp, p_, δ, spec, asm; guard_norm = fp_norm)
        end
        # Sanitize the warm-start: any non-finite coord (NaN/Inf produced
        # upstream) is replaced with p0[i] before clamping. Then clamp into
        # the box and nudge at-bound coords a tiny amount inward, since
        # LeastSquaresOptim requires STRICTLY-feasible initial guesses
        # (its check is `<`/`>`, not `<=`/`>=`).
        p_start_safe = if has_bounds
            p_safe = similar(p_start)
            for i in eachindex(p_start)
                p_safe[i] = isfinite(p_start[i]) ? p_start[i] : p0[i]
            end
            p_safe = clamp.(p_safe, lb_vec, ub_vec)
            # Scale uses only finite bounds — `max(..., Inf)` would inflate
            # the nudge to Inf and push the coord back outside the box.
            ε_b = 1e-10
            for i in eachindex(p_safe)
                scale = one(p_safe[i])
                isfinite(lb_vec[i]) && (scale = max(scale, abs(lb_vec[i])))
                isfinite(ub_vec[i]) && (scale = max(scale, abs(ub_vec[i])))
                if isfinite(lb_vec[i]) && p_safe[i] <= lb_vec[i]
                    p_safe[i] = lb_vec[i] + ε_b * scale
                end
                if isfinite(ub_vec[i]) && p_safe[i] >= ub_vec[i]
                    p_safe[i] = ub_vec[i] - ε_b * scale
                end
            end
            p_safe
        else
            copy(p_start)
        end
        function f_lm!(r, p_)
            _cancel_check!()   # every evaluation is a stop point, whatever the method
            _SS_TIMING_TAG[] = :lm_f
            req = max(ε_vfi_eff, min(nF_best[] * 1e-6, 1e-9))
            _vfi_eps_request!(req)
            val = F_safe(p_)
            nF  = norm(val)
            # As in the other methods: convergence is never declared off a loose
            # evaluation; near the gate the point is measured again at the full
            # policy tolerance.
            full = !(req > ε_vfi_eff)
            if !full && nF < 100 * ε_ss
                _SS_TIMING_TAG[] = :lm_f_verify
                _vfi_eps_request!(0.0)
                val  = F_safe(p_)
                nF   = norm(val)
                full = true
            end
            nF < nF_best[] && (nF_best[] = nF)
            _heartbeat!(hb, nF)   # counts the iteration's trial evaluations (2026-11-21)
            copyto!(r, val)
            _seen!(p_, nF, full)
        end
        prob = LeastSquaresProblem(x = p_start_safe, f! = f_lm!, g! = g_lm!,
                                   output_length = n_lm_resid)
        # LM's own rules on the size of the step and of the gradient are set to
        # the limit of the arithmetic: the monitor ends the search at ‖F‖ < ε.
        # Until 2026-11-30 both were ε, and LM stopped on a small step with ‖F‖
        # still above ε (RBC: 3 iterations, ‖F‖ = 1.45e-8 against 1e-8).
        lm_tol = eps(Float64)
        lm_ground[] = false
        result = nothing
        x_end  = try
            result = if has_bounds
                optimize!(prob, LevenbergMarquardt();
                          x_tol = lm_tol, g_tol = lm_tol, f_tol = 0.0,
                          iterations = 300, Δ = _LM_TRUST_RADIUS_0, show_trace = false,
                          lower = lb_vec, upper = ub_vec)
            else
                optimize!(prob, LevenbergMarquardt();
                          x_tol = lm_tol, g_tol = lm_tol, f_tol = 0.0,
                          iterations = 300, Δ = _LM_TRUST_RADIUS_0, show_trace = false)
            end
            prob.x
        catch e
            if e isa SSConverged
                e.p
            elseif e isa SSGrind
                lm_ground[] = true
                _log_line("($label steady-state search: Levenberg–Marquardt ended, the best ‖F‖ " *
                          "improved by less than $(round(Int, 100 * (1 - mon.factor)))% over " *
                          "$(mon.window) evaluations)")
                isempty(mon.best_x) ? copy(p_start_safe) : copy(mon.best_x)
            else
                rethrow()
            end
        end
        # The steps taken before the last Jacobian: one Jacobian per accepted
        # step, after the first at the start — the search's rows (2026-11-21).
        # A last accepted step that ends the search asks for no Jacobian; the
        # call sites add it. `result.iterations` also counts the rejected
        # trial steps, which the rows cannot show.
        (x_end, result, lm_iter[] - 1)
    end

    # ── Dispatch on the effective solver (≡ spec.ss_solver, but forced to :lm
    #    for non-square systems; see the auto-select block above) ──────────────
    # (The `solver:` line prints ABOVE the column-scaling probe — 2026-08-17.)
    # (No blank line here since 2026-11-21: the rows are sub-lines of the
    # `Solver:` header, in one group with its set-up line.)
    # try/finally: the ladder request must never leak past the solver — every
    # post-solve eval (extraction, diagnostics) runs at full tolerance.
    p, our_converged = try
    if effective_solver === :lm
        _search_stage!(mon; factor = _GRIND_FACTOR_LAST)   # the only stage is the last
        p_sol, lm_result, lm_steps = run_lm!(p0)
        _SS_TIMING_TAG[] = :final_check
        _vfi_eps_request!(0.0)
        fn = norm(F_safe(p_sol))
        conv = fn < ε_ss
        # The last row: the step that ended the search, if it took one after
        # its last Jacobian (rejected trial steps move nothing).
        moved = p_sol != last_J_y[]
        lm_steps += moved
        _ss_search_end!(hb, fn; moved)
        _heartbeat_close!(hb)
        if conv
            helix_print(:HX_RUN_SS_DONE; level = 1, norm = _fmt_norm(fn),
                        t = round(time() - hb.t0, digits = 1))
            _kkt_at_ss_notice!()
        else
            helix_print(:HX_RUN_SS_FAIL; level = 1, n = lm_steps, pl = _pl(lm_steps),
                        t = round(time() - hb.t0, digits = 1))
            if report_noconv
                helix_warn(:HX_SS_NOCONV; label, norm = _fmt_norm(fn),
                           n = lm_steps, pl = _pl(lm_steps), tol = ε_ss)
                _report_search_unknowns(asm, spec, ss_spec, label, p_sol, lb_vec, ub_vec)
            end
        end
        _flow_quiet() || println()   # gap after the closer
        p_sol, conv

    elseif effective_solver ∈ (:broyden, :newton, :anderson)
        nlsolve_method = effective_solver  # :broyden / :newton / :anderson all accepted by NLsolve
        # The first stage of the chain "the chosen method, then LM, then stop"
        # (the search monitor, above). The stage ends when:
        #   1. the monitor finds ‖F‖ < ε: the search has converged;
        #   2. the monitor finds the stage grinding (`:stall`);
        #   3. the Newton step failed on a singular Jacobian (`:singular`);
        #   4. an equation evaluated to a non-finite number (`:nonfinite`);
        #   5. NLsolve stopped by its own rule or ran out of iterations, with
        #      the last iterate outside the bounds (`:out_of_bounds`) or with
        #      ‖F‖ ≥ ε (`:noconv`).
        # In cases 2 to 5 LM continues from the best iterate so far.
        # Anything else rethrows — we don't want to swallow real bugs.
        _search_stage!(mon)
        best_or_p0() = isempty(mon.best_x) ? copy(p0) : copy(mon.best_x)
        p_nl, fn, stalled, fail_reason = try
            # Armijo backtracking instead of NLsolve's default Static (full-step)
            # line search. A full Newton step is only safe where F is close to
            # linear; on the two-asset model the β-column of J is ~200× stiffer
            # than the others and the full step overshoots past the ray minimum
            # (measured: ‖F‖ 7.53 → 16.7 at α=1 vs 1.81 at α=0.5), exits the
            # guess box, and wanders — while backtracking converges in 5 steps.
            nl_result = nlsolve(f_nlsolve!, g!, copy(p0);
                                method     = nlsolve_method,
                                linesearch = NLsolve.LineSearches.BackTracking(),
                                ftol       = ε_ss,
                                xtol       = ε_ss,
                                iterations = 300,
                                show_trace = false)
            p_done = nl_result.zero
            _SS_TIMING_TAG[] = :final_check
            _vfi_eps_request!(0.0)
            (p_done, norm(F_safe(p_done)), false, :ok)
        catch e
            if e isa SSConverged
                _SS_TIMING_TAG[] = :final_check
                _vfi_eps_request!(0.0)
                (e.p, norm(F_safe(e.p)), false, :ok)
            elseif e isa SSGrind
                (best_or_p0(), mon.best_norm, true, :stall)
            elseif e isa LinearAlgebra.SingularException
                (best_or_p0(), mon.best_norm, true, :singular)
            elseif e isa NLsolve.IsFiniteException
                # A non-finite residual ends the stage like any other failure
                # of the method (until 2026-11-30 NLsolve's exception escaped:
                # `ss_solver: anderson` on OLG, labor search and two-asset).
                (best_or_p0(), mon.best_norm, true, :nonfinite)
            else
                rethrow(e)
            end
        end

        # Detect bound drift on the returned iterate (only meaningful if the
        # caller path supplied finite bounds and we didn't already classify the
        # failure as :stall / :singular). atol=1e-8 absorbs FP noise — anything
        # beyond that is genuine drift, not a clamp boundary.
        if fail_reason === :ok && has_bounds
            atol = 1e-8
            drift = any(i -> (isfinite(lb_vec[i]) && p_nl[i] < lb_vec[i] - atol) ||
                              (isfinite(ub_vec[i]) && p_nl[i] > ub_vec[i] + atol),
                         eachindex(p_nl))
            if drift
                fail_reason = :out_of_bounds
                stalled     = true     # disable :ok-conv branch below
            end
        end

        conv = fn < ε_ss && !stalled

        if conv
            _ss_search_end!(hb, fn; moved = p_nl != last_J_y[])   # the last iteration's row (`newton`)
            _heartbeat_close!(hb)
            helix_print(:HX_RUN_SS_DONE; level = 1, norm = _fmt_norm(fn),
                        t = round(time() - hb.t0, digits = 1))
            _kkt_at_ss_notice!()
            _flow_quiet() || println()   # gap after the closer
            p_nl, true
        else
            # ── Fallback to LM, warm-started from best point seen ────────────
            # Pick whichever of p0 and p_nl has the smaller residual. This
            # automatically handles the case where p_nl is geometrically
            # inside the box but F_raw throws there (signature: ‖F‖ ≈
            # √(n_lm_resid)·1e6 from F_safe's fallback) — ‖F(p0)‖ will be
            # smaller, so we use p0 instead of the model-failing iterate.
            # :singular already has p_nl == p0 (Newton couldn't move).
            # Every hand-over starts from the best iterate of the search so far
            # (Vasudeva, 2026-11-30): the point inside the bounds with the
            # smallest ‖F‖. The guesses are the first evaluation, so it is never
            # worse than the guesses, and it is the guesses when the method
            # found nothing better.
            warm_start   = best_or_p0()
            use_p0       = warm_start == p0
            # One id for all four failure modes (HX-SS-LM-FALLBACK): the
            # {reason}/{start} phrases live in the
            # registry; the call site passes keys. Severity advisory → info.
            reason = fail_reason === :stall ? :stall :
                     fail_reason === :singular ? :singular :
                     fail_reason === :nonfinite ? :nonfinite :
                     fail_reason === :out_of_bounds ? :out_of_bounds : :noconv
            # The primary search's last row (`newton`); a singular Jacobian
            # took no step (the reported point is the start, not a move).
            _ss_search_end!(hb, fn; moved = fail_reason !== :singular && p_nl != last_J_y[])
            _heartbeat_close!(hb)
            # Nothing of the household's state, and nothing the Newton round
            # learned about ‖F‖, crosses the hand-over (Vasudeva, 2026-11-29):
            # the caches go back to their state at the start of
            # the search, and the trial tolerance starts again from scratch. A
            # fallback from the guesses is then, bit for bit, the search that
            # `ss_solver: lm` runs from the same guesses.
            _warmstart_restore!(spec, asm, ws_start)
            nF_best[] = Inf
            # LM from the guesses is the last stage; LM from a better iterate
            # has it as its successor.
            _search_stage!(mon; factor = use_p0 ? _GRIND_FACTOR_LAST : _GRIND_FACTOR)
            helix_info(:HX_SS_LM_FALLBACK; label,
                       solver = _solver_display(effective_solver), reason,
                       start = use_p0 ? :yaml : :best,
                       w = _GRIND_WINDOW, norm = _fmt_norm(fn))
            # The solver line refreshes (as a new line — rewriting the earlier
            # one in place is unreliable once other output sits between).
            # A new search group: its own `Solver:` header, rows from iter 0.
            _flow_println("  Solver: LM, until ‖F‖ ≤ $(ε_ss) (fell back from $(_solver_display(effective_solver)))")
            hb.mode = :iter
            hb.thin = true       # LM's rows thin after 20
            last_J_y[] = Float64[]
            p_lm, lm_result, lm_steps = run_lm!(warm_start)
            # The verdict is taken at the full policy tolerance, as on the two
            # other paths. Until 2026-11-29 this evaluation ran under whatever
            # looser tolerance LM's last trial or Jacobian had requested (up to
            # 1e-9 against ε/10⁴), so a fallback could report convergence that
            # the full-tolerance residual did not confirm.
            _SS_TIMING_TAG[] = :final_check
            _vfi_eps_request!(0.0)
            fn_lm = norm(F_safe(p_lm))
            conv_lm = fn_lm < ε_ss
            moved = p_lm != last_J_y[]   # the step that ended the search, if any
            lm_steps += moved
            if !conv_lm && !use_p0
                # The third stage: LM from the guesses, which is the search
                # that `ss_solver: lm` runs (same point, same cached state).
                _ss_search_end!(hb, fn_lm; moved)
                _heartbeat_close!(hb)
                _warmstart_restore!(spec, asm, ws_start)
                nF_best[] = Inf
                _search_stage!(mon; factor = _GRIND_FACTOR_LAST)
                helix_info(:HX_SS_LM_FALLBACK; label, solver = "LM",
                           reason = lm_ground[] ? :stall : :noconv, start = :yaml,
                           w = _GRIND_WINDOW, norm = _fmt_norm(fn_lm))
                _flow_println("  Solver: LM, until ‖F‖ ≤ $(ε_ss) (fell back from $(_solver_display(effective_solver)))")
                last_J_y[] = Float64[]
                p_lm, lm_result, lm_steps = run_lm!(p0)
                _SS_TIMING_TAG[] = :final_check
                _vfi_eps_request!(0.0)
                fn_lm = norm(F_safe(p_lm))
                conv_lm = fn_lm < ε_ss
                moved = p_lm != last_J_y[]
                lm_steps += moved
            end
            _ss_search_end!(hb, fn_lm; moved)
            _heartbeat_close!(hb)
            if conv_lm
                helix_print(:HX_RUN_SS_DONE; level = 1, norm = _fmt_norm(fn_lm),
                            t = round(time() - hb.t0, digits = 1))
                _kkt_at_ss_notice!()
            else
                helix_print(:HX_RUN_SS_FAIL; level = 1, n = lm_steps, pl = _pl(lm_steps),
                            t = round(time() - hb.t0, digits = 1))
                if report_noconv
                    helix_warn(:HX_SS_NOCONV; label, norm = _fmt_norm(fn_lm),
                               n = lm_steps, pl = _pl(lm_steps), tol = ε_ss)
                    _report_search_unknowns(asm, spec, ss_spec, label, p_lm, lb_vec, ub_vec)
                end
            end
            _flow_quiet() || println()   # gap after the closer
            p_lm, conv_lm
        end

    else
        helix_error(:HX_SS_BADSOLVER; s = spec.ss_solver)
    end
    finally
        _vfi_eps_request!(0.0)
        _heartbeat_close!(hb)   # error paths must not leave a live ticker behind
    end

    # If neither the primary solver nor the LM fallback converged, abort BEFORE
    # the extraction step below. Otherwise `get_xVals` calls value_fn directly
    # (no F_safe wrapper), so any NaNInValueFunction at the non-converged point
    # propagates as an uncaught exception with a confusing stack trace.
    # `strict=false` (the default, cf. the signature) returns the FLOORED
    # least-squares point (the SteadyState built below from the best iterate) so a
    # caller can diagnose *this* run — e.g. SVD the residual Jacobian at the floor.
    # The point is NOT a valid steady state; the warning says so. `strict=true` is
    # opt-in fail-fast for scripted runs: abort here rather than let a garbage
    # point crash extraction (NaNInValueFunction) or burn minutes downstream.
    # HX-SS-NOCONV (already printed above) carries the returned-state caveat, so
    # the old strict=false "returning the floored point" warning is absorbed
    # into it (one event, one message).
    strict && !our_converged && helix_error(:HX_SS_NOCONV_STOP; label)

    # Unscale the solved point back to model coordinates (the solver ran in the
    # scaled coordinates y = col_scale .* p; see the column-scaling block above).
    p = p ./ col_scale

    # ── Extract final SS values ───────────────────────────────────────────────
    lm_endog_p_final = @view p[1:n_lm_endog]
    upkeys           = asm.unknown_param_keys
    unknown_param_vals = NamedTuple{upkeys}(
        Tuple(Float64(p[n_lm_endog + j]) for j in 1:n_free_params))

    # Household VFI at the final point — also the reproducible-diagnostics
    # warm-start snapshot (`ss_value`). NaN-safe: a floored (non-converged) point
    # can throw here, so degrade rather than propagate. A CONVERGED point must
    # extract cleanly — if it throws, that's a real bug, so re-raise.
    t_extract = time()
    xVals_ss, ss_value = try
        get_xVals(asm, lm_endog_p_final, unknown_param_vals)
    catch err
        (our_converged || _is_cancelled(err)) && rethrow(err)
        (nothing, nothing)
    end
    _ss_timing_on() && println("  [ss-timing:$label] extraction get_xVals: " *
                               "$(round(time() - t_extract, digits=2)) s")

    # ── Diagnostics bundle (always populated; SVD / sensitivity tools consume it) ──
    # Reproducible, NaN-safe residual for post-hoc finite-difference Jacobians: reset
    # the HH VFI warm-start to the floored point's value function before each call so
    # `fd_jacobian` is a consistent linearisation at `point` regardless of call order
    # (RANK: no value cache ⇒ already pure). Returns a large finite penalty (NOT NaN,
    # which would poison the SVD) if the HH block throws or goes non-finite.
    _can_warm  = asm isa SSAssembler
    resid_diag = function (pp)
        try
            _SS_TIMING_TAG[] = :post_diag
            _can_warm && (asm.value_cache[] = ss_value)
            r = _resid_orig(pp)
            return all(isfinite, r) ? Vector{Float64}(r) : (_ss_debug_nonfinite(r, "search"); fill(1e6, n_lm_resid))
        catch e
            _ss_bad_point!(e)
            return fill(1e6, n_lm_resid)
        end
    end
    F_at_point  = resid_diag(p)
    diagnostics = SSDiagnostics(
        resid_diag, copy(p), F_at_point, norm(F_at_point),
        Symbol[collect(asm.lm_endog_keys); collect(upkeys)],
        collect(ss_structure.lm_eq_indices),
        String[_equation_label(spec, i) for i in ss_structure.lm_eq_indices],
        our_converged, copy(col_scale), _kkt_fallbacks_now())
    _ss_timing_summary(label, t_ss0)

    # Floored point whose extraction failed above ⇒ degrade to a vars-less
    # SteadyState (the diagnostics bundle still carries the point + residual).
    if xVals_ss === nothing
        return SteadyState(NamedTuple(), NamedTuple(), sparse(1.0I, 1, 1),
                           Float64[], nothing), unknown_param_vals, diagnostics
    end

    vars = NamedTuple{asm.all_keys}(Tuple(xVals_ss))
    # full_params_final = known ⊕ pinned STEADY()-params ⊕ solved free STEADY()-params
    #                     ⊕ STEADY(var) deferred params (now resolved from the SS vars).
    full_params_final = merge(spec.known_params, ss_spec.fixed_params, unknown_param_vals,
                              _resolve_deferred_params(spec.deferred_params, vars))

    if is_rank(spec)
        # No household block: empty policies, 1×1 identity Λ, empty distribution.
        return SteadyState(vars, NamedTuple(),
                           sparse(1.0I, 1, 1), Float64[], nothing),
               unknown_param_vals, diagnostics
    end

    # HA policy / Λ / D extraction. Wrapped so a floored point that solved the VFI
    # but trips policy/distribution assembly still degrades gracefully (never-throw).
    t_hx = time()
    try
        tmp_model = SequenceModel(spec.variables, spec.equations, spec.compspec,
                                  full_params_final, spec.compiled_functions,
                                  spec.heterogeneity, spec.space, spec.Λ_exog,
                                  spec.Π_exog_joint, spec.exog_grids, spec.record)
        result_ss = tmp_model.compiled_functions.value_fn(ss_value, xVals_ss, tmp_model)
        # Record the household warm start at this converged point — the state
        # every off-steady-state evaluation (Jacobian, perturbation, Newton)
        # reinstates instead of resetting. See `_restore_ss_warmstart!`.
        our_converged && hasproperty(spec.compiled_functions, :ss_warmstart) &&
            (spec.compiled_functions.ss_warmstart[] =
                 spec.compiled_functions.snapshot_egm_warmstart())

        all_policy_keys = policy_var_names(tmp_model)
        policies = NamedTuple{all_policy_keys}(Tuple(result_ss[k] for k in all_policy_keys))

        # Compute Λ_exog from the converged SS variable values.
        xVals_nt_ss = NamedTuple{asm.all_keys}(Tuple(xVals_ss))
        Λ_exog_ss   = spec.compiled_functions.exog_Λ_fn(full_params_final, xVals_nt_ss)

        Λ_endog = make_endogenous_transition(
            [policies[k] for k in asm.endog_dim_keys], collect(asm.endog_dims), asm.n_exog)
        Λss = Λ_exog_ss * Λ_endog
        D   = stationary_distribution(Λ_exog_ss, Λ_endog, spec.space, full_params_final,
                                      xVals_nt_ss)
        our_converged && _kkt_fallback_mass_guard(diagnostics.kkt_fallbacks, D,
                                                  asm.n_exog, label)
        # A block with entry whose kernels read model variables: its closed-class
        # and unreached-state checks, deferred from the parse, run at these values.
        our_converged && validate_entry_at_steady_state!(spec.space, spec.heterogeneity,
                                                          full_params_final, xVals_nt_ss)
        our_converged && _ss_top_of_grid_notice(D, asm.endog_dim_keys, asm.endog_dims,
                                                asm.n_exog, label)
        our_converged && _ss_even_power_notice(spec, result_ss, xVals_nt_ss,
                                               full_params_final, D, asm, label)
        # An inverse that holds on one side only (a square for a square root)
        # checked at the accepted point, for the cells that hold households.
        our_converged && _ss_strict_inverse_check(spec, tmp_model, ss_value, xVals_ss,
                                                  result_ss, D, label)

        _ss_timing_on() && println("  [ss-timing:$label] policy/Λ/D extraction: " *
                                   "$(round(time() - t_hx, digits=2)) s;  find_ss TOTAL " *
                                   "$(round(time() - t_ss0, digits=2)) s")
        return SteadyState(vars, policies, Λss, D, ss_value), unknown_param_vals, diagnostics
    catch err
        (our_converged || _is_cancelled(err)) && rethrow(err)
        extract_msg = helix_msg(:HX_SS_EXTRACT_FAIL; label)
        _log_line("WARN  $extract_msg ($err)")
        @warn extract_msg err
        return SteadyState(vars, NamedTuple(), sparse(1.0I, 1, 1), Float64[], nothing),
               unknown_param_vals, diagnostics
    end
end


"""
    _guess_valued_spec_final(spec, s_init) -> ModelSpec

The prefetch worker's spec_final stand-in, constructible BEFORE the initial
search: same known/unknown SETS as the real spec_final (free STEADY() params
promoted to knowns), with guess values in place of the solved ones. The
structural analysis of the ending steady state depends on the sets, not the
values (verified), so warming on this spec makes the ending stage's
true-valued derivation nearly free.
"""
function _guess_valued_spec_final(spec::ModelSpec, s_init)
    upv_guess = NamedTuple{Tuple(keys(spec.unknown_params))}(
        Tuple(spec.unknown_params[k].guess for k in keys(spec.unknown_params)))
    vns = var_names(spec)
    vars_guess = NamedTuple{Tuple(vns)}(
        Tuple(Float64(get(spec.ss_initial.guesses, k, 1.0)) for k in vns))
    resolved = merge(spec.known_params, spec.ss_initial.fixed_params, upv_guess,
                     _resolve_deferred_params(spec.deferred_params, vars_guess))
    return ModelSpec(spec.variables, spec.equations, spec.compspec, resolved,
                     Dict{Symbol, @NamedTuple{guess::Float64, lb::Float64, ub::Float64}}(),
                     Dict{Symbol, Symbol}(),
                     spec.compiled_functions, spec.ss_initial, spec.ss_ending,
                     spec.heterogeneity, spec.space, spec.Λ_exog, spec.Π_exog_joint, spec.exog_grids,
                     spec.method, spec.solver, spec.ss_solver, spec.order,
                     spec.name, spec.block_name, s_init, nothing,
                     spec.hh_agg_inputs, spec.hh_aggregates, spec.record)
end


"""
    _model_compiled_functions(spec) -> NamedTuple

The compiled functions of the `SequenceModel` that a steady-state call returns:
those of `spec`, with a slot of its own for the household snapshot
(`ss_warmstart`), holding the snapshot this call recorded.

Until 2026-11-29 the model shared the slot of `spec`, which a later steady-state
call on the same `spec` overwrites. A Jacobian or a transition computed from the
first result after that call then started from the second call's household state.
The snapshot itself is never changed in place
(`restore_egm_warmstart!` copies it), so sharing the object is safe; only the
slot must be the model's own.
"""
function _model_compiled_functions(spec::ModelSpec)
    cf = spec.compiled_functions
    hasproperty(cf, :ss_warmstart) || return cf
    return merge(cf, (; ss_warmstart = Ref{Any}(cf.ss_warmstart[])))
end

"""
    get_SteadyStates(spec::ModelSpec; ss_reduction=nothing, strict=false,
                     prefetch=true, use=nothing)
        -> (ss_initial, ss_ending, SequenceModel, diagnostics)

Finds both steady states and returns a fully concrete `SequenceModel` ready for
the Jacobian and Newton-Raphson solver.

1. Run `find_ss` on the initial SS → get `ss_initial` and solved (free) STEADY() vals.
2. Build a finalized `ModelSpec` (free STEADY() params promoted to `known_params`)
   for the ending SS solve, so they are not re-calibrated.
3. Run `find_ss` on the ending SS (or reuse ss_initial for transitory shocks, and
   when the initial search did not converge).
4. Build and return the final `SequenceModel` with all params concrete.

`diagnostics` is a `NamedTuple (; initial, ending)` of [`SSDiagnostics`](@ref)
captured from each solve. `strict=false` (default) never throws on
non-convergence (check `diagnostics.initial.converged`); `strict=true` restores
fail-fast. (The 4th return value is ignored by 3-value destructuring, so existing
`ss_i, ss_e, mod = get_SteadyStates(...)` call sites are unaffected.)

`ss_reduction` (`nothing` = the model's `reduce_ss` setting) is passed to
`find_ss`. `prefetch=true` starts background work (the ending-SS structural pass,
the transition reduction) while the initial search runs, when Julia has more than
one thread and the solve's output is not quiet. `use` is `nothing` or a
NamedTuple `(initial = payload|nothing, ending = payload|nothing)` of provided
steady states, each verified like a `use:` file.
"""
function get_SteadyStates(spec::ModelSpec; ss_reduction::Union{Nothing,Bool}=nothing,
                          strict::Bool=false,
                          prefetch::Bool=true, use::Union{Nothing, NamedTuple}=nothing)
    # YAML `solution.ss_reduction` sets the model's default; an explicit kwarg
    # overrides per call (explicit beats config).
    ss_reduction = something(ss_reduction, spec.compspec.reduce_ss)
    # The household snapshot of an earlier steady-state call on this model object
    # is not this call's: a search that does not converge must not leave it in
    # place for what follows (see `_model_compiled_functions`).
    hasproperty(spec.compiled_functions, :ss_warmstart) &&
        (spec.compiled_functions.ss_warmstart[] = nothing)
    # `use` (programmatic route, cf. get_steady_state's `use=` kwarg): a
    # NamedTuple `(initial = payload|nothing, ending = payload|nothing)` of
    # in-memory pre-computed steady states, each verified-and-accepted by
    # find_ss exactly like a YAML `use:` file (and stopping on failure).
    # Stage: Initial steady state. The structure
    # is derived HERE (build no longer computes it), its result
    # prints first as the stage's own line, and the derived object is handed
    # to find_ss so nothing is computed twice.
    t_stage = _stage_begin(:ss_initial)
    # A provided steady state (`use:` / `use=`) never searches, so its stage
    # skips the reduction summary and the structural derivation entirely —
    # find_ss's provided path verifies the full point without a structure.
    has_use_init = spec.ss_initial.use !== nothing ||
                   (use !== nothing && use.initial !== nothing)
    has_use_end  = spec.ss_ending.use !== nothing ||
                   (use !== nothing && use.ending !== nothing)
    ss_struct_init = nothing
    if has_use_init
        # nothing to derive or print — the `using:` line comes from find_ss
    elseif !ss_reduction
        _print_ss_noreduction_block(spec)
    else
        ss_struct_init = spec.ss_structure_initial
        if ss_struct_init === nothing
            # Pre-line/✓ around the structural derivation — the stage's first
            # silent stretch on heavy models (2026-08-17; wording Vasudeva's).
            _t_red = time()
            _compile_preline("Reducing size of steady-state system")
            ss_struct_init = analyze_ss_structure(spec, spec.ss_initial)
            _compile_preline_done()
            _flow_println("  ✓ Steady-state reduction complete  ($(round(time() - _t_red, digits = 1)) s)")
        end
        _print_ss_reduction_summary(ss_struct_init, spec)
    end

    # The background prefetch worker.
    # Two tasks, both quiet, both crash-proof:
    #  - sym_task: warms the ending-SS structural pass on a guess-valued
    #    spec_final (the known/unknown SETS are decided before the search;
    #    only VALUES arrive after, and the structure was verified identical).
    #    The ending-SS stage waits on it before deriving.
    #  - aux_task: transition reduction into its cache, then the shared
    #    warm-up (joined, never raced; an interactive session only, as at
    #    `using Helix`).
    # BOTH enter Symbolics (the reducer isolates variables symbolically; it is
    # not AST-only, as this comment used to say), beside each other and beside
    # the main thread. What keeps that safe is `_SYMBOLIC_LOCK`, taken at every
    # Symbolics entry, and the reducer memo's lock, which makes the Jacobian
    # stage wait for this worker's reduction instead of building a second one
    # (see the lock's comment block in ModelCompilation.jl).
    sym_task = nothing
    if prefetch && Threads.nthreads() > 1 && !_flow_quiet()
        if ss_reduction && spec.ss_initial !== spec.ss_ending && !has_use_end
            spec_fg = _guess_valued_spec_final(spec, ss_struct_init)
            sym_task = Threads.@spawn with(FLOW_QUIET => true) do
                with_logger(NullLogger()) do
                    try
                        analyze_ss_structure(spec_fg, spec.ss_ending)
                    catch err
                        _note_interrupt!(err)   # a Ctrl+C that landed here is the solve's
                        nothing   # the ending-SS stage re-derives; a worker failure is harmless
                    end
                end
            end
        end
        Threads.@spawn with(FLOW_QUIET => true) do
            with_logger(NullLogger()) do
                try
                    build_transition_reduction(spec)
                    _auto_prewarm_wanted() && prewarm()
                catch err
                    _note_interrupt!(err)   # a Ctrl+C that landed here is the solve's
                    nothing
                end
            end
        end
    end

    ss_initial, unknown_param_vals, diag_initial =
        find_ss(spec, spec.ss_initial, "initial"; ss_reduction=ss_reduction,
                strict=strict, ss_structure=ss_struct_init,
                use_override = use === nothing ? nothing : use.initial)
    _stage_end(:ss_initial, t_stage)

    # Build the complete final params NamedTuple (no NaN, all groups merged):
    # known_params ⊕ STEADY()-params pinned in the initial SS `fixed:` block ⊕ the
    # solved values of the *free* STEADY() params ⊕ STEADY(var) deferred params
    # (= the converged value of the variable each one mirrors).
    all_resolved = merge(spec.known_params, spec.ss_initial.fixed_params, unknown_param_vals,
                         _resolve_deferred_params(spec.deferred_params, ss_initial.vars))

    if spec.ss_initial === spec.ss_ending
        # Stage: Ending steady state — the transitory one-liner.
        t_end = _stage_begin(:ss_ending)
        helix_print(:HX_RUN_SS_REUSE; indent = 2)
        _flow_quiet() || println()   # gap before the Jacobian header
        _stage_end(:ss_ending, t_end)
        seq_model = SequenceModel(spec.variables, spec.equations, spec.compspec,
                                  all_resolved, _model_compiled_functions(spec),
                                  spec.heterogeneity,
                                  _freeze_entry_if_solved(spec.space, all_resolved, ss_initial),
                                  spec.Λ_exog, spec.Π_exog_joint, spec.exog_grids, spec.record)
        # Transitory shock: ending SS ≡ initial, so diagnostics coincide.
        return ss_initial, ss_initial, seq_model, (; initial = diag_initial, ending = diag_initial)
    end

    # A failed initial search stops the two-SS pipeline here (settled
    # 2026-08-13): the ending solve — and a provided ending point's
    # verification — would run on calibrated parameters resolved off the
    # floored point, so searching it diagnoses nothing. The ending stage
    # prints its skip one-liner; diagnostics mirror the initial failure.
    # (strict=true never reaches this — find_ss threw HX-SS-NOCONV-STOP.)
    if !diag_initial.converged
        t_end = _stage_begin(:ss_ending)
        helix_print(:HX_RUN_SS_SKIP; indent = 2)
        _stage_end(:ss_ending, t_end)
        seq_model = SequenceModel(spec.variables, spec.equations, spec.compspec,
                                  all_resolved, _model_compiled_functions(spec),
                                  spec.heterogeneity,
                                  _freeze_entry_if_solved(spec.space, all_resolved, ss_initial),
                                  spec.Λ_exog, spec.Π_exog_joint, spec.exog_grids, spec.record)
        return ss_initial, ss_initial, seq_model,
               (; initial = diag_initial, ending = diag_initial)
    end

    # Build a finalized spec for the ending SS — unknown params are now concrete,
    # so the ending SS solve treats them as fixed known values.
    #
    # ss_structure_ending is passed as `nothing`, NOT spec.ss_structure_ending:
    # the parse-time structure was analyzed while the free STEADY() params were
    # still unknowns, so its steady_param_keys would direct the assembler to
    # look them up in spec_final.unknown_params (emptied above) → KeyError —
    # and, worse, the variables those params were paired with in the initial
    # `fixed:` block would stay out of the LM set, mis-squaring the ending
    # system. SSAssembler's nothing-fallback re-runs analyze_ss_structure
    # against spec_final, where the params are knowns and any ending-free
    # variables (unpinned in the ending `fixed:`) enter lm_endog_vars.
    # Stage: Ending steady state. The ending structure
    # is derived against spec_final — the free STEADY() params are knowns now
    # (see the comment above) — printed as the stage's own line, and handed to
    # find_ss. The background prefetch worker warms this derivation during the
    # initial search (a structural pass on the post-initial sets).
    t_end = _stage_begin(:ss_ending)
    spec_final = ModelSpec(spec.variables, spec.equations, spec.compspec,
                           all_resolved,
                           Dict{Symbol, @NamedTuple{guess::Float64, lb::Float64, ub::Float64}}(),
                           Dict{Symbol, Symbol}(),
                           spec.compiled_functions,
                           spec.ss_initial, spec.ss_ending,
                           spec.heterogeneity, spec.space, spec.Λ_exog,
                           spec.Π_exog_joint, spec.exog_grids,
                           spec.method, spec.solver, spec.ss_solver, spec.order,
                           spec.name, spec.block_name,
                           ss_struct_init, nothing,
                           spec.hh_agg_inputs, spec.hh_aggregates, spec.record)
    ss_struct_end = nothing
    if !has_use_end
        if ss_reduction
            # One symbolic task at a time: if the prefetch worker is still warming
            # this derivation, wait for it before deriving here. The derivation
            # below then runs on the warmed path (~0 s after the warm) and
            # carries the TRUE values — the worker's guess-valued product is never
            # used directly, only its warmth. The pre-line opens BEFORE the wait:
            # the wait is part of the same silent stretch the user stares at.
            _t_red = time()
            _compile_preline("Reducing size of steady-state system")
            sym_task === nothing || wait(sym_task)
            ss_struct_end = analyze_ss_structure(spec_final, spec.ss_ending)
            _compile_preline_done()
            _flow_println("  ✓ Steady-state reduction complete  ($(round(time() - _t_red, digits = 1)) s)")
            _print_ss_reduction_summary(ss_struct_end, spec_final)
        else
            _print_ss_noreduction_block(spec_final)
        end
    end
    ss_ending, _, diag_ending = find_ss(spec_final, spec.ss_ending, "ending";
                                        ss_reduction=ss_reduction, strict=strict,
                                        ss_structure=ss_struct_end,
                                        use_override = use === nothing ? nothing : use.ending)
    _stage_end(:ss_ending, t_end)

    # The model of the path and of J̄: an entry vector formed at the steady-state
    # values of model variables is held at the ENDING steady state's (Vasudeva,
    # 2026-11-15), so that the path reaches it.
    seq_model = SequenceModel(spec.variables, spec.equations, spec.compspec,
                              all_resolved, _model_compiled_functions(spec),
                              spec.heterogeneity,
                              _freeze_entry_if_solved(spec.space, all_resolved, ss_ending),
                              spec.Λ_exog, spec.Π_exog_joint, spec.exog_grids, spec.record)
    return ss_initial, ss_ending, seq_model, (; initial = diag_initial, ending = diag_ending)
end

# `freeze_entry` at a steady state that has values: a failed search returns one
# without a distribution, and its model is not used for a path.
_freeze_entry_if_solved(space::HetSpace, params, ss::SteadyState) =
    isempty(ss.D) ? space : freeze_entry(space, params, ss.vars)

"""
    SingleRun(ss_initial::SteadyState, ss_ending::SteadyState,
              model::SequenceModel) -> Vector

Runs the complete forward pass (backward iteration → forward iteration →
residuals) from the initial steady state, using a constant sequence equal to
`ss_initial.vars` as the starting guess for all endogenous variables.

Generates exogenous paths via `model.variables[key].seq_fn`, so results are
stochastic for random exogenous processes.
"""
function SingleRun(ss_initial::SteadyState,
                   ss_ending::SteadyState,
                   model::SequenceModel)
    @unpack T, n_endog = model.compspec

    endog_keys  = vars_of_type(model, :endogenous)
    xVec_endog  = repeat(Float64[ss_initial.vars[k] for k in endog_keys], T - 1)

    exog_paths      = generate_exog_paths(model, T - 1)
    if is_rank(model)
        # No household block: skip BackwardIteration / ForwardIteration entirely.
        padded_xMat = assemble_full_xMat(xVec_endog, NamedTuple(), exog_paths,
                                         model, ss_initial, ss_ending)
        return Residuals(padded_xMat, model)
    end
    Λ_exog_ss       = model.compiled_functions.exog_Λ_fn(model.params, ss_initial.vars)
    Λ_exog_seqs     = [Λ_exog_ss for _ in 1:T-1]
    policy_seqs     = BackwardIteration(xVec_endog, exog_paths, model, ss_ending)
    agg_seqs, _     = ForwardIteration(policy_seqs, model, ss_initial, Λ_exog_seqs)
    padded_xMat     = assemble_full_xMat(xVec_endog, agg_seqs, exog_paths,
                                         model, ss_initial, ss_ending)
    return Residuals(padded_xMat, model)
end


"""
    directJVPJacobian(mod, ss_initial, ss_ending) -> SparseMatrixCSC

Computes the first `n_endog` columns of the sequence-space Jacobian using
forward-mode JVPs (one JVP per endogenous variable at t=1). Useful for
debugging and AD validation.
"""
function directJVPJacobian(mod, ss_initial, ss_ending)
    @unpack T, n_endog = mod.compspec
    n       = n_endog * (T - 1)
    idmat   = sparse(1.0I, n, n)

    endog_keys  = vars_of_type(mod, :endogenous)
    xVec_endog  = repeat(Float64[ss_initial.vars[k] for k in endog_keys], T - 1)
    exog_paths  = generate_exog_paths(mod, T - 1)
    Λ_exog_ss   = mod.compiled_functions.exog_Λ_fn(mod.params, ss_initial.vars)
    Λ_exog_seqs = [Λ_exog_ss for _ in 1:T-1]

    dirJacobian = spzeros(n_endog * (T - 1), n_endog)

    function fullFunction(x_Vec::AbstractVector)
        policy_seqs    = BackwardIteration(x_Vec, exog_paths, mod, ss_ending)
        agg_seqs, _    = ForwardIteration(policy_seqs, mod, ss_initial, Λ_exog_seqs)
        padded_xMat    = assemble_full_xMat(x_Vec, agg_seqs, exog_paths,
                                            mod, ss_initial, ss_ending)
        return Residuals(padded_xMat, mod)
    end

    for i in 1:n_endog
        dirJacobian[:, i] = JVP(fullFunction, xVec_endog, idmat[:, i])
    end

    return dirJacobian
end


"""
    directNumJacobian(mod, ss_initial, ss_ending) -> SparseMatrixCSC

Computes the first `n_endog` columns of the sequence-space Jacobian via
finite differences. Useful as a reference for validating `directJVPJacobian`.
"""
function directNumJacobian(mod, ss_initial, ss_ending)
    @unpack T, n_endog = mod.compspec
    n       = n_endog * (T - 1)
    idmat   = sparse(1.0I, n, n)

    endog_keys  = vars_of_type(mod, :endogenous)
    xVec_endog  = repeat(Float64[ss_initial.vars[k] for k in endog_keys], T - 1)
    exog_paths  = generate_exog_paths(mod, T - 1)
    Λ_exog_ss   = mod.compiled_functions.exog_Λ_fn(mod.params, ss_initial.vars)
    Λ_exog_seqs = [Λ_exog_ss for _ in 1:T-1]

    dirJacobian = spzeros(n, n_endog)

    function fullFunction(x_Vec::AbstractVector)
        policy_seqs    = BackwardIteration(x_Vec, exog_paths, mod, ss_ending)
        agg_seqs, _    = ForwardIteration(policy_seqs, mod, ss_initial, Λ_exog_seqs)
        padded_xMat    = assemble_full_xMat(x_Vec, agg_seqs, exog_paths,
                                            mod, ss_initial, ss_ending)
        return Residuals(padded_xMat, mod)
    end

    fullX = fullFunction(xVec_endog)

    for i in 1:n_endog
        xDiff = xVec_endog + (1e-4 * idmat[:, i])
        dirJacobian[:, i] = fullFunction(xDiff) - fullX
    end

    return dirJacobian ./ 1e-4
end
