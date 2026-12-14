# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ─────────────────────────────────────────────────────────────────────────────
# QuotientReductionIntegration.jl — Helix-integrated orchestrator for the
# quotient-graph transition reduction. Depends on Helix types (ModelSpec,
# TransitionReduction, SequentialStep), vars_of_type, and the per-equation
# symbolic-inversion oracle _try_extract_rhs (SSAnalyzer.jl). The pure graph
# core lives in QuotientReduction.jl (standalone-testable, Graphs-only).
# ─────────────────────────────────────────────────────────────────────────────


# ─────────────────────────────────────────────────────────────────────────────
# Helix-integrated orchestrator.  Runs the quotient pipeline on a
# parsed ModelSpec and emits a `TransitionReduction` in the existing 3-field
# contract (genuine_var_keys = outer Newton unknowns; genuine_eq_indices = target
# residuals; sequential_steps = closed-form per-period substitutions, including
# recursions which `expand_x_full` resolves lazily against the SS boundaries).
#
# StaticBlock / SolvedBlock residual components are dissolved where a pivot
# breaks their coupling (`qr_dissolve`); the pivots and any irreducible remainder
# are kept GENUINE (the outer Newton solves their members directly).
#
# Squareness (#genuine == #targets) is automatic: every non-genuine variable is
# matched to exactly one equation it is isolated from (its sequential step), so the
# leftover equations number exactly the genuine variables.
# ─────────────────────────────────────────────────────────────────────────────

"""
    QRReduction

Diagnostic view of one quotient reduction (for inspection). Not consumed by the
runtime, which uses the emitted `TransitionReduction`.
"""
struct QRReduction
    cut_flow   :: Int
    outer      :: Vector{Symbol}
    targets    :: Vector{Int}
    seq        :: Vector{Tuple{Symbol,Int,String}}
    blocks     :: Vector{Tuple{QRBlockType,Vector{Symbol}}}
    recursions :: Vector{Tuple{Symbol,QRBlockType}}
end

# ── Robust per-equation isolation oracle (quotient path) ──────────────────────
# Symbolics.symbolic_solve fails silently on isolations as simple as `Y = L*Z → Y`,
# which forces spurious promotions to genuine. We try, in order: (1) a bare-token
# fast path, (2) a LINEAR-coefficient extractor (handles the overwhelming majority
# — any equation linear in the matched variable, however nested elsewhere), and
# only then (3) the general symbolic_solve fallback. Scoped to the quotient reducer;
# the steady-state path keeps using `_try_extract_rhs` unchanged.

# True if a Symbolics expression is structurally zero (used for the linearity test).
# `Symbolics.Num <: Number`, so a symbolic value takes the FIRST branch: Symbolics'
# own `iszero(::Num)` (`fraction_iszero` → `expand`), outside the `try`. That is
# the behaviour every gate was measured on, so it stays; an exception there is
# loud. It fills SymbolicUtils' shared PolyForm tables, which is why the caller
# holds `_SYMBOLIC_LOCK` (it crashed the website's Jacobian stage while the
# prefetch worker's reducer ran unlocked, 2026-09-25).
function _qr_sym_iszero(x)::Bool
    x isa Number && return iszero(x)
    s = try Symbolics.simplify(x; expand = true) catch e; _pass_stop(e); return false end
    s isa Number && return iszero(s)
    return try isequal(s, 0) catch e; _pass_stop(e); false end
end

# Isolate `var` from `lhs = rhs` when the residual is LINEAR in `var` (at shift 0).
# Writes residual = a·var + b with a, b independent of var, then var = −b/a. Lead/lag
# notation is preserved through `back_map` + `_sym_to_str`. Returns nothing if `var`
# does not appear linearly (e.g. it sits inside a log) — the caller then falls back.
# Held under `_SYMBOLIC_LOCK` (see its comment block in ModelCompilation.jl).
_qr_linear_isolate(lhs::AbstractString, rhs::AbstractString,
                   var::Symbol)::Union{String,Nothing} =
    _with_symbolic_lock(() -> _qr_linear_isolate_impl(lhs, rhs, var))

function _qr_linear_isolate_impl(lhs::AbstractString, rhs::AbstractString,
                                 var::Symbol)::Union{String,Nothing}
    lhs_ast = try Meta.parse(lhs) catch; return nothing end
    rhs_ast = try Meta.parse(rhs) catch; return nothing end
    back_map = Dict{Symbol,Tuple{Symbol,Int}}()
    flat_lhs = _flatten_lagleads!(lhs_ast, back_map)
    flat_rhs = _flatten_lagleads!(rhs_ast, back_map)
    syms = Set{Symbol}()
    _collect_syms_ast!(flat_lhs, syms); _collect_syms_ast!(flat_rhs, syms)
    delete!(syms, :nothing)
    var ∈ syms || return nothing
    sv = Dict{Symbol,Any}(s => Symbolics.variable(s) for s in syms)
    lhs_sym = _ast_to_sym(flat_lhs, sv); rhs_sym = _ast_to_sym(flat_rhs, sv)
    (lhs_sym === nothing || rhs_sym === nothing) && return nothing
    vsym  = sv[var]
    resid = lhs_sym - rhs_sym
    a  = try Symbolics.derivative(resid, vsym) catch e; _pass_stop(e); return nothing end
    a2 = try Symbolics.derivative(a, vsym)     catch e; _pass_stop(e); return nothing end
    _qr_sym_iszero(a2) || return nothing            # not linear in var
    _qr_sym_iszero(a)  && return nothing            # var does not actually appear
    b   = try Symbolics.substitute(resid, Dict(vsym => 0)) catch e; _pass_stop(e); return nothing end
    sol = try Symbolics.simplify(-b / a) catch e; _pass_stop(e); (-b / a) end
    return _sym_to_str(sol, back_map)
