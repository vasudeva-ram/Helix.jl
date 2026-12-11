# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ModelExpressions.jl — what a model file may say, and how Helix evaluates it.
#
# A model file is data. Its expressions are read as mathematics over the names
# the model declares, never as Julia code. Before this file existed, parameter
# values, `fixed:` entries and `HETERO(...)` were handed to `Core.eval`, function
# names resolved through `Main`, and an equation could call any function Julia
# knows; a model file could therefore run arbitrary code, and an undeclared `π`
# silently meant 3.14159. Model strings are now evaluated in a closed
# namespace.
#
# Three pieces, used by the parser:
#
#   check_model_expressions(yaml, ns)  — run once per build, after parsing and
#       before the first equation is compiled into code: every expression in
#       the (lowered) model file may use only the model's declared names, `Inf`
#       and `NaN`, the functions below, time shifts of time-varying names, and
#       the functions of the model's own function file. Anything else stops the
#       build, naming the place and the symbol.
#   _lookup_fn(name)  — a function NAME in the file (a call in a field of a
#       state, in `path:` or in an equation) resolves to the model's function
#       file or to Helix's built-ins, and nowhere else.
#   _eval_model_expr(ex, lookup)  — evaluates a checked expression by walking
#       it; it calls only the functions in its tables, so it cannot reach
#       anything else even if the check were bypassed.

# ── What an expression may contain ───────────────────────────────────────────

const _EXPR_ARITH = Dict{Symbol, Function}(:+ => +, :- => -, :* => *, :/ => /, :^ => ^)

# The functions every stage of the solve supports (the steady-state reduction,
# the household compiler, the residuals); the Reference page "Aggregate
# variables & equations › Functions" lists the same set. Extend deliberately,
# and only with a function every stage handles.
const _EXPR_MATH = Dict{Symbol, Function}(
    :exp => exp, :log => log, :ln => log, :log10 => log10, :log2 => log2,
    :sqrt => sqrt, :cbrt => cbrt, :abs => abs, :sign => sign,
)

# Comparisons appear only as the top of a constraint (`a >= 0`).
const _EXPR_COMPARE = Set{Symbol}([:>=, :<=, :>, :<, :(==), :≥, :≤])

# Helix's own markers; their arguments are checked like any expression.
const _EXPR_MARKERS = Set{Symbol}([:Σ, :STEADY, :HETERO])

# Inside `HETERO(...)` only: a dimension's fields, and reductions over a grid.
const _EXPR_DIM_FIELDS = (:n, :grid)
const _EXPR_REDUCERS = Dict{Symbol, Function}(
    :sum => sum, :maximum => maximum, :minimum => minimum,
    :length => length, :first => first, :last => last,
)

const _EXPR_CONSTANTS = Dict{Symbol, Float64}(:Inf => Inf, :NaN => NaN)

"""
Helix's built-in functions that a model file may call in `grid:`, `process:`
or `path:`. Every other function name must come from the model's own function
file.
"""
const HELIX_BUILTIN_FNS = (:double_exponential, :rouwenhorst_discretization, :ar1_path)

# Keys whose values are names or text, never expressions. Everything else that
# holds a string is checked as an expression, so a key added later is checked
# by default.
const _EXPR_TEXT_KEYS = Set{String}([
    "description", "name", "agent_name", "function_file", "type", "labels",
    "use", "comment",
])
# Keys that declare a name: the value must be an identifier (states may carry
# their lag, `a(-1)`), and it joins the model's vocabulary.
const _EXPR_DECL_KEYS = Set{String}([
    "param", "variable", "state", "envelope_var", "policy", "multiplier",
    "defined_var", "aggregate_var", "clearing_var",
])
# Subtrees that are never evaluated as expressions: solver settings (matched
# against fixed lists or converted with `Float64`) and guesses (read by a number
# parser).
const _EXPR_SKIP_KEYS = Set{String}(["solution", "guesses"])
# The fields of a state and the path of an exogenous variable. Each may be a
# call with keyword arguments, `"my_grid(n = 7, ρ = 0.9)"` (Vasudeva
# 2026-11-28, 2026-12-02), to a function of the function file or
# to one of Helix's built-ins; keyword arguments are refused everywhere else.
const _EXPR_DIMFN_KEYS = ("grid", "transition", "process", "equilibrium_distribution", "path")   # a tuple: no state


