# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# OrderedBackward.jl — ordered (slice-by-slice) backward induction over a
# nilpotent exogenous dimension in the SS household solve.
#
# When a model has a
# strict-lifecycle exogenous dim (age: superdiagonal Leslie, zero terminal row),
# the stationary VFI Picard iteration V ← G(V) rediscovers backward induction
# one age per sweep (~J sweeps per residual evaluation, λ ≈ 0.977). Solving the
# slices in topological order (terminal age first) is EXACT in one pass at the
# cell-work cost of roughly one sweep.
#
# ELIGIBILITY (the precise conditions). The load-bearing test is
# NILPOTENCY of the dim's transition pattern, evaluated at REAL parameters:
#   • no self-loops, no cycles (topological order exists). Leaky (substochastic)
#     is necessary but NOT sufficient: a heterogeneous-firm exit hazard is leaky
#     but has diagonal entries ⇒ cycles ⇒ ineligible (correctly — its value
#     function is a genuine fixed point).
#   • the joint exogenous kernel is a Kronecker product of per-dim kernels
#     (guaranteed by the dim architecture), so ONE nilpotent factor makes the
#     joint graph acyclic regardless of the other dims' ergodicity.
#   • the kernel must be constant within one inner solve: params-only factories
#     qualify (two-point vars test below); genuinely vars_nt-dynamic kernels are
#     rejected (dynamic + leaky is a deferred feature anyway).
#   • the compiled block must be on the BRANCHING path (the only path with slice
#     support). The dim must be leaky in the block's stored regimes (HetSpace) —
#     exactly the compile-time forcing condition (HeterogeneousBlockCompiler
#     `has_leaky`), so requiring it guarantees the compiled value_fn accepts `slice`.
#
# SAFETY NET: after assembling the ordered pass, ONE whole-grid verification
# sweep must reproduce it: ‖G(V)−V‖∞ ≤ max(ε_vfi, 1e-11) (the 1e-11 floor sits
# ≳ 20× above the measured EGM inner-solve noise ≈ 4.3e-13; ordered mode has
# no Picard limit cycles, so the policy-Δ machinery of the Picard path does not
# apply). On failure the caller falls back to the
# production Picard/Anderson path, warm-started from the assembled V.
#
# The verification sweep's output — a genuine whole-grid value_fn result — is
# what the caller consumes, preserving the "returned iterate is always a
# genuine output of value_fn" doctrine from the Anderson work.

"""
    OrderedPlan

Per-evaluation plan for the ordered backward pass. Deliberately recomputed on
every residual evaluation (microseconds — tiny matrices) rather than cached:
a transition kernel may depend on trial STEADY() parameters, and recomputing
makes staleness impossible. Only the once-per-solve announcement is memoized
(on the caller's Ref).

Fields:
- `dim`        — name of the nilpotent exogenous dim (the slicing dim)
- `n_slices`   — its state count J
- `n_cols`     — columns per slice = ∏(other exog dims' sizes)
- `n_e_joint`  — total joint exogenous columns
- `topo`       — slice indices in solve order (terminal/sink slices first)
- `succ`       — per slice v: `(u, w)` pairs with `w = Q_dim[v, u] ≠ 0`
- `cols`       — per slice v: ascending joint column indices with dim-index v
- `Π_others_t` — `transpose(kron(other dims' kernels))`, `n_cols × n_cols`;
                 identity if the nilpotent dim is the only exogenous dim
"""
struct OrderedPlan
    dim        :: Symbol
    n_slices   :: Int
    n_cols     :: Int
    n_e_joint  :: Int
    topo       :: Vector{Int}
    succ       :: Vector{Vector{Tuple{Int, Float64}}}
    cols       :: Vector{Vector{Int}}
    Π_others_t :: Matrix{Float64}
end

# Session override: `set_ordered_backward!(:on/:off/:auto/nothing)` beats the
# model's YAML `solution.ordered_backward` (mirrors set_vfi_accel!). `nothing`
# = defer to the YAML value.
const _ORDERED_OVERRIDE = Ref{Union{Nothing, Symbol}}(nothing)