end

# Closed-form RHS for `var` from an equation string: fast path → linear extractor →
# general symbolic_solve. Returns nothing if none succeeds.
function _qr_extract_rhs(eq_str::AbstractString, var::Symbol)::Union{String,Nothing}
    parts = split(eq_str, "="; limit = 2)
    length(parts) == 2 || return nothing
    lhs = strip(String(parts[1])); rhs = strip(String(parts[2]))
    try; Meta.parse(lhs) === var && return rhs; catch; end   # var = expr
    try; Meta.parse(rhs) === var && return lhs; catch; end   # expr = var
    r = _qr_linear_isolate(lhs, rhs, var)
    r !== nothing && return r
    return _try_extract_rhs_sym(lhs, rhs, var)               # general fallback
end

# ── Zero-pivot guard (2026-09-17) — the transition twin of the steady-state chain guard ─
# `_qr_linear_isolate` certifies an isolation SYMBOLICALLY: the equation is linear
# in the matched variable and the coefficient is not identically zero. It never
# looks at the coefficient's VALUE. The Rotemberg cost
# `Ψ = c·log(1+π)²·Y` is linear in `Y` with coefficient `c·log(1+π)²`, which is
# symbolically nonzero and numerically zero at the zero-inflation steady state,
# so the reducer happily emitted `Y ← 2Ψκ(μp−1)/(log(1+π)²μp)` on a
# TANK model file and the reduced Jacobian came out with entries of 6.8e29. The
# steady-state reduction already guards against exactly this
# (`_mtk_structural_analysis_impl` demotes a step whose stored RHS is non-finite
# at the solver's reference point); this is the same guard for the transition,
# with a magnitude test added because at the solved steady state the offending
# coefficient is a tiny finite number, not an exact zero. Evaluated twice: at
# the steady-state reference point (`_ss_reference_point`) when the reduction is derived (pins + guesses, so the
# reduction stays a pure function of the spec and the memo is untouched), and at
# the solved steady state before the Jacobian is built (`_tr_pivot_guard_at_ss!`),
# which catches a guess that sits away from the singular point.

"Relative coefficient size below which a sequential inversion is degenerate."
const _QR_PIVOT_RTOL = 1e-9

"""
    _qr_pivot_degenerate(eq_str, rhs_str, var, vals, scope, var_set;
                         rtol = _QR_PIVOT_RTOL) -> Union{Nothing,Symbol}

Is the closed form `var ← rhs_str`, isolated from `eq_str`, a degenerate
inversion at the point `vals`? Returns `:nonfinite` when the stored RHS does not
evaluate finitely there (the test the steady-state chain guard applies) or when
∂(lhs − rhs)/∂var is not finite, `:zero` when ∂(lhs − rhs)/∂var is
below `rtol` times the largest derivative of the same residual with
respect to any other model-variable occurrence in the equation (central
differences on the string evaluator; each lag and lead is its own occurrence,
valued at the steady state, and only `var`'s shift-0 occurrence is the pivot),
and `nothing`
when the inversion is sound — or when the point cannot be evaluated at all
(unknown symbol, user function without scope), which is left to the solver.
`var_set` is the set of model variables (endogenous ∪ exogenous); parameters do
not enter the scale.
"""
function _qr_pivot_degenerate(eq_str::AbstractString, rhs_str::AbstractString, var::Symbol,
                              vals::Dict{Symbol,Float64}, scope, var_set::Set{Symbol};
                              rtol::Float64 = _QR_PIVOT_RTOL)::Union{Nothing,Symbol}
    parts = split(eq_str, "="; limit = 2)
    length(parts) == 2 || return nothing
    haskey(vals, var)   || return nothing
    try
        r = _eval_ss_str(String(rhs_str), vals, scope)
        isfinite(r) || return :nonfinite
        # The isolation inverts the SHIFT-0 occurrence of `var`, so that is the
        # coefficient to test. Lags and leads are flattened into their own
        # symbols (`x_m1`, `x_p1`), each carrying the base variable's value, and
        # only the bare symbol is perturbed. Collapsing them first would fold
        # every shift's coefficient into one: an Euler equation
        # `λ = β(1+r(+1))λ(+1)` has shift-0 coefficient 1 but collapsed
        # coefficient 1 − β(1+r) = 0 at the steady state — a false positive.
        bm       = Dict{Symbol,Tuple{Symbol,Int}}()
        lhs_flat = _flatten_lagleads!(Meta.parse(strip(String(parts[1]))), bm)
        rhs_flat = _flatten_lagleads!(Meta.parse(strip(String(parts[2]))), bm)
        pt = copy(vals)
        for (flat, (base, _)) in bm
            haskey(vals, base) && (pt[flat] = vals[base])
        end
        F(v) = _eval_ss_expr(lhs_flat, v, scope) - _eval_ss_expr(rhs_flat, v, scope)
        function dF(sym::Symbol)
            x  = pt[sym]; h = 1e-6 * max(1.0, abs(x))
            vp = copy(pt); vp[sym] = x + h
            vm = copy(pt); vm[sym] = x - h
            return (F(vp) - F(vm)) / (2h)
        end
        a = dF(var)
        isfinite(a) || return :nonfinite
        syms = Set{Symbol}()
        _collect_syms_ast!(lhs_flat, syms)
        _collect_syms_ast!(rhs_flat, syms)
        scale = 0.0
        for s in syms
            s == var && continue
            base = haskey(bm, s) ? bm[s][1] : s
            (base ∉ var_set || !haskey(pt, s)) && continue
            d = dF(s)
            isfinite(d) && (scale = max(scale, abs(d)))
        end
        return abs(a) <= rtol * scale ? :zero : nothing
    catch e
        _pass_stop(e)
        return nothing
    end
