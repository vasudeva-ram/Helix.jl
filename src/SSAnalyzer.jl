# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ─────────────────────────────────────────────────────────────────────────────
# SSAnalyzer.jl — compile-time structural analysis of the steady-state system
#
# Reduces the steady-state search to its irreducible minimum by:
#   1. Removing variables pinned by ss_spec.fixed from the search
#   2. Assigning equations to free endogenous variables via bipartite matching
#   3. Ordering sequentially-solvable variables via SCC topological sort
#   4. Exposing only the truly simultaneous (irreducible) system to LM
#
# Public entry points:
#   SSStructure         — result struct; attached to ModelSpec at parse time
#   analyze_ss_structure — ModelSpec + SteadyStateSpec → SSStructure
#   eval_sequential!     — evaluate all sequential steps into a pre-allocated
#                          variable-value dict (called inside each LM iteration)
# ─────────────────────────────────────────────────────────────────────────────


# ─────────────────────────────────────────────────────────────────────────────
# Note: SequentialStep and SSStructure are defined in GeneralStructures.jl so
# that ModelSpec can carry them as typed fields.
# ─────────────────────────────────────────────────────────────────────────────
# _register_opaque — opaque registered-symbolic proxy for OpaqueBlock nodes
#
# General registry for every kind of opaque node (household aggregates and user
# runtime functions today; auto-solved blocks are not built). The household
# front-end `_register_hh_opaque` is a thin caller. It underpins the `OpaqueBlock`
# abstraction.
# ─────────────────────────────────────────────────────────────────────────────

# Cache: (function-name, arity) → registered Function. Re-registration of the same
# pair is a no-op; this avoids redundant `@register_symbolic` work across repeat
# `build_model` calls in a single session.
const _OPAQUE_REGISTRY = Dict{Tuple{Symbol,Int}, Function}()

# Names whose arity-free `promote_symtype(::typeof(fn), args...) = Real` method is
# already defined. One function serves every arity of a name (`HH_c` with 3 inputs
# in one model, 5 in another), so the method is defined once per NAME: defining it
# again overwrote an identical method, which moved the world age at run time and
# is an error while Helix precompiles (2026-11-02, perf/precompile-workload).
const _OPAQUE_SYMTYPE_DEFINED = Set{Symbol}()

"""
    _register_opaque(name::Symbol, arity::Int; kind="opaque block",
                     symbolic_wrappers=true) -> Function

Define a stub function `name(x1, …, xN)` that errors if invoked at runtime, then
make it usable as an opaque (non-simplifiable, non-invertible) symbolic operation.
This is the shell that lets MTK match an [`OpaqueBlock`]'s definition equation
but reduce *around* it without ever inverting it.

`symbolic_wrappers=true` (default) registers via `Symbolics.@register_symbolic`,
which generates a dispatch wrapper for **every symbolic/non-symbolic argument
combination — 2^N − 1 method definitions**. Measured: 2.8 s at
arity 6, 34.9 s at arity 8, **250.7 s at arity 9**, per name, superexponential.
That buys exactly one thing: `name(::Num, …)` calls work. Callers that construct
the opaque `Term` themselves (the household Σ-proxies — arity = #proxy_inputs,
which GROWS with model richness) pass `symbolic_wrappers=false`, which instead
defines the single `promote_symtype` method SymbolicUtils needs to re-derive the
term's type when `substitute`/`maketerm` rebuilds it. The resulting term is
structurally identical (`Term{Real}(fn, args)` is precisely what the generated
wrappers construct) — only the never-used dispatch surface is skipped.

`kind` is woven into the runtime error message so a leaked proxy reports against
the right feature (e.g. "household-aggregate proxy", "auto-solved block").

Returns the cached function on subsequent calls with the same `(name, arity)`.

Runs under `_SYMBOLIC_LOCK`: the registry check-then-write and the
`@register_symbolic` method definitions are shared state, and the parser
(`_register_user_fn`) calls this outside the structural analysis's locks.
"""
_register_opaque(name::Symbol, arity::Int; kind::AbstractString = "opaque block",
                 symbolic_wrappers::Bool = true)::Function =
    _with_symbolic_lock(() -> _register_opaque_impl(name, arity; kind, symbolic_wrappers))

function _register_opaque_impl(name::Symbol, arity::Int; kind::AbstractString,
                               symbolic_wrappers::Bool)::Function
    key = (name, arity)
    haskey(_OPAQUE_REGISTRY, key) && return _OPAQUE_REGISTRY[key]

    arg_syms = [Symbol("x", i) for i in 1:arity]
    call_expr = Expr(:call, name, arg_syms...)

    err_msg = "Helix: opaque $(kind) proxy '$(name)' was called at " *
              "runtime. This function is structural-analysis scaffolding only — " *
              "the actual value comes from the block's solver, not " *
              "from invoking this proxy. Reaching this error means MTK leaked " *
              "the proxy into a runtime equation; please report as a bug."
    fn_def = Expr(:function, call_expr, Expr(:call, :error, err_msg))
    # Capture the function value from `Core.eval` directly (evaluating a function
    # definition expression returns the function). Avoids a follow-up
    # `getfield(@__MODULE__, name)`, which would access the freshly-created
    # binding from the caller's older world age — triggering Julia 1.12's
    # "access to binding in a world prior to its definition" warning.
    fn = Core.eval(@__MODULE__, fn_def) :: Function

    if symbolic_wrappers
        reg_expr = Expr(:macrocall,
                        GlobalRef(Symbolics, Symbol("@register_symbolic")),
                        LineNumberNode(0, :SSAnalyzer),
                        call_expr)
        Core.eval(@__MODULE__, reg_expr)
    else
        # One method instead of 2^N − 1: symtype of a rebuilt `fn(...)` term is
        # Real. Callers construct the term via `_opaque_term` — never by calling
        # `fn` on symbolic arguments (the stub would raise its scaffold error).
        if !(name in _OPAQUE_SYMTYPE_DEFINED)
            Core.eval(@__MODULE__,
                      :($(GlobalRef(Symbolics.SymbolicUtils, :promote_symtype))(
                            ::typeof($fn), args...) = Real))
            push!(_OPAQUE_SYMTYPE_DEFINED, name)
        end
    end

    _OPAQUE_REGISTRY[key] = fn
    return fn
end

"""
    _opaque_term(fn::Function, args) -> Symbolics.Num

Construct the opaque symbolic call `fn(args…)` directly — the exact
`Term{Real}(fn, args)` the `@register_symbolic` wrappers would have built — for
proxies registered with `symbolic_wrappers=false`.
"""
_opaque_term(fn::Function, args) =
    Symbolics.wrap(Symbolics.SymbolicUtils.Term{Real}(
        fn, Any[Symbolics.unwrap(a) for a in args]))

"""
    _register_hh_opaque(name::Symbol, arity::Int) -> Function

Household front-end of [`_register_opaque`]. Each het aggregate `Σ(hk)` gets its
own `HH_<hk>` registered symbol whose definition equation `_Σ_hk ~ HH_<hk>(inputs…)`
records the input dependence in a single equation MTK can match but cannot
algebraically invert. Thin caller — kept so the household call site reads in
domain terms; the general machinery lives in `_register_opaque`.
"""
_register_hh_opaque(name::Symbol, arity::Int)::Function =
    _register_opaque(name, arity; kind = "household-aggregate",
                     symbolic_wrappers = false)

"""
    _household_opaque_block(hk::Symbol, proxy_inputs::Vector{Symbol}) -> OpaqueBlock

Build the [`OpaqueBlock`] describing the household Σ-aggregate for het key `hk`:
the registered `HH_<hk>` symbol, its inputs (the household-read aggregates and
calibrated params, contemporaneous), its single scalar output `_Σ_hk`, and the
`:household` origin. `evaluator` is the registered symbolic stub at this stage
(the real EGM solve lives in `ForwardIteration`); unifying the runtime evaluator
onto this field is a later stage. `diff` is `ad_through` (the household block is
differentiated by the household Jacobian's own construction, not the IFT path).
"""
function _household_opaque_block(hk::Symbol, proxy_inputs::Vector{Symbol})::OpaqueBlock
    fn_sym = Symbol("HH_", hk)
    fn     = _register_hh_opaque(fn_sym, length(proxy_inputs))
    return OpaqueBlock(fn_sym,
                       [InputRef(inp, 0) for inp in proxy_inputs],
                       [OutputSpec(Symbol("_Σ_$(hk)"), :scalar)],
                       fn,
                       ad_through,
                       :household)
end


# ─────────────────────────────────────────────────────────────────────────────
# User-runtime-function registries.
#
# An inline user function `f(args…)` in an aggregate equation is represented to MTK
# by a DISTINCT registered-symbolic proxy `ufproxy_f` (a clean name, never the
# user's `f`, so MTK's `structural_simplify`/`observed` output round-trips cleanly).
# Two lookups, populated at parse time by `_register_user_fn`:
#   • `_USER_FN_PROXY_OF[(f, n)]` = `ufproxy_f`  — used by `_ast_to_sym` to emit the
#     opaque symbolic call MTK reduces around.
#   • `_USER_FN_NAME_OF[ufproxy_f]` = `f`        — used by `_sym_to_str` to translate
#     MTK's output back to the user's name (alongside the lag/lead back-map).
# Both hold names only — the proxy is a body-free stub — so every model may share
# them. The real callable is NOT kept here: it goes into the table of the build in
# progress (`ModelNamespace.fns`, stored on the model as
# `compiled_functions.user_fns`), and every evaluator reads it from the
# `RuntimeScope` it is given. A process-wide name → body table made a model run
# whichever body the latest build had registered under that name (until
# 2026-09-28).
# ─────────────────────────────────────────────────────────────────────────────
const _USER_FN_PROXY_OF = Dict{Tuple{Symbol,Int}, Symbol}()
const _USER_FN_NAME_OF  = Dict{Symbol, Symbol}()

"""
    _register_user_fn(name::Symbol, arity::Int, real_fn::Function) -> Symbol

Register the opaque proxy for an inline user runtime function and record the two
name lookups above; put `real_fn` in the table of the build in progress. Returns
the proxy symbol. Idempotent across repeat `build_model`s.
"""
function _register_user_fn(name::Symbol, arity::Int, real_fn::Function)::Symbol
    ns = _BUILD_NS[]
    ns === nothing &&
        error("internal: user function `$name` registered outside a model build")
    proxy = Symbol("ufproxy_", name)
    # Under `_SYMBOLIC_LOCK`: the locked isolation oracles read these tables.
    _with_symbolic_lock() do
        _register_opaque(proxy, arity; kind = "user-runtime")
        _USER_FN_PROXY_OF[(name, arity)] = proxy
        _USER_FN_NAME_OF[proxy]          = name
    end
    ns.fns[name] = real_fn
    return proxy
end


# ─────────────────────────────────────────────────────────────────────────────
# _max_bipartite_match — rectangular augmenting-path matching
# ─────────────────────────────────────────────────────────────────────────────

"""
    _max_bipartite_match_rows(A::Matrix{Bool}, order::Vector{Int})
        -> (var_to_eq::Vector{Int}, eq_to_var::Vector{Int})

Maximum bipartite matching that augments from the EQUATIONS, visiting them in
`order`, rather than from the variables. Same maximum-matching guarantee; what
changes is which equations end up unmatched when the system is tall.

An augmenting path never unmatches a vertex that is already matched, so an
equation early in `order` gets first claim on the variables and keeps it. The
tall-system drop uses this to steer the slack: it puts the equations it is NOT
allowed to drop first, so the unmatched rows it is left with are the droppable
ones. Matching from the variables instead (`_max_bipartite_match`) leaves the
choice to incidence-matrix row order, which on a heterogeneous model parks the
slack on a Σ-scaffolding row the drop must not touch.
"""
function _max_bipartite_match_rows(A::Matrix{Bool}, order::Vector{Int})
    n_eq, n_var = size(A)
    var_to_eq = fill(0, n_var)
    eq_to_var = fill(0, n_eq)

    function _augment(eq_i::Int, visited::Vector{Bool})::Bool
        for var_j in 1:n_var
            A[eq_i, var_j] || continue
            visited[var_j]  && continue
            visited[var_j]   = true
            curr_eq = var_to_eq[var_j]
            if curr_eq == 0 || _augment(curr_eq, visited)
                var_to_eq[var_j] = eq_i
                eq_to_var[eq_i]  = var_j
                return true
            end
        end
        return false
    end

    for eq_i in order
        eq_to_var[eq_i] == 0 || continue
        _augment(eq_i, fill(false, n_var))
    end
    return var_to_eq, eq_to_var
end


"""
    _tall_drop_point(ref_point, unknowns) -> Dict{Symbol,Float64}

The point at which `_tall_drop_numeric` evaluates the Jacobian: the solver's
reference point (pins, guesses, parameters), with every unknown moved by about
one percent. A guess often sits where a derivative vanishes by coincidence
(`π = 0` zeroes the derivative of `log(1 + π)^2`), and such a zero could make an
informative equation look redundant. A redundancy that comes from the model's
structure holds at every point, so moving off the guesses loses nothing. The
moves are deterministic (no random number generator), so the choice of dropped
equations is reproducible.
"""
function _tall_drop_point(ref_point::AbstractDict{Symbol,Float64},
                          unknowns::Vector{Symbol})
    vals = Dict{Symbol, Float64}(ref_point)
    for (i, u) in enumerate(unknowns)
        base = get(ref_point, u, 1.0)
        s    = 2 * mod(0.7548776662466927 * i, 1.0) - 1      # in (-1, 1)
        vals[u] = base + 0.01 * (abs(base) + 0.1) * s
    end
    return vals
end


