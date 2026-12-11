# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ─────────────────────────────────────────────────────────────────────────────
# QuotientReduction.jl — Transition reduction v2: shift-weighted quotient graph
#
# Supersedes the flatten-to-parameter + MTK-structural_simplify path for the
# AGGREGATE transition block.
#
# Instead of flattening every VAR(±n) into an opaque parameter (which deletes the
# time-shift information MTK needs and forces a stack of after-the-fact guards),
# we keep the shift as an INTEGER WEIGHT on the edges of a one-period dependency
# multigraph — the "quotient graph", the infinite stacked transition system with
# its translation symmetry quotiented out. Matching, SCC, and a sign-classification
# of cycle weight-sums run on this graph in custom code (all trivial at n_e ≤ 100),
# and classify each block of the model, ex ante and provably, as one of:
#
#   SequentialStep   — triangular, no time coupling (substitution)
#   Recursion        — solvable forward/backward in time (lazy resolver; no Newton)
#   StaticBlock      — finite per-period simultaneous block (small Newton × T)
#   SolvedBlock      — genuine two-boundary coupling (banded Newton over horizon)
#   outer            — the GE cycle through the dense household block (outer Newton)
#
# This file owns Stages 2-7 of the pipeline (incidence → matching → orientation →
# SCC → sign classification → outer cut → block emission). MTK is not used: the
# closed-form inversions come from a per-equation symbolic-inversion oracle
# (`_qr_extract_rhs` in QuotientReductionIntegration.jl, which falls back on
# `_try_extract_rhs_sym` in SSAnalyzer.jl). The runtime (`expand_x_full`) is reused.
#
# The pure graph functions below depend only on `Graphs` + Base, so they can be
# `include`d and unit-tested standalone (see test/quotient_graph_classifier.jl).
# ─────────────────────────────────────────────────────────────────────────────


# ── Sentinel shift for a "dense" (`*`) edge: an OpaqueBlock output-at-t depending
#    on an input-at-every-τ. Any cycle through a dense edge is mixed-sign by
#    definition (handled by an override before the Bellman-Ford sign test). ──────
const _QR_DENSE = typemax(Int)

@enum QRBlockType begin
    QR_SEQUENTIAL    # singleton SCC, no self-loop: pure substitution
    QR_BACKWARD      # all cycle weight-sums > 0: backward-in-time recursion
    QR_FORWARD       # all cycle weight-sums < 0: forward-in-time recursion
    QR_STATIC        # all cycle weight-sums = 0: per-period simultaneous block
    QR_SOLVED        # mixed-sign cycles: two-boundary banded solve over horizon
    QR_DENSE         # contains a dense node / `*` edge: part of the outer problem
end


# ─────────────────────────────────────────────────────────────────────────────
# Stage 2 — incidence extraction.  AST walk recording (var, shift) occurrences of
# endogenous variables, WITHOUT rewriting them (cf. the old `_flatten_lagleads!`,
# which demoted them to parameters). Triples are never aggregated across shifts.
# ─────────────────────────────────────────────────────────────────────────────

# Parse a lag/lead integer argument: literal `-1`, or `Expr(:call, :+, 1)` / `:-`.
function _qr_int_arg(arg)::Union{Int,Nothing}
    arg isa Integer && return Int(arg)
    if arg isa Expr && arg.head == :call && length(arg.args) == 2
        op, n = arg.args
        n isa Integer || return nothing
        op === :+ && return  Int(n)
        op === :- && return -Int(n)
    end
    return nothing
end

# Walk an AST, pushing (var, shift) for every endogenous-variable occurrence.
# A call node `f(±n)` where `f ∈ var_set` is a time-shift; otherwise recurse into
# the call arguments (skipping the operator/function head).
function _qr_walk!(ast, var_set::Set{Symbol}, occ::Set{Tuple{Symbol,Int}})
    if ast isa Symbol
        ast ∈ var_set && push!(occ, (ast, 0))
        return
    end
    ast isa Expr || return
    if ast.head === :call && ast.args[1] isa Symbol && length(ast.args) == 2
        off = _qr_int_arg(ast.args[2])
        if off !== nothing
            v = ast.args[1]::Symbol
            v ∈ var_set && push!(occ, (v, off))
            return
        end
    end
    if ast.head === :call
        for a in @view ast.args[2:end]
            _qr_walk!(a, var_set, occ)
        end
    else
        for a in ast.args
            _qr_walk!(a, var_set, occ)
        end
    end
