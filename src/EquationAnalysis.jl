# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ─────────────────────────────────────────────────────────────────────────────
# EquationAnalysis.jl — generic AST and graph utilities for equation systems
#
# Model-agnostic helpers used by ModelCompilation (EGM block ordering) and
# the ReductionExperiments diagnostics.
#
# Public entry points:
#   collect_vars          — extract variable symbols from an expression string
#   build_symbol_incidence — equation × variable incidence via symbol presence
#   find_sequential_order  — greedy triangular-peel solve order
#   find_block_order       — bipartite matching + SCC block-lower-triangular order
# ─────────────────────────────────────────────────────────────────────────────

using Graphs


# ─────────────────────────────────────────────────────────────────────────────
# Built-in symbols that should never be treated as model variables/params
# ─────────────────────────────────────────────────────────────────────────────

const _BUILTIN_SYMS = Set{Symbol}([
    :+, :-, :*, :/, :^, :%, :.+, :.-, :.*, :./, :.^,
    :log, :exp, :sqrt, :cbrt, :abs, :sign, :min, :max,
    :sin, :cos, :tan, :asin, :acos, :atan, :sinh, :cosh, :tanh,
    :log10, :log2, :floor, :ceil, :round, :trunc,
    :isfinite, :isnan, :isinf, :zero, :one,
    Symbol("true"), Symbol("false"), Symbol("nothing"),
    :pi, :π, :e, Symbol("Inf"), Symbol("NaN"),
    :Bool, :Int, :Float64, :Float32,
    :call, :block, :return, Symbol("=>"),
])


# ─────────────────────────────────────────────────────────────────────────────
# collect_vars
# ─────────────────────────────────────────────────────────────────────────────

"""
    collect_vars(expr_str::String, candidate_syms) -> Set{Symbol}

Walk the AST of `expr_str` and return the subset of `candidate_syms` that
appear in it. Handles all Helix equation AST conventions:

- **Plain symbol**: `r` → `:r`
- **Lag / lead**: `r(-1)`, `Y(+1)` — the outer function symbol is the variable
- **Σ-aggregation**: `Σ(a)`, `Σ(ne)` — the argument symbol is the variable

Only symbols present in `candidate_syms` are returned; built-in operators and
functions are silently ignored.

`candidate_syms` may be any iterable of `Symbol`s.
"""
function collect_vars(expr_str::String, candidate_syms)::Set{Symbol}
    syms = Set{Symbol}(candidate_syms)
    found = Set{Symbol}()

    function walk(expr)
        expr isa Symbol && expr ∈ syms && push!(found, expr)
        expr isa Expr   || return

        if expr.head == :call
            func = expr.args[1]

            # Σ(x) aggregation notation: Expr(:call, :Σ, :x)
            if func === :Σ && length(expr.args) == 2
                arg = expr.args[2]
                arg isa Symbol && arg ∈ syms && push!(found, arg)
                return   # don't recurse — Σ itself is a keyword, not a var
            end

            # Lag / lead: VAR(±i) — Julia parses as Expr(:call, :VAR, integer)
            if func isa Symbol && length(expr.args) == 2 && expr.args[2] isa Integer
                func ∈ syms && push!(found, func)
                return   # terminal node; integer arg is not a variable
            end
        end

        for a in expr.args
            walk(a)
        end
    end

    for part in split(expr_str, r"[=<>]+"; limit = 10)
        try
            walk(Meta.parse(strip(String(part))))
        catch
        end
    end
    return found
end


# ─────────────────────────────────────────────────────────────────────────────
# build_symbol_incidence
# ─────────────────────────────────────────────────────────────────────────────