end

# Every sequential step whose inversion is degenerate at `vals`, in emission order.
function _tr_degenerate_steps(steps::Vector{SequentialStep}, eq_strs::Vector{String},
                              vals::Dict{Symbol,Float64}, scope, var_set::Set{Symbol})
    out = NamedTuple{(:var, :eq, :why), Tuple{Symbol,Int,Symbol}}[]
    for st in steps
        why = _qr_pivot_degenerate(eq_strs[st.eq_idx], st.rhs_str, st.var, vals, scope, var_set)
        why === nothing || push!(out, (var = st.var, eq = st.eq_idx, why = why))
    end
    return out
end

_qr_why_text(why::Symbol) = why === :zero ? "numerically zero" : "not finite"

# The steady-state reference point (`_ss_reference_point`) for the transition reducer: the initial steady
# state's pins and guesses, exog at 0, params at their values or guesses.
function _tr_reference_point(spec::ModelSpec)
    ref_point, ref_params = _ss_reference_point(spec, spec.ss_initial)
    return ref_point, RuntimeScope(ref_params, spec.heterogeneity, _model_user_fns(spec))
end

_tr_var_set(spec::ModelSpec) = Set{Symbol}(collect(Symbol, vars_of_type(spec, :endogenous))) ∪
                               Set{Symbol}(collect(Symbol, vars_of_type(spec, :exogenous)))

"""
    _tr_pivot_guard_at_ss!(spec, tr, ss_ending, mod) -> TransitionReduction

Re-run the zero-pivot guard at the SOLVED steady state (`ss_ending.vars` +
`mod.params`), where the singular point is exact rather than guessed. Each
degenerate step's variable is promoted to genuine and the reduction re-derived
(one promotion per pass, like the same-period-cycle backstop); a re-derived
reduction REPLACES the memoised one so every later consumer of
`build_transition_reduction(spec)` — the Jacobian, the residual closure, the
perturbation path, the Newton driver — agrees on the same core. Called at the
two Jacobian derivation sites (`get_jacobian`, `solve_model`), always before
the reduced Jacobian is built.
"""
function _tr_pivot_guard_at_ss!(spec::ModelSpec, tr::TransitionReduction,
                                ss_ending, mod)::TransitionReduction
    isempty(tr.sequential_steps) && return tr
    vals = Dict{Symbol,Float64}()
    for (k, v) in pairs(ss_ending.vars)
        v isa Real && (vals[k] = Float64(v))
    end
    for (k, v) in pairs(mod.params)
        v isa Real && !haskey(vals, k) && (vals[k] = Float64(v))
    end
    scope   = RuntimeScope(mod.params, mod.heterogeneity, _model_user_fns(mod))
    eq_strs = String[String(eq.text) for eq in spec.equations]
    var_set = _tr_var_set(spec)
    forced  = Set{Symbol}()
    cur     = tr
    for _ in 1:length(tr.sequential_steps)
        deg = _tr_degenerate_steps(cur.sequential_steps, eq_strs, vals, scope, var_set)
        isempty(deg) && break
        d = first(deg)
        helix_warn(:HX_JAC_PIVOT_ZERO; v = d.var, eq = d.eq, why = _qr_why_text(d.why),
                   at = "steady state")
        push!(forced, d.var)
        cur = build_transition_reduction(spec; _extra_forced = copy(forced))
    end
    if cur !== tr
        lock(_TR_CACHE_LOCK) do
            _TR_CACHE[spec] = cur
        end
    end
    return cur
end