end

# (var, shift) occurrences of endogenous variables across both sides of an equation.
function _qr_occurrences(eq_str::AbstractString, var_set::Set{Symbol})::Set{Tuple{Symbol,Int}}
    occ = Set{Tuple{Symbol,Int}}()
    for side in split(eq_str, "="; limit = 2)
        ast = try Meta.parse(strip(String(side))) catch; continue end
        _qr_walk!(ast, var_set, occ)
    end
    return occ
end


# ─────────────────────────────────────────────────────────────────────────────
# QuotientGraph — the incidence object (never collapses (e,v,s) triples).
# ─────────────────────────────────────────────────────────────────────────────

"""
    QuotientGraph

Incidence of the single-period aggregate system, with time shifts preserved as
integer weights (the design's core invariant: never aggregate
`(e, v, s)` triples by sum or absolute value).

Fields:
- `vars`        — endogenous variable names; index = node id.
- `eq_strs`     — equation strings; index = equation id.
- `occ`         — `occ[e]` = set of `(var, shift)` occurrences in equation `e`
                  (endogenous vars only; knowns/het/exog excluded).
- `dense_eq`    — `dense_eq[e] = true` iff equation `e` is a household Σ-aggregate
                  definition (`out = Σ(target)`); its matched variable is a dense
                  OpaqueBlock output and gets `*` input edges.
- `hh_inputs`   — aggregate variables the household block reads (the `*` edge
                  sources for every dense equation).
- `var_index`   — variable name → node id (the inverse of `vars`).

Which variables are matched to a dense equation is recorded in
`QRMatching.dense_out`, filled by `qr_match`.
"""
struct QuotientGraph
    vars      :: Vector{Symbol}
    eq_strs   :: Vector{String}
    occ       :: Vector{Set{Tuple{Symbol,Int}}}
    dense_eq  :: Vector{Bool}
    hh_inputs :: Vector{Symbol}
    var_index :: Dict{Symbol,Int}
end

"""
    build_quotient_graph(eq_strs, vars; hh_inputs=Symbol[]) -> QuotientGraph

Build the incidence graph from equation strings and the endogenous variable list.
An equation is flagged DENSE iff it references a household aggregate `Σ(`. The
system must be square (`length(vars) == length(eq_strs)`).
"""
function build_quotient_graph(eq_strs::Vector{String}, vars::Vector{Symbol};
                              hh_inputs::Vector{Symbol} = Symbol[])::QuotientGraph
    var_set = Set{Symbol}(vars)
    occ      = Set{Tuple{Symbol,Int}}[_qr_occurrences(e, var_set) for e in eq_strs]
    dense_eq = Bool[occursin("Σ(", e) for e in eq_strs]
    vindex   = Dict{Symbol,Int}(v => i for (i, v) in enumerate(vars))
    return QuotientGraph(vars, eq_strs, occ, dense_eq, hh_inputs, vindex)
end


# ─────────────────────────────────────────────────────────────────────────────
# Stage 3 — matching.  Perfect matching on the DEDUPLICATED bipartite graph
# (e ~ v iff any (e,v,s) exists), shift-0 edges preferred.
# ─────────────────────────────────────────────────────────────────────────────

"""
    QRMatching

- `eq_to_var[e]` — variable index matched to equation `e` (0 = unmatched).
- `var_to_eq[v]` — equation index matched to variable `v` (0 = unmatched).
- `s_m[e]`       — the matched shift for equation `e` (0 preferred; the min-|shift|
                   occurrence otherwise). Undefined (0) for unmatched / dense eqs.
- `dense_out`    — `dense_out[v]` = true iff `v` is matched to a dense equation.
"""
struct QRMatching
    eq_to_var :: Vector{Int}
    var_to_eq :: Vector{Int}
    s_m       :: Vector{Int}
    dense_out :: Vector{Bool}
end