"""
    _tall_drop_numeric(resid, unknowns, incidence, candidates, evaluable, sv,
                       vals, n_drop) -> Union{Vector{Int}, Nothing}

Choose the `n_drop` equations of a tall steady-state system to set aside from
the reduction, by their values rather than their structure. The reduction needs
a square system, and it is well-posed only if the kept equations determine
every unknown: the kept rows of the Jacobian must have full column rank. A
maximum matching (the historical choice) guarantees only that every unknown
APPEARS in a kept equation; on the NK2 calibration file in the
agents-in-markets layout it kept equations that determined only a combination
of τ and ω. The rows to KEEP are chosen, and the rest set aside. Starting from the
rows that may not be set aside (the Σ scaffolding), each step adds the
candidate with the largest component orthogonal to the rows already kept —
pivoted QR on the rows of the Jacobian — until the kept rows have full column
rank. A row that only repeats others (an identity: the Taylor rule and the
Fisher equation both reduce to `i = r_ss` once π and r are pinned) adds
nothing once its twin is in, so it is never kept; an equation that carries
information is taken early. The first version removed, instead, the first
candidates whose removal kept the rank; but at a generic point almost any row
can go without losing rank, so the candidate ORDER decided, and on the legacy
NK2 calibration file it set aside the household budget constraint (the
second phase of `find_ss` repaired it). The tier preference now only breaks
ties: among rows that add the same amount, a row that does not mention a pin
is kept first.

`resid[r]` is equation r's residual (lhs − rhs), `incidence` its sparsity,
`candidates` the rows that may be set aside, in order of preference to set
aside (first = set aside first), `evaluable[r]` whether row r may be
differentiated (the Σ scaffolding rows hold opaque household proxies that
must never be called), and `vals` the point (`_tall_drop_point`). An entry
that cannot be evaluated (a scaffolding row, a user function without a
derivative rule) takes a generic value on the incidence pattern. Rows are
scaled to unit length, so the choice does not depend on how an equation
happens to be written.

Returns `nothing` when the kept rows cannot reach full column rank, or when
the rows that must be kept are dependent among themselves (so more than `n_u`
rows would stay); the caller then keeps the structural choice. Either way
`find_ss` checks the set-aside equations at the steady state it finds and
searches with them when they fail (`_find_ss_phases`), so this choice affects
how well-posed the reduction is, not the answer.
"""
function _tall_drop_numeric(resid::AbstractVector, unknowns::Vector{Symbol},
                            incidence::Matrix{Bool}, candidates::Vector{Int},
                            evaluable::AbstractVector{Bool},
                            sv::AbstractDict{Symbol}, vals::AbstractDict{Symbol,Float64},
                            n_drop::Int)
    n_e, n_u = size(incidence)
    # The substitution: unknowns first, then every other named symbol. A
    # `STEADY(var)` alias shares its target's Symbolics object, so the target's
    # (moved) value must win; `haskey` keeps the first assignment.
    subs = Dict{Any, Float64}()
    for u in unknowns
        haskey(sv, u) && (subs[sv[u]] = vals[u])
    end
    for k in sort!(collect(keys(sv)))
        v = get(vals, k, nothing)
        v === nothing && continue
        haskey(subs, sv[k]) || (subs[sv[k]] = v)
    end
    unk_syms = [sv[u] for u in unknowns]
    generic(r, c) = 0.5 + mod(0.6180339887498949 * (131 * r + 17 * c), 1.0)

    J = zeros(Float64, n_e, n_u)
    for r in 1:n_e
        for c in 1:n_u
            incidence[r, c] || continue
            x = NaN
            if evaluable[r]
                v = try
                    d = Symbolics.derivative(resid[r], unk_syms[c])
                    Symbolics.value(Symbolics.substitute(d, subs))
                catch e
                    _is_cancelled(e) && rethrow()
                    nothing
                end
                v isa Real && (x = Float64(v))
            end
            J[r, c] = isfinite(x) ? x : generic(r, c)
        end
        nr = norm(@view J[r, :])
        nr > 0 && (J[r, :] ./= nr)
    end

    # Pivoted QR on the rows: `Q` holds an orthonormal basis of the kept rows.
    Q    = zeros(Float64, n_u, 0)
    keep = Int[]
    tol  = 1e-8
    add!(r, v) = (push!(keep, r); Q = hcat(Q, v ./ norm(v)))
    # Component orthogonal to the kept rows; projected twice, because one pass of
    # Gram–Schmidt loses orthogonality on nearly dependent rows.
    orth(x) = (y = x .- Q * (Q' * x); y .- Q * (Q' * y))
    cand_set  = Set(candidates)
    must_keep = [r for r in 1:n_e if r ∉ cand_set]
    for r in must_keep                       # rows that may not be set aside
        v = orth(J[r, :])
        norm(v) > tol || return nothing      # dependent among themselves
        add!(r, v)
    end
    # Preference to KEEP: the reverse of the preference to set aside.
    pref = Dict(r => k for (k, r) in enumerate(reverse(candidates)))
    pool = copy(candidates)
    while size(Q, 2) < n_u
        isempty(pool) && return nothing
        res  = [orth(J[r, :]) for r in pool]
        nrm  = norm.(res)
        best = maximum(nrm)
        best > tol || return nothing         # cannot reach full column rank
        ties = [k for k in eachindex(pool) if nrm[k] >= (1 - 1e-9) * best]
        k    = ties[argmin([pref[pool[t]] for t in ties])]
        add!(pool[k], res[k])
        deleteat!(pool, k)
    end
    length(keep) == n_e - n_drop || return nothing
    return sort!(pool)
end


"""
    _max_bipartite_match(A::Matrix{Bool})
        -> (var_to_eq::Vector{Int}, eq_to_var::Vector{Int})

Maximum bipartite matching on a rectangular `(n_eq × n_var)` incidence matrix
via augmenting paths. Used to assign equations to free endogenous variables.

`var_to_eq[j]` = equation index assigned to variable `j` (0 = unmatched).
`eq_to_var[i]` = variable index assigned to equation `i` (0 = unmatched).
"""
function _max_bipartite_match(A::Matrix{Bool})
    n_eq, n_var = size(A)
    var_to_eq = fill(0, n_var)
    eq_to_var = fill(0, n_eq)

    function _augment(var_j::Int, visited::Vector{Bool})::Bool
        for eq_i in 1:n_eq
            A[eq_i, var_j] || continue
            visited[eq_i]  && continue
            visited[eq_i]   = true
            curr_var = eq_to_var[eq_i]
            if curr_var == 0 || _augment(curr_var, visited)
                eq_to_var[eq_i]  = var_j
                var_to_eq[var_j] = eq_i
                return true
            end
        end
        return false
    end

    for var_j in 1:n_var
        _augment(var_j, fill(false, n_eq))
    end
    return var_to_eq, eq_to_var
end


# ─────────────────────────────────────────────────────────────────────────────
# _try_extract_rhs — attempt to isolate var on one side
#
# Fast path: check if var appears bare on one side (zero cost).
# Symbolics fallback: handles forms like "1 + r = expr" where the variable
# is not the sole token on either side but can still be algebraically isolated.
# Called once per (equation, variable) pair at build_model time only.
# ─────────────────────────────────────────────────────────────────────────────

# Parse a lag/lead integer argument: handles both literal -1 and Expr(:call,:+,1)
function _try_parse_int_arg(arg)::Union{Int, Nothing}
    arg isa Integer && return Int(arg)
    if arg isa Expr && arg.head == :call && length(arg.args) == 2
        op, n = arg.args
        n isa Integer || return nothing
        op == :+ && return  Int(n)
        op == :- && return -Int(n)
    end
    return nothing
end

# Walk a Julia AST, replacing VAR(±N) call-nodes with flat symbols like VAR_m1.
# Mutates back_map: flat_sym => (orig_sym, offset).  Returns the flattened AST.
function _flatten_lagleads!(ast, back_map::Dict{Symbol, Tuple{Symbol, Int}})
    ast isa Number && return ast
    ast isa Symbol && return ast
    ast isa Bool   && return ast
    if ast isa Expr
        if ast.head == :call && ast.args[1] isa Symbol && length(ast.args) == 2
            func   = ast.args[1]::Symbol
            offset = _try_parse_int_arg(ast.args[2])
            if offset !== nothing
                if offset == 0
                    return func                        # VAR(0) ≡ bare VAR
                elseif offset < 0
                    flat = Symbol("$(func)_m$(abs(offset))")
                else
                    flat = Symbol("$(func)_p$(offset)")
                end
                back_map[flat] = (func, offset)
                return flat
            end
        end
        new_args = Any[_flatten_lagleads!(a, back_map) for a in ast.args]
        return Expr(ast.head, new_args...)
    end
    return ast
end

# Collect variable-name symbols from a flattened AST (skips operator symbols).
function _collect_syms_ast!(ast, out::Set{Symbol})
    if ast isa Symbol
        push!(out, ast)
    elseif ast isa Expr
        if ast.head == :call
            foreach(a -> _collect_syms_ast!(a, out), ast.args[2:end])  # skip op name
        else
            foreach(a -> _collect_syms_ast!(a, out), ast.args)
        end
    end
end

# Arithmetic ops supported for Symbolics expression construction.
const _SYM_OPS = Dict{Symbol, Any}(
    :+    => +,    :-    => -,    :*    => *,    :/    => /,    :^    => ^,
    :log  => log,  :ln   => log,  :exp  => exp,
    :sqrt => sqrt, :cbrt => cbrt, :abs  => abs, :sign => sign,
    :log10 => log10, :log2 => log2,
)

# Recursively convert a flattened Julia AST to a Symbolics expression.
# sigma_proxy_map: het_key → proxy Symbolics expression (for embedded Σ(x) substitution).
# Returns nothing for any unsupported node.
function _ast_to_sym(ast, sv::Dict{Symbol, Any},
                     sigma_proxy_map::Dict{Symbol,Any} = Dict{Symbol,Any}())
    ast isa Number && return ast
    ast isa Symbol && return get(sv, ast, nothing)
    ast isa Expr   || return nothing
    ast.head == :call || return nothing
    # Σ(x) — substitute with proxy expression if available
    if ast.args[1] === :Σ && length(ast.args) == 2 && ast.args[2] isa Symbol
        return get(sigma_proxy_map, ast.args[2]::Symbol, nothing)
    end
    # User runtime function: emit its DISTINCT registered @register_symbolic proxy
    # (`ufproxy_<name>`) so the call becomes an opaque (non-invertible) symbolic term
    # MTK can reduce around. `_sym_to_str` translates the proxy back to the user's
    # name on the way out. `invokelatest` because the proxy was registered in a newer
    # world age than this (compiled) caller.
    if ast.args[1] isa Symbol
        uf_key = (ast.args[1]::Symbol, length(ast.args) - 1)
        if haskey(_USER_FN_PROXY_OF, uf_key)
            proxy_fn = _OPAQUE_REGISTRY[(_USER_FN_PROXY_OF[uf_key], uf_key[2])]
            uf_args  = [_ast_to_sym(a, sv, sigma_proxy_map) for a in ast.args[2:end]]
            any(isnothing, uf_args) && return nothing
            return Base.invokelatest(proxy_fn, uf_args...)
        end
    end
    fn = get(_SYM_OPS, ast.args[1], nothing)
    fn === nothing && return nothing
    args = [_ast_to_sym(a, sv, sigma_proxy_map) for a in ast.args[2:end]]
    any(isnothing, args) && return nothing
    try
        op = ast.args[1]
        if op ∈ (:+, :*) && length(args) > 2
            return reduce(fn, args)                 # fold variadic +/* pairwise
        end
        return fn(args...)
    catch e
        _pass_stop(e)
        return nothing
    end
end

# Symbolics-backed RHS extractor.  Handles forms like "1 + r = expr" that the
# bare-symbol fast path misses.  Preserves lag/lead notation in the output string.
# Held under `_SYMBOLIC_LOCK`: the steady-state reduction, the EGM stage
# reduction and the transition reducer all call it, sometimes from different
# tasks at once (see the lock's comment block in ModelCompilation.jl).
_try_extract_rhs_sym(lhs::AbstractString, rhs::AbstractString, var::Symbol;
                     ss_mode::Bool = false)::Union{String, Nothing} =
    _with_symbolic_lock(() -> _try_extract_rhs_sym_impl(lhs, rhs, var; ss_mode))

function _try_extract_rhs_sym_impl(lhs::AbstractString, rhs::AbstractString, var::Symbol;
                                   ss_mode::Bool = false)::Union{String, Nothing}
    _t0 = time()   # search-cost trace
    lhs_ast = try Meta.parse(lhs) catch; return nothing end
    rhs_ast = try Meta.parse(rhs) catch; return nothing end

    # Steady-state mode: lags/leads ARE the variable (x(+1) ≡ x(-1) ≡ x), exactly
    # as `_eq_to_mtk` already treats them on the MTK path. Handing Symbolics the
    # transition form instead (x_p1 a separate symbol) can turn a one-occurrence
    # isolation into a multi-occurrence non-polynomial grind: the two-asset
    # capital FOC `α·Z(+1)·(N(+1)/K)^(1-α)·mc(+1) - (K(+1)/K - (1-δ)) = …`
    # inverted for K took 463 s and FAILED (no Nemo backend; 2026-08-28 live
    # pass, "reducing size of steady-state system" stuck on the web) — at the
    # steady state K(+1)/K = 1 and K occurs once. In transition mode the
    # offsets stay distinct (they are different unknowns there).
    back_map = Dict{Symbol, Tuple{Symbol, Int}}()
    flat_lhs = ss_mode ? _substitute_lagleads_bare(lhs_ast) : _flatten_lagleads!(lhs_ast, back_map)
    flat_rhs = ss_mode ? _substitute_lagleads_bare(rhs_ast) : _flatten_lagleads!(rhs_ast, back_map)

    syms = Set{Symbol}()
    _collect_syms_ast!(flat_lhs, syms)
    _collect_syms_ast!(flat_rhs, syms)
    delete!(syms, :nothing)

    if var ∉ syms   # var not present at offset 0
        _search_log!(:extract_rhs, :absent, 1, 1, time() - _t0, false; what = string(var))
        return nothing
    end

    sv = Dict{Symbol, Any}(s => Symbolics.variable(s) for s in syms)

    lhs_sym = _ast_to_sym(flat_lhs, sv)
    rhs_sym = _ast_to_sym(flat_rhs, sv)
    (lhs_sym === nothing || rhs_sym === nothing) && return nothing

    var_sym = sv[var]
    _what = "seq-step invert $(var) ⟨$(first(String(lhs), 60)) = $(first(String(rhs), 60))⟩"

    # ── Linear fast path ──────────────────────────────────────────────────────
    # Toggleable (A/B gate style, like `_G1_SKIP_GROEBNERLESS_SYSTEM`): OFF
    # reproduces the pre-linear-pre-step oracle exactly, so plan-level diffs can
    # be attributed to this pre-step vs other changes. Callers must
    # `_clear_extract_rhs_memo!()` after flipping (the memo caches the oracle's
    # answers).
    # `linear_expansion(res, x)` returns `(a, b, islinear)` with `res = a·x + b`
    # and `a`, `b` free of `x` — a cheap affine decomposition. When it holds and
    # `a` is not the literal zero, the unique solution is `x = -b/a`: exact and
    # instant, no `ia_solve` grind (which fails after ~20-90 s on many
    # linear-in-x equations whose COEFFICIENTS it cannot normalize — e.g. the
    # Stage-3 envelope equations, linear in λ under abs/sign-laden χ terms).
    # This is a strictly stronger oracle than symbolic_solve alone, so plan
    # CONTENT can change (denser A_book, longer chains); the F-12 chain guard
    # in `_mtk_structural_analysis_impl` re-validates order + consumption for
    # whatever chain results. A symbolic (non-literal-zero) `a` is accepted —
    # same semantics as symbolic_solve's own closed forms, which also divide by
    # parameter expressions. A literal-zero `a` (x cancelled) falls through to
    # symbolic_solve for exact legacy behavior.
    _t1 = time()
    sols = nothing
    if _LINEAR_EXTRACT_PRE[]
        try
            a, b, islin = Symbolics.linear_expansion(lhs_sym - rhs_sym, var_sym)
            if islin
                av = Symbolics.value(a)
                if !(av isa Number && iszero(av))
                    sols = [-b / a]
                end
            end
        catch e
            _record_symbolic_failure!("seq_step_linear", _what, e)
            _extract_threw!()
        end
        _search_log!(:extract_rhs, :linear_pre, 1, 1, time() - _t1,
                     sols !== nothing; what = _what)
    end

    # ── Reciprocal fast path (2026-12-01) ─────────────────────────────────────
    # The residual may be linear in 1/x without being linear in x: `a + b/x = 0`,
    # as in a Phillips curve with the growth factors `λ(+1)/λ` and `Y(+1)/Y`,
    # whose shift-0 `λ` and `Y` appear only as a denominator. Writing x = 1/u
    # gives `a + b·u`, so u = −a/b and x = −b/a: exact and instant. Without
    # this, such an equation goes to `symbolic_solve` below, which on the
    # Rotemberg Phillips curve of a student's small-open-economy model did not
    # return (stopped after 150 s for λ and for Y; the student waited 15
    # minutes, "the solve hangs before the Jacobian size is printed"). A
    # symbolic call cannot be interrupted, so the remedy is to not make it.
    if sols === nothing && _LINEAR_EXTRACT_PRE[]
        _t1 = time()
        try
            u_sym = Symbolics.variable(:_helix_reciprocal_u)
            res_u = Symbolics.substitute(lhs_sym - rhs_sym, Dict(var_sym => 1 / u_sym))
            c1, c0, islin = Symbolics.linear_expansion(res_u, u_sym)   # res = c1·u + c0
            if islin
                v1, v0 = Symbolics.value(c1), Symbolics.value(c0)
                if !(v1 isa Number && iszero(v1)) && !(v0 isa Number && iszero(v0))
                    sols = [-c1 / c0]
                end
            end
        catch e
            _record_symbolic_failure!("seq_step_reciprocal", _what, e)
            _extract_threw!()
        end
        _search_log!(:extract_rhs, :reciprocal_pre, 1, 1, time() - _t1,
                     sols !== nothing; what = _what)
    end

    if sols === nothing
        # `NullLogger` silences Symbolics' per-call chatter — chiefly the
        # "Nemo is required to properly solve this expression" `@warn`, which
        # `ia_solve` emits for every nonlinear expression it cannot isolate (we have
        # no Nemo backend). It fires once per un-invertible equation, so a real model
        # prints a wall of them at build time. The information is not lost: an
        # un-invertible equation returns `nothing` here and the variable stays a
        # genuine LM unknown (visible in the model summary's LM count), and the
        # `_record_symbolic_failure!` below surfaces it under `set_symbolic_debug!`.
        # Matches the three `symbolic_solve` sites in `ModelCompilation.jl`, which are
        # already wrapped this way.
        _t1 = time()   # search-cost trace: the symbolic_solve is the expensive part
        sols = try
            Logging.with_logger(Logging.NullLogger()) do
                Symbolics.symbolic_solve(lhs_sym - rhs_sym, var_sym)
            end
        catch e
            _record_symbolic_failure!("seq_step", _what, e)
            _extract_threw!()
            _search_log!(:extract_rhs, :symbolic_solve, 1, 1, time() - _t1, false; what = _what)
            return nothing
        end
        _search_log!(:extract_rhs, :symbolic_solve, 1, 1, time() - _t1,
                     !(sols === nothing || isempty(sols)); what = _what)
    end

    # `symbolic_solve` may RETURN `nothing` (no closed form found) rather than throw,
    # so guard before `isempty` — otherwise `isempty(nothing)` errors.
    (sols === nothing || isempty(sols) || length(sols) != 1) && return nothing

    sol_expr = try Symbolics.toexpr(only(sols)) catch; return nothing end
    # Symbolics' own functions (`slog`, `square`, …) as plain ones; an answer
    # outside the real numbers is not an isolation (EquationAnalysis.jl).
    sol_expr = _plain_symbolics_answer(sol_expr)
    sol_expr === nothing && return nothing
    sol_str  = string(sol_expr)

    # Not a closed form (2026-12-01): `symbolic_solve` can return one "solution"
    # that is the unevaluated `roots_of(polynomial)` (a quadratic in the variable,
    # e.g. `ξ·(PiH−1)·PiH = …` for PiH), or one that still carries a temporary
    # symbol of its own in place of an exponent (`C = λ^(1/var"##280")` from
    # `λ = C^(-σa)`). Neither can be evaluated, so neither is an isolation, in
    # either mode (Vasudeva, 2026-12-01).
    #  * Transition: nothing downstream catches it. The zero-pivot guard treats
    #    a step it cannot evaluate as sound; a student's model got
    #    `PiH ← roots_of(…)` as a sequential step.
    #  * Steady state: the F-12 (d) guard demotes a step that does not evaluate,
    #    but only when it has a reference point, only after the answer has taken
    #    an equation in the matching, and with a warning that blames the
    #    calibration. Refusing the answer here leaves the equation to a variable
    #    that can use it (labor-search tutorial: 6 search unknowns, was 7).
    (occursin("roots_of", sol_str) || occursin("var\"#", sol_str)) && return nothing

    # Restore lag/lead notation; sort longest flat names first to avoid
    # prefix collisions (e.g. "π_m10" must not be replaced before "π_m1").
    for (flat, (orig, off)) in sort(collect(back_map);
                                    by  = kv -> length(string(kv.first)),
                                    rev = true)
        lag_str = off < 0 ? "$(orig)($(off))" : "$(orig)(+$(off))"
        sol_str = replace(sol_str, string(flat) => lag_str)
    end

    try Meta.parse(sol_str) catch; return nothing end   # sanity-check parseability
    return sol_str