# Isolate `var` from equation `e`, rejecting RHSs that reference a household
# aggregate `Σ(` (not runtime-evaluable as a substitution). Memoised in `cache`.
function _qr_isolate(eq_strs, e::Int, var::Symbol,
                     cache::Dict{Tuple{Int,Symbol},Union{String,Nothing}})
    key = (e, var)
    haskey(cache, key) && return cache[key]
    _cancel_check!()   # a stop point before each symbolic isolation
    r = _qr_extract_rhs(eq_strs[e], var)
    (r !== nothing && occursin("Σ(", r)) && (r = nothing)
    cache[key] = r
    return r
end

# Transcendental functions whose inversion to isolate the matched variable is
# numerically fragile (an `exp`/root that can overflow or go out of domain during
# the outer Newton, feeding NaNs into the household block). `^` is included because
# `x^a → x = y^(1/a)` is fragile for non-integer/negative cases.
const _QR_TRANSC_FNS = Set{Symbol}([:log, :ln, :exp, :sqrt, :cbrt, :log10, :log2, :^])

# True if the SHIFT-0 occurrence of `var` sits inside a transcendental call in `ast`.
# A `var(±n)` node is a shifted occurrence (different period) and never the matched
# shift-0 variable, so it is treated as opaque and does not count.
function _qr_under_transc(ast, var::Symbol, inside::Bool)::Bool
    if ast isa Symbol
        return inside && ast === var
    elseif ast isa Expr && ast.head === :call && ast.args[1] isa Symbol
        head = ast.args[1]::Symbol
        if length(ast.args) == 2 && _qr_int_arg(ast.args[2]) !== nothing
            return false                      # shifted var occurrence — not shift-0
        end
        now = inside || head ∈ _QR_TRANSC_FNS
        for a in @view ast.args[2:end]
            _qr_under_transc(a, var, now) && return true
        end
        return false
    elseif ast isa Expr
        for a in ast.args
            _qr_under_transc(a, var, inside) && return true
        end
    end
    return false
end

# `var` can be isolated from equation `e` by DIRECT (linear/rational) algebra, i.e.
# its shift-0 occurrence is not buried inside a transcendental function. Such
# isolations are robust to sequentialize; transcendental ones are kept as a last
# resort (the variable is preferentially left genuine, with its equation a residual
# — the "NKPC-type equations stay targets" rule).
function _qr_direct_isolable(eq_str::AbstractString, var::Symbol)::Bool
    for side in split(eq_str, "="; limit = 2)
        ast = try Meta.parse(strip(String(side))) catch; continue end
        _qr_under_transc(ast, var, false) && return false
    end
    return true
end

# ── DOMAIN-SENSITIVITY (NaN-safety), distinct from isolation-robustness above ────
# A variable whose shift-0 occurrence sits in a DOMAIN-RESTRICTED position must stay
# genuine: a DERIVED value can leave the function's domain mid-Newton (→ NaN/Inf/throw
# into the household block), whereas a genuine search variable is bounded by the
# outer solver. This is a SEPARATE concern from whether the equation is fragile to
# INVERT (handled by `_qr_under_transc`/`_QR_TRANSC_FNS` above, which legitimately
# stays broad — inverting `exp`/`x^2` needs `log`/`sqrt`, fragile, even though
# computing them is domain-safe). Precise rule:
#   • `log`/`ln`/`sqrt`/`log10`/`log2` ALWAYS restrict their argument's domain.
#   • `exp` and `cbrt` are domain-SAFE everywhere (exp never NaNs; cbrt is total on
#     the reals) — they do NOT make their argument domain-sensitive.
#   • `base ^ exp` restricts `base` UNLESS `exp` is a positive-integer literal:
#     `x^2`,`x^3` are total on ℝ (safe); `x^-1`→Inf at 0, `x^α`/`x^0.5`/`x^(1/3)`
#     throw or NaN for negative/zero base (unsafe). Even-vs-odd is irrelevant to
#     domain safety (only to invertibility, which the single-solution check handles).
const _QR_DOMAIN_FNS = Set{Symbol}([:log, :ln, :sqrt, :log10, :log2])
_qr_pos_int_literal(x)::Bool = (x isa Integer && x > 0)

# True if the SHIFT-0 occurrence of `var` sits in a domain-restricted position in `ast`.
# Mirrors `_qr_under_transc`'s shift-0 handling (a `var(±n)` node is opaque), with the
# precise `^` / exp / cbrt rule above.
function _qr_domain_under(ast, var::Symbol, inside::Bool)::Bool
    if ast isa Symbol
        return inside && ast === var
    elseif ast isa Expr && ast.head === :call && ast.args[1] isa Symbol
        head = ast.args[1]::Symbol
        if length(ast.args) == 2 && _qr_int_arg(ast.args[2]) !== nothing
            return false                      # shifted var occurrence — not shift-0
        end
        if head === :^ && length(ast.args) == 3
            base, ex = ast.args[2], ast.args[3]
            base_inside = inside || !_qr_pos_int_literal(ex)   # base unsafe unless exp is a pos-int literal
            _qr_domain_under(base, var, base_inside) && return true
            _qr_domain_under(ex,   var, inside)      && return true   # exponent is an ordinary subexpr
            return false
        end
        now = inside || head ∈ _QR_DOMAIN_FNS
        for a in @view ast.args[2:end]
            _qr_domain_under(a, var, now) && return true
        end
        return false
    elseif ast isa Expr
        for a in ast.args
            _qr_domain_under(a, var, inside) && return true
        end
    end
    return false