# Two-pass augmenting-path matching: pass 1 over shift-0 edges only, pass 2 extends
# the still-unmatched equations with any-shift edges. n_eq == n_var.
function qr_match(g::QuotientGraph)::QRMatching
    n = length(g.vars)
    @assert length(g.eq_strs) == n "quotient system not square: $(length(g.eq_strs)) eqs, $n vars"

    # Adjacency: shift-0 edges and any-shift edges, equation → variable indices.
    adj0 = [Int[] for _ in 1:n]
    adjA = [Int[] for _ in 1:n]
    for e in 1:n
        seen0 = Set{Int}(); seenA = Set{Int}()
        for (v, s) in g.occ[e]
            vi = g.var_index[v]
            if vi ∉ seenA; push!(adjA[e], vi); push!(seenA, vi); end
            if s == 0 && vi ∉ seen0; push!(adj0[e], vi); push!(seen0, vi); end
        end
    end

    eq_to_var = fill(0, n); var_to_eq = fill(0, n)
    function augment(e::Int, adj::Vector{Vector{Int}}, vis::Vector{Bool})::Bool
        for vi in adj[e]
            vis[vi] && continue
            vis[vi] = true
            if var_to_eq[vi] == 0 || augment(var_to_eq[vi], adj, vis)
                eq_to_var[e] = vi; var_to_eq[vi] = e
                return true
            end
        end
        return false
    end
    # Pass 0: dense (household Σ) equations first, so each is matched to its output
    # variable and that variable is flagged a dense output. A Σ-definition has a
    # single endogenous candidate (its output), but a non-Σ equation may also mention
    # that output (e.g. `A = B` alongside `A = Σ(a)`); matching the Σ-equation first
    # claims the output for the dense node, leaving the other equation free to host
    # the output's substitution.
    for e in 1:n
        g.dense_eq[e] || continue
        augment(e, adj0, fill(false, n))
    end
    for e in 1:n; augment(e, adj0, fill(false, n)); end          # pass 1: shift-0
    for e in 1:n
        eq_to_var[e] == 0 || continue
        augment(e, adjA, fill(false, n))                         # pass 2: any shift
    end

    # Matched shift per equation: 0 if available, else the min-|shift| occurrence.
    s_m       = fill(0, n)
    dense_out = fill(false, n)
    for e in 1:n
        vi = eq_to_var[e]
        vi == 0 && continue
        v = g.vars[vi]
        shifts = sort!(Int[s for (u, s) in g.occ[e] if u == v]; by = abs)
        s_m[e] = isempty(shifts) ? 0 : (0 ∈ shifts ? 0 : shifts[1])
        dense_out[vi] = g.dense_eq[e]
    end
    return QRMatching(eq_to_var, var_to_eq, s_m, dense_out)
end


# ─────────────────────────────────────────────────────────────────────────────
# Stage 4 — orientation.  For equation `e` matched to `v` at shift `s_m`, every
# OTHER occurrence `(u, s)` becomes a directed weighted edge `u → v` of weight
# `w = s − s_m` ("v_τ requires u_{τ+w}"). Dense equations contribute the
# `*` input edges `inp → out` for every household input.
# ─────────────────────────────────────────────────────────────────────────────

"""
    QROriented

- `edges`  — directed weighted edges `(u_idx, v_idx, w)`; `w == _QR_DENSE` for `*`.
             Parallel edges (same `(u,v)`, different `w`) are kept distinct.
- `dg`     — `Graphs.SimpleDiGraph` over the variable nodes (for Tarjan SCC).
"""
struct QROriented
    edges :: Vector{Tuple{Int,Int,Int}}
    dg    :: SimpleDiGraph{Int}
end

function qr_orient(g::QuotientGraph, m::QRMatching)::QROriented
    n = length(g.vars)
    edges = Tuple{Int,Int,Int}[]
    for e in 1:n
        vi = m.eq_to_var[e]
        vi == 0 && continue
        v   = g.vars[vi]
        s_m = m.s_m[e]
        if g.dense_eq[e]
            # Dense node: the matched var is the output; its inputs are the HH-read
            # aggregates, each entering at "every shift" (`*`). Orientation is the
            # standard rule applied to those occurrences: inp → out, weight `*`.
            for inp in g.hh_inputs
                ii = get(g.var_index, inp, 0)
                ii == 0 && continue
                ii == vi && continue
                push!(edges, (ii, vi, _QR_DENSE))
            end
        else
            for (u, s) in g.occ[e]
                ui = g.var_index[u]
                # Skip exactly the matched occurrence; keep all others (incl. self
                # at a different shift → self-loop, and parallel shifts).
                (ui == vi && s == s_m) && continue
                push!(edges, (ui, vi, s - s_m))
            end
        end
    end
    dg = SimpleDiGraph(n)
    for (u, v, _) in edges
        u == v && continue          # self-loops handled via the edge list, not dg
        add_edge!(dg, u, v)
    end
    return QROriented(edges, dg)