end

"""
    _try_extract_rhs(eq_str::String, var::Symbol; ss_mode::Bool = false)
        -> Union{String, Nothing}

Given an equation string and the variable assigned to it, attempt to extract
a closed-form RHS expression.

Fast path: succeeds when `var` appears as the sole token on exactly one side.
Symbolics fallback: handles forms like `1 + r = expr` (linear and reciprocal
fast paths first, then `symbolic_solve`).

Returns the RHS string on success, `nothing` otherwise.

`ss_mode = true` treats lags/leads as the bare variable (steady state); the
default keeps them distinct (transition). Memoized on `(eq_str, var, ss_mode)`
content. The
underlying function is pure — a deterministic map from the equation string +
variable name to a RHS string — so the memo returns the IDENTICAL value the
recompute would, by construction. A `nothing` that came from a caught exception
is remembered for the current build only. This is a cache of the same function, NOT a
stronger isolation oracle (a stronger oracle would reshuffle the A_book
matching and change the reduced model — never "improve" the solver here).
Measured motivation: the two-asset A_book presence loop re-runs the same doomed
`symbolic_solve` (invert λ from the same branch-invariant Stage-3 equation) once
per branch at ~28 s each — identical input, identical failure, 4×.

Observable side differences on a hit (both intentional): no `:extract_rhs`
search-log records (the trace measures real work), and `_record_symbolic_failure!`
fires once per distinct input rather than once per call (once per build for a
failure that came from an exception).
"""
function _try_extract_rhs(eq_str::String, var::Symbol; ss_mode::Bool = false)::Union{String, Nothing}
    key = (eq_str, var, ss_mode)   # the two modes are different functions of the string
    build = objectid(_BUILD_NS[])
    @lock _EXTRACT_RHS_MEMO_LK begin
        v = get(_EXTRACT_RHS_MEMO, key, _EXTRACT_RHS_MISS)
        v === _EXTRACT_RHS_MISS || return v
        (build, key...) in _EXTRACT_RHS_THREW && return nothing
    end
    threw = Ref(false)
    val = Base.ScopedValues.with(_EXTRACT_THREW => threw) do
        _try_extract_rhs_impl(eq_str, var; ss_mode)
    end
    @lock _EXTRACT_RHS_MEMO_LK begin
        if threw[] && val === nothing
            # A failure that came from a caught exception is remembered for this
            # build only (2026-11-29, cache review item 7): the oracle threw, which
            # is not proof that the equation cannot be inverted (the Symbolics
            # races of 2026-09 threw once and then worked). Within the build the
            # memo still saves the repeats (a two-asset build asks the same
            # question once per branch, at about 28 s each); the next build asks
            # again.
            length(_EXTRACT_RHS_THREW) < _EXTRACT_RHS_MEMO_MAX &&
                push!(_EXTRACT_RHS_THREW, (build, key...))
        else
            # Size valve: never let a pathological corpus grow the memo unboundedly.
            length(_EXTRACT_RHS_MEMO) < _EXTRACT_RHS_MEMO_MAX &&
                (_EXTRACT_RHS_MEMO[key] = val)
        end
    end
    return val
end

# Set by `_try_extract_rhs` around one call of the oracle; the oracle's `catch`
# blocks mark it. A ScopedValue, so tasks the oracle spawns see it too.
const _EXTRACT_THREW = Base.ScopedValues.ScopedValue{Union{Nothing, Base.RefValue{Bool}}}(nothing)
_extract_threw!() = (f = _EXTRACT_THREW[]; f === nothing || (f[] = true); nothing)
# Failures that came from a caught exception: (build, equation, variable, mode).
const _EXTRACT_RHS_THREW = Set{Tuple{UInt, String, Symbol, Bool}}()

# Sentinel distinguishing "cached nothing" from "not cached".
const _EXTRACT_RHS_MISS     = :__extract_rhs_miss__
const _EXTRACT_RHS_MEMO     = Dict{Tuple{String,Symbol,Bool}, Union{String, Nothing}}()
const _EXTRACT_RHS_MEMO_LK  = ReentrantLock()
const _EXTRACT_RHS_MEMO_MAX = 50_000

# A/B toggle for the linear fast path in `_try_extract_rhs_sym` (see the
# comment there). Flip + `_clear_extract_rhs_memo!()` to reproduce the
# pre-linear-pre-step oracle exactly.
const _LINEAR_EXTRACT_PRE = Ref(true)

"""Clear the `_try_extract_rhs` memo (test hook; content-keyed, never stale otherwise)."""
_clear_extract_rhs_memo!() = @lock _EXTRACT_RHS_MEMO_LK (empty!(_EXTRACT_RHS_THREW); empty!(_EXTRACT_RHS_MEMO))

function _try_extract_rhs_impl(eq_str::String, var::Symbol; ss_mode::Bool = false)::Union{String, Nothing}
    parts = split(eq_str, "="; limit = 2)
    length(parts) == 2 || return nothing
    lhs = strip(String(parts[1]))
    rhs = strip(String(parts[2]))

    try
        lhs_ast = Meta.parse(lhs)
        lhs_ast === var && return rhs   # var = expr
    catch; end

    try
        rhs_ast = Meta.parse(rhs)
        rhs_ast === var && return lhs   # expr = var
    catch; end

    return _try_extract_rhs_sym(lhs, rhs, var; ss_mode)
end


# ─────────────────────────────────────────────────────────────────────────────
# MTK structural analysis — unified pipeline for SS and transition reduction
# ─────────────────────────────────────────────────────────────────────────────

# Test whether a Symbolics expression is identically zero.
# Symbolic simplification first; numerical probe as backstop to guard against
# simplify() leaving a non-zero expression in a zero-looking form or vice versa.
# Used by the redundancy check that identifies convertible equations implicitly
# consumed by the sequential substitutions (so they don't leak into residuals).
function _is_residual_trivial(residual)::Bool
    residual === 0                     && return true
    # A residual in which every name has been substituted away is a number. It is
    # judged with the tolerance of the probe below (1e-8), not by `iszero`: a step's
    # own equation can leave a rounding remainder. In the TANK tutorial with the
    # shares [0.95, 0.05], the step s__S := (S − 0.05·s__H)/0.95 with S = 1 and
    # s__H = 0 leaves 1 − 0.95·fl(1/0.95) = 1.1e-16 in its own equation, which
    # `iszero` kept as an extra residual of the search (HX-SS-CHAIN-MISMATCH, then
    # LM on a tall system; 13 of the shares 0.01, 0.02, …, 0.99; Vasudeva 2026-12-17).
    if residual isa Number
        v = Symbolics.value(residual)    # a Num holds its value; a number is itself
        return v isa Number ? abs(v) <= 1e-8 : iszero(residual)
    end

    # Numeric pre-screen (cheap, PRIMARY test). A residual that is identically zero
    # must vanish at every point, so we probe random points FIRST:
    #   • nonzero at any probe        ⇒ definitely NOT trivial — return false now,
    #     skipping the (sometimes pathologically slow) `simplify(expand=true)`.
    #   • vanishes at every probe      ⇒ trivial (the old code already trusted the
    #     numeric probe as the final authority on true zeros).
    # Only when a probe can't be evaluated to a Number (e.g. residual carries an
    # opaque/registered proxy that won't reduce numerically) do we fall through to
    # the symbolic check. Most convertible eqs are NOT redundant, so the fast exit
    # dominates. This single change is what unblocks tightly-coupled models:
    # there `simplify(expand=true)` took ~1000s on a ~100-node residual that a probe
    # rejects in microseconds.
    free_vars = try
        collect(Symbolics.get_variables(residual))
    catch e
        _pass_stop(e)
        Any[]
    end
    if !isempty(free_vars)
        probe_ok = true
        for _ in 1:8
            subs = Dict(v => 0.5 + 0.5 * rand() for v in free_vars)
            val = try
                Symbolics.value(Symbolics.substitute(residual, subs))
            catch e
                _pass_stop(e)
                probe_ok = false; break
            end
            if !(val isa Number)
                probe_ok = false; break
            end
            abs(Float64(val)) > 1e-8 && return false   # nonzero ⇒ not trivial
        end
        probe_ok && return true   # vanished at every probe ⇒ trivial
        # probe_ok == false ⇒ inconclusive (opaque proxy) → symbolic fallback below
    end

    # Symbolic fallback (only for residuals a probe couldn't evaluate). `expand` is
    # dropped here: it is the source of the pathological blow-up, and omitting it can
    # only yield a false NEGATIVE (an undetected redundancy → the eq stays genuine,
    # which is conservative/correct), never a false positive.
    simplified = try
        Symbolics.simplify(residual)
    catch e
        _pass_stop(e)
        return false
    end
    simplified isa Number && return iszero(simplified)
    return try
        Symbolics.isequal(simplified, 0)
    catch e
        _pass_stop(e)
        false
    end
end

# SS-mode lag/lead substitution: x(-1) → x  (at SS, all lags/leads equal bare var)
function _substitute_lagleads_bare(ast)
    ast isa Number && return ast
    ast isa Symbol && return ast
    ast isa Bool   && return ast
    if ast isa Expr
        if ast.head == :call && ast.args[1] isa Symbol && length(ast.args) == 2
            offset = _try_parse_int_arg(ast.args[2])
            offset !== nothing && return ast.args[1]::Symbol
        end
        return Expr(ast.head, Any[_substitute_lagleads_bare(a) for a in ast.args]...)
    end
    return ast
end

# Convert a Symbolics RHS expression (from MTK observed) back to our string notation.
function _sym_to_str(sym_expr, back_map::Dict{Symbol, Tuple{Symbol, Int}}) :: Union{String, Nothing}
    julia_expr = try Symbolics.toexpr(sym_expr) catch; return nothing end
    julia_expr = _plain_symbolics_answer(julia_expr)
    julia_expr === nothing && return nothing
    raw_str    = string(julia_expr)
    # Translate user-function proxies back to the user's name. MTK serializes the
    # registered operation as `<Mod>.var"#ufproxy_f"()` (a callable wrapper) applied
    # to the args; collapse the WHOLE wrapper straight to the bare `f` so the parsed
    # call head is a plain Symbol the SS / transition-expand evaluators dispatch on.
    # The mangled-wrapper form must be replaced before any bare-name fallback, else
    # the inner `ufproxy_f` token would be rewritten in place and leave `var"#f"()`.
    for (proxy_sym, uname) in _USER_FN_NAME_OF
        ps = string(proxy_sym); un = string(uname)
        for modq in ("Helix.", "Main.", "")
            raw_str = replace(raw_str, modq * "var\"#" * ps * "\"()" => un)  # mangled wrapper
        end
        for modq in ("Helix.", "Main.", "")
            raw_str = replace(raw_str, modq * ps => un)                       # clean fallback
        end
    end
    for (flat, (orig, off)) in sort(collect(back_map);
                                    by = kv -> length(string(kv.first)), rev = true)
        lag_str = off < 0 ? "$(orig)($(off))" : "$(orig)(+$(off))"
        raw_str = replace(raw_str, string(flat) => lag_str)
    end
    try Meta.parse(raw_str) catch; return nothing end
    return raw_str
end

# Detect a Σ(x) = rhs equation; return (aggregate_name, rhs_str) or nothing.
function _parse_sigma_eq(eq_str::String, het_set::Set{Symbol}) :: Union{Tuple{Symbol,String}, Nothing}
    parts = split(eq_str, "="; limit = 2)
    length(parts) == 2 || return nothing
    lhs_str = strip(String(parts[1]))
    rhs_str = strip(String(parts[2]))
    function sigma_name(s::AbstractString)
        ast = try Meta.parse(s) catch; return nothing end
        (ast isa Expr && ast.head == :call && ast.args[1] === :Σ &&
         length(ast.args) == 2 && ast.args[2] isa Symbol &&
         ast.args[2] ∈ het_set) || return nothing
        return ast.args[2]
    end
    n = sigma_name(lhs_str); n !== nothing && return (n, rhs_str)
    n = sigma_name(rhs_str); n !== nothing && return (n, lhs_str)
    return nothing