end

# `var`'s shift-0 occurrence is in a domain-restricted position somewhere in `eq_str`.
function _qr_domain_sensitive(eq_str::AbstractString, var::Symbol)::Bool
    for side in split(eq_str, "="; limit = 2)
        ast = try Meta.parse(strip(String(side))) catch; continue end
        _qr_domain_under(ast, var, false) && return true
    end
    return false
end

# Collect the SHIFT-0 (same-period) symbols appearing in a parsed RHS AST. A
# `VAR(±n)` occurrence (Expr(:call, :VAR, ±Integer)) is a different-period read and
# is skipped entirely; call heads (operators `+,*,…` and user-function names) are
# not variables and are not collected, but their non-shift arguments are recursed.
# Mirrors expand_x_full's own VAR(±n) convention so the two agree on what is "this
# period". Used to detect same-period cycles among sequential steps.
function _qr_shift0_syms!(acc::Set{Symbol}, expr)::Set{Symbol}
    if expr isa Symbol
        push!(acc, expr)
    elseif expr isa Expr && expr.head == :call
        f = expr.args[1]
        if f isa Symbol && length(expr.args) == 2 && expr.args[2] isa Integer
            return acc                       # VAR(±n): not a same-period read
        end
        for a in expr.args[2:end]
            _qr_shift0_syms!(acc, a)
        end
    end
    return acc
end

# Detect a same-period cycle among the sequential steps. Build the directed graph
# u → w meaning "resolving u(t) needs w(t)" (w another sequential var, shift 0),
# and return ONE variable lying on a cycle (the lexicographically-first member of
# the first cycle found, for determinism) or `nothing` if the sequentialization is
# acyclic. A cycle means `expand_x_full` would hit an unresolvable same-period loop
# (e.g. Y←Taylor needs i, i←IS needs Y), so a member must be promoted to genuine.
function _qr_same_period_cycle(seq_steps::Vector{SequentialStep})::Union{Symbol,Nothing}
    S = Set{Symbol}(s.var for s in seq_steps)
    adj = Dict{Symbol,Vector{Symbol}}()
    for s in seq_steps
        ast  = try Meta.parse(strip(s.rhs_str)) catch; nothing end
        deps = ast === nothing ? Set{Symbol}() : _qr_shift0_syms!(Set{Symbol}(), ast)
        adj[s.var] = sort!(Symbol[w for w in deps if w ∈ S && w != s.var])
    end

    state = Dict{Symbol,Int}()   # absent/0 = white, 1 = gray (on stack), 2 = black
    stack = Symbol[]
    found = Ref{Union{Symbol,Nothing}}(nothing)
    function dfs(u::Symbol)
        found[] === nothing || return
        state[u] = 1; push!(stack, u)
        for w in adj[u]
            found[] === nothing || break
            st = get(state, w, 0)
            if st == 1                       # back edge → cycle from w..u on the stack
                ci = findfirst(==(w), stack)
                found[] = first(sort(stack[ci:end]))
            elseif st == 0
                dfs(w)
            end
        end
        pop!(stack); state[u] = 2
    end
    for v in sort!(collect(S))
        found[] === nothing || break
        get(state, v, 0) == 0 && dfs(v)
    end
    return found[]
end

"""
    build_transition_reduction(spec::ModelSpec) -> TransitionReduction

Transition reduction v2 (shift-weighted quotient graph; supersedes the legacy
flatten-leads + MTK path). Builds the incidence graph from the aggregate equation
strings, classifies the GE loop and the recursions/blocks, tears the dense
household loop with a min vertex cut, and emits closed-form sequential steps for
everything outside the outer/solved core.

The result is memoised per `spec` object (the reduction is a pure function of
the spec): the banner, `get_jacobian`, `solve_transition`, `solve_model` and the
perturbation path all share one computation instead of five. The internal
`_extra_forced` re-entry
(same-period-cycle and zero-pivot promotions) bypasses the cache; the
steady-state-time zero-pivot guard (`_tr_pivot_guard_at_ss!`) may replace the
memoised entry before the Jacobian is built.
"""
function build_transition_reduction(spec::ModelSpec;
            _extra_forced::Set{Symbol} = Set{Symbol}())::TransitionReduction
    isempty(_extra_forced) || return _build_transition_reduction_impl(spec; _extra_forced)
    # The memo lock is held ACROSS the build, so requests run one at a time. The
    # prefetch worker (`get_SteadyStates`) and the Jacobian stage both ask for
    # this spec's reduction; the second now waits for the first and reads its
    # memo. They used to build it side by side, racing in Symbolics (the
    # website's `would break bijectiveness`, 2026-09-25), and a late worker
    # write could replace the entry `_tr_pivot_guard_at_ss!` had just guarded.
    return lock(_TR_CACHE_LOCK) do
        get!(() -> _build_transition_reduction_impl(spec), _TR_CACHE, spec)
    end