# ── The model's own names ────────────────────────────────────────────────────

"""
    _model_own_bindings(ns) -> (fns::Set{Symbol}, consts::Set{Symbol})

The names the model's function file defines: its functions, and its other
bindings (constants). Names the module merely sees — Base, Helix — are not
the file's, and are excluded.
"""
function _model_own_bindings(ns)
    fns = Set{Symbol}(); consts = Set{Symbol}()
    ns === nothing && return (fns, consts)
    m = ns.mod
    for s in Base.invokelatest(names, m; all = true)
        s in (:Helix, :include, :eval, nameof(m)) && continue
        startswith(string(s), '#') && continue
        Base.invokelatest(isdefined, m, s) || continue
        Base.binding_module(m, s) === m || continue
        obj = Base.invokelatest(getfield, m, s)
        obj isa Module && continue
        push!(obj isa Function ? fns : consts, s)
    end
    return (fns, consts)
end

# A declared name: `K`, `a(-1)`, `Va` → the identifier, or `nothing`.
function _declared_identifier(s::AbstractString)
    m = match(r"^\s*([^\s()=]+)\s*(\(\s*[-+]?\s*\d+\s*\))?\s*$", s)
    m === nothing && return nothing
    Base.isidentifier(m.captures[1]) || return nothing
    return Symbol(m.captures[1])
end

# Collect every name the file declares, in two sets: `names` (anything an
# expression may mention) and `varying` (names that change over time, the only
# ones that may carry a time shift `x(±k)`). Parameters, the named vectors of a
# state's `grid:` (`ηj: [...]`) and the keys of `fixed:` / `guesses:` are names but
# not time-varying: a parameter `exit` must not make `exit(1)` legal, because
# the equation compiler turns shifts of variables, not of parameters, into data
# access.
function _collect_declared_names!(names::Set{Symbol}, varying::Set{Symbol}, x,
                                  key::String = "", parent::String = "")
    if x isa AbstractDict
        for (k, v) in x
            ks = string(k)
            if ks in ("fixed", "guesses", "grid") && v isa AbstractDict
                for kk in keys(v)
                    id = _declared_identifier(string(kk))
                    id === nothing || push!(names, id)
                end
            end
            _collect_declared_names!(names, varying, v, ks, key)
        end
    elseif x isa AbstractVector
        for v in x
            _collect_declared_names!(names, varying, v, key, parent)
        end
    elseif x isa AbstractString
        if key in _EXPR_DECL_KEYS
            id = _declared_identifier(x)
            if id !== nothing
                push!(names, id)
                key == "param" || push!(varying, id)
            end
        end
    end
    return names
end


# ── The check ────────────────────────────────────────────────────────────────

struct _ExprScope
    names   :: Set{Symbol}   # every name the model declares
    varying :: Set{Symbol}   # the time-varying ones (may carry a shift)
    fns     :: Set{Symbol}   # functions of the model's function file
    consts  :: Set{Symbol}   # other bindings of the model's function file
end

# Remove line numbers and one-statement blocks (`Y(+1) = C` parses as a
# short-form function definition whose body is a block).
_expr_strip(ex) = ex
function _expr_strip(ex::Expr)
    ex.head === :macrocall && return ex   # refused anyway; its printer needs the line node
    args = [_expr_strip(a) for a in ex.args if !(a isa LineNumberNode)]
    if ex.head === :block && length(args) == 1
        return args[1]
    end
    return Expr(ex.head, args...)
end

# An integer time shift: `1`, `-1`, `+1`.
function _expr_shift_arg(a)
    a isa Integer && return true
    a isa Expr && a.head === :call && length(a.args) == 2 &&
        a.args[1] in (:+, :-) && a.args[2] isa Integer && return true
    return false