end


# ─────────────────────────────────────────────────────────────────────────────
# Stage 5 — SCC + sign classification.  Tarjan SCC (Graphs), then per SCC the
# Bellman-Ford negative-cycle test on the weights and on the negated weights gives
# the sign set of the cycle weight-sums. The sign set is gauge-invariant: shifting
# one variable's time index adds a constant to every edge into its node and
# subtracts it from every edge out, so cycle sums are unchanged.
# ─────────────────────────────────────────────────────────────────────────────

# Bellman-Ford negative-cycle detection over a node subset with weighted edges.
# All-zero initial potentials ⟺ a virtual super-source with 0-edges to every node,
# so this detects a negative cycle ANYWHERE in the subgraph. O(V·E).
function _qr_has_neg_cycle(node_ids::Vector{Int},
                           sub_edges::Vector{Tuple{Int,Int,Int}})::Bool
    isempty(sub_edges) && return false
    pos  = Dict{Int,Int}(nd => i for (i, nd) in enumerate(node_ids))
    dist = zeros(Int, length(node_ids))
    for _ in 1:length(node_ids)
        changed = false
        for (u, v, w) in sub_edges
            if dist[pos[u]] + w < dist[pos[v]]
                dist[pos[v]] = dist[pos[u]] + w
                changed = true
            end
        end
        changed || break
    end
    for (u, v, w) in sub_edges
        dist[pos[u]] + w < dist[pos[v]] && return true
    end
    return false
end

"""
    QRComponent

One strongly-connected component of the oriented quotient graph, with its block
classification and (for diagnostics) the cycle sign-set witnesses.

- `members`  — variable indices in the SCC.
- `btype`    — the `QRBlockType`.
- `has_pos`  — a cycle of strictly positive weight-sum exists.
- `has_neg`  — a cycle of strictly negative weight-sum exists.
"""
struct QRComponent
    members :: Vector{Int}
    btype   :: QRBlockType
    has_pos :: Bool
    has_neg :: Bool
end

"""
    qr_classify(g, m, o) -> Vector{QRComponent}

Tarjan SCC of the oriented graph, then classify each component (see `QRBlockType`). A
component containing a dense node (or any `*` edge internal to it) is `QR_DENSE`
(outer) by override; otherwise the Bellman-Ford sign pair decides the type.
Components are returned in REVERSE topological order (Graphs' Tarjan convention),
i.e. dependencies before dependents — the natural emission order.
"""
function qr_classify(g::QuotientGraph, m::QRMatching, o::QROriented)::Vector{QRComponent}
    sccs = strongly_connected_components(o.dg)
    out = QRComponent[]
    for scc in sccs
        members = scc
        mset    = Set{Int}(members)

        # Internal edges of this SCC (both endpoints inside). Dense `*` edges are
        # separated out: their presence forces the dense override.
        internal  = Tuple{Int,Int,Int}[]
        has_dense = any(m.dense_out[v] for v in members)
        has_self  = false
        for (u, v, w) in o.edges
            (u ∈ mset && v ∈ mset) || continue
            u == v && (has_self = true)
            if w == _QR_DENSE
                has_dense = true
            else
                push!(internal, (u, v, w))
            end
        end

        local btype, has_pos, has_neg
        if has_dense
            btype, has_pos, has_neg = QR_DENSE, false, false
        elseif length(members) == 1 && !has_self
            btype, has_pos, has_neg = QR_SEQUENTIAL, false, false
        else
            has_neg = _qr_has_neg_cycle(members, internal)                    # cycle sum < 0
            has_pos = _qr_has_neg_cycle(members,
                          Tuple{Int,Int,Int}[(u, v, -w) for (u, v, w) in internal])  # > 0
            btype = (!has_neg && !has_pos) ? QR_STATIC :
                    ( has_pos && !has_neg) ? QR_BACKWARD :
                    ( has_neg && !has_pos) ? QR_FORWARD  : QR_SOLVED
        end
        push!(out, QRComponent(members, btype, has_pos, has_neg))
    end
    return out
end