"""
    collect_vars_with_offsets(expr_str::String, candidate_syms)
        -> Dict{Symbol, Set{Int}}

Walk the AST of `expr_str` and return, for each symbol in `candidate_syms`
that appears, the set of time offsets with which it appears:

- Plain `r`      → offset  0
- Lag  `r(-1)`   → offset -1
- Lead `Y(+1)`   → offset +1

A symbol may appear with multiple offsets (e.g. both `π` and `π(+1)`).
Used by the ReductionExperiments diagnostics to detect cross-period dependencies
(production transition reduction extracts its own incidence in QuotientReduction.jl).
"""
function collect_vars_with_offsets(expr_str::String, candidate_syms) :: Dict{Symbol, Set{Int}}
    syms   = Set{Symbol}(candidate_syms)
    result = Dict{Symbol, Set{Int}}()

    function walk(expr)
        if expr isa Symbol
            expr ∈ syms && push!(get!(result, expr, Set{Int}()), 0)
        elseif expr isa Expr && expr.head == :call
            func = expr.args[1]
            # Lag / lead: VAR(±n) — Julia parses Y(+1) as Expr(:call, :Y, 1)
            if func isa Symbol && func ∈ syms &&
               length(expr.args) == 2 && expr.args[2] isa Integer
                push!(get!(result, func, Set{Int}()), expr.args[2])
                return   # terminal node; integer is not a sub-expression
            end
            # Σ(x) — treat argument as offset-0 appearance
            if func === :Σ && length(expr.args) == 2
                arg = expr.args[2]
                arg isa Symbol && arg ∈ syms &&
                    push!(get!(result, arg, Set{Int}()), 0)
                return
            end
            for a in expr.args[2:end]; walk(a); end
        elseif expr isa Expr
            for a in expr.args; walk(a); end
        end
    end

    for part in split(expr_str, r"[=<>]+"; limit = 10)
        try walk(Meta.parse(strip(String(part)))) catch end
    end
    return result
end


"""
    build_symbol_incidence(eq_strs::Vector{String},
                           var_syms::Vector{Symbol}) -> Matrix{Bool}

Build a `(k_eq × k_var)` Boolean incidence matrix `A` where `A[i,j] = true`
iff `var_syms[j]` appears symbolically in equation `i` (either side).

Uses `collect_vars` for presence detection — no symbolic differentiation.
Appropriate for aggregate equation dependency analysis (steady-state SCC,
Newton-path reduction). EGM compilation uses its own diff-based variant.
"""
function build_symbol_incidence(eq_strs::Vector{String},
                                var_syms::Vector{Symbol})::Matrix{Bool}
    k_eq  = length(eq_strs)
    k_var = length(var_syms)
    A = Matrix{Bool}(undef, k_eq, k_var)
    for (i, eq_str) in enumerate(eq_strs)
        vars_in_eq = collect_vars(eq_str, var_syms)
        for (j, v) in enumerate(var_syms)
            A[i, j] = v ∈ vars_in_eq
        end
    end
    return A
end


# ─────────────────────────────────────────────────────────────────────────────
# find_sequential_order
# ─────────────────────────────────────────────────────────────────────────────

"""
    find_sequential_order(A::Matrix{Bool}) -> Union{Vector{Tuple{Int,Int}}, Nothing}

Greedy triangular peel: repeatedly find an equation with exactly one remaining
unknown, assign it, remove that row/column, repeat. Returns an ordered list of
`(eq_idx, var_idx)` pairs if the system is fully lower-triangular after
permutation, or `nothing` otherwise.

Used as a fast pre-check before the full `find_block_order` call.
"""
function find_sequential_order(A::Matrix{Bool})::Union{Vector{Tuple{Int,Int}}, Nothing}
    k_eq, k_unk = size(A)
    k_eq == k_unk || return nothing
    k = k_eq

    rem_rows = collect(1:k)
    rem_cols = collect(1:k)
    order    = Vector{Tuple{Int,Int}}(undef, k)

    for step in 1:k
        found = false
        for (ri, row) in enumerate(rem_rows)
            n_active  = 0
            col_local = 0
            for (ci, col) in enumerate(rem_cols)
                if A[row, col]
                    n_active  += 1
                    col_local  = ci
                    n_active > 1 && break
                end
            end
            if n_active == 1
                order[step] = (row, rem_cols[col_local])
                deleteat!(rem_rows, ri)
                deleteat!(rem_cols, col_local)
                found = true
                break
            end
        end
        found || return nothing
    end
    return order
end


# ─────────────────────────────────────────────────────────────────────────────
# find_block_order
# ─────────────────────────────────────────────────────────────────────────────