end

# Convert one equation string to a symbolic MTK equation.
# ss_mode=true  → lags/leads become bare variables (x(-1) → x).
# ss_mode=false → lags/leads become flat parameter symbols (x(-1) → x_m1).
# sigma_proxy_map substitutes embedded Σ(x) calls with proxy expressions.
function _eq_to_mtk(eq_str::String, sv::Dict{Symbol,Any},
                    back_map::Dict{Symbol,Tuple{Symbol,Int}},
                    ss_mode::Bool,
                    sigma_proxy_map::Dict{Symbol,Any} = Dict{Symbol,Any}()) :: Union{Any, Nothing}
    parts = split(eq_str, "="; limit = 2)
    length(parts) == 2 || return nothing
    lhs_raw = try Meta.parse(strip(String(parts[1]))) catch; return nothing end
    rhs_raw = try Meta.parse(strip(String(parts[2]))) catch; return nothing end
    flat_lhs = ss_mode ? _substitute_lagleads_bare(lhs_raw) : _flatten_lagleads!(lhs_raw, back_map)
    flat_rhs = ss_mode ? _substitute_lagleads_bare(rhs_raw) : _flatten_lagleads!(rhs_raw, back_map)
    # Register new flat lag/lead symbols in sv immediately so _ast_to_sym can resolve them.
    # Required in transition mode where each equation may introduce new lag/lead flat symbols.
    for flat_sym in keys(back_map)
        haskey(sv, flat_sym) || (sv[flat_sym] = Symbolics.variable(flat_sym))
    end
    lhs_sym  = _ast_to_sym(flat_lhs, sv, sigma_proxy_map)
    rhs_sym  = _ast_to_sym(flat_rhs, sv, sigma_proxy_map)
    (lhs_sym === nothing || rhs_sym === nothing) && return nothing

    # MTK form choice:
    # - If LHS is a bare symbol (single variable), use `lhs ~ rhs` form.
    #   This is the natural "this equation defines this variable" hint.
    # - If LHS is a compound expression (e.g. `1 + π_w`, `log(1 + π)`), use
    #   residual form `(lhs - rhs) ~ 0`. MTK's `process_parameter_equations`
    #   rejects compound LHS that contains only parameters (e.g. `1 + π_w`
    #   when π_w is pinned), interpreting it as an ill-formed parameter
    #   dependency. Residual form bypasses that classification — MTK sees
    #   `expression ~ 0` and treats it as a normal residual.
    #
    # For the existing parity tests (KS, OneAsset, LaborSearchHank, NK_RANK),
    # equations with compound LHS are skipped by `_eq_mentions_endog` before
    # reaching here, so this branch isn't exercised — N=1 parity preserved.
    if flat_lhs isa Symbol
        return lhs_sym ~ rhs_sym
    else
        return (lhs_sym - rhs_sym) ~ 0
    end
end

# Check whether an equation string mentions at least one free endogenous unknown.
# Equations involving only known/param symbols are trivially satisfied and
# would cause MTK to error ("LHS of parameter dependency equation must be a
# single parameter") when the LHS is non-trivial (e.g. "1 + r = expr" with r pinned).
function _eq_mentions_endog(eq_str::String, endog_set::Set{Symbol}, ss_mode::Bool) :: Bool
    parts = split(eq_str, "="; limit = 2)
    length(parts) == 2 || return true   # conservative: keep malformed equations
    dummy_map = Dict{Symbol, Tuple{Symbol, Int}}()
    for part_str in parts
        ast  = try Meta.parse(strip(String(part_str))) catch; return true end
        flat = ss_mode ? _substitute_lagleads_bare(ast) : _flatten_lagleads!(ast, dummy_map)
        syms = Set{Symbol}()
        _collect_syms_ast!(flat, syms)
        any(s ∈ endog_set for s in syms) && return true
    end
    return false
end


# ─────────────────────────────────────────────────────────────────────────────
# F-12 sequential-chain validation
#
# `observed(ssys)` is a valid topological order for MTK's OWN RHS choices.
# Whenever a step's RHS is replaced by a YAML inversion (the proxy-contamination
# fallback in `_mtk_structural_analysis_impl`), that guarantee is void: the
# stored RHS may reference variables MTK ordered later. A cycle that reaches
# FORWARD to a not-yet-evaluated symbol throws at runtime (`_eval_ss_expr:
# unknown symbol`); one that closes through an EARLIER-ordered variable
# silently evaluates against a stale value and returns a plausible-but-wrong
# steady state.
#
# The guard enforces the DEFINITION of a valid chain on the exact strings that
# will execute: build the dependency graph over the stored `rhs_str`s, demote
# every SCC of size > 1 (and every self-dependency) to genuine, and order the
# survivors by a topological sort of THAT graph. Demotion is always sound: a
# demoted variable goes back to the outer solver as a genuine unknown and its
# equation stays an LM residual — the reduction gets smaller, never wrong.
# At SS every lag/lead `x(±n)` evaluates to `x` (see `_eval_ss_expr`), so
# references at ANY offset count as dependencies.
#
# The topological sort is Kahn's algorithm with smallest-original-index
# tie-breaking: whenever the incoming order is already valid for the stored
# RHSs (every healthy model), the output order is EXACTLY the incoming order —
# plans stay byte-identical and only change when they had to.
# ─────────────────────────────────────────────────────────────────────────────

# Variables of `var_set` that `step.rhs_str` references, at any lag/lead offset.
function _seq_step_deps(step::SequentialStep, var_set::Set{Symbol})::Set{Symbol}
    ast = try Meta.parse(strip(step.rhs_str)) catch; nothing end
    ast === nothing && return Set{Symbol}()   # unparseable RHS fails loudly at eval time
    back = Dict{Symbol, Tuple{Symbol, Int}}()
    flat = _flatten_lagleads!(ast, back)
    syms = Set{Symbol}()
    _collect_syms_ast!(flat, syms)
    deps = Set{Symbol}()
    for s in syms
        base = haskey(back, s) ? back[s][1] : s
        base ∈ var_set && push!(deps, base)
    end
    return deps
end

"""
    _validate_sequential_chain(steps) -> (ordered::Vector{SequentialStep},
                                          demoted::Vector{SequentialStep})

Validate a candidate sequential chain against its OWN stored RHS strings.
Steps in a dependency cycle (SCC of size > 1, or a self-dependency) are
returned in `demoted`; the survivors are returned in a stable topological
order of the stored-RHS dependency graph (identical to the incoming order
whenever that order was already valid).
"""
function _validate_sequential_chain(steps::Vector{SequentialStep})
    n = length(steps)
    n == 0 && return steps, SequentialStep[]
    var_set = Set{Symbol}(st.var for st in steps)
    idx_of  = Dict{Symbol, Int}(st.var => i for (i, st) in enumerate(steps))
    g   = SimpleDiGraph(n)                 # edge j → i: step j must evaluate before step i
    bad = Set{Int}()
    for (i, st) in enumerate(steps)
        for d in _seq_step_deps(st, var_set)
            j = idx_of[d]
            j == i ? push!(bad, i) : add_edge!(g, j, i)
        end
    end
    for c in strongly_connected_components(g)
        length(c) > 1 && union!(bad, c)
    end
    if isempty(bad)
        # Stable Kahn: pop the smallest-index ready node. If the incoming order
        # is already topological, node k+1's deps ⊆ {1..k} at every step, so the
        # output reproduces the incoming order exactly.
        indeg = [length(inneighbors(g, v)) for v in 1:n]
        ready = sort([v for v in 1:n if indeg[v] == 0])
        order = Int[]
        while !isempty(ready)
            v = popfirst!(ready)
            push!(order, v)
            for w in outneighbors(g, v)
                indeg[w] -= 1
                indeg[w] == 0 && insert!(ready, searchsortedfirst(ready, w), w)
            end
        end
        length(order) == n || error("_validate_sequential_chain: internal error — " *
                                    "acyclic graph but Kahn emitted $(length(order))/$n steps")
        return steps[order], SequentialStep[]
    end
    # Survivors (singleton, self-loop-free SCCs) induce an acyclic subgraph —
    # any cycle among them would have been an SCC > 1 above. Recurse once for
    # the ordering; the recursive call cannot demote further.
    keep = [i for i in 1:n if i ∉ bad]
    ordered, sub_demoted = _validate_sequential_chain(steps[keep])
    return ordered, vcat(steps[sort!(collect(bad))], sub_demoted)
end


# ModelingToolkit's `find_eq_solvables!` warns "Internal error: Variable v was marked
# as being in eq, but was actually zero" when v sits in an equation's incidence with a
# zero linear coefficient — in steady-state form that happens whenever terms in v
# cancel once lags and leads are equated (NK v2: (D + p_e)·S − p_e·S). MTK handles it
# conservatively (the equation is not treated as solvable for v), so the message is a
# log record, not a user-facing warning. Every other log record passes through.
const _MTK_ZERO_INCIDENCE =
    r"^Internal error: Variable (.+) was marked as being in (.+), but was actually zero$"s

struct _MTKZeroIncidenceLogger <: Logging.AbstractLogger
    parent :: Logging.AbstractLogger
end
Logging.min_enabled_level(l::_MTKZeroIncidenceLogger) = Logging.min_enabled_level(l.parent)
Logging.shouldlog(l::_MTKZeroIncidenceLogger, args...) = Logging.shouldlog(l.parent, args...)
Logging.catch_exceptions(l::_MTKZeroIncidenceLogger)   = Logging.catch_exceptions(l.parent)
function Logging.handle_message(l::_MTKZeroIncidenceLogger, lvl, msg, args...; kwargs...)
    m = lvl == Logging.Warn ? match(_MTK_ZERO_INCIDENCE, string(msg)) : nothing
    m === nothing || return helix_warn(:HX_SS_MTK_ZERO_INCIDENCE; var = m[1], eq = m[2])
    return Logging.handle_message(l.parent, lvl, msg, args...; kwargs...)
end

_mtk_zero_incidence_to_log(f) =
    Logging.with_logger(f, _MTKZeroIncidenceLogger(Logging.current_logger()))


# "3", "3 and 12", "3, 12, and 24" (the serial comma from three items on).
function _and_list(xs)
    strs = string.(xs)
    length(strs) <= 1 && return join(strs)
    length(strs) == 2 && return strs[1] * " and " * strs[2]
    return join(strs[1:end-1], ", ") * ", and " * strs[end]
end

# What HX-SS-REDUCE-FALLBACK says of the error that stopped the reduction. For a
# system that ModelingToolkit finds unbalanced, only its two counts: its error
# also lists "potential extra" variables or equations, a guess by its own
# account ("a best-effort heuristic"), and a user who met `C` there looked for
# the fault in `C` when the missing pin was inflation. Every other error is
# printed as it is.
function _reduce_fallback_reason(err)
    if err isa ModelingToolkit.ExtraVariablesSystemException ||
       err isa ModelingToolkit.ExtraEquationsSystemException
        m = match(r"There are (\d+) highest order derivative variables and (\d+) equations", err.msg)
        m === nothing ||
            return "ModelingToolkit counts $(m[1]) unknowns and $(m[2]) equations"
        return err isa ModelingToolkit.ExtraVariablesSystemException ?
            "ModelingToolkit counts more unknowns than equations" :
            "ModelingToolkit counts more equations than unknowns"
    end
    return sprint(showerror, err)
end


# MTK is not safe to enter concurrently. `_mtk_compile_stage` calls this once per
# EGM branch, so the parallel branch compile runs 2^M of them at once —
# through `_register_opaque`'s check-then-`Core.eval`-then-write memo, and through
# MTK's own global state. Serialize the whole analysis.
#
# The analysis also runs Symbolics (the isolation oracle, `substitute`,
# `simplify`), so it takes `_SYMBOLIC_LOCK` first and `_MTK_LOCK` inside it —
# always in that order. It used to hold `_MTK_LOCK` alone, which left it free
# to run beside the prefetch worker's transition reducer on SymbolicUtils'
# shared tables (see `_SYMBOLIC_LOCK` in ModelCompilation.jl).
const _MTK_LOCK = ReentrantLock()

"""
    _mtk_structural_analysis(eq_strs, endog_keys, het_keys, hh_agg_inputs,
                              steady_params, known_syms, ss_mode;
                              deferred_aliases, ref_point, ref_scope,
                              pinned_endog, tall_choice) -> NamedTuple

Unified structural analysis via ModelingToolkit `structural_simplify`. The
keyword arguments are described at their definitions in
`_mtk_structural_analysis_impl`.

### Equation classification
- Pure `Σ(x) = rhs` equations → `_Σ_x ~ rhs` added to MTK; always LM residuals.
- Equations with embedded `Σ(x)` (e.g. `Y = Z*Σ(ne)`) → `Σ(x)` replaced by the variable
  `_Σ_x`, passed to MTK.
- All-parameter equations (no free endog symbol) → skipped (trivially satisfied).
- All other equations → converted to MTK symbolic form.

### Household block as a "typed node"
Each het aggregate `Σ(hk)` becomes a fresh variable `_Σ_hk` plus one definition equation
`_Σ_hk ~ HH_<hk>(inputs…)`, where `HH_<hk>` is an opaque function registered via
`_register_hh_opaque` (without the `@register_symbolic` wrappers; the call term is built by
`_opaque_term`). Consumer equations reference the
clean variable `_Σ_hk`; the input dependence is confined to the single definition equation,
whose registered-symbolic call is opaque to MTK — no simplification rules, no algebraic
inversion for any input. MTK matches `_Σ_hk` to its definition, so the inputs are free to be
sequenced via their own equations rather than trapped inside the proxy — i.e. the structural
reduction sees the household block the way a hand-built block-DAG does. `_Σ_hk` is pure
scaffolding: filtered out of `genuine_vars` and `seq_steps`. `HH_<hk>` is likewise scaffolding:
its function body errors if invoked, since actual Σ values come from the household solve, not
from this function. (No proxy inputs at all ⇒ historical bare-free-variable form, no
definition equation and no registered function.)

### STEADY() params and proxies
`steady_params` are unknowns calibrated by the outer LM solver, so **all** of them go into
both `endog_sym_vec` (their calibration equations are in `eq_strs`; omitting one leaves MTK
over-determined) **and** `proxy_inputs` (a STEADY() param is calibrated to make the household
block hit a target, so it influences `Σ(·)` — and string-testing "does it also appear in an
aggregate equation" is the wrong test; e.g. `φ`/`β` appear literally in the wage Phillips curve
yet their structural second role is through `Σ(·)`, so excluding them makes that one curve their
sole aggregate equation ⇒ structurally singular). Firm/policy-side params merely end up
over-connected via the proxy — harmless scaffolding.

After `structural_simplify`, every `steady_param` is forced back into `genuine_vars` (even if
MTK chose to make one sequential) — they are LM-calibrated, never evaluated from an equation at
runtime. Callers strip them from `genuine_vars` and track them separately (`steady_param_keys`).

Returns `(genuine_vars, seq_steps, genuine_eq_indices, f12_demoted_vars, tall_dropped)`.
`f12_demoted_vars` lists variables the F-12 chain guard demoted from sequential
back to genuine (double-consumption or dependency cycle in the stored RHSs, or a
step that is not finite at `ref_point`) —
empty on every healthy model; per-EGM-stage callers surface it in the strategy
log.
"""
_mtk_structural_analysis(args...; kwargs...) =
    _with_symbolic_lock() do
        _maybe_lock(_MTK_LOCK, _LOCK_MTK) do
            _mtk_structural_analysis_impl(args...; kwargs...)
        end
    end