end

"""
    _check_expr(ex, scope, where; hetero = false, top = true, dims = Set{Symbol}(),
                kwcall = false)

Throws a registry error if `ex` uses anything a model expression may not use.
`where` names the place in the file, for the message. `dims` holds the state
names whose fields (`a.n`, `a.grid`) may be used inside `HETERO(...)`. With
`kwcall = true`, a call may also go to one of Helix's built-ins, and a call to
a function of the function file or a built-in may take keyword arguments.
"""
function _check_expr(ex, scope::_ExprScope, where::AbstractString;
                     hetero::Bool = false, top::Bool = true, dims = Set{Symbol}(),
                     kwcall::Bool = false)
    rec(a; t = false, h = hetero) = _check_expr(a, scope, where; hetero = h, top = t, dims)
    if ex isa Bool || ex isa Real
        return nothing
    elseif ex isa Symbol
        (ex in scope.names || ex in scope.consts || haskey(_EXPR_CONSTANTS, ex) ||
         (hetero && ex in dims)) && return nothing
        # A function of the model's own file, named as a value (a `manual_entry`
        # field that names its builder).
        ex in scope.fns && return nothing
        helix_error(:HX_PARSE_EXPR_UNKNOWN; where, name = ex)
    elseif ex isa Expr
        h = ex.head
        if h === :call
            f = ex.args[1]
            args = ex.args[2:end]
            f isa Symbol ||
                helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :qualified, text = string(ex))
            if haskey(_EXPR_ARITH, f) || haskey(_EXPR_MATH, f) || f in _EXPR_MARKERS
                if f === :STEADY
                    length(args) <= 1 ||
                        helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :steady, text = string(ex))
                    isempty(args) || args[1] isa Symbol ||
                        helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :steady, text = string(ex))
                    isempty(args) || rec(args[1])
                    return nothing
                end
                for a in args
                    rec(a; h = hetero || f === :HETERO)
                end
                return nothing
            elseif f in _EXPR_COMPARE
                top || helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :comparison,
                                   text = string(ex))
                foreach(rec, args)
                return nothing
            elseif hetero && haskey(_EXPR_REDUCERS, f)
                foreach(a -> rec(a), args)
                return nothing
            elseif f in scope.fns || (kwcall && f in HELIX_BUILTIN_FNS)
                for a in args
                    if kwcall && a isa Expr && a.head === :kw       # `f(n = 7)`
                        rec(a.args[2])
                    elseif kwcall && a isa Expr && a.head === :parameters   # `f(x; n = 7)`
                        for p in a.args
                            rec(p isa Expr && p.head === :kw ? p.args[2] : p)
                        end
                    else
                        rec(a)
                    end
                end
                return nothing
            elseif (f in scope.varying) && length(args) == 1 && _expr_shift_arg(args[1])
                return nothing                          # a time shift, `Y(+1)`
            elseif f in scope.names
                helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :shift, text = string(ex))
            elseif length(args) == 1 && _expr_shift_arg(args[1])
                # `Vk(+1)` with no `Vk` declared: the name is missing, not a function.
                helix_error(:HX_PARSE_EXPR_UNKNOWN; where, name = f)
            else
                helix_error(:HX_PARSE_EXPR_FN; where, name = f)
            end
        elseif h === :(=)
            top || helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :assignment,
                               text = string(ex))
            foreach(rec, ex.args)
            return nothing
        elseif h === :. && hetero
            # `a.n`, `a.grid` — a dimension's field, inside HETERO only.
            length(ex.args) == 2 && ex.args[1] isa Symbol && ex.args[1] in dims &&
                ex.args[2] isa QuoteNode && ex.args[2].value in _EXPR_DIM_FIELDS ||
                helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :field, text = string(ex))
            return nothing
        elseif h in (:vect, :vcat, :hcat, :row, :tuple)
            foreach(rec, ex.args)
            return nothing
        elseif h === :block
            helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :statements, text = string(ex))
        elseif h in (:incomplete, :error)
            helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :unparsable, text = string(ex))
        else
            # `x = 0.0` for a keyword argument, not Julia's internal form of it.
            text = h === :kw && length(ex.args) == 2 ? "$(ex.args[1]) = $(ex.args[2])" : string(ex)
            helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = _expr_construct(h), text)
        end
    elseif ex isa AbstractString || ex isa AbstractChar
        helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :text, text = repr(ex))
    else
        helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :other, text = repr(ex))
    end