end

const _TR_CACHE      = IdDict{Any,TransitionReduction}()
const _TR_CACHE_LOCK = ReentrantLock()

function _build_transition_reduction_impl(spec::ModelSpec;
            _extra_forced::Set{Symbol} = Set{Symbol}())::TransitionReduction
    endog_keys = collect(Symbol, vars_of_type(spec, :endogenous))
    eq_strs    = String[String(eq.text) for eq in spec.equations]
    n          = length(endog_keys)

    _unreduced() = TransitionReduction(copy(endog_keys),
                                       collect(1:length(eq_strs)), SequentialStep[])

    spec.compspec.reduce_transition || return _unreduced()
    if n != length(eq_strs)
        # HX-JAC-NONSQUARE stops the pipeline at the Jacobian; this advisory
        # fires at first derivation (usually the build banner, memoised).
        helix_info(:HX_JAC_NOREDUCE; n_eq = length(eq_strs), n_endog = n)
        return _unreduced()
    end

    hh_inputs = collect(Symbol, spec.hh_agg_inputs)
    g = build_quotient_graph(eq_strs, endog_keys; hh_inputs = hh_inputs)
    m = qr_match(g)
    o = qr_orient(g, m)
    cut, _    = qr_outer_cut(g, m, o)
    dense_set = Set{Int}(v for v in 1:n if m.dense_out[v])

    # Domain-sensitive variables are forced genuine and treated as KNOWN from the
    # start — exactly like the GE cut variables. A variable whose shift-0 occurrence
    # sits inside a transcendental (`log`, `exp`, root, power) in ANY equation must
    # NOT be sequentialized: as a genuine search variable it is bounded by the outer
    # Newton, but DERIVING it lets an intermediate iterate leave the function's domain
    # (e.g. `log(1+π)` in the dividend equation goes NaN once a sequentialized π drops
    # below −1). This is the structural reading of the "NKPC-type equations stay targets" rule (NKPC/Phillips
    # jump variables stay genuine). Removing them BEFORE the residual classification
    # (rather than adding them back afterwards) frees their equations for OTHER
    # variables to sequentialize, so the genuine set stays minimal instead of growing.
    domain_sensitive = Set{Int}(v for v in 1:n
        if any(e -> _qr_domain_sensitive(eq_strs[e], g.vars[v]), 1:n))

    # Variables promoted by the same-period cycle backstop (a re-reduction pass)
    # join the GE cut / domain-sensitive vars as forced-genuine, known from the
    # start — so the offending contemporaneous loop is broken before classification.
    extra_forced = Set{Int}(v for v in 1:n if g.vars[v] ∈ _extra_forced)
    forced  = union(Set{Int}(cut), domain_sensitive, extra_forced)
    removed = union(dense_set, forced)
    resid   = qr_residual_classify(g, m, o, removed)

    # Stage C — DISSOLUTION. A StaticBlock/SolvedBlock of k > 1 members need not be
    # searched as a k-wide Newton: `qr_dissolve` greedily promotes the fewest PIVOT
    # members whose removal turns the rest into one-directional recursions / substitutions
    # (multi-pivot, recursing on residual sub-blocks; an irreducible remainder comes back
    # as `core`, kept wholly genuine — the fallback / future nested banded Newton).
    # Pivots/core stay genuine; the dissolved members fall through to `seq_cands` and are
    # sequentialized below (resolved lazily by `expand_x_full`). Pivots/core of already-
    # dissolved blocks become known for later blocks. RANK {Y,π,i} → pivot π, with Y
    # sequential from the NKPC and i a backward recursion from the Taylor rule → n_g 3→1
    # (validated: reduced≡full solve at rel 3e-16).
    #
    # EMISSION PINNING: each dissolved member is recorded in `seq_pinned` against the
    # equation the classifier matched it to (`m.var_to_eq`). The emission below isolates
    # it from EXACTLY that equation, so contention among the free sequential candidates
    # can never displace a dissolved member onto a different equation (which could
    # re-introduce a same-period cycle `expand_x_full` cannot resolve).
    block_genuine   = Set{Int}()
    seq_pinned      = Dict{Int,Int}()       # dissolved var → its quotient-matched equation
    dissolved_known = copy(removed)
    for c in resid
        (c.btype == QR_STATIC || c.btype == QR_SOLVED) || continue
        pivots, core = qr_dissolve(g, m, o, c, dissolved_known)
        kept = union(Set{Int}(pivots), Set{Int}(core))
        isempty(kept) && (kept = Set{Int}(c.members))   # safety: keep whole block genuine
        union!(block_genuine, kept)
        union!(dissolved_known, kept)
        for v in c.members
            v ∈ kept && continue
            me = m.var_to_eq[v]
            (me != 0 && !g.dense_eq[me]) && (seq_pinned[v] = me)
        end
    end

    genuine_core = union(forced, block_genuine)

    # Sequential candidates: everything not forced genuine. Each must be isolated
    # from a NON-sigma equation (sigma `out = Σ(target)` equations are forced GE
    # residuals/targets — never substitutions). A var may be isolatable from several
    # equations (e.g. a dense output `A` from `A = B` even though it is quotient-
    # matched to its sigma def); we take a MAXIMUM matching of sequential vars to
    # isolation equations so as few vars as possible are promoted to genuine. The
    # var's own quotient-matched equation is tried first (the structurally natural
    # home), so well-posed models keep the obvious assignment.
    sigma_eq  = Set{Int}(e for e in 1:n if g.dense_eq[e])
    nonsigma  = Int[e for e in 1:n if e ∉ sigma_eq]
    seq_cands = Int[v for v in 1:n if v ∉ genuine_core]

    iso_cache = Dict{Tuple{Int,Symbol},Union{String,Nothing}}()
    var_eq    = Dict{Int,Int}(); eq_var = Dict{Int,Int}()

    # PIN PASS: dissolved block members are isolated from EXACTLY the equation the
    # dissolution certified (their quotient match `m.var_to_eq`), and those equations
    # are locked out of the free matching below — so contention can never displace a
    # dissolved member onto a different equation and re-introduce a same-period cycle.
    #
    # If a pinned equation is NOT isolable for its variable, the dissolution's
    # sequential guarantee is void: the certified equation cannot carry the member,
    # and that only happens when the member is buried in an opaque / non-invertible
    # term — most importantly an inline USER FUNCTION (e.g. a function φ(a), or a
    # user-defined nkpc_slope(Y)). Such a member must be FORCED GENUINE, not handed to the
    # free matching: the matcher is blind to contemporaneous cycles and can hand it a
    # cyclic home (Y←Taylor needs i, i←IS needs Y) that expand_x_full cannot resolve.
    pinned_eqs   = Set{Int}()
    pin_promoted = Set{Int}()
    for (v, e) in seq_pinned
        if _qr_isolate(eq_strs, e, g.vars[v], iso_cache) === nothing
            helix_warn(:HX_JAC_NOISOLATE; v = g.vars[v])
            push!(pin_promoted, v)
            continue
        end
        var_eq[v] = e; eq_var[e] = v; push!(pinned_eqs, e)
    end

    # Move the force-genuine promotions out of the candidate pool before matching.
    if !isempty(pin_promoted)
        genuine_core = union(genuine_core, pin_promoted)
        filter!(v -> v ∉ pin_promoted, seq_cands)
    end

    # Per (non-pinned) seq candidate, split isolation equations into DIRECT (robust,
    # linear/rational) and TRANSCENDENTAL (fragile exp/log inversion). The matched
    # equation is tried first within each class as the structurally natural home.
    # Pinned equations are excluded so no free candidate can claim them.
    cand_dir  = Dict{Int,Vector{Int}}()   # direct isolation equations
    cand_all  = Dict{Int,Vector{Int}}()   # direct + transcendental fallback
    for v in seq_cands
        haskey(var_eq, v) && continue       # pinned — already assigned
        vs   = g.vars[v]
        me   = m.var_to_eq[v]
        order = Int[]
        (me != 0 && me ∉ sigma_eq && me ∉ pinned_eqs) && push!(order, me)
        append!(order, (e for e in nonsigma if e != me && e ∉ pinned_eqs))
        dir = Int[]; all = Int[]
        for e in order
            _qr_isolate(eq_strs, e, vs, iso_cache) === nothing && continue
            push!(all, e)
            _qr_direct_isolable(eq_strs[e], vs) && push!(dir, e)
        end
        cand_dir[v] = dir; cand_all[v] = all
    end

    # Two-pass maximum matching: pass 1 uses only DIRECT isolation edges, so a
    # variable that can be isolated directly from an equation claims it ahead of a
    # variable that could only invert that equation transcendentally (e.g. the
    # wage from the NKPC, leaving inflation π genuine with the NKPC as its residual).
    # Pass 2 extends still-unmatched candidates with transcendental fallbacks.
    function _aug(v::Int, vis::Set{Int})::Bool      # augmenting over DIRECT edges only
        for e in cand_dir[v]
            e ∈ vis && continue
            push!(vis, e)
            prev = get(eq_var, e, 0)
            if prev == 0 || _aug(prev, vis)
                var_eq[v] = e; eq_var[e] = v; return true
            end
        end
        return false
    end
    for v in seq_cands; haskey(var_eq, v) || _aug(v, Set{Int}()); end   # pass 1: maximum direct match
    # Pass 2 is GREEDY (no displacement): a still-unmatched candidate may claim a
    # genuinely-free transcendental equation, but never displaces a direct match
    # back onto a fragile inversion. So when the NKPC is already taken (directly) by
    # the wage, inflation π stays GENUINE with the NKPC as its residual.
    for v in seq_cands
        haskey(var_eq, v) && continue
        for e in cand_all[v]
            haskey(eq_var, e) && continue
            var_eq[v] = e; eq_var[e] = v; break
        end
    end

    promoted    = Set{Int}(v for v in seq_cands if !haskey(var_eq, v))
    genuine_idx = union(genuine_core, promoted)

    seq_steps = SequentialStep[]
    for v in seq_cands
        haskey(var_eq, v) || continue
        e = var_eq[v]
        push!(seq_steps, SequentialStep(g.vars[v], e, iso_cache[(e, g.vars[v])]::String))
    end

    genuine_vars = Symbol[g.vars[v] for v in 1:n if v ∈ genuine_idx]
    consumed     = Set{Int}(values(var_eq))
    targets      = sort(Int[e for e in 1:n if e ∉ consumed])

    @assert length(genuine_vars) == length(targets) "quotient reduction non-square: " *
            "$(length(genuine_vars)) genuine vs $(length(targets)) targets " *
            "(model '$(spec.name)')"

    # SAME-PERIOD CYCLE BACKSTOP. A valid bipartite var↔eq matching can still place
    # two sequential vars in a contemporaneous loop (u←eqᵤ needs w(t), w←eq_w needs
    # u(t)) that `expand_x_full` cannot unroll. The pin pass above pre-empts the common
    # cause (an opaque term breaking isolability of a dissolved member), but any
    # residual cycle from the free matching is caught here: promote one cycle member
    # to forced-genuine and re-reduce. The forced set grows by one each pass over a
    # finite variable set, so the recursion terminates.
    cyc = _qr_same_period_cycle(seq_steps)
    if cyc !== nothing && cyc ∉ _extra_forced
        helix_warn(:HX_JAC_SEQCYCLE; v = cyc)
        return build_transition_reduction(spec;
                   _extra_forced = union(_extra_forced, Set{Symbol}([cyc])))
    end

    # ZERO-PIVOT GUARD at the steady-state reference point (see the block above
    # `_qr_pivot_degenerate`). A step whose inversion coefficient vanishes there
    # is promoted to forced-genuine and the reduction re-derived, one promotion
    # per pass; the forced set grows over a finite variable set, so it ends.
    ref_vals, ref_scope = _tr_reference_point(spec)
    deg = _tr_degenerate_steps(seq_steps, eq_strs, ref_vals, ref_scope, _tr_var_set(spec))
    filter!(d -> d.var ∉ _extra_forced, deg)
    if !isempty(deg)
        d = first(deg)
        helix_warn(:HX_JAC_PIVOT_ZERO; v = d.var, eq = d.eq, why = _qr_why_text(d.why),
                   at = "reference point")
        return build_transition_reduction(spec;
                   _extra_forced = union(_extra_forced, Set{Symbol}([d.var])))
    end

    return TransitionReduction(genuine_vars, targets, seq_steps)