# ─────────────────────────────────────────────────────────────────────────────
# Stage 6 — the outer cut.  The outer unknowns must break every cycle through the
# dense node(s); they need NOT break recursion cycles or non-dense mixed-sign
# cycles (those become nested SolvedBlocks). Every cycle through a dense node
# leaves through one of its outputs and returns through one of its inputs, so the
# minimum outer set is a MINIMUM VERTEX CUT separating the dense outputs' successors
# from the dense inputs' predecessors, in the quotient digraph with dense nodes
# removed. Computed by max-flow on the vertex-split graph; the flow value is
# a certificate of minimality (= #vertex-disjoint GE loops through the household).
# ─────────────────────────────────────────────────────────────────────────────

const _QR_INF = typemax(Int) ÷ 4

# BFS augmenting-path max-flow (Edmonds–Karp) on a capacity dict. Returns the
# residual capacities (for min-cut extraction) and the max-flow value.
function _qr_maxflow(cap::Dict{Tuple{Int,Int},Int}, adj::Dict{Int,Vector{Int}},
                     s::Int, t::Int)
    res = copy(cap)
    flow = 0
    while true
        # BFS for an augmenting path in the residual graph.
        parent = Dict{Int,Int}(s => s)
        q = Int[s]
        while !isempty(q)
            u = popfirst!(q)
            u == t && break
            for v in get(adj, u, Int[])
                if !haskey(parent, v) && get(res, (u, v), 0) > 0
                    parent[v] = u
                    push!(q, v)
                end
            end
        end
        haskey(parent, t) || break
        # Bottleneck along the path.
        b = _QR_INF; v = t
        while v != s
            u = parent[v]; b = min(b, res[(u, v)]); v = u
        end
        v = t
        while v != s
            u = parent[v]
            res[(u, v)] -= b
            res[(v, u)] = get(res, (v, u), 0) + b
            v = u
        end
        flow += b
    end
    return res, flow
end

"""
    qr_outer_cut(g, m, o) -> (cut::Vector{Int}, flow::Int)

Minimum vertex cut separating the dense outputs' successors from the dense inputs'
predecessors. `cut` is the set of variable indices (the outer Newton unknowns);
`flow` is the certificate of minimality. Empty when there is no dense node (the
whole system is recursions / solved blocks with no GE loop — e.g. RANK).
"""
function qr_outer_cut(g::QuotientGraph, m::QRMatching, o::QROriented)
    n = length(g.vars)
    dense    = Set{Int}(v for v in 1:n if m.dense_out[v])
    isempty(dense) && return (Int[], 0)
    hh_idx   = Set{Int}(get(g.var_index, h, 0) for h in g.hh_inputs); delete!(hh_idx, 0)

    # Residual edges: drop dense nodes and `*` edges; drop self-loops.
    # With the dense node removed, every GE loop is a residual path running from a
    # SUCCESSOR of a dense output to a household INPUT (where the `*` edge used to
    # re-enter the dense node). The min vertex cut between these is the outer set.
    sources = Set{Int}()   # successors of dense outputs
    sinks   = Set{Int}(i for i in hh_idx if i ∉ dense)   # the household inputs
    resid   = Tuple{Int,Int}[]
    for (u, v, w) in o.edges
        w == _QR_DENSE && continue
        if u ∈ dense && v ∉ dense
            push!(sources, v)
        end
        (u ∈ dense || v ∈ dense || u == v) && continue
        push!(resid, (u, v))
    end
    (isempty(sources) || isempty(sinks)) && return (Int[], 0)

    # Vertex-split graph: v_in = 2v-1, v_out = 2v, internal arc cap 1; super-source
    # SS = 2n+1 → each source's v_in (∞); each sink's v_out → super-sink TT = 2n+2 (∞).
    SS = 2n + 1; TT = 2n + 2
    cap = Dict{Tuple{Int,Int},Int}()
    adj = Dict{Int,Vector{Int}}()
    addarc!(a, b, c) = (cap[(a, b)] = get(cap, (a, b), 0) + c;
                        push!(get!(adj, a, Int[]), b); push!(get!(adj, b, Int[]), a))
    for v in 1:n
        v ∈ dense && continue
        addarc!(2v - 1, 2v, 1)
    end
    for (u, v) in resid
        addarc!(2u, 2v - 1, _QR_INF)
    end
    for v in sources; addarc!(SS, 2v - 1, _QR_INF); end
    for u in sinks;   addarc!(2u, TT, _QR_INF);     end

    res, flow = _qr_maxflow(cap, adj, SS, TT)

    # Min cut: nodes reachable from SS in the residual graph. A var v is cut iff its
    # internal arc is saturated, i.e. v_in reachable but v_out not.
    reach = Set{Int}([SS]); q = Int[SS]
    while !isempty(q)
        u = popfirst!(q)
        for v in get(adj, u, Int[])
            if v ∉ reach && get(res, (u, v), 0) > 0
                push!(reach, v); push!(q, v)
            end
        end
    end
    cut = Int[v for v in 1:n if v ∉ dense && (2v - 1) ∈ reach && (2v) ∉ reach]
    return (cut, flow)