# Diagnostics: the most recent ordered pass's verification residual ‖G(V)−V‖∞
# and whether it passed the gate. Read by tests and post-mortems.
const _LAST_ORDERED = Ref{NamedTuple}((resid = NaN, ok = false))

# Debug stash (off in production): when `_ORDERED_DEBUG_ON[]`, `_vfi_ordered!`
# stores (plan, assembled env, verification env) for slice-level forensics.
const _ORDERED_DEBUG_ON = Ref{Bool}(false)
const _ORDERED_DEBUG    = Ref{Any}(nothing)

"Session override for the ordered backward pass: `:on`, `:off`, `:auto`, or `nothing` (defer to YAML)."
function set_ordered_backward!(mode::Union{Nothing, Symbol})
    mode in (nothing, :on, :off, :auto) ||
        error("set_ordered_backward!: mode must be :on, :off, :auto, or nothing")
    _ORDERED_OVERRIDE[] = mode
    return mode
end

_ordered_mode(compspec)::Symbol =
    something(_ORDERED_OVERRIDE[],
              hasproperty(compspec, :ordered_backward) ? compspec.ordered_backward : :auto)

"""
    _terminal_first_order(P::AbstractMatrix{Bool}) -> Union{Vector{Int}, Nothing}

Topological order of the transition DAG with SINKS FIRST (backward-induction
order: a slice is solvable once all its successors are solved). `P[v, u]`
means state v transitions to state u. Returns `nothing` when the pattern has
any cycle — including self-loops (a state with `P[v, v]` never reaches
out-degree 0). Kahn's algorithm on out-degrees; deterministic (ascending
index within each frontier).
"""
function _terminal_first_order(P::AbstractMatrix{Bool})
    n = size(P, 1)
    outdeg = [count(view(P, v, :)) for v in 1:n]
    order  = Int[]
    queue  = Int[v for v in 1:n if outdeg[v] == 0]
    done   = falses(n)
    while !isempty(queue)
        v = popfirst!(queue)
        push!(order, v)
        done[v] = true
        for w in 1:n
            if !done[w] && P[w, v]
                outdeg[w] -= 1
                outdeg[w] == 0 && push!(queue, w)
            end
        end
    end
    return length(order) == n ? order : nothing
end

# Joint-column indices whose `dim_pos`-th exogenous coordinate equals `v`,
# ascending (so every slice orders its other-dims multi-index identically —
# the invariant the per-slice kernel algebra relies on). Layout contract:
# first exogenous dim varies fastest (GeneralStructures Π_exog_joint docs).
function _slice_cols(exog_sizes::Vector{Int}, dim_pos::Int, v::Int)
    stride = prod(exog_sizes[1:dim_pos-1]; init = 1)
    n_d    = exog_sizes[dim_pos]
    return [c for c in 1:prod(exog_sizes)
            if (div(c - 1, stride) % n_d) + 1 == v]
end