"""
    find_block_order(A::Matrix{Bool})
        -> Union{Vector{Vector{Tuple{Int,Int}}}, Nothing}

Find a block-lower-triangular solve order via bipartite matching + SCC.

1. Find a perfect bipartite matching (equation → unique variable) via
   augmenting paths.
2. Build the directed dependency graph: edge j → k means "k depends on j"
   (j appears in the equation matched to k, so j must be solved before k).
3. Run Kosaraju/Tarjan SCC (via `Graphs.strongly_connected_components`) on
   the dependency graph.
4. Reverse the SCC list to get solve order (no-dependency SCCs first).

Returns `nothing` if no perfect matching exists (malformed/underdetermined
system). Each block is a `Vector{Tuple{Int,Int}}` of `(eq_idx, var_idx)`
pairs — a singleton block is directly solvable; a multi-element block is a
simultaneous system.
"""
function find_block_order(A::Matrix{Bool})::Union{Vector{Vector{Tuple{Int,Int}}}, Nothing}
    k_eq, k_unk = size(A)
    k_eq == k_unk || return nothing
    k = k_eq

    # ── Step 1: Bipartite matching (variable → equation) via augmenting paths ──
    # unk_matched_to[j] = equation assigned to variable j  (0 = unmatched)
    # eq_matched_to[i]  = variable that equation i solves  (0 = unmatched)
    unk_matched_to = fill(0, k)
    eq_matched_to  = fill(0, k)

    function _augment(unk::Int, visited_eqs::Vector{Bool})::Bool
        for eq in 1:k
            A[eq, unk] || continue
            visited_eqs[eq] && continue
            visited_eqs[eq] = true
            curr_unk = eq_matched_to[eq]
            if curr_unk == 0 || _augment(curr_unk, visited_eqs)
                eq_matched_to[eq]   = unk
                unk_matched_to[unk] = eq
                return true
            end
        end
        return false
    end

    for unk in 1:k
        _augment(unk, fill(false, k))
    end

    all(unk_matched_to .!= 0) || return nothing   # no perfect matching

    # ── Step 2: Dependency graph: edge j → k_idx if k_idx depends on j ────────
    g = SimpleDiGraph(k)
    for k_idx in 1:k
        eq_k = unk_matched_to[k_idx]
        for j in 1:k
            j == k_idx && continue
            A[eq_k, j] && add_edge!(g, j, k_idx)
        end
    end

    # ── Step 3: SCC via Graphs.jl — returns SCCs in reverse topological order ──
    sccs = strongly_connected_components(g)
    reverse!(sccs)   # sinks-first → sources-first (solve order)

    # ── Step 4: Build result blocks ───────────────────────────────────────────
    result = Vector{Vector{Tuple{Int,Int}}}()
    for scc in sccs
        block = Tuple{Int,Int}[(unk_matched_to[unk], unk) for unk in scc]
        push!(result, block)
    end
    return result
end


# ─────────────────────────────────────────────────────────────────────────────
# The functions Symbolics writes in an answer
# ─────────────────────────────────────────────────────────────────────────────
#
# When Symbolics isolates a variable it writes the answer with functions of its
# own: `slog`, `ssqrt` and `scbrt` (its "safe" logarithm and roots, which go to
# the complex numbers where the real function is not defined), `square` and
# `cube` (the inverses of `sqrt` and `cbrt`), `exp2`, `exp10` and the inverse
# trigonometric and hyperbolic functions. `Symbolics.toexpr` puts them in the
# expression as function objects. Helix's evaluators know none of the first
# group: the transition stopped with "unsupported function :slog", and the
# compile of an agent called `square` on a whole grid matrix, a product of
# matrices, which throws (students' final projects, 2026-12-09/10).
#
# Every place that takes an answer from Symbolics passes it through
# `_plain_symbolics_answer`, which returns the expression with plain names, or
# `nothing` when the answer cannot be evaluated in the real numbers; the caller
# then has no closed form and uses its own fallback.

# ── Inverses that hold on one side only, in an agent's block ─────────────────
#
# `sqrt(x) = y` solved for `x` gives `y^2`, and `x^(1/n) = y` gives `y^n`: each
# holds only where `y ≥ 0`. Where `y < 0` the formula returns a root that the
# squaring invented, and the equation the user wrote fails there. Helix does
# not refuse the cell during a solve: a guard that returned `NaN` at every trial
# point stopped a valid solve and gave a misleading message on an invalid one
# (2026-12-12, bench/scratch_jbi/a2_2026-12-12). The formulas therefore carry a
# switch, `θ.__strict__`, which is `nothing` in every solve: the value is then
# the plain power. One pass at the converged steady state (`_ss_strict_inverse_check`,
# SteadyState.jl) passes a `StrictInverseLog`: the formula then returns `NaN`
# where its argument is negative and records the equation it came from.

"Collects the equations whose one-sided inverse met a negative argument (strict pass only)."
struct StrictInverseLog
    eqs::Set{String}
    lk::ReentrantLock
end
StrictInverseLog() = StrictInverseLog(Set{String}(), ReentrantLock())
Base.broadcastable(s::StrictInverseLog) = Ref(s)