function _mtk_structural_analysis_impl(
    eq_strs       :: Vector{String},
    endog_keys    :: Vector{Symbol},
    het_keys      :: Vector{Symbol},
    hh_agg_inputs :: Vector{Symbol},
    steady_params :: Vector{Symbol},   # all STEADY() params (empty for transition mode)
    known_syms    :: Set{Symbol},
    ss_mode       :: Bool;
    # `STEADY(var)` deferred-param aliases (SS only). Each (p → v) is rewritten as
    # `sv[p] = sv[v]` so MTK sees the SAME symbolic object for both — the structural
    # encoding of "at SS, the deferred param equals its target variable". Without this,
    # an equation like `β = β_ss + ε_β` (β_ss = STEADY(β)) looks to MTK like it
    # algebraically pins `β`, when in reality it's a tautology at SS. Empty (= no-op)
    # in transition mode, where deferred params are frozen post-SS constants.
    deferred_aliases :: AbstractDict{Symbol,Symbol} = Dict{Symbol,Symbol}(),
    # F-12 invariant (d): reference point for the chain-evaluability check —
    # the same values `find_ss` seeds its first iterate with (pins + yaml
    # guesses + 1.0 defaults + params + exog at 0). A sequential step whose
    # stored RHS evaluates NON-FINITE here is demoted: either its inversion is
    # invalid at this calibration (e.g. a linear coefficient that is
    # numerically zero, like `chi = 0` making `a·x + b` uninformative about x)
    # or the chain would kill the solver's first residual anyway. `nothing`
    # (per-stage / transition callers) skips the check.
    ref_point :: Union{Nothing, Dict{Symbol, Float64}} = nothing,
    ref_scope                                          = nothing,
    # Endogenous variables this steady state pins in its `fixed:` block. Pinning
    # one is what makes the system tall, so the equation that goes slack must be
    # one that mentions it — see the Layer A drop below. Exogenous pins (`ε_m: 0`)
    # are deliberately NOT here: they are always present and the system is square
    # without them. Empty ⇒ the drop keeps its historical candidate set.
    pinned_endog :: Set{Symbol}                        = Set{Symbol}(),
    # How a tall system's extra equations are chosen: `:numeric` (the rank test,
    # `_tall_drop_numeric`) or `:structural` (the maximum matching alone). Tests
    # use `:structural` to reproduce the NK2 failure and check its recovery.
    tall_choice  :: Symbol                             = :numeric,
) :: NamedTuple
    het_set   = Set{Symbol}(het_keys)
    endog_set = Set{Symbol}(endog_keys)

    # Search-cost trace: phase-boundary marks (each a single Ref-load when the log is off).
    _t_ph   = Ref(time())
    _phase! = function (p::Symbol)
        _search_log!(:ss_analysis, p, length(eq_strs), length(endog_keys),
                     time() - _t_ph[], true)
        _t_ph[] = time()
        return nothing
    end

    # Equations with embedded Σ(het_key) must not be skipped: extend the "mentions endog"
    # check to include het_keys so that e.g. "Y = Z*Σ(ne)" passes through to MTK.
    extended_endog_set = endog_set ∪ het_set

    # ── Pass 1: classify equations (no conversion yet) ────────────────────────
    sigma_idxs      = Int[]
    skipped_eq_idxs = Set{Int}()
    convertible_idxs = Int[]   # non-sigma, non-skipped → will go to MTK

    for (i, eq_str) in enumerate(eq_strs)
        if _parse_sigma_eq(eq_str, het_set) !== nothing
            push!(sigma_idxs, i)
        elseif !_eq_mentions_endog(eq_str, extended_endog_set, ss_mode)
            push!(skipped_eq_idxs, i)
        else
            push!(convertible_idxs, i)
        end
    end

    _phase!(:classify)

    # ── STEADY() params: unknowns + proxy inputs ─────────────────────────────
    # Every STEADY() param is an UNKNOWN of the SS LM system (the outer solver
    # calibrates it), so all of them go into `mtk_unknowns` — their calibration
    # equations are in the equation list, and omitting a param as an unknown leaves
    # the system over-determined.
    #
    # Every STEADY() param also goes into `proxy_inputs`. A STEADY() param is
    # calibrated precisely to make the household block hit a target, so it influences
    # Σ(·) and belongs in the proxy expression. We do NOT try to exclude params that
    # "also appear in an aggregate equation": string-matching is the wrong test —
    # e.g. `φ` (labor disutility) appears literally in the wage Phillips curve, but
    # that's only *one* of its two structural roles; the other is through Σ(u), i.e.
    # the household block. And `β` appears in the wage Phillips curve only as the term
    # `β·log(1+π_w)` — its real bite is through Σ(b)/Σ(a). Leaving β, φ out of the
    # proxy makes the wage Phillips curve their *only* aggregate equation — two unknowns
    # sharing one equation ⇒ structurally singular. Genuinely firm/policy-side params
    # (α, μ_p, …) are merely over-connected by also sitting in the proxy: harmless, since
    # the proxy is non-evaluated scaffolding and MTK still matches them to their real
    # equations (and `seq_var_order`/`genuine_sym_names` force every STEADY param genuine).
    steady_set        = Set{Symbol}(steady_params)
    proxy_inputs      = [hh_agg_inputs..., steady_params...]

    # ── Household-block "typed node" scaffold ─────────────────────────────────
    # Each het aggregate `Σ(hk)` is modelled as a fresh variable `_Σ_hk` plus a single
    # DEFINITION equation `_Σ_hk ~ HH_<hk>(inputs…)`, where `HH_<hk>` is an opaque
    # `@register_symbolic`-declared function (see `_register_hh_opaque`). Equations
    # that reference `Σ(hk)` use the *variable* `_Σ_hk` inline — clean, so MTK can
    # eliminate those equations normally — while the input dependence is confined to
    # the one definition equation, whose registered-symbolic call is opaque to MTK
    # (no simplification rules, no algebraic inversion). MTK matches `_Σ_hk` to its
    # own definition; the inputs are then free to be sequenced via their own equations
    # rather than trapped inside the proxy. (This is the "typed household node"
    # that a solver written by hand as a graph of blocks has by construction.) `_Σ_hk` is pure structural
    # scaffolding — never genuine, never a runtime sequential step, filtered out of all
    # outputs. `HH_<hk>` is likewise scaffolding: never invoked at runtime (the actual
    # Σ values come from the household solve), and any seq-RHS that contains an
    # `HH_<hk>` symbol is rejected by `proxy_regex` and falls back to YAML extraction.
    # Empty `proxy_inputs` (household reads no aggregates, no calibrated params) ⇒
    # keep the historical bare-free-variable form (no def equation, no registered fn).
    has_proxy       = !isempty(proxy_inputs)
    sigma_var_names = has_proxy ? [Symbol("_Σ_$(hk)") for hk in het_keys] : Symbol[]
    sigma_var_set   = Set{Symbol}(sigma_var_names)
    non_runtime_set = steady_set ∪ sigma_var_set   # never genuine, never sequential

    # ── Build Symbolics variable dict ─────────────────────────────────────────
    # MTK unknowns: free endog vars + ALL STEADY() params + the `_Σ_hk` scaffold vars.
    mtk_unknowns  = [endog_keys..., steady_params..., sigma_var_names...]
    all_init_syms = Set{Symbol}(mtk_unknowns) ∪ known_syms
    sv       = Dict{Symbol, Any}(s => Symbolics.variable(s) for s in all_init_syms)
    back_map = Dict{Symbol, Tuple{Symbol, Int}}()

    # ── Deferred-param aliasing (SS only) ─────────────────────────────────────
    # A `STEADY(var)` param `p` is bound to `var`'s value at SS, so any occurrence
    # of `p` in an equation must resolve to the SAME Symbolics object as `var`.
    # That collapses tautological equations (e.g. `β = β_ss + ε_β` → `β ~ β + ε_β`)
    # into a form that the post-conversion all-pinned check drops, and rewrites
    # equations like `L = Y/Z` (Z = STEADY(Y)) to `L ~ Y/Y` so MTK sequentializes
    # them correctly. In transition mode `deferred_aliases` is empty (deferred
    # params are frozen post-SS constants, structurally distinct from their target).
    if ss_mode && !isempty(deferred_aliases)
        for (p, v) in deferred_aliases
            haskey(sv, v) || (sv[v] = Symbolics.variable(v))
            sv[p] = sv[v]
        end
    end

    # ── Sigma proxy map + definition equations ────────────────────────────────
    # `sigma_proxy_map[hk]` is the symbolic stand-in substituted wherever `Σ(hk)` appears:
    # the fresh variable `_Σ_hk` (or a bare free var when there are no proxy inputs). The
    # input dependence lives in `sigma_def_eqs`: `_Σ_hk ~ HH_<hk>(inp₁, inp₂, …)`, where
    # `HH_<hk>` is registered via `_register_hh_opaque` so Symbolics/MTK treats it as an
    # opaque function — no simplification rules, no inversion for any `inpᵢ`. The function
    # is pure scaffolding: never evaluated at runtime (its body raises an error if invoked).
    # Each het aggregate gets its own `HH_<hk>` so distinct aggregates produce distinct
    # symbolic expressions even when their input lists coincide. `hh_fn_names` collects
    # the registered names for the downstream `proxy_regex` (which rejects seq-RHSs that
    # leak `HH_<hk>(…)` symbols).
    sigma_proxy_map = Dict{Symbol, Any}()
    sigma_def_eqs   = Symbolics.Equation[]
    hh_fn_names     = Symbol[]
    for hk in het_keys
        if has_proxy
            sv_hk = sv[Symbol("_Σ_$(hk)")]
            sigma_proxy_map[hk] = sv_hk
            # The household Σ-aggregate as an OpaqueBlock: its registered `HH_<hk>`
            # symbol (`blk.evaluator`) + declared inputs (`blk.inputs`). See
            # `_household_opaque_block`.
            _t_reg     = time()   # search-cost trace: registration vs first-call split
            blk        = _household_opaque_block(hk, proxy_inputs)
            _search_log!(:ss_analysis, :register_fn, length(proxy_inputs), 1,
                         time() - _t_reg, true; what = string(blk.name))
            push!(hh_fn_names, blk.name)
            input_syms = [sv[inp.name] for inp in blk.inputs]
            # Direct `Term` construction — NOT `blk.evaluator(input_syms...)`.
            # The HH proxy is registered with `symbolic_wrappers=false` (the
            # 2^N wrapper methods cost 34.9 s per name at arity 8, 250.7 s at 9,
            # for dispatch surface nothing uses), so calling the stub on Nums
            # would hit its scaffold error. `_opaque_term` builds the identical
            # `Term{Real}(fn, args)` the wrappers would have produced.
            _t_reg     = time()
            hh_call    = _opaque_term(blk.evaluator, input_syms)
            _search_log!(:ss_analysis, :register_call, length(proxy_inputs), 1,
                         time() - _t_reg, true; what = string(blk.name))
            push!(sigma_def_eqs, sv_hk ~ hh_call)
        else
            sigma_proxy_map[hk] = Symbolics.variable(Symbol("_sigma_$(hk)"))
        end
    end

    _phase!(:register_opaque)

    # ── Pass 2: convert equations to MTK form ────────────────────────────────
    # Also store a stable i → mtk_eq map so the post-hoc redundancy check can
    # look up each convertible equation's Symbolics form without re-parsing.
    mtk_eqs             = Symbolics.Equation[]
    mtk_eq_origin       = Int[]   # parallel to mtk_eqs: YAML eq index, or 0 for Σ scaffolding
    convertible_mtk_eq  = Dict{Int, Any}()
    mtk_unknown_set     = Set{Symbol}(mtk_unknowns)

    for i in convertible_idxs
        mtk_eq = _eq_to_mtk(eq_strs[i], sv, back_map, ss_mode, sigma_proxy_map)
        if mtk_eq === nothing
            helix_warn(:HX_SS_EQ_CONVERT; i, eq = eq_strs[i])
            continue
        end
        # Post-conversion all-parameter check. `_eq_mentions_endog` (Pass 1) runs
        # on the raw AST, but Symbolics may constant-fold away the only free
        # variable: e.g. `1 + π_w = (1 + π) * w / w(-1)` collapses in ss_mode to
        # `1 + π_w = 1 + π` (w(-1)→w, then w/w cancels), leaving a trivial identity
        # among pinned params. Feeding such an equation to MTK trips
        # `process_parameter_equations` ("LHS of parameter dependency equation
        # must be a single parameter"). Drop it — it constrains nothing.
        eq_syms = Set{Symbol}(Symbol(string(v))
                              for v in Symbolics.get_variables(mtk_eq.lhs - mtk_eq.rhs))
        if isempty(intersect(eq_syms, mtk_unknown_set))
            push!(skipped_eq_idxs, i)
            continue
        end
        push!(mtk_eqs, mtk_eq)
        push!(mtk_eq_origin, i)
        convertible_mtk_eq[i] = mtk_eq
    end
    # Drop any equations skipped post-conversion from the convertible set so the
    # downstream bookkeeping (A_book, redundancy check, genuine_eq_indices) stays consistent.
    convertible_idxs = [i for i in convertible_idxs if i ∉ skipped_eq_idxs]

    # Extend sv with flat lag/lead symbols discovered during conversion
    for flat_sym in keys(back_map)
        haskey(sv, flat_sym) || (sv[flat_sym] = Symbolics.variable(flat_sym))
    end

    # Household-aggregate definition equations: `_Σ_hk ~ HH_<hk>(inputs…)`.
    append!(mtk_eqs, sigma_def_eqs)
    append!(mtk_eq_origin, fill(0, length(sigma_def_eqs)))  # Σ scaffolding (not droppable)

    # Pure sigma equations (`X = Σ(x)`) → `_Σ_x ~ X` (or bare-proxy-var ~ X).
    for i in sigma_idxs
        parsed = _parse_sigma_eq(eq_strs[i], het_set)
        parsed === nothing && continue
        hk, rhs_str = parsed
        rhs_raw = try Meta.parse(rhs_str) catch; continue end
        flat_rhs = ss_mode ? _substitute_lagleads_bare(rhs_raw) : _flatten_lagleads!(rhs_raw, back_map)
        rhs_sym  = _ast_to_sym(flat_rhs, sv)   # RHS is aggregate vars, no sigma substitution
        rhs_sym === nothing && continue
        push!(mtk_eqs, sigma_proxy_map[hk] ~ rhs_sym)
        push!(mtk_eq_origin, 0)   # Σ scaffolding (not droppable)
    end

    # ── Layer A: tall-system redundant-equation drop (before structural_simplify) ──
    # Pinning more variables in a `fixed:` block than strictly necessary makes some
    # equations redundant, leaving the system TALL (more equations than unknowns). MTK's
    # `structural_simplify` requires a SQUARE system and errors on a tall one (the redundant
    # equation surfaces as a `0 = 0` / parameter-dependency error). So the extra equations
    # are set aside from the REDUCTION here, and MTK always sees a square problem; they are
    # not dropped from the steady state: `analyze_ss_structure` lists them with the
    # residuals (`tall_dropped`), and `find_ss` checks them and searches with them when
    # they fail. Which ones are set aside decides how well-posed the reduction is, not
    # whether the answer is right.
    # Gated on `n_eqs > n_unknowns` ⇒ an exact NO-OP on square models (the whole corpus).
    tall_dropped = Int[]   # YAML indices of the set-aside equations (back in the search as residuals)
    if length(mtk_eqs) > length(mtk_unknowns)
        n_e = length(mtk_eqs); n_u = length(mtk_unknowns)
        incidence = zeros(Bool, n_e, n_u)
        for (r, eq) in enumerate(mtk_eqs)
            evars = Set{Symbol}(Symbol(string(v))
                                for v in Symbolics.get_variables(eq.lhs - eq.rhs))
            for (c, u) in enumerate(mtk_unknowns)
                @inbounds incidence[r, c] = u ∈ evars
            end
        end
        # Match from the equations, NOT from the variables, and give the rows the
        # drop may not touch first claim. Σ scaffolding rows (origin 0) pair 1:1
        # with their `_Σ_hk` and are never droppable; if the matching parks the
        # slack on one of them the drop finds nothing to drop, the system stays
        # tall, and `structural_simplify` rejects it — which is exactly what the
        # heterogeneous NK-family models did once an explicit price level made
        # them tall. Ordering the rows so the
        # non-droppable ones are matched first leaves the slack where the drop
        # can reach it; augmenting paths never unmatch an already-matched row, so
        # the priority holds.
        #
        # Among the droppable rows the choice is not arbitrary either. A maximum
        # matching says only that a row COULD go slack, not that it is redundant,
        # and dropping a row that carries real information silently solves the
        # wrong model: NK2 with a pinned price level had `S = 1` (equity market
        # clearing) declared slack while the vacuous inflation definition was
        # kept, and the steady state settled 4e-2 away from the right one.
        # Pinning an endogenous variable is what made the system tall, so the
        # equation that went redundant must be one that mentions that variable.
        # Rank those last, so the slack lands there; when no such row exists the
        # tier is empty and the historical candidate set is what remains.
        mentions_pin(eq) = !isempty(pinned_endog) &&
            any(Symbol(string(v)) ∈ pinned_endog
                for v in Symbolics.get_variables(eq.lhs - eq.rhs))
        tier(r) = mtk_eq_origin[r] == 0 ? 1 : (mentions_pin(mtk_eqs[r]) ? 3 : 2)
        row_order = vcat([r for r in 1:n_e if tier(r) == 1],
                         [r for r in 1:n_e if tier(r) == 2],
                         [r for r in 1:n_e if tier(r) == 3])
        # First choice: by value (`_tall_drop_numeric`), at the solver's reference
        # point, among the droppable rows in the same tier preference (rows that
        # mention a pin first). The rows that stay must still match every unknown
        # structurally, which `structural_simplify` needs; full numerical rank
        # implies it, and the check below makes sure.
        drop_rows = nothing
        if ref_point !== nothing && tall_choice === :numeric
            candidates = vcat([r for r in 1:n_e if tier(r) == 3],
                              [r for r in 1:n_e if tier(r) == 2])
            drop_rows = _tall_drop_numeric(
                [eq.lhs - eq.rhs for eq in mtk_eqs], mtk_unknowns, incidence,
                candidates, [o != 0 for o in mtk_eq_origin], sv,
                _tall_drop_point(ref_point, mtk_unknowns), n_e - n_u)
            if drop_rows !== nothing
                keep_try = [r for r in 1:n_e if r ∉ Set(drop_rows)]
                v2e, _   = _max_bipartite_match_rows(incidence[keep_try, :],
                                                     collect(1:length(keep_try)))
                all(!=(0), v2e) || (drop_rows = nothing)
            end
        end
        # Otherwise the structural choice: the equations a maximum matching leaves
        # unmatched, among those that map to a real (convertible) YAML equation.
        if drop_rows === nothing
            _, eq_to_var = _max_bipartite_match_rows(incidence, row_order)
            drop_rows = [r for r in 1:n_e if eq_to_var[r] == 0 && mtk_eq_origin[r] != 0]
        end
        if !isempty(drop_rows)
            dropset    = Set(drop_rows)
            dropped_is = sort([mtk_eq_origin[r] for r in drop_rows])
            append!(tall_dropped, dropped_is)
            for i in dropped_is
                push!(skipped_eq_idxs, i)
                delete!(convertible_mtk_eq, i)
            end
            convertible_idxs = [i for i in convertible_idxs if i ∉ skipped_eq_idxs]
            keep             = [r for r in 1:n_e if r ∉ dropset]
            mtk_eqs          = mtk_eqs[keep]
            mtk_eq_origin    = mtk_eq_origin[keep]
            num = length(dropped_is) == 1 ? :one : :many
            helix_info(:HX_SS_TALL_DROP; eq = num, be = num, them = num, hold = num,
                       list = _and_list(dropped_is), kept = length(mtk_eqs), unk = n_u)
        end
    end

    _phase!(:convert_layerA)

    # ── Build and simplify NonlinearSystem ────────────────────────────────────
    endog_sym_vec = [sv[k] for k in mtk_unknowns]
    param_set     = known_syms ∪ Set(keys(back_map))
    param_sym_vec = [sv[s] for s in param_set if haskey(sv, s)]

    sys  = ModelingToolkit.NonlinearSystem(mtk_eqs, endog_sym_vec, param_sym_vec; name = :helix)
    _phase!(:nlsys_build)
    # ── Layer B: graceful degradation if MTK still can't balance the system ────
    # Even after Layer A, a model can be genuinely imbalanced (dependent-but-non-trivial
    # redundancy matching can't cleanly resolve, or a true over/under-specification). Rather
    # than hard-fail, fall back to an UNREDUCED structure — every free variable genuine, every
    # equation an LM residual — so the outer solver always at least attempts a least-squares
    # solve (the pre-`ca58333` behavior). The non-square `@warn` in `analyze_ss_structure`
    # then fires downstream.
    local ssys
    try
        ssys = _mtk_zero_incidence_to_log() do
            ModelingToolkit.structural_simplify(sys)
        end
    catch err
        _pass_stop(err)
        helix_warn(:HX_SS_REDUCE_FALLBACK; err = _reduce_fallback_reason(err))
        genuine_vars       = [k for k in mtk_unknowns if k ∉ sigma_var_set]
        genuine_eq_indices = sort(vcat(sigma_idxs, convertible_idxs))
        return (genuine_vars       = genuine_vars,
                seq_steps          = SequentialStep[],
                genuine_eq_indices = genuine_eq_indices,
                f12_demoted_vars   = Symbol[],
                tall_dropped       = tall_dropped)
    end

    _phase!(:structural_simplify)

    # ── Extract genuine and sequential variables from MTK output ──────────────
    genuine_sym_names = Set{Symbol}(Symbol(string(v)) for v in ModelingToolkit.unknowns(ssys))

    # Safeguard: every STEADY() param stays genuine even if MTK made one sequential.
    # They are calibrated by the outer LM solver, not evaluated from an equation at
    # runtime (proxy-routed ones additionally have non-evaluable registered-symbolic
    # RHSs, since `HH_<hk>(…)` errors if invoked).
    for k in steady_params
        push!(genuine_sym_names, k)
    end

    # Sequential steps: exclude STEADY() params (always genuine — see above) and the
    # `_Σ_hk` scaffold vars (pure structural placeholders, never a runtime step).
    seq_obs         = ModelingToolkit.observed(ssys)
    seq_var_order   = [Symbol(string(oeq.lhs)) for oeq in seq_obs
                       if Symbol(string(oeq.lhs)) ∉ non_runtime_set]
    seq_rhs_map     = Dict{Symbol, String}()         # stringified (for runtime compilation)
    seq_rhs_sym_map = Dict{Symbol, Any}()            # Symbolics form (for redundancy check)
    for oeq in seq_obs
        v = Symbol(string(oeq.lhs))
        v ∈ non_runtime_set && continue
        seq_rhs_sym_map[v] = oeq.rhs
        rhs = _sym_to_str(oeq.rhs, back_map)
        rhs !== nothing && (seq_rhs_map[v] = rhs)
    end

    _phase!(:extract_observed)

    # ── Assign each sequential var to one original equation (bookkeeping) ─────
    # A var MTK made sequential via a proxy equation has no structural equation in
    # convertible_idxs — its registered-symbolic RHS (`HH_<hk>(…)`) is not evaluable
    # at runtime. Those vars are demoted back to genuine so the LM solver handles them.
    n_ns  = length(convertible_idxs)
    n_seq = length(seq_var_order)
    A_book = zeros(Bool, n_ns, n_seq)
    for (a, i) in enumerate(convertible_idxs), (b, v) in enumerate(seq_var_order)
        A_book[a, b] = _try_extract_rhs(eq_strs[i], v; ss_mode) !== nothing
    end
    var_to_ns, _ = _max_bipartite_match(A_book)
    _phase!(:a_book)

    # MTK's observed(ssys) RHS can reference scaffold symbols: the registered opaque
    # household-aggregate functions `HH_<hk>` or the proxy variables `_Σ_hk`. Neither
    # is runtime-evaluable (the registered fn errors if called; the proxy variable has
    # no runtime equation), so we reject such RHSs and fall back to YAML extraction.
    # Clean MTK RHSs are kept.
    scaffold_names = vcat(string.(sigma_var_names), string.(hh_fn_names))
    proxy_regex = isempty(scaffold_names) ? nothing :
        Regex("\\b(?:" * join(scaffold_names, "|") * ")\\b")

    # Build seq_steps (runtime evaluation). The A_book match here is for picking a
    # runtime equation source when MTK's RHS is proxy-contaminated; it does NOT
    # determine which equations are consumed for LM bookkeeping — that is decided
    # below by the redundancy check, since A_book's match may disagree with MTK's
    # actual choice of isolation equation.
    seq_steps          = SequentialStep[]
    demoted_to_genuine = Set{Symbol}()
    yaml_rhs_vars      = Set{Symbol}()   # steps whose stored RHS is OUR inversion, not MTK's
    for (b, v) in enumerate(seq_var_order)
        ns_idx = var_to_ns[b]
        if ns_idx == 0
            # No structural equation can evaluate this var at runtime — demote to genuine.
            push!(demoted_to_genuine, v)
            continue
        end
        eq_i = convertible_idxs[ns_idx]
        rhs  = get(seq_rhs_map, v, nothing)
        if rhs !== nothing && proxy_regex !== nothing && occursin(proxy_regex, rhs)
            rhs = nothing   # scaffold-contaminated — reject and try YAML extraction
        end
        from_yaml = false
        if rhs === nothing
            rhs = _try_extract_rhs(eq_strs[eq_i], v; ss_mode)
            from_yaml = true
        end
        # A YAML-extracted RHS may still reference a household aggregate `Σ(x)` (e.g.
        # `S := Σ(b) + Σ(a)`). Those come from the household block, not an algebraic
        # step, so the runtime sequential evaluator can't compute them — demote to genuine.
        if rhs !== nothing && occursin("Σ(", rhs)
            rhs = nothing
        end
        if rhs === nothing
            push!(demoted_to_genuine, v)
            continue
        end
        from_yaml && push!(yaml_rhs_vars, v)
        push!(seq_steps, SequentialStep(v, eq_i, rhs))
    end

    _phase!(:seq_steps)

    # ── Redundancy check + F-12 chain guard (one fixpoint loop) ───────────────
    # An equation is consumed iff substituting the sequential RHSs reduces its
    # residual to identically zero. This directly tests the correctness
    # invariant — no guessing MTK's internal isolation choices, no dependence
    # on A_book (which may pair vars with different equations than MTK used).
    #
    # Interleaved with it, the F-12 guard (see `_validate_sequential_chain`)
    # enforces two invariants on the chain we ACTUALLY stored:
    #
    #   (b) CONSUMED-ONCE — a YAML-provenance step whose source equation is
    #       already annihilated by the MTK-provenance substitutions is re-using
    #       an equation that resolved a different variable (one identity, two
    #       variables — the F-12 repro: the tax identity inverted
    #       for `LtaxBase` while also resolving `Tl` forward). Demote it: the
    #       variable is typically PRODUCED by the household block (its Σ
    #       equation is the LM residual that binds it), not solvable from
    #       another identity.
    #   (c) ACYCLIC + ORDERED — the stored RHSs must admit a topological order;
    #       SCCs of size > 1 and self-dependencies are demoted, and the
    #       surviving steps are REORDERED by a stable topological sort of the
    #       stored-RHS graph (MTK's order is only valid for MTK's own RHSs).
    #
    # Demotions can expose further conflicts (a demoted MTK step shrinks the
    # annihilated set), so iterate to a fixpoint. Terminates: the step set
    # strictly shrinks each round; the bottom (everything genuine) is the
    # known-safe Layer-B unreduced plan. Healthy models take exactly one round
    # and keep their steps and order bit-identical.
    assigned_orig = Set{Int}()
    f12_dbl = SequentialStep[]   # demoted: double-consumption           (invariant b)
    f12_cyc = SequentialStep[]   # demoted: dependency cycle             (invariant c)
    f12_dom = SequentialStep[]   # demoted: non-finite at reference point (invariant d)
    while true
        # (a) Equations annihilated by the MTK-provenance substitutions.
        # Only vars that actually made it into seq_steps are sequentially resolved
        # at runtime. A var MTK put in observed(ssys) but that we demoted (A_book
        # miss or contaminated RHS with no YAML fallback) is runtime-LM, not
        # runtime-seq. Substituting a demoted var's MTK RHS would incorrectly
        # collapse equations that are its real binding residuals (e.g. NKPC
        # binding a demoted w).
        assigned_orig      = Set{Int}()
        committed_seq_vars = Set{Symbol}(st.var for st in seq_steps)
        if !isempty(seq_rhs_sym_map)
            # Resolve each sequential RHS in terms of only genuine vars + parameters
            # by recursively substituting prior (topologically earlier) sequentials.
            # Skip proxy-contaminated MTK RHSs — substituting them would inject `_Σ_*`
            # or `HH_*` scaffold symbols that could cause spurious cancellations
            # (false-positive trivial). YAML-provenance steps are likewise absent
            # here (their MTK form is what was rejected); they are credited in (b').
            resolved_subs = Dict{Any, Any}()
            for v in seq_var_order
                v ∈ committed_seq_vars || continue
                v ∈ yaml_rhs_vars      && continue
                haskey(seq_rhs_sym_map, v) || continue
                rhs_expr = seq_rhs_sym_map[v]
                resolved_rhs = isempty(resolved_subs) ? rhs_expr :
                    Symbolics.substitute(rhs_expr, resolved_subs)
                resolved_subs[sv[v]] = resolved_rhs
            end

            for i in convertible_idxs
                haskey(convertible_mtk_eq, i) || continue
                eq = convertible_mtk_eq[i]
                residual = eq.lhs - eq.rhs
                subbed = try
                    Symbolics.substitute(residual, resolved_subs)
                catch e
                    _pass_stop(e)
                    continue   # keep as residual if substitution fails
                end
                if _is_residual_trivial(subbed)
                    push!(assigned_orig, i)
                end
            end
        end

        # (b) Double-consumption demotion (see block comment above).
        dbl_vars = Set{Symbol}(st.var for st in seq_steps
                               if st.var ∈ yaml_rhs_vars && st.eq_idx ∈ assigned_orig)
        surviving = isempty(dbl_vars) ? seq_steps :
                    [st for st in seq_steps if st.var ∉ dbl_vars]

        # (c) Cycle demotion + stable topological re-order of the stored RHSs.
        ordered, cyc = _validate_sequential_chain(surviving)

        # (d) Chain evaluability at the solver's reference point (see the
        # `ref_point` kwarg doc). Each demoted step's variable keeps its
        # reference value for the remainder of the walk, so one bad step does
        # not cascade-demote its downstream consumers.
        dom = SequentialStep[]
        if ref_point !== nothing && !isempty(ordered)
            vals_d = copy(ref_point)
            for st in ordered
                val = try
                    _eval_ss_str(st.rhs_str, vals_d, ref_scope)
                catch
                    NaN
                end
                isfinite(val) ? (vals_d[st.var] = val) : push!(dom, st)
            end
        end

        if isempty(dbl_vars) && isempty(cyc) && isempty(dom)
            seq_steps = ordered
            break
        end
        append!(f12_dbl, [st for st in seq_steps if st.var ∈ dbl_vars])
        append!(f12_cyc, cyc)
        append!(f12_dom, dom)
        dom_vars  = Set{Symbol}(st.var for st in dom)
        seq_steps = isempty(dom) ? ordered :
                    [st for st in ordered if st.var ∉ dom_vars]
    end

    f12_demoted = vcat(f12_dbl, f12_cyc, f12_dom)
    if !isempty(f12_demoted)
        for st in f12_demoted
            push!(demoted_to_genuine, st.var)
        end
        _dbl_desc = isempty(f12_dbl) ? "" :
            " consumed-twice (their source equation already resolves another " *
            "step): $([st.var for st in f12_dbl]) — if such a variable is a " *
            "household Σ-aggregate output it is PRODUCED by the household block " *
            "and its Σ equation is the residual that binds it;"
        _cyc_desc = isempty(f12_cyc) ? "" :
            " dependency cycle in the stored RHSs: $([st.var for st in f12_cyc]);"
        _dom_desc = isempty(f12_dom) ? "" :
            " non-finite at the solver's reference point (inversion invalid at " *
            "this calibration, e.g. a numerically-zero linear coefficient): " *
            "$([st.var for st in f12_dom]);"
        helix_warn(:HX_SS_CHAIN_GUARD; n = length(f12_demoted),
                   descs = _dbl_desc * _cyc_desc * _dom_desc)
    end

    _phase!(:redundancy)

    # (b') YAML-provenance credit: when a step's stored `rhs_str` came from
    # `_try_extract_rhs(eq_strs[eq_idx], v)` (MTK's RHS scaffold-contaminated,
    # or absent), the symbolic redundancy check above couldn't substitute that
    # var. But by construction `rhs_str` IS the algebraic isolation of v from
    # `eq_strs[eq_idx]`, so substituting `v := rhs_str` into that equation
    # yields zero. Credit eq_idx here. Steps that would double-credit an
    # equation already annihilated in (a) were demoted by invariant (b) above,
    # so this cannot over-count.
    #
    # Concrete case (KS_compiled, transition): MTK gave `KS => _Σ_a` (proxy
    # via eq 4); A_book paired KS with eq 3 (`K = KS`); seq_steps[KS].rhs_str
    # = "K" (clean YAML extraction from eq 3). Without this credit, eq 3
    # (`K - KS`) doesn't reduce, and both eq 3 + sigma eq 4 land in
    # genuine_eq_indices → n_g_eq = 2 vs n_g = 1 mismatch.
    for st in seq_steps
        st.var ∈ yaml_rhs_vars && push!(assigned_orig, st.eq_idx)
    end

    # Accounting tripwire (diagnostic, not load-bearing: acyclicity and
    # consumed-once are enforced structurally above). A shortfall here means an
    # MTK-provenance step's equation failed to annihilate symbolically — e.g. a
    # `substitute` throw, or (until 2026-12-17) a rounding remainder of 1e-16 in a
    # residual that is a number (`_is_residual_trivial`) — leaving the LM system
    # taller than intended. Such an equation stays a residual, so none goes
    # unenforced; the
    # downstream non-square @warn + least-squares degradation handles it.
    if length(assigned_orig) != length(seq_steps)
        helix_warn(:HX_SS_CHAIN_MISMATCH; n_steps = length(seq_steps),
                   n_eqs = length(assigned_orig))
    end

    # genuine_vars = MTK unknowns + vars demoted from sequential (no evaluable equation),
    # minus the `_Σ_hk` scaffold vars (pure structural placeholders — never real unknowns).
    # STEADY() params that ended up genuine are included so callers can see them;
    # callers should strip them out (they are tracked separately as steady_param_keys).
    genuine_vars = [k for k in mtk_unknowns
                    if k ∉ sigma_var_set && (k ∈ genuine_sym_names || k ∈ demoted_to_genuine)]

    # LM residuals = sigma equations + non-sigma equations MTK left unresolved
    genuine_eq_indices = sort(vcat(
        sigma_idxs,
        [i for i in convertible_idxs if i ∉ assigned_orig],
    ))

    return (genuine_vars       = genuine_vars,
            seq_steps          = seq_steps,
            genuine_eq_indices = genuine_eq_indices,
            f12_demoted_vars   = Symbol[st.var for st in f12_demoted],
            tall_dropped       = tall_dropped)