end

# The phrase table key for a construct a model expression may not use.
_expr_construct(h::Symbol) =
    h === :macrocall                    ? :macro      :
    h in (:string, :quote, :$)          ? :text       :
    h === :.                            ? :field      :
    h === :ref                          ? :indexing   :
    h in (:->, :function, :let, :do)    ? :function   :
    h in (:if, :elseif, :&&, :||, :?)   ? :branch     :
    h in (:for, :while, :comprehension, :generator) ? :loop :
    h in (:kw, :parameters, :...)       ? :keyword    :
    h === :comparison                   ? :comparison :
    :other

"""
    _parse_model_string(s, where) -> Expr | Symbol | Number

Parses one expression string of the model file. A parse error, or more than
one statement, stops the build.
"""
function _parse_model_string(s::AbstractString, where::AbstractString)
    cleaned = replace(String(s), r"\$(\w+)" => s"\1")   # `$f(x)` → `f(x)`
    ex = try
        Meta.parse(cleaned; raise = false)
    catch
        helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :unparsable, text = s)
    end
    ex isa Expr && ex.head in (:incomplete, :error) &&
        helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :unparsable, text = s)
    ex isa Expr && ex.head === :toplevel &&
        helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :statements, text = s)
    return _expr_strip(ex)
end

"""
    check_model_expressions(yaml::AbstractDict, ns; extra_names = Symbol[]) -> nothing

Checks every expression of a (lowered) model file before any of it is compiled
into code: each may use only the model's declared names (plus `extra_names`,
the named vectors a `process:` function returns), `Inf` and `NaN`, the
mathematical functions Helix knows, time shifts of time-varying declared names,
and the functions of the model's own function file. The first violation stops the
build with HX-PARSE-EXPR-UNKNOWN, HX-PARSE-EXPR-FN or HX-PARSE-EXPR-SYNTAX.
"""
function check_model_expressions(yaml::AbstractDict, ns; extra_names = Symbol[])
    fns, consts = _model_own_bindings(ns)
    varying = Set{Symbol}()
    names = _collect_declared_names!(Set{Symbol}(), varying, yaml)
    union!(names, extra_names)   # named vectors returned by a `process:` function
    scope = _ExprScope(names, varying, fns, consts)
    dims  = Set{Symbol}()
    for b in get(yaml, "heterogeneous_blocks", [])
        b isa AbstractDict || continue
        for st in get(b, "state_spec", [])
            st isa AbstractDict || continue
            id = _declared_identifier(string(get(st, "state", "")))
            id === nothing || push!(dims, id)
        end
    end
    _check_tree(yaml, scope, dims)
    return nothing
end

# A place in the file that a reader recognizes, in either layout: the value of
# a parameter, a `fixed:` entry, or else the expression itself.
function _expr_place(ks::String, parent::AbstractDict, v)
    if ks == "value" && haskey(parent, "param")
        return "The value of parameter `$(parent["param"])`"
    end
    text = v isa AbstractString ? strip(v) : string(v)
    length(text) > 90 && (text = first(text, 87) * "…")
    return "In `$text`"
end