end


# ─────────────────────────────────────────────────────────────────────────────
# Stage 7 (structure) — residual re-classification.  With the dense nodes and the
# torn (cut) variables removed-as-knowns, re-run SCC + sign classification on what
# remains. THIS is where the recursions, StaticBlocks, and SolvedBlocks of the
# table appear (e.g. two-asset's {K,Q} SolvedBlock and π/p BackwardRecursions).
# Block EMISSION (closed-form RHS extraction via the symbolic-inversion oracle, runtime block
# specs) is layered on top in the Helix-integrated `build_transition_reduction`.
# ─────────────────────────────────────────────────────────────────────────────

"""
    qr_residual_classify(g, m, o, removed) -> Vector{QRComponent}

Re-classify the quotient graph with the variable indices in `removed` (dense
outputs ∪ outer cut ∪ any other variables already forced genuine) treated as known. Returns the residual components, in
reverse-topological (emission) order, each carrying its `QRBlockType`.
"""
function qr_residual_classify(g::QuotientGraph, m::QRMatching, o::QROriented,
                              removed::Set{Int})::Vector{QRComponent}
    n = length(g.vars)
    sub  = SimpleDiGraph(n)            # keep node ids; just omit removed-incident edges
    for (u, v, w) in o.edges
        (u ∈ removed || v ∈ removed || u == v) && continue
        add_edge!(sub, u, v)
    end

    out = QRComponent[]
    for scc in strongly_connected_components(sub)
        all(v -> v ∈ removed, scc) && continue
        members = Int[v for v in scc if v ∉ removed]
        isempty(members) && continue
        mset = Set{Int}(members)

        internal = Tuple{Int,Int,Int}[]
        has_self = false
        for (u, v, w) in o.edges
            (u ∈ mset && v ∈ mset && w != _QR_DENSE) || continue
            u == v && (has_self = true)
            push!(internal, (u, v, w))
        end
        # self-loops live in the edge list, not the SimpleDiGraph; restore them for
        # singleton-recursion detection.
        local btype, has_pos, has_neg
        if length(members) == 1 && !has_self
            btype, has_pos, has_neg = QR_SEQUENTIAL, false, false
        else
            has_neg = _qr_has_neg_cycle(members, internal)
            has_pos = _qr_has_neg_cycle(members,
                          Tuple{Int,Int,Int}[(u, v, -w) for (u, v, w) in internal])
            btype = (!has_neg && !has_pos) ? QR_STATIC :
                    ( has_pos && !has_neg) ? QR_BACKWARD :
                    ( has_neg && !has_pos) ? QR_FORWARD  : QR_SOLVED
        end
        push!(out, QRComponent(members, btype, has_pos, has_neg))
    end
    return out
end