end


# ─────────────────────────────────────────────────────────────────────────────
# _eval_ss_expr — pure-Julia recursive SS expression evaluator
# ─────────────────────────────────────────────────────────────────────────────

"""
    _eval_ss_expr(expr, known::Dict{Symbol,Float64}, scope = nothing) -> Float64

Recursively evaluate a Julia AST `expr` at steady state given the dict of
already-known symbol values. At steady state, lags and leads `x(±n)` are
identical to the current value `x`, so they resolve via the same dict lookup.

Handles: arithmetic operators, standard math functions, integer/float literals,
symbol lookups, and calls to user runtime functions (taken from the
`RuntimeScope` `scope`, which such a call requires). Raises an informative error
on unknown symbols.
"""
function _eval_ss_expr(expr, known::Dict{Symbol, Float64}, scope = nothing)::Float64
    if expr isa Number
        return Float64(expr)

    elseif expr isa Symbol
        haskey(known, expr) && return known[expr]
        helix_error(:HX_SS_EVAL_EXPR; issue = :unknown, expr, sym = expr,
                    available = sort(collect(keys(known))))

    elseif expr isa Expr
        if expr.head == :call
            func = expr.args[1]

            # Lag / lead at SS: var(±n) → same as var
            if func isa Symbol && length(expr.args) == 2 && expr.args[2] isa Integer
                haskey(known, func) &&
                    return known[func]
                helix_error(:HX_SS_EVAL_EXPR; issue = :laglead, expr, fn = func)
            end

            # User runtime function (a `:user_runtime` OpaqueBlock that MTK reduced
            # into this sequential step): dispatch to the real callable with the
            # injected RuntimeScope as the leading argument. `invokelatest` because
            # the function was included in a newer world age than this caller.
            if func isa Symbol && (scope === nothing ? _build_user_fn(func) !== nothing :
                                                       haskey(scope.ufns, func))
                scope === nothing && error(
                    "SSAnalyzer._eval_ss_expr: user function ':$func' appears in a " *
                    "sequential step but no RuntimeScope was threaded in (internal error).")
                uargs = Float64[_eval_ss_expr(a, known, scope) for a in expr.args[2:end]]
                return Float64(Base.invokelatest(_ufn(scope, func), scope, uargs...))
            end

            args = Float64[_eval_ss_expr(a, known, scope) for a in expr.args[2:end]]
            if     func == :+    return length(args) == 1 ? args[1] : sum(args)
            elseif func == :-    return length(args) == 1 ? -args[1] : args[1] - args[2]
            elseif func == :*    return prod(args)
            elseif func == :/    return args[1] / args[2]
            elseif func == Symbol("//") return args[1] / args[2]   # rational literal (e.g. 3//2) from symbolic isolation
            elseif func == :^    return args[1] ^ args[2]
            elseif func == :log  return log(args[1])
            elseif func == :ln   return log(args[1])
            elseif func == :exp  return exp(args[1])
            elseif func == :sqrt return sqrt(args[1])
            elseif func == :cbrt return cbrt(args[1])
            elseif func == :abs  return abs(args[1])
            elseif func == :sign return sign(args[1])
            elseif func == :min  return min(args...)
            elseif func == :max  return max(args...)
            elseif func == :log10 return log10(args[1])
            elseif func == :log2  return log2(args[1])
            else
                helix_error(:HX_SS_EVAL_EXPR; issue = :unsupported_fn, expr,
                            fn = func)
            end

        elseif expr.head == :ref    # array indexing — not expected but guard
            helix_error(:HX_SS_EVAL_EXPR; issue = :ref, expr)
        end
    end

    helix_error(:HX_SS_EVAL_EXPR; issue = :other, expr, got = typeof(expr))