function _check_tree(x, scope::_ExprScope, dims::Set{Symbol}, parent = nothing,
                     key::String = "")
    if x isa AbstractDict
        for (k, v) in x
            ks = string(k)
            (ks in _EXPR_TEXT_KEYS || ks in _EXPR_SKIP_KEYS) && continue
            if ks in _EXPR_DECL_KEYS
                v isa AbstractString && _declared_identifier(v) === nothing &&
                    helix_error(:HX_PARSE_EXPR_SYNTAX; where = "In `$(ks): $(v)`",
                                what = :name, text = v)
            elseif ks == "grid" && v isa AbstractDict
                # Several named vectors on one state: `ηj: [0.6, 1.4, 1.0]`.
                for (gk, gv) in v
                    _check_value(gv, scope, dims, "In `grid: $(gk)`"; kwcall = true)
                end
            elseif ks in _EXPR_DIMFN_KEYS && (v isa AbstractString || v isa AbstractVector)
                where = v isa AbstractString ? _expr_place(ks, x, v) : "In `$(ks)`"
                _check_value(v, scope, dims, where; kwcall = true)
            elseif ks == "fixed" && v isa AbstractDict
                for (fk, fv) in v
                    _check_value(fv, scope, dims, "The `fixed:` value of `$(fk)`")
                end
            elseif ks == "entry" && v isa AbstractDict
                # A block's `entry:` section (Heterogeneity.jl, `_parse_entry_section`):
                # `distribution:` may be a map from state names to vectors; each
                # vector, or its entries, is an expression. Each value may also be
                # a call to a function of the function file with keyword
                # arguments, as the fields of `manual_entry` (2026-11-28).
                for (ek, ev) in v
                    if ev isa AbstractDict
                        for (sk, sv) in ev
                            _check_value(sv, scope, dims, "In `entry: $(ek): $(sk)`"; kwcall = true)
                        end
                    else
                        _check_value(ev, scope, dims, "In `entry: $(ek): $(ev)`"; kwcall = true)
                    end
                end
            else
                _check_tree(v, scope, dims, x, ks)
            end
        end
    elseif x isa AbstractVector
        for v in x
            _check_tree(v, scope, dims, parent, key)
        end
    elseif x isa AbstractString
        where = parent isa AbstractDict ? _expr_place(key, parent, x) : "In `$(strip(x))`"
        _check_value(x, scope, dims, where)
    end
    return nothing
end

function _check_value(v, scope::_ExprScope, dims::Set{Symbol}, where::AbstractString;
                      kwcall::Bool = false)
    if v isa AbstractVector
        foreach(e -> _check_value(e, scope, dims, where; kwcall), v)
        return nothing
    end
    v isa AbstractString || return nothing
    ex = _parse_model_string(v, where)
    _check_expr(ex, scope, where; dims, kwcall)
    return nothing
end


"""
    _assert_model_callable(f, where)

For the code generators that turn equations into compiled functions: a call
head that is not arithmetic, a comparison, a mathematical function, or `Σ` stops
the build. The checker has already refused such a call; this is the second
wall, at the point where the call would become code.
"""
function _assert_model_callable(f, where)
    f isa Symbol && (haskey(_EXPR_ARITH, f) || haskey(_EXPR_MATH, f) ||
                     f in _EXPR_COMPARE || f === :Σ) && return nothing
    helix_error(:HX_PARSE_EXPR_FN; where = string(where), name = f)
end


# ── Function names ───────────────────────────────────────────────────────────

"""
    _lookup_fn(name::String; builtins = true) -> Function

Resolves a function NAME from the model file: a function the model's own
function file defines, or (with `builtins = true`) one of Helix's built-ins
($(join(HELIX_BUILTIN_FNS, ", "))). Nothing else is reachable — not Base, not
Helix's other functions, not `Main`. Throws HX-PARSE-FN-RESOLVE otherwise.
"""
function _lookup_fn(name::String; builtins::Bool = true)
    sym = Symbol(name)
    ns  = _BUILD_NS[]
    if ns !== nothing && Base.invokelatest(isdefined, ns.mod, sym) &&
       Base.binding_module(ns.mod, sym) === ns.mod
        obj = Base.invokelatest(getfield, ns.mod, sym)
        obj isa Function ||
            helix_error(:HX_PARSE_FN_RESOLVE; issue = :notfn, name, got = typeof(obj))
        return obj
    end
    builtins && sym in HELIX_BUILTIN_FNS && return getfield(@__MODULE__, sym)
    helix_error(:HX_PARSE_FN_RESOLVE; issue = :notfound, name)