end


"""
    quotient_reduction_report(spec::ModelSpec) -> QRReduction

Run the quotient pipeline and return a structured diagnostic view (cut size, outer
unknowns, per-block classification, recursions, sequential steps) WITHOUT requiring
the compiled EGM block — intended for fast inspection via
`build_model_from_yaml(yaml; skip_compilation=true)`.
"""
function quotient_reduction_report(spec::ModelSpec)::QRReduction
    endog_keys = collect(Symbol, vars_of_type(spec, :endogenous))
    eq_strs    = String[String(eq.text) for eq in spec.equations]
    n          = length(endog_keys)
    hh_inputs  = collect(Symbol, spec.hh_agg_inputs)
    g = build_quotient_graph(eq_strs, endog_keys; hh_inputs = hh_inputs)
    m = qr_match(g); o = qr_orient(g, m)
    cut, flow = qr_outer_cut(g, m, o)
    dense_set = Set{Int}(v for v in 1:n if m.dense_out[v])
    # Mirror build_transition_reduction's removed set (dense ∪ cut ∪ domain-sensitive)
    # so the reported residual blocks match what the reduction actually uses.
    domain = Set{Int}(v for v in 1:n
        if any(e -> _qr_domain_sensitive(eq_strs[e], g.vars[v]), 1:n))
    resid  = qr_residual_classify(g, m, o, union(dense_set, Set{Int}(cut), domain))
    blocks = Tuple{QRBlockType,Vector{Symbol}}[]
    recs   = Tuple{Symbol,QRBlockType}[]
    for c in resid
        names = Symbol[g.vars[v] for v in c.members]
        if c.btype == QR_STATIC || c.btype == QR_SOLVED
            push!(blocks, (c.btype, names))
        elseif c.btype == QR_BACKWARD || c.btype == QR_FORWARD
            for nm in names; push!(recs, (nm, c.btype)); end
        end
    end
    tr  = build_transition_reduction(spec)
    seq = Tuple{Symbol,Int,String}[(s.var, s.eq_idx, s.rhs_str) for s in tr.sequential_steps]
    return QRReduction(flow, tr.genuine_var_keys, tr.genuine_eq_indices, seq, blocks, recs)
end