end


"""
    _eval_ss_str(rhs_str::String, known::Dict{Symbol,Float64}, scope = nothing) -> Float64

Parse `rhs_str` and delegate to `_eval_ss_expr`.
"""
function _eval_ss_str(rhs_str::String, known::Dict{Symbol, Float64}, scope = nothing)::Float64
    ast = Meta.parse(strip(rhs_str))
    return _eval_ss_expr(ast, known, scope)
end


"""
    _ss_reference_point(spec, ss_spec) -> (ref_point::Dict{Symbol,Float64}, ref_params)

The values `find_ss` seeds its first iterate with: pins, yaml guesses (1.0
default, mirroring SteadyState.jl `get(ss_spec.guesses, k, 1.0)`), exogenous
variables at 0, all params (calibrated ones at their guesses), deferred params
at their target's value. F-12 invariant (d) evaluates every sequential step of
the steady-state reduction here — a chain that cannot be evaluated finitely at
this point would kill the solver's first residual evaluation — and the
transition reducer's zero-pivot guard (`_qr_pivot_degenerate`) evaluates its
inversion coefficients at the same point. `ref_params` is the merged parameter
NamedTuple the accompanying `RuntimeScope` is built from.
"""
function _ss_reference_point(spec::ModelSpec, ss_spec::SteadyStateSpec)
    pinned_set = Set{Symbol}(keys(ss_spec.fixed))
    ref_point  = Dict{Symbol, Float64}(pairs(ss_spec.fixed))
    for k in vars_of_type(spec, :endogenous)
        k ∈ pinned_set && continue
        ref_point[k] = Float64(get(ss_spec.guesses, k, 1.0))
    end
    for k in vars_of_type(spec, :exogenous)
        haskey(ref_point, k) || (ref_point[k] = 0.0)
    end
    ref_params = merge(merge(spec.known_params, ss_spec.fixed_params),
                       Dict(k => v.guess for (k, v) in spec.unknown_params))
    for (k, v) in pairs(ref_params)
        haskey(ref_point, k) || (ref_point[k] = Float64(v))
    end
    for (p, v) in spec.deferred_params
        haskey(ref_point, v) && (ref_point[p] = ref_point[v])
    end
    return ref_point, ref_params
end


# ─────────────────────────────────────────────────────────────────────────────
# eval_sequential! — execute sequential steps inside an LM iteration
# ─────────────────────────────────────────────────────────────────────────────

"""
    eval_sequential!(vals::Dict{Symbol,Float64},
                     steps::Vector{SequentialStep},
                     params_nt;
                     deferred_params::AbstractDict{Symbol,Symbol} = Dict{Symbol,Symbol}(),
                     heterogeneity = NamedTuple(),
                     user_fns = NamedTuple()) -> nothing

Evaluate each sequential step in topological order, writing results into `vals`.
`vals` must already contain all pinned values and any free-`STEADY()` param values
for this LM iteration (keyed by param name). `params_nt` is the current fully-merged
parameter NamedTuple — its entries are merged into `vals` before evaluation so
equation expressions can reference model parameters directly.

`deferred_params` maps a `STEADY(var)` parameter name → the variable `var` it
mirrors. Each such param is bound in `vals` to `var`'s current value: at the start
for vars already known (pinned / LM-endog / params), and immediately after the step
that resolves `var` otherwise. The topological order guarantees `var` is resolved
before any sequential step that uses the deferred param (such a step references
`var` too, so MTK orders it after `var`).

`heterogeneity` (the model's grids) and `user_fns` (its table of user functions)
go, with `params_nt`, into the `RuntimeScope` that any user runtime function in
a sequential step is called with.
"""
function eval_sequential!(vals::Dict{Symbol, Float64},
                           steps::Vector{SequentialStep},
                           params_nt;
                           deferred_params::AbstractDict{Symbol,Symbol} = Dict{Symbol,Symbol}(),
                           heterogeneity = NamedTuple(),
                           user_fns = NamedTuple())
    # Merge all params into the lookup dict so expressions can reference them
    for (k, v) in pairs(params_nt)
        haskey(vals, k) || (vals[k] = Float64(v))
    end
    # Bind deferred params whose target variable is already known.
    for (p, v) in deferred_params
        haskey(vals, v) && (vals[p] = vals[v])
    end

    # Scope for any user runtime function appearing in a sequential step: the live
    # (merged) params, the model's heterogeneity grids and its table of user
    # functions. `nothing` would also work for user-fn-free models, but building
    # it unconditionally is cheap.
    scope = RuntimeScope(params_nt, heterogeneity, user_fns)

    for step in steps
        vals[step.var] = _eval_ss_str(step.rhs_str, vals, scope)
        # A STEADY(var) param mirroring this just-resolved var: bind it now so
        # later steps (which, if they use it, also reference `var`) see it.
        for (p, v) in deferred_params
            v == step.var && (vals[p] = vals[step.var])
        end
    end
    return nothing
end


# ─────────────────────────────────────────────────────────────────────────────
# analyze_ss_structure — main entry point
# ─────────────────────────────────────────────────────────────────────────────