end


# ── Evaluation ───────────────────────────────────────────────────────────────

"""
    _is_expr_refusal(e) -> Bool

Whether `e` is the checker's or the evaluator's refusal (HX-PARSE-EXPR-*):
callers that wrap evaluation errors in a message of their own let it through,
so the reader sees which name or construct was refused.
"""
_is_expr_refusal(e) = e isa ErrorException && occursin("error code: HX-PARSE-EXPR-", e.msg)

# A function of the model's own file, or `nothing`.
function _model_own_fn(f::Symbol)
    ns = _BUILD_NS[]
    ns === nothing && return nothing
    (Base.invokelatest(isdefined, ns.mod, f) && Base.binding_module(ns.mod, f) === ns.mod) ||
        return nothing
    obj = Base.invokelatest(getfield, ns.mod, f)
    return obj isa Function ? obj : nothing
end

"""
    _eval_model_expr(ex, lookup; dims = nothing, where = "In a model expression") -> value

Evaluates a model expression by walking it. `lookup(sym)` returns the value of
a name or throws `UndefVarError` (the multi-pass `fixed:` resolver relies on
that to defer an entry). Calls go only to the arithmetic and mathematical
functions above, to the reductions inside `HETERO`, and to functions of the
model's own function file; `dims` binds dimension objects for `a.n`, `a.grid`.
Anything else raises HX-PARSE-EXPR-FN or HX-PARSE-EXPR-SYNTAX naming `where`.
Literals keep their Julia types, so the arithmetic is exactly what `Core.eval`
of the same expression gave.
"""
function _eval_model_expr(ex, lookup; dims = nothing, where::AbstractString = "In a model expression")
    rec(a) = _eval_model_expr(a, lookup; dims, where)
    (ex isa Real) && return ex
    if ex isa Symbol
        haskey(_EXPR_CONSTANTS, ex) && return _EXPR_CONSTANTS[ex]
        dims !== nothing && haskey(dims, ex) && return dims[ex]
        return lookup(ex)
    end
    if ex isa Expr
        if ex.head === :call
            f = ex.args[1]
            f isa Symbol ||
                helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :qualified, text = string(ex))
            if haskey(_EXPR_ARITH, f)
                return _EXPR_ARITH[f](map(rec, ex.args[2:end])...)
            elseif haskey(_EXPR_MATH, f)
                return _EXPR_MATH[f](map(rec, ex.args[2:end])...)
            elseif dims !== nothing && haskey(_EXPR_REDUCERS, f)
                return _EXPR_REDUCERS[f](map(rec, ex.args[2:end])...)
            end
            fn = _model_own_fn(f)
            fn === nothing && helix_error(:HX_PARSE_EXPR_FN; where, name = f)
            return Base.invokelatest(fn, map(rec, ex.args[2:end])...)
        elseif ex.head === :. && dims !== nothing && ex.args[1] isa Symbol &&
               haskey(dims, ex.args[1]) && ex.args[2] isa QuoteNode &&
               ex.args[2].value in _EXPR_DIM_FIELDS
            return getproperty(dims[ex.args[1]], ex.args[2].value)
        elseif ex.head === :block
            body = [a for a in ex.args if !(a isa LineNumberNode)]
            length(body) == 1 && return rec(body[1])
            helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :statements, text = string(ex))
        elseif ex.head === :.
            helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :field, text = string(ex))
        else
            helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = _expr_construct(ex.head),
                        text = string(ex))
        end
    end
    (ex isa AbstractString || ex isa AbstractChar || ex isa QuoteNode) &&
        helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :text, text = repr(ex))
    helix_error(:HX_PARSE_EXPR_SYNTAX; where, what = :other, text = repr(ex))
end