"""
    detect_ordered_plan(heterogeneity, params, vars_nt; leaky = nothing)
        -> Union{OrderedPlan, Nothing}

Structural eligibility test + plan construction (conditions in the file
header). `params`/`vars_nt` are the CURRENT evaluation's values —
kernels are evaluated exactly the way `exog_Π_fn` evaluates them, never with
empty placeholder arguments. Among multiple eligible dims, the LARGEST wins
(fewer, wider slices — Vasudeva's call).

`leaky`: the names of the dims the compiled block treats as leaky — the block's
stored regimes, `leaky_dims(model.space)`, which decided the branching path at
compile time. `nothing` (a call outside a compiled block, e.g. a unit test):
a dim counts as leaky when its kernel at the current values leaks.
"""
function detect_ordered_plan(heterogeneity::NamedTuple, params, vars_nt;
                             leaky::Union{Nothing, AbstractVector{Symbol}} = nothing)
    exog = [(name, dim) for (name, dim) in pairs(heterogeneity)
            if dim.dim_type == :exogenous]
    isempty(exog) && return nothing

    # Evaluate every exogenous kernel at real values; any failure ⇒ ineligible
    # model (we cannot form the per-slice expectation kernels without them).
    Qs = Vector{Matrix{Float64}}(undef, length(exog))
    for (i, (_, dim)) in enumerate(exog)
        dim.trans_fn === nothing && return nothing
        Q = try
            Matrix{Float64}(dim.trans_fn(params, vars_nt))
        catch
            return nothing
        end
        Qs[i] = Q
    end

    best = nothing   # (pos, name, topo)
    for (pos, (name, dim)) in enumerate(exog)
        Q = Qs[pos]
        size(Q, 1) == size(Q, 2) == dim.n || continue
        # Constant within a solve: params-only kernels ignore vars_nt.
        # Two-point test: a genuinely vars-dependent kernel changes under a
        # vars perturbation ⇒ ineligible (conservative; dynamic + leaky is a
        # deferred feature anyway).
        Q2 = try
            vars2 = map(x -> x isa Real ? x * (1 + 1e-6) + 1e-9 : x, vars_nt)
            Matrix{Float64}(dim.trans_fn(params, vars2))
        catch
            continue
        end
        Q == Q2 || continue
        # Branching-path guarantee: the compile-time `has_leaky` forcing
        # condition — only the branching value_fn supports `slice`.
        is_leaky = leaky === nothing ? _classify_transition(Q) === :substochastic :
                                       name in leaky
        is_leaky || continue
        # Nilpotency: no self-loops, no cycles.
        P = Q .!= 0.0
        any(P[v, v] for v in 1:dim.n) && continue
        topo = _terminal_first_order(P)
        topo === nothing && continue
        if best === nothing || dim.n > exog[best[1]][2].n
            best = (pos, name, topo)
        end
    end
    best === nothing && return nothing

    pos, name, topo = best
    dim        = exog[pos][2]
    Q_dim      = Qs[pos]
    exog_sizes = [d.n for (_, d) in exog]
    n_e_joint  = prod(exog_sizes)
    n_cols     = n_e_joint ÷ dim.n

    # kron of the OTHER dims' kernels, same convention as exog_Π_fn
    # (first dim innermost: Π = kron(Π_K, …, Π_1)).
    Π_others = Matrix{Float64}(I, 1, 1)
    for (i, (_, d)) in enumerate(exog)
        i == pos && continue
        Π_others = kron(Qs[i], Π_others)
    end
    size(Π_others, 1) == n_cols ||
        return nothing   # defensive: non-Kronecker layouts don't exist today

    succ = [Tuple{Int, Float64}[(u, Q_dim[v, u]) for u in 1:dim.n if Q_dim[v, u] != 0.0]
            for v in 1:dim.n]
    cols = [_slice_cols(exog_sizes, pos, v) for v in 1:dim.n]

    return OrderedPlan(name, dim.n, n_cols, n_e_joint, topo, succ, cols,
                       Matrix(Π_others'))
end

"""
    _vfi_ordered!(plan, tmp_model, xVals, env_keys, endog_dim_keys, ε_vfi)
        -> (result_nt, n_iters, tol_vfi, ok::Bool)

The ordered driver. Solves the household block slice-by-slice in `plan.topo`
order, assembling full-width matrices; then runs ONE whole-grid verification
sweep whose output is the returned `result_nt` (a genuine `value_fn` output)
and whose env-var residual ‖G(V)−V‖∞ is the returned `tol_vfi`. `ok = false`
(caller falls back to Picard/Anderson, warm-started on the assembled V via
`result_nt`) when the residual misses the gate or anything is non-finite.

Per-slice E[V′] is exact by construction: slice v reads only its successor
slices' already-assembled values,
    E_V[:, cols(v)] = Σ_{(u,w) ∈ succ(v)} w · V[:, cols(u)] · Π_othersᵀ,
which equals the corresponding columns of `value_next · Π_jointᵀ` under the
Kronecker layout. Terminal slices have no successors ⇒ E_V = 0 ⇒ the existing
leaky-terminal machinery (per-column invalidation + NaN-poison + binding-
branch KKT fallback) produces the consume-everything corner exactly as in a
whole-grid sweep.

KKT-fallback reporting: sliced calls run quiet (`quiet_kkt`), the driver
aggregates the slices' fallbacks through the search's `SearchState` (remapped
to JOINT column indices so the accept-point notice reads as usual) and emits
at most ONE HX-SS-KKT-FALLBACK per pass.
"""
function _vfi_ordered!(plan::OrderedPlan, tmp_model, xVals,
                       env_keys, endog_dim_keys, ε_vfi::Float64)
    # The slices report their KKT fallbacks through the running search's
    # `SearchState`. Outside a search, collect them in a private one for this
    # pass (its ε_vfi request is 0.0, exactly what a household solve outside a
    # search reads anyway).
    _SEARCH_STATE[] === nothing &&
        return with(() -> _vfi_ordered!(plan, tmp_model, xVals, env_keys,
                                        endog_dim_keys, ε_vfi),
                    _SEARCH_STATE => SearchState())
    st = _SEARCH_STATE[]
    value_fn = tmp_model.compiled_functions.value_fn

    full = Dict{Symbol, Matrix{Float64}}()   # all output keys, full width
    pass_fallbacks = Tuple{Int, Int, Float64}[]
    pass_nocol = String[]

    reset_caches! = tmp_model.compiled_functions.reset_egm_warmstart!

    for v in plan.topo
        cols = plan.cols[v]
        # E[V'] for this slice from already-assembled successor slices.
        E_V = _slice_expectation(full, env_keys, plan, v, tmp_model)

        # COLD-SEED every slice. The per-branch EGM stage caches would
        # otherwise carry the PREVIOUS slice's solution as the Newton seed —
        # usually a great warm start (adjacent ages), but across a policy
        # discontinuity it can drop the stage Newton into a wrong basin:
        # measured on a life-cycle model, the first working-age slice (47)
        # seeded with the adjacent RETIREE slice's l ≈ 0 policies converged to
        # a spurious labor-FOC root that passed every KKT/finiteness check —
        # caught only by the verification sweep (‖G(V)−V‖∞ = 3.17). Cold
        # slices reproduce the whole-grid pass's eval-1 behavior exactly and
        # make the pass fully deterministic; the cost (a few extra Newton
        # iterations per 350-cell slice) is noise next to the ~J-sweep saving.
        # Warm per-slice seeding from the PREVIOUS EVAL's same slice is a
        # possible optimization if profiling ever demands it.
        reset_caches!()

        st.kkt_fallbacks = Tuple{Int, Int, Float64}[]
        res = value_fn(E_V, xVals, tmp_model;
                       slice = (cols = cols, E_V = E_V))
        _ss_hb_poke!()   # heartbeat fallback: one slice = one unit of work
        append!(pass_nocol, st.branch_nocol)
        # Assemble into full-width buffers (allocate on first sight).
        for k in keys(res)
            m = res[k]
            buf = get!(full, k) do
                Matrix{Float64}(undef, size(m, 1), plan.n_e_joint)
            end
            @views buf[:, cols] .= Float64.(m)
        end
        # Aggregate KKT fallbacks, remapping slice column j → joint column.
        for (i, j, viol) in st.kkt_fallbacks
            push!(pass_fallbacks, (i, cols[j], viol))
        end
    end

    st.kkt_fallbacks = pass_fallbacks
    st.kkt_genuine   = count(t -> t[3] > 1e-8, pass_fallbacks)
    st.branch_nocol  = unique(pass_nocol)
    if !isempty(pass_fallbacks)
        n_genuine = st.kkt_genuine
        if n_genuine > 0
            helix_warn(:HX_SS_KKT_FALLBACK; maxlog = 8,
                       n = n_genuine, n_benign = length(pass_fallbacks) - n_genuine)
        end
    end

    assembled_env = NamedTuple{env_keys}(Tuple(full[k] for k in env_keys))

    # Verification sweep — genuine whole-grid output, consumed as the result.
    verify = value_fn(assembled_env, xVals, tmp_model)
    resid  = _env_resid(verify, assembled_env, env_keys)
    finite = all(all(isfinite, verify[k]) for k in env_keys) &&
             all(all(isfinite, verify[k]) for k in endog_dim_keys)
    ok = finite && resid < max(ε_vfi, 1e-11)
    _LAST_ORDERED[] = (resid = resid, ok = ok)
    if _ORDERED_DEBUG_ON[]
        _ORDERED_DEBUG[] = (plan = plan, assembled = assembled_env,
                            verify = NamedTuple{env_keys}(
                                Tuple(verify[k] for k in env_keys)))
    end
    return verify, 2, resid, ok
end

"""
    _try_ordered_vfi(compspec, heterogeneity, tmp_model, full_params, vars_nt,
                     xVals, env_keys, endog_dim_keys, ε_vfi;
                     announce = nothing, block = "heterogeneous")
        -> Union{Nothing, Tuple{Any, Int, Float64, Bool}}

Mode resolution + detection + (when applicable) the ordered pass, shared by
both SS residual-evaluation sites (`get_xVals`, `_full_point_residuals`).
Returns `nothing` when the ordered pass does not apply (ineligible model, or
mode `:off`) — the caller proceeds with the production Picard/Anderson path
untouched. Otherwise returns `(result_nt, n_iters, tol_vfi, ok)`; on
`ok = false` the caller warm-starts the production path from `result_nt`'s
env vars (the ordered assembly is still the best available iterate).

`announce` is a `Ref{Any}` used to emit each once-per-solve message a single
time (the ON banner, the eligible-but-off note, the on-but-ineligible warn);
pass `nothing` to suppress announcements (verification evals).
"""
function _try_ordered_vfi(compspec, heterogeneity, tmp_model, full_params,
                          vars_nt, xVals, env_keys, endog_dim_keys,
                          ε_vfi::Float64;
                          announce::Union{Nothing, Ref{Any}} = nothing,
                          block::AbstractString = "heterogeneous-agent")
    mode = _ordered_mode(compspec)
    plan = detect_ordered_plan(heterogeneity, full_params, vars_nt;
                               leaky = leaky_dims(tmp_model.space))
    if plan === nothing
        if mode === :on && announce !== nothing && announce[] === nothing
            helix_warn(:HX_SS_ORDERED_INELIGIBLE)
            announce[] = :warned_ineligible
        end
        return nothing
    end
    if mode === :off
        if announce !== nothing && announce[] === nothing
            helix_print(:HX_SS_ORDERED_ELIGIBLE_OFF; dim = plan.dim)
            announce[] = :logged_off
        end
        return nothing
    end
    if announce !== nothing && announce[] === nothing
        helix_print(:HX_SS_ORDERED_ON; dim = plan.dim, n = plan.n_slices,
                    block = block)
        announce[] = :announced
    end
    result_nt, n_iters, tol_vfi, ok =
        _vfi_ordered!(plan, tmp_model, xVals, env_keys, endog_dim_keys, ε_vfi)
    ok || helix_warn(:HX_SS_ORDERED_FALLBACK; maxlog = 3,
                     resid = _fmt_norm(tol_vfi))
    return (result_nt, n_iters, tol_vfi, ok)
end

# E[V'] columns for slice v: Σ_{(u,w)} w · V[:, cols(u)] · Π_othersᵀ. Terminal
# slices (no successors) get zeros — the n_a row count then comes from the
# model's endogenous dims (the assembly buffers don't exist yet on the very
# first slice).
function _slice_expectation(full::Dict{Symbol, Matrix{Float64}}, env_keys,
                            plan::OrderedPlan, v::Int, tmp_model)
    n_a = prod(d.n for d in values(tmp_model.heterogeneity)
               if d.dim_type == :endogenous)
    return NamedTuple{env_keys}(Tuple(begin
        E = zeros(Float64, n_a, plan.n_cols)
        if haskey(full, k)
            buf = full[k]
            for (u, w) in plan.succ[v]
                @views E .+= w .* (buf[:, plan.cols[u]] * plan.Π_others_t)
            end
        end
        E
    end for k in env_keys))
end