"""
    analyze_ss_structure(spec::ModelSpec, ss_spec::SteadyStateSpec;
                         tall_choice::Symbol = :numeric) -> SSStructure

Perform compile-time structural analysis of the steady-state equation system
and return a plan (`SSStructure`) that minimizes the LM search dimension.

The heavy lifting is delegated to `_mtk_structural_analysis`, which routes the
system through ModelingToolkit's `structural_simplify`. This function sets up the
classification (endogenous / Σ-aggregated / pinned / free; free vs pinned STEADY()
params; deferred-param aliasing) and post-processes MTK's output into an
`SSStructure`.

### Pipeline (in `_mtk_structural_analysis`)

1. **Classify variables**: free endogenous (= endogenous − pinned), Σ-aggregated
   (`:heterogeneous`) modeled as opaque household nodes, and the free STEADY()
   params (always forced genuine — calibrated by the outer LM solver).

2. **Convert** each non-Σ equation to a Symbolics equation; drop equations that
   reduce to only known symbols (pinned vars + params).

3. **Tall-system set-aside** (Layer A): if pinning leaves the system tall (more
   equations than unknowns), the extra equations are set aside so MTK sees a square
   system — chosen by the rank of the Jacobian at the reference point
   (`_tall_drop_numeric`), or by a maximum bipartite matching when the values cannot
   decide (or when `tall_choice = :structural`). `analyze_ss_structure` lists them
   with the residuals, and `find_ss`
   checks them after the square search. No-op when the system is already square.

4. **`structural_simplify`**: MTK matches equations to unknowns and tears the
   system; `observed(ssys)` are the sequential (analytically-resolved) variables,
   `unknowns(ssys)` the genuine LM unknowns. If MTK still can't balance the system,
   Layer B falls back to an unreduced (all-genuine, least-squares) plan rather than
   erroring.

5. **Post-process**: demote sequential vars with no runtime-evaluable equation back
   to genuine; a redundancy check (`_is_residual_trivial` after substituting the
   resolved sequentials) decides which original equations are consumed, leaving the
   rest as LM residuals (`genuine_eq_indices`).

A genuinely non-square system (no clean redundancy to drop) is not an error: the
non-square `@warn` below fires and the LM solver minimizes ‖F‖² via least-squares.
"""
function analyze_ss_structure(spec::ModelSpec, ss_spec::SteadyStateSpec;
                              tall_choice::Symbol = :numeric)::SSStructure
    endog_keys    = collect(Symbol, vars_of_type(spec, :endogenous))
    het_keys      = collect(Symbol, vars_of_type(spec, :heterogeneous))
    # A STEADY() param pinned in this SS spec's `fixed:` block (→ ss_spec.fixed_params)
    # is a concrete known, not an LM unknown — drop it from the search set and treat
    # it as a constant for the structural analysis (its value flows through
    # `ss_spec.fixed_params` into `full_params` at solve time, like a known_param).
    pinned_param_set = Set{Symbol}(keys(ss_spec.fixed_params))
    steady_params    = Symbol[p for p in keys(spec.unknown_params) if p ∉ pinned_param_set]
    pinned_set       = Set{Symbol}(keys(ss_spec.fixed))
    free_endog       = Symbol[k for k in endog_keys if k ∉ pinned_set]
    pinned_vals      = Dict{Symbol, Float64}(pairs(ss_spec.fixed))   # model-VARIABLE pins only
    eq_strs          = String[eq.text for eq in spec.equations]

    # Known symbols for MTK: model params + pinned vars + pinned STEADY() params +
    # exog vars. STEADY(var) deferred params are NOT added as separate knowns here —
    # instead they are passed as `deferred_aliases` and rewritten inside
    # `_mtk_structural_analysis` to share the same Symbolics object as their target
    # variable, which is the structural encoding of "at SS, the deferred param
    # equals its target var". *Free* STEADY() params (the LM unknowns) are NOT
    # passed as known, so MTK can identify if any are genuinely sequential (and
    # they get force-genuined).
    known_syms = Set{Symbol}(keys(spec.known_params)) ∪
                 pinned_set ∪ pinned_param_set ∪
                 Set{Symbol}(collect(Symbol, vars_of_type(spec, :exogenous)))

    # F-12 invariant (d) reference point — see `_ss_reference_point`. The
    # transition reducer's zero-pivot guard evaluates at the same point.
    ref_point, ref_params = _ss_reference_point(spec, ss_spec)
    ref_scope = RuntimeScope(ref_params, spec.heterogeneity, _model_user_fns(spec))

    # `_SEARCH_CTX`: label the aggregate-block reduction's search-cost trace records so
    # they are distinguishable from the per-EGM-stage `_mtk_structural_analysis`
    # calls (which stamp their branch/stage instead).
    result = @with(_SEARCH_CTX => (branch = "ss_aggregate", stage = ""),
                   _mtk_structural_analysis(
                       eq_strs, free_endog, het_keys, spec.hh_agg_inputs,
                       steady_params,        # only the *free* STEADY() params
                       known_syms, true;
                       deferred_aliases = spec.deferred_params,
                       ref_point = ref_point,
                       ref_scope = ref_scope,
                       pinned_endog = Set{Symbol}(k for k in endog_keys
                                                  if k ∈ pinned_set),
                       tall_choice = tall_choice))

    # Strip STEADY() params from genuine_vars — they are tracked separately.
    steady_set    = Set{Symbol}(steady_params)
    lm_endog_vars = [v for v in result.genuine_vars if v ∉ steady_set]
    seq_steps     = result.seq_steps
    # The equations the tall drop set aside were left out of the REDUCTION only,
    # which needs a square system. The steady state needs every equation, so they
    # are listed with the residuals: `find_ss` searches the square part first and
    # checks them at its point, and if they fail it searches every row,
    # H̃(U_g) = [H(U_g); F_D(M(U_g))], evaluated at the full point the chain
    # reconstructs — least squares, whose extra rows restore the rank when the
    # reduced system H is singular at the steady state (`_find_ss_phases`).
    lm_eq_indices = sort!(union(result.genuine_eq_indices, result.tall_dropped))

    n_lm_total = length(lm_endog_vars) + length(steady_params)
    n_lm_resid = length(lm_eq_indices)
    if n_lm_total != n_lm_resid - length(result.tall_dropped)
        helix_warn(:HX_SS_LM_NONSQUARE; n_unknowns = n_lm_total,
                   n_endog = length(lm_endog_vars),
                   n_params = length(steady_params), n_resid = n_lm_resid)
    end

    return SSStructure(pinned_vals, seq_steps, het_keys,
                       lm_endog_vars, lm_eq_indices, steady_params,
                       result.tall_dropped)
end


"""
    unreduced_ss_structure(reduced::SSStructure, n_eq::Int) -> SSStructure

Build the UNREDUCED counterpart of a reduced SS structure: every sequential
variable is promoted back to an LM unknown and every model equation becomes an
LM residual. Used by `find_ss(...; ss_reduction=false)` to solve the full
square system directly (bypassing the MTK structural reduction), so the reduced
and unreduced solves can be compared without hand-written scripts.

The `fixed:` pins, HH-output (Σ-aggregate) vars, and STEADY() params are carried
over unchanged — those are economic/structural, not reduction artifacts. The
result is square: the reduced system removed one equation per sequential step
(`|lm_endog| + |steady| = n_eq - |seq|`), so re-adding both gives
`(|lm_endog| + |seq|) + |steady| = n_eq`.
"""
function unreduced_ss_structure(reduced::SSStructure, n_eq::Int)::SSStructure
    free_endog = vcat(reduced.lm_endog_vars,
                      Symbol[s.var for s in reduced.sequential_steps])
    return SSStructure(reduced.pinned_vals, SequentialStep[], reduced.hh_output_vars,
                       free_endog, collect(1:n_eq), reduced.steady_param_keys)
end


# ─────────────────────────────────────────────────────────────────────────────
# expand_x_full — lazy memoised resolver
#
# Sequential steps may reference each other ACROSS PERIODS (e.g. `Y_t = f(Y(+1))`
# when both Y_t and Y_{t+1} are sequential). A strict forward time-walk cannot
# satisfy this. Instead we resolve `(var, period)` pairs on demand: any symbol
# encountered in a RHS expression is looked up via `resolve(sym, abs_period)`,
# which:
#   • for params / exog / genuine vars / boundary periods, returns the value
#     directly from `mod.params` / `exog_paths` / `x_genuine` / SS dicts;
#   • for sequential vars at interior periods, recursively evaluates the var's
#     defining step (memoising the result so each (var, period) is computed
#     at most once).
#
# The recursion terminates at the [1, T1] boundary (sequential lookups outside
# that range fall through to ss_initial / ss_ending). Same-period self-cycles
# (`Y_t = f(Y_t, ...)` with Y sequential) — which would indicate an MTK bug —
# are detected via an `in_progress` set and reported with a clear error.
#
# Type-generic on TF so ForwardDiff Duals propagate through the chain rule.
# ─────────────────────────────────────────────────────────────────────────────

"""
    expand_x_full(x_genuine, exog_paths, mod, tr, ss_initial, ss_ending)
        -> Vector{TF}

Given the reduced search vector `x_genuine` (length `n_g × (T-1)`), expand to
the full endogenous vector (length `n_endog × (T-1)`) by lazily resolving each
sequential variable at each transition period from the structural reduction's
RHS expressions. Cross-period references like `Y(+1)` and `π(-1)` are resolved
recursively against the appropriate period (with boundary fall-through to
`ss_initial.vars` / `ss_ending.vars`), then memoised.
"""
function expand_x_full(x_genuine  :: AbstractVector{TF},
                        exog_paths :: NamedTuple,
                        mod        :: SequenceModel,
                        tr         :: TransitionReduction,
                        ss_initial,
                        ss_ending) where TF
    @unpack T, n_endog = mod.compspec
    T1             = T - 1
    all_endog_keys = collect(Symbol, vars_of_type(mod, :endogenous))
    n_g            = length(tr.genuine_var_keys)

    # Symbol → genuine-var index (1-based) inside each period block of x_genuine
    genuine_idx = Dict{Symbol, Int}()
    for (i, sym) in enumerate(tr.genuine_var_keys)
        genuine_idx[sym] = i
    end

    # Symbol → pre-parsed RHS AST for each sequential step (avoids re-parsing
    # on every call inside hot Jacobian loops).
    step_ast = Dict{Symbol, Any}()
    for step in tr.sequential_steps
        step_ast[step.var] = Meta.parse(strip(step.rhs_str))
    end

    exog_syms = Set{Symbol}(keys(exog_paths))
    params_nt = mod.params

    # Scope for any user runtime function in a sequential step (built once). Params
    # are fixed over the transition, so this carries Float64 params + grids; the
    # function's variable arguments arrive as `TF` (possibly AD `Dual`s) and the
    # result flows back as `TF`, differentiated through.
    uf_scope = RuntimeScope(params_nt, mod.heterogeneity, _model_user_fns(mod))

    memo        = Dict{Tuple{Symbol, Int}, TF}()
    in_progress = Set{Tuple{Symbol, Int}}()

    # `resolve` and `eval_at` are mutually recursive closures. Julia resolves
    # the references at call time, so the order of definition doesn't matter.
    function eval_at(expr, base_period::Int) :: TF
        if expr isa Number
            return convert(TF, expr)
        elseif expr isa Symbol
            return resolve(expr, base_period)
        elseif expr isa Expr && expr.head == :call
            func = expr.args[1]
            # VAR(±n): resolve at base_period + offset
            if func isa Symbol && length(expr.args) == 2 && expr.args[2] isa Integer
                return resolve(func, base_period + expr.args[2])
            end
            # User runtime function (a `:user_runtime` OpaqueBlock reduced into this
            # sequential step): call the real function with the injected scope.
            # `invokelatest` for world-age safety; `Dual` args differentiate through.
            if func isa Symbol && haskey(uf_scope.ufns, func)
                uargs = TF[eval_at(a, base_period) for a in expr.args[2:end]]
                return convert(TF, Base.invokelatest(_ufn(uf_scope, func), uf_scope, uargs...))
            end
            args = TF[eval_at(a, base_period) for a in expr.args[2:end]]
            if     func == :+     return length(args) == 1 ? args[1] : sum(args)
            elseif func == :-     return length(args) == 1 ? -args[1] : args[1] - args[2]
            elseif func == :*     return prod(args)
            elseif func == :/     return args[1] / args[2]
            elseif func == Symbol("//") return args[1] / args[2]   # rational literal (e.g. 3//2) from symbolic isolation
            elseif func == :^     return args[1] ^ args[2]
            elseif func == :log   return (v = args[1]; v > 0  ? log(v)   : oftype(v, NaN))
            elseif func == :ln    return (v = args[1]; v > 0  ? log(v)   : oftype(v, NaN))
            elseif func == :exp   return exp(args[1])
            elseif func == :sqrt  return (v = args[1]; v >= 0 ? sqrt(v)  : oftype(v, NaN))
            elseif func == :cbrt  return cbrt(args[1])
            elseif func == :abs   return abs(args[1])
            elseif func == :sign  return sign(args[1])
            elseif func == :min   return min(args...)
            elseif func == :max   return max(args...)
            elseif func == :log10 return (v = args[1]; v > 0  ? log10(v) : oftype(v, NaN))
            elseif func == :log2  return (v = args[1]; v > 0  ? log2(v)  : oftype(v, NaN))
            else
                helix_error(:HX_TR_EXPAND_EXPR; issue = :unsupported_fn, expr,
                            fn = func)
            end
        end
        helix_error(:HX_TR_EXPAND_EXPR; issue = :other, expr, got = typeof(expr))
    end

    function resolve(sym::Symbol, ap::Int) :: TF
        # Time-invariant: params first (may shadow boundary lookups for any
        # symbols that legitimately appear in both — e.g. r_n).
        haskey(params_nt, sym) && return convert(TF, Float64(params_nt[sym]))

        # Out-of-range periods: fall through to SS boundary values + clamped exog.
        # Exogenous values keep their own element type: the perturbation solver
        # differentiates in the shock direction with Duals in the paths.
        if ap < 1
            # A Dual is kept: the perturbation solver differentiates in the
            # direction of the initial state (`_initial_along`).
            if haskey(ss_initial.vars, sym)
                v0 = ss_initial.vars[sym]
                return v0 isa ForwardDiff.Dual ? convert(TF, v0) : convert(TF, Float64(v0))
            end
            sym ∈ exog_syms && return convert(TF, exog_paths[sym][1])
            helix_error(:HX_TR_EXPAND_EXPR; issue = :boundary, expr = sym,
                        sym, p = ap)
        elseif ap > T1
            haskey(ss_ending.vars, sym) && return convert(TF, Float64(ss_ending.vars[sym]))
            sym ∈ exog_syms && return convert(TF, exog_paths[sym][T1])
            helix_error(:HX_TR_EXPAND_EXPR; issue = :boundary, expr = sym,
                        sym, p = ap)
        end

        # Interior period: exog → genuine → sequential.
        sym ∈ exog_syms && return convert(TF, exog_paths[sym][ap])

        if haskey(genuine_idx, sym)
            return x_genuine[(ap - 1) * n_g + genuine_idx[sym]]
        end

        if haskey(step_ast, sym)
            haskey(memo, (sym, ap)) && return memo[(sym, ap)]
            (sym, ap) ∈ in_progress &&
                error("expand_x_full: cyclic same-period dependency on (:$sym, $ap). " *
                      "MTK should have collapsed this into the genuine set.")
            push!(in_progress, (sym, ap))
            val = eval_at(step_ast[sym], ap)
            delete!(in_progress, (sym, ap))
            memo[(sym, ap)] = val
            return val
        end

        helix_error(:HX_TR_EXPAND_EXPR; issue = :uncat, expr = sym, sym, p = ap)
    end

    # Lead chains resolve backward in time. A sequential step whose RHS reads a
    # sequential variable at a lead — `rstar = rstar(+1)`, a constant pinned by
    # its terminal condition, is the canonical case — recurses from t = 1 all
    # the way to the horizon before the first value is memoised: T nested
    # `eval_at` frames, each carrying the Jacobian's Dual type. At T = 300 that
    # fits on the stack; at T = 800 it overflowed (2026-09-22, a two-asset model).
    # Filling those steps from T1 down to 1 first makes every resolve recurse
    # one period at most; lag chains (`P = P(-1)(1+π)`) already run that way
    # under the forward main loop below.
    lead_steps = Symbol[step.var for step in tr.sequential_steps
                        if _reads_sequential_lead(step_ast[step.var], step_ast)]
    for t in T1:-1:1, sym in lead_steps
        resolve(sym, t)
    end

    x_full = Vector{TF}(undef, n_endog * T1)
    for t in 1:T1, (j, sym) in enumerate(all_endog_keys)
        x_full[(t - 1) * n_endog + j] = resolve(sym, t)
    end
    return x_full
end

# Does this sequential step's RHS reference any sequential variable at a
# positive offset (`x(+k)`)? Such steps are evaluated horizon-first by
# `expand_x_full` (see the lead-chain note there).
function _reads_sequential_lead(ast, step_ast)
    ast isa Expr || return false
    if ast.head == :call && length(ast.args) == 2 &&
       ast.args[1] isa Symbol && ast.args[2] isa Integer
        return ast.args[2] > 0 && haskey(step_ast, ast.args[1])
    end
    return any(_reads_sequential_lead(a, step_ast) for a in ast.args)
end


# ─────────────────────────────────────────────────────────────────────────────
# Shared time-shift / Σ-reference string helpers
# (`build_transition_reduction` itself lives in QuotientReductionIntegration.jl —
#  the quotient-graph reduction.)
# ─────────────────────────────────────────────────────────────────────────────

# True if `eq` contains a Dynare time-shift term — an identifier immediately
# followed by a parenthesized signed integer, e.g. `K(-1)` or `π(+1)`. The leading
# identifier character distinguishes a genuine lag/lead from a numeric coefficient
# like `(-2)`; `\p{L}` covers unicode variable names (π, β, …), and `\p{M}` a
# name that ends in an accent, `K̃(-1)` (2026-12-07: K̃ is K and U+0303).
const _TIME_SHIFT_RE = r"[\p{L}\p{M}\p{N}_]\s*\(\s*[+-]\s*\d+\s*\)"
_has_time_shift(eq::AbstractString)::Bool = occursin(_TIME_SHIFT_RE, eq)

# True if the equation references a household aggregate Σ(·).
_references_sigma(eq::AbstractString)::Bool = occursin("Σ", eq)