# ─────────────────────────────────────────────────────────────────────────────
# Stage C (structure) — dissolution.  A genuine two-boundary SolvedBlock (or a
# StaticBlock) of k > 1 members need not be searched as a k-wide Newton: often a
# single PIVOT member, kept genuine, makes every OTHER member individually
# resolvable as a one-directional recursion (BACKWARD/FORWARD) or a plain
# substitution (SEQUENTIAL) — which `expand_x_full` evaluates lazily against the
# SS boundaries with no nested solve. Concretely the pivot carries the block's
# two-boundary dynamics (its residual is banded / dense-Toeplitz over the horizon,
# handled by the existing `_tile_block_toeplitz`), and the rest sequentialize.
#
# MULTI-PIVOT (greedy).  One pivot need not fully dissolve a block. `qr_dissolve`
# first looks for a pivot that dissolves the block COMPLETELY (every other member
# → a singleton substitution / one-directional recursion). Failing that, it takes
# the pivot that makes the most progress (leaves the SMALLEST still-coupled residual
# SCC), promotes it, and RECURSES on the residual sub-block(s). It stops when a
# sub-block is irreducible — no pivot breaks its same-period coupling — and returns
# that remainder as a `core` kept wholly genuine (the future home of a nested banded
# Newton). So a k-block costs as few genuine vars as its coupling truly requires.
#
# RESOLVABILITY of a remaining member = its component is a SINGLETON that substitutes
# (SEQUENTIAL) or recurses one-directionally (BACKWARD/FORWARD). A *multi-member*
# component — even if sign-classified BACKWARD/FORWARD — is still coupled at the same
# period (expand_x_full would hit a cyclic same-period dependency and cannot resolve
# it); a STATIC/SOLVED singleton self-loop likewise needs a per-period solve. Neither
# counts as resolved.
#
# NOTE: resolvability also depends on the EMISSION assigning each remaining member to
# the equation the classifier used (the quotient match `m`). The integrated emitter
# PINS dissolved members to `m.var_to_eq[v]` so this holds under contention.
# ─────────────────────────────────────────────────────────────────────────────

# Still-STUCK residual SCCs among `block \ {p}` after treating `known ∪ {p}` as
# known: the components that intersect the block but are NOT a lone resolvable
# variable. Empty ⟺ pivot `p` fully dissolves `block`. Each returned set is the
# block members of one stuck SCC (a subproblem to recurse on).
function _qr_stuck_after(g::QuotientGraph, m::QRMatching, o::QROriented,
                         block::Set{Int}, known::Set{Int}, p::Int)::Vector{Set{Int}}
    sub   = qr_residual_classify(g, m, o, union(known, Set{Int}([p])))
    stuck = Vector{Set{Int}}()
    for c in sub
        inter = Set{Int}(v for v in c.members if v ∈ block && v != p)
        isempty(inter) && continue
        resolvable = length(c.members) == 1 &&
            (c.btype == QR_SEQUENTIAL || c.btype == QR_BACKWARD || c.btype == QR_FORWARD)
        resolvable || push!(stuck, inter)
    end
    return stuck
end

"""
    qr_dissolve(g, m, o, comp, removed) -> (pivots::Vector{Int}, core::Vector{Int})

Greedily dissolve the SOLVED/STATIC component `comp`. `removed` is the set already
treated as known (dense ∪ outer-cut ∪ domain-sensitive ∪ other forced-genuine
variables ∪ pivots and cores of already-dissolved blocks). Returns `pivots` (members promoted to genuine to break the coupling) and
`core` (an irreducible remainder kept wholly genuine). Members in neither sequentialize.
A fully-dissolvable block returns `core == []`; a fully-irreducible block returns
`pivots == []`, `core == comp.members`.
"""
function qr_dissolve(g::QuotientGraph, m::QRMatching, o::QROriented,
                     comp::QRComponent, removed::Set{Int})
    block0 = Set{Int}(comp.members)
    length(block0) <= 1 && return (Int[], Int[])
    pivots   = Int[]
    core     = Int[]
    known    = copy(removed)
    worklist = Vector{Set{Int}}([block0])
    while !isempty(worklist)
        block = pop!(worklist)
        length(block) <= 1 && continue
        # Pick the pivot leaving the SMALLEST largest-residual-SCC (0 = full dissolution).
        # Deterministic: iterate members in index order; first minimiser wins ties.
        best_p = 0; best_largest = typemax(Int); best_stuck = Vector{Set{Int}}()
        for p in sort!(collect(block))
            stuck   = _qr_stuck_after(g, m, o, block, known, p)
            largest = isempty(stuck) ? 0 : maximum(length, stuck)
            if largest < best_largest
                best_largest = largest; best_p = p; best_stuck = stuck
            end
            best_largest == 0 && break
        end
        # No pivot breaks the coupling (best leaves an SCC as large as block∖{p}) ⇒
        # irreducible: keep the whole sub-block genuine.
        if best_largest >= length(block) - 1
            append!(core, sort!(collect(block)))
        else
            push!(pivots, best_p); push!(known, best_p)
            append!(worklist, best_stuck)
        end
    end
    return pivots, core
end