@inline _pow_checked(v, n, ::Nothing, eq) = v ^ n
function _pow_checked(v, n, log::StrictInverseLog, eq)
    v >= 0 && return v ^ n
    @lock log.lk push!(log.eqs, String(eq))
    return oftype(float(v), NaN)
end

const _SYMBOLICS_PLAIN_NAME = IdDict{Any, Symbol}(
    Symbolics.slog  => :log,
    Symbolics.ssqrt => :sqrt,
    Symbolics.scbrt => :cbrt,
)

# Function objects an answer may keep, written back as the name the evaluators
# know them under.
const _SYMBOLICS_KEPT_FNS = IdDict{Any, Symbol}(
    (f => nameof(f) for f in (+, -, *, /, //, ^, exp, log, log2, log10, log1p, expm1,
                              sqrt, cbrt, abs, sign, min, max,
                              sin, cos, tan, asin, acos, atan,
                              sinh, cosh, tanh, asinh, acosh, atanh))...)

"""
    _plain_symbolics_answer(ast; square = :refuse, label = "") -> ast or nothing

`ast` is `Symbolics.toexpr` of an answer of `symbolic_solve` / `solve_for`.
Returns it with the functions of Symbolics replaced by plain ones:

- `slog(x)` → `log(x)`, `ssqrt(x)` → `sqrt(x)`, `scbrt(x)` → `cbrt(x)`. In the
  real numbers they are the same function where it is defined; where it is not,
  the plain one fails at the point, which the solver treats as a bad point,
  where Symbolics would return a complex number.
- `square(x)`: `square` is the inverse of `sqrt`, so the answer satisfies the
  equation it came from only where `x ≥ 0`; at a point with `x < 0` it is a
  root that the squaring invented (`sqrt(X) = Y` with `Y = -3` gives `X = 9`,
  and `sqrt(9) ≠ -3`). Helix may not accept such a point, since it fails an
  equation the user wrote (Vasudeva, 2026-12-12).
  `square = :refuse` (the default, used for the aggregate equations) returns
  `nothing`: the caller has no closed form, and the equation stays among those
  solved numerically, as written.
  `square = :checked` (an agent's block) writes `_pow_checked(x, 2, …)`: the
  plain square in every solve, and `NaN` with a record of `label` in the one
  strict pass at the converged steady state (see `StrictInverseLog` above).
- `cube(x)` → `x^3`, `exp2(x)` → `2^x`, `exp10(x)` → `10^x`.
- a known function object (`+`, `exp`, …) → its name.

Returns `nothing` when the answer holds another function of Symbolics,
`complex`, or a complex number: it is then not an answer in the real numbers.
Every other head (a variable's lag or lead, a user function or its proxy,
`roots_of`) is left as it is; the callers have their own checks for them.
"""
function _plain_symbolics_answer(ast; square::Symbol = :refuse, label::AbstractString = "")
    ok = Ref(true)
    function walk(ex)
        ex isa Complex && (ok[] = false)
        ex isa Expr || return ex
        if ex.head === :call && !isempty(ex.args)
            f    = ex.args[1]
            args = Any[walk(a) for a in @view ex.args[2:end]]
            if f isa Function
                n1 = length(args) == 1
                if haskey(_SYMBOLICS_PLAIN_NAME, f) && n1
                    return Expr(:call, _SYMBOLICS_PLAIN_NAME[f], args[1])
                elseif f === Symbolics.square && n1
                    square === :checked &&
                        return Expr(:call, :_pow_checked, args[1], 2, :__hetstrict__, String(label))
                    ok[] = false
                    return ex
                elseif f === Symbolics.cube && n1
                    return Expr(:call, :^, args[1], 3)
                elseif f === exp2 && n1
                    return Expr(:call, :^, 2, args[1])
                elseif f === exp10 && n1
                    return Expr(:call, :^, 10, args[1])
                elseif haskey(_SYMBOLICS_KEPT_FNS, f)
                    return Expr(:call, _SYMBOLICS_KEPT_FNS[f], args...)
                elseif f === complex || parentmodule(f) === Symbolics
                    ok[] = false
                    return ex
                end
                # Any other function object (the proxy of a user function) stays.
                return Expr(:call, f, args...)
            end
            return Expr(:call, walk(f), args...)
        end
        return Expr(ex.head, Any[walk(a) for a in ex.args]...)
    end
    out = walk(ast)
    return ok[] ? out : nothing
end
