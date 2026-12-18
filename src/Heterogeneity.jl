# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# Heterogeneity.jl — heterogeneity dimensions: types, construction from YAML,
# regime classification, validation.
#
# The definitions below were gathered here on 2026-08-28 from
# GeneralStructures.jl (types), ModelParser.jl (construction + validation) and
# ForwardIteration.jl (runtime regime probe).
#
# Reading order:
#   §1 types        — HeterogeneityDimension, dim_attr_grids, n_total,
#                     EntryRule, EntrySection, HetSpace
#   §2 regime       — _classify_transition (matrix level)
#   §3 construction — _build_dimension_from_yaml and its parsers (manual state vectors,
#                     symbolic matrices, probability vectors, static probe, the
#                     block's `entry:` section)
#   §4 validation   — _resolve_dist_layer (per dim), _validate_markov_transition!,
#                     _validate_distribution_layer! (model level)
#   §5 small parsers — _parse_state_var_name
#   §6 HetSpace     — the facts of a block's state space, computed once (layout,
#                     regime and `dynamic` per dimension, entry rule, forcing specs)
#
# Conventions that consumers rely on:
#   • the regime of each dimension is computed ONCE, when the model is built, from
#     the kernel evaluated at the build point (parameters + the initial steady
#     state's guesses), and stored in the block's `HetSpace` (§6). Nothing at solve
#     time re-detects it. (Until 2026-11-12 about ten sites re-probed it by calling
#     `trans_fn` with empty arguments and read a failure as "ergodic");
#   • every statically-evaluable transition is re-baked as a constant closure at
#     parse time, so a static kernel ignores its arguments.


# ─────────────────────────────────────────────────────────────────────────────
# §1 Types (from GeneralStructures.jl)
# ─────────────────────────────────────────────────────────────────────────────

"""
    HeterogeneityDimension

Represents one dimension of household heterogeneity (e.g., wealth, productivity, age).
Stored as values in a NamedTuple inside `SequenceModel.heterogeneity`, where the
key provides the dimension name (e.g., `model.heterogeneity.wealth`).

The NamedTuple key is the canonical name for this dimension and — for endogenous
dimensions — also the name of the policy variable that drives distribution evolution
via Young's (2010) method.

The distribution **regime** of an exogenous dimension — frozen (`Q≈I`), ergodic
(`r=0`), or leaky (`r≠0`) — is not a field of the dimension; it is computed once
when the model is built and stored in the block's `HetSpace` (§6).

Fields:
- `dim_type::Symbol`: `:endogenous` or `:exogenous`
- `n::Int`: number of grid/state points along this dimension
- `grid::Vector{Float64}`: discretized grid values (length `n`). Always a static
  `Float64` vector determined at model parse time.
- `trans_fn::Union{Function, Nothing}`: for `:exogenous` dimensions, a compiled
  function `(params::NamedTuple, vars_nt::NamedTuple) -> Matrix` that returns the
  transition matrix for the current period. `vars_nt` is a NamedTuple of all model
  variable values (e.g. from `xVals`), allowing the transition to depend on
  aggregate endogenous or exogenous variables. For static transitions (e.g.
  Rouwenhorst), `trans_fn` simply returns a pre-captured constant matrix.
  `nothing` for `:endogenous` dimensions.
- `dist_eq::Vector{Float64}`: the user-supplied equilibrium marginal `μ`, populated
  **only** for a frozen (Regime A, `Q≈I`) dimension where the operator determines
  nothing. Empty (`Float64[]`) for ergodic/leaky/endogenous dims (their marginal is
  derived from the operator).
- `attr_grids::NamedTuple`: the attribute grids of a dimension that bundles several
  attributes under one index; empty otherwise (see `dim_attr_grids`).

Where entrants start is not a field of the dimension: it is stated once, in the
block's `entry:` section, and held by the block's `EntryRule` (composable
heterogeneity; until 2026-11-15 a leaky dimension carried `entry_exog` and
`entry_endog`).

HETERO expressions can access `.n`, `.grid`, and `.trans_fn` on dimension objects.
"""
struct HeterogeneityDimension
    dim_type    :: Symbol
    n           :: Int
    grid        :: Vector{Float64}
    trans_fn    :: Union{Function, Nothing}
    dist_eq     :: Vector{Float64}
    attr_grids  :: NamedTuple
end

"""
    HeterogeneityDimension(dim_type, n, grid, trans_fn; dist_eq=Float64[], attr_grids=NamedTuple())

Convenience constructor preserving the 4-positional-argument form. `dist_eq`
defaults to empty, matching every dimension whose marginal the operator derives;
the parser populates it for a frozen dimension.
"""
HeterogeneityDimension(dim_type, n, grid, trans_fn;
                       dist_eq     = Float64[],
                       attr_grids  = NamedTuple()) =
    HeterogeneityDimension(dim_type, n, grid, trans_fn, dist_eq, attr_grids)


"""
    dim_attr_grids(name::Symbol, dim::HeterogeneityDimension) -> NamedTuple

The equation-facing attribute grids of an exogenous dimension: a NamedTuple
mapping each attribute symbol that may appear in household equations to its
length-`n` `Float64` value vector.

A single dimension may bundle several **perfectly-correlated** attributes — e.g.
an OLG `age` index `j` carrying discount factor `β`, survival `s`, and employment
`e`, all deterministic functions of age. These share the dimension's transition
(one Leslie matrix) and its position in the joint exogenous layout, but each is a
distinct symbol broadcast into the Bellman/FOC equations. For such a dimension
`attr_grids` is populated explicitly and the dimension's own `grid` is the integer
state index `1:n` (the index `j` itself never appears in equations).

When `attr_grids` is empty — the common single-attribute case, and every dimension
constructed directly without bundling — the dimension's own `grid` is the single
attribute, keyed by the dimension `name` (its NamedTuple key in
`model.heterogeneity`). So a plain exogenous dim like `β` or `e` behaves exactly as
before this feature existed.
"""
dim_attr_grids(name::Symbol, dim::HeterogeneityDimension) =
    isempty(dim.attr_grids) ? NamedTuple{(name,)}((dim.grid,)) : dim.attr_grids


"""
    n_total(heterogeneity::NamedTuple) -> Int

Returns the total number of states in the discretized heterogeneity space,
computed as the product of all dimension sizes. For example, with 200 wealth
points and 7 productivity points, `n_total` returns 1400.
"""
n_total(heterogeneity::NamedTuple) = prod(d.n for d in values(heterogeneity))

"""
    EntryRule

Where entrants appear: the entry distribution `e` of the distribution step

    D′ = (S + b·e) / g

stored on its support in the flat (internal) layout, at the build point. It comes
from the block's `entry:` section. By default `e = ⊗_d e_d`, one
vector per dimension: the vector the section gives for the dimension, or else its
default — the bottom of the grid along an endogenous dimension, the stationary
distribution of its kernel along an ergodic one, `equilibrium_distribution` along a
frozen one. A leaky dimension has no default. Each factor is solved on its own,
never read off the joint solve. Or the section gives `e` whole, as an array.

- `mass` — the entry mass `b`, a function `(params, vars) -> number`; `nothing` is
  the default, replacement, `b = g − 1ᵀS`;
- `growth` — the normalization `g`, likewise; `nothing` is `1`, and then no
  division is performed;
- `reform` — `nothing` when `e` is the same at every point; otherwise a function
  `(params, vars, where) -> (indices, weights)` that forms `e` again, with every
  check (`resolve_entry`). It is set when the section gives `e` whole, when a vector
  it gives reads parameters, or when `reads_vars`;
- `growth_at_build` — `g` at the build point (1 when `growth` is left out), for the
  parse-time checks;
- `reads_vars` — some dimension left out of the section has a kernel that reads
  model variables, so its default entry vector is the stationary distribution of
  that kernel **at the steady-state values** (DECIDED, Vasudeva, 2026-11-12), and
  `e` must be formed with the values of each steady-state evaluation. On the path,
  `e` is held at the ending steady state's values: each steady state uses its own,
  and the model of the path and of `J̄` carries the ending one (`freeze_entry`;
  DECIDED, Vasudeva, 2026-11-15; `e` that moves with the variables along
  the path waits for v2.0).

No value of the section itself may read a model variable (v2.0); its functions are
called with an empty `vars`.
"""
struct EntryRule
    source_indices  :: Vector{Int}       # flat indices of the support of e, ascending
    source_weights  :: Vector{Float64}   # e on that support; sums to 1
    mass            :: Union{Nothing, Function}
    growth          :: Union{Nothing, Function}
    reform          :: Union{Nothing, Function}
    growth_at_build :: Float64
    reads_vars      :: Bool
end

"An entry rule with the default mass and normalization and a fixed `e`."
EntryRule(idx::Vector{Int}, w::Vector{Float64}) =
    EntryRule(idx, w, nothing, nothing, nothing, 1.0, false)

"""
    _EntryConst(value)

A value of the `entry:` section that reads no parameter, written as the function
`(params, vars) -> value` of the section's convention. Its type marks it as
constant, so `e` need not be formed again at every evaluation.
"""
struct _EntryConst{T} <: Function
    value :: T
end
(c::_EntryConst)(params, vars) = c.value

_as_entry_fn(x) = x === nothing ? nothing : x isa Function ? x : _EntryConst(x)

"""
    EntrySection

The parsed `entry:` section of a block, before the entry rule is assembled. `given` is whether the section
is present at all. `mass`, `growth` and `distribution` are `nothing` (left out) or a
function `(params, vars) -> value`; `distribution` is the joint form, an array with
one axis per state in the order of declaration. `by_state` is the map form: state
name ⇒ a function `(params, vars) -> vector`, the shares of entrants by position
along that state. At most one of `distribution` and `by_state` is given.

`EntrySection()` is a block with no section; `entry_section(; mass, growth,
distribution, by_state)` builds one from its parts, wrapping plain values.
"""
struct EntrySection
    given        :: Bool
    mass         :: Union{Nothing, Function}
    growth       :: Union{Nothing, Function}
    distribution :: Union{Nothing, Function}
    by_state     :: Vector{Pair{Symbol, Function}}
end
EntrySection() = EntrySection(false, nothing, nothing, nothing, Pair{Symbol, Function}[])

"An `entry:` section from its parts; plain values are wrapped as constants."
entry_section(; mass = nothing, growth = nothing, distribution = nothing, by_state = ()) =
    EntrySection(true, _as_entry_fn(mass), _as_entry_fn(growth), _as_entry_fn(distribution),
                 Pair{Symbol, Function}[Symbol(k) => _as_entry_fn(v) for (k, v) in pairs(by_state)])

"""
    HetSpace

The facts about a block's heterogeneity dimensions that the solver needs, computed
once when the model is built and stored on `ModelSpec` / `SequenceModel` as `space`.

**Layout.** `names` in the internal order (endogenous dimensions first, then
exogenous, each in declaration order; the first runs fastest in the flat state
vector), their `sizes`, and `decl_perm`, the way back to the order of declaration:
`names[k]` is the `decl_perm[k]`-th dimension declared in the YAML. `endog` / `exog`
are the names of each kind; `n_endog`, `n_exog`, `n_total` the products of their
sizes.

**Per dimension** (aligned with `names`): `regime` — `:endogenous`, `:ergodic`,
`:frozen` or `:leaky` — and `dynamic`, whether the kernel reads model variables
(it fails when called without them; a static kernel is baked into a constant at
parse time and ignores its arguments). Both come from the kernel evaluated at the
**build point** — the parameters and the initial steady state's `guesses`/`fixed`
values — never from an empty-argument probe:

- a static kernel is classified by `_classify_transition`: the identity ⇒ frozen,
  some row summing to less than 1 ⇒ leaky, otherwise ergodic;
- a dynamic kernel is never frozen (the identity at one point says nothing about
  the other periods); it is leaky when it leaks at the build point, which is not yet
  supported (HX-PARSE-LEAKY-DYNAMIC), and ergodic otherwise.

`kernels` holds each exogenous dimension's kernel at the build point (order of
`exog`). It is a build-time fact — the solve re-evaluates every kernel at the live
values — read only for the entrants' stationary marginals and the parse-time
irreducibility check. For a kernel that reads model variables both are formed again
at each steady state's values (`EntryRule.reads_vars`,
`validate_entry_at_steady_state!`).

**Distribution.** `entry` is the `EntryRule` (`nothing` when no agent enters: no
dimension leaks and the block has no `entry:` section);
`force_spec` the frozen dimensions' marginal-forcing specs (`force_marginals`,
`ss_distribution_blockwise`), each `(name, stride, n, ν)`. In a block with entry
`force_spec` is empty: exit and entry connect the frozen types, entrants arrive with
the shares `μ`, and the frozen marginal is `μ` without forcing.
"""
struct HetSpace
    names      :: Vector{Symbol}
    decl_perm  :: Vector{Int}
    sizes      :: Vector{Int}
    endog      :: Vector{Symbol}
    exog       :: Vector{Symbol}
    n_endog    :: Int
    n_exog     :: Int
    n_total    :: Int
    regime     :: Vector{Symbol}
    dynamic    :: Vector{Bool}
    kernels    :: Vector{Matrix{Float64}}
    entry      :: Union{Nothing, EntryRule}
    force_spec :: Vector{NamedTuple}
end

"The space of a block with no heterogeneity dimensions (a representative agent)."
HetSpace() = HetSpace(Symbol[], Int[], Int[], Symbol[], Symbol[], 1, 1, 1,
                      Symbol[], Bool[], Matrix{Float64}[], nothing, NamedTuple[])

# ─────────────────────────────────────────────────────────────────────────────
# §2 Regime classification (matrix level; the per-dimension facts are in §6)
# ─────────────────────────────────────────────────────────────────────────────

"""
    _classify_transition(Π) -> Symbol

Classify a static transition matrix for SS-distribution dispatch:
- `:identity`      — frozen dimension (agents never change state);
- `:ergodic`       — irreducible + aperiodic (unique derivable stationary);
- `:substochastic` — some row sums < 1 (OLG / Leslie territory);
- `:periodic`      — irreducible but periodic;
- `:reducible`     — multiple communicating classes, not the identity;
- `:other`         — super-stochastic / malformed row sums.

Mirrors the structural checks in `_validate_markov_transition!`.
"""
function _classify_transition(Π::AbstractMatrix)
    n        = size(Π, 1)
    row_sums = vec(sum(Π, dims = 2))
    any(<(1 - 1e-8), row_sums)       && return :substochastic
    all(abs.(row_sums .- 1) .< 1e-8) || return :other
    n == 1                            && return :ergodic
    isapprox(Matrix(Π), Matrix(1.0I, n, n); atol = 1e-10) && return :identity
    all(>(0), (I + Π)^(n - 1))        || return :reducible
    any(>(0), diag(Π))                && return :ergodic
    P_k = Π * Π; prim = all(>(0), P_k)
    for _ in 3:(n^2)
        prim && break
        P_k = P_k * Π; prim = all(>(0), P_k)
    end
    return prim ? :ergodic : :periodic
end

# ─────────────────────────────────────────────────────────────────────────────
# §3 Construction from YAML (from ModelParser.jl)
# ─────────────────────────────────────────────────────────────────────────────

"""
    _build_dimension_from_yaml(dim_dict, param_syms, param_context; gridless = false) -> HeterogeneityDimension

Builds a `HeterogeneityDimension` from one entry of `state_spec:`. The fields of
a state are `grid:`, `transition:` and `process:` (Vasudeva, 2026-12-02):

- **An endogenous state** has `grid:`, one vector of grid points, finite and
  strictly increasing.
- **An exogenous state** has either `process:`, or `grid:` and `transition:`.
  - `process:` holds a call to a function that returns the grid and the
    transition matrix together: `rouwenhorst_discretization(n = 7, ρ = 0.966,
    σ = 0.283)`.
  - `grid:` holds one vector, which takes the state's name, or several entries
    `name: vector` (attributes that move together under one index).
  - `transition:` holds the matrix. Its entries may read parameters and model
    variables.

How a value is written:

- **A vector or a matrix is written as Julia writes it**: `[0.0, 0.5,
  1.0]`, `[1-f f; s 1-s]`. A vector may also be a YAML list. An entry is a
  number or an expression in the parameters whose values the file gives; an
  entry of a matrix may also read model variables.
- **A function is called with its parentheses and its arguments**:
  `double_exponential(n = 200, grid_min = 0.0, grid_max = 200.0)`,
  `my_grid(7, ρ = 0.9)`, `my_grid()`. A name without parentheses is never a
  function. The function is called once, while the file is read, and what it
  returns is checked as the written value would be.
- **What a matrix reads is decided from what is written**. A function
  returns a matrix of numbers. A matrix written in the file is constant when
  every name in it is a parameter with a value in the file, and reads model
  variables otherwise.

Where entrants start is not read here: it is the block's `entry:` section
(`_parse_entry_section`, `_build_entry_rule`). `gridless`: the dimension belongs to
a gridless block, whose own check (the transition must be exactly the identity)
reports a non-identity transition (`_resolve_dist_layer`).
"""
function _build_dimension_from_yaml(dim_dict,
                                     param_syms::Set{Symbol},
                                     param_context::Dict{Symbol,Float64};
                                     gridless::Bool = false)
    dim_name   = string(_parse_state_var_name(dim_dict["state"]))
    dim_type   = Symbol(dim_dict["type"])
    dim_type in (:endogenous, :exogenous) ||
        helix_error(:HX_PARSE_DIM_TYPE; got = dim_type, d = dim_name)
    has(key) = haskey(dim_dict, key)

    # The distribution regime (frozen / ergodic / leaky) is NOT user-declared — it
    # is detected structurally from the transition matrix (see _resolve_dist_layer,
    # and the stored per-dimension facts of HetSpace, §6). There is no `kind:` key.

    # ── An endogenous state: its grid points ────────────────────────────────────
    if dim_type == :endogenous
        for key in ("transition", "process", "equilibrium_distribution")
            has(key) && helix_error(:HX_PARSE_DIM_STATESPEC; issue = :endog_key, d = dim_name, key)
        end
        has("grid") || helix_error(:HX_PARSE_DIM_STATESPEC; issue = :endog_missing, d = dim_name)
        dim_dict["grid"] isa AbstractDict &&
            helix_error(:HX_PARSE_DIM_STATESPEC; issue = :endog_named, d = dim_name)
        grid = _state_vector(dim_dict["grid"], dim_name, "grid", param_context)
        (length(grid) >= 2 && all(isfinite, grid) && all(>(0), diff(grid))) ||
            helix_error(:HX_PARSE_SV_INVALID; issue = :increasing, d = dim_name)
        return HeterogeneityDimension(:endogenous, length(grid), grid, nothing)
    end

    # ── An exogenous state from `process:`: the whole state from one call ───────
    # Nothing of the state is written beside it (Vasudeva, 2026-12-03): the
    # function returns the equilibrium distribution too, where one is needed.
    if has("process")
        for key in ("grid", "transition", "equilibrium_distribution")
            has(key) && helix_error(:HX_PARSE_DIM_STATESPEC; issue = :process_and, d = dim_name, key)
        end
        pr       = _state_process(dim_dict["process"], dim_name, param_context)
        n        = pr.n
        trans_fn = let Π_cap = pr.Π; (params, vars_nt) -> Π_cap end
        dist_src = pr.μ === nothing ? Dict{String,Any}() :
                   Dict{String,Any}("equilibrium_distribution" => pr.μ)
        dist_eq  = _resolve_dist_layer(dist_src, pr.Π, n, dim_name; gridless, param_context)
        return HeterogeneityDimension(:exogenous, n, pr.grid, trans_fn;
                                       dist_eq = dist_eq, attr_grids = pr.attr_grids)
    end

    # ── An exogenous state from `grid:` and `transition:` ───────────────────────
    (has("grid") && has("transition")) ||
        helix_error(:HX_PARSE_DIM_STATESPEC; issue = :exog_missing, d = dim_name,
                    key = has("grid") ? "transition" : "grid")

    # One vector, or several named vectors that move together under one index.
    sv_spec    = _parse_state_grid(dim_dict["grid"], dim_name, param_context)
    grid       = sv_spec.grid
    n          = sv_spec.n
    attr_grids = sv_spec.attr_grids

    raw_mat = dim_dict["transition"]
    fn_mat  = _user_fn_value(raw_mat, "State '$dim_name', `transition:`"; param_context)
    Π_maybe, trans_fn = if fn_mat !== nothing
        # A function returns a matrix of numbers. Until 2026-12-03 it
        # could also return a function of (params, vars); a matrix that reads
        # model variables is now written out in the file.
        fn_mat isa Function &&
            helix_error(:HX_PARSE_MANUAL_PI; issue = :fn_returns_fn, d = dim_name,
                        fn = _dimfn_text(raw_mat))
        (fn_mat isa AbstractMatrix && all(x -> x isa Real, fn_mat)) ||
            helix_error(:HX_PARSE_MANUAL_PI; issue = :fn_type, d = dim_name,
                        fn = _dimfn_text(raw_mat), got = typeof(fn_mat))
        (Matrix{Float64}(fn_mat), nothing)
    else
        fn, reads_only_values = _compile_symbolic_matrix(_matrix_text(raw_mat), param_syms,
                                                         dim_name; n, valued = keys(param_context))
        if reads_only_values
            # Every name is a parameter with a value in the file: the matrix is
            # constant, and it is evaluated here. An error is the user's to read
            # (before, any failure of this call made the matrix one "that reads
            # model variables").
            Π = try
                Base.invokelatest(fn, NamedTuple(param_context), NamedTuple())
            catch e
                e isa InterruptException && rethrow()
                helix_error(:HX_PARSE_MANUAL_PI; issue = :eval, d = dim_name,
                            err = sprint(showerror, e))
            end
            (collect(Float64, Π), nothing)
        else
            (nothing, fn)
        end
    end
    # Conformability: the transition must be square and match the state count.
    if Π_maybe !== nothing && size(Π_maybe) != (n, n)
        helix_error(:HX_PARSE_MANUAL_PI; issue = :shape, d = dim_name,
                    got = "$(size(Π_maybe, 1))×$(size(Π_maybe, 2))", n)
    end
    # A constant Π is wrapped as a constant closure. Downstream machinery calls
    # a static dim's trans_fn with EMPTY NamedTuples (leaky reinjection in
    # ForwardIteration, transition compilation) on the invariant that static
    # dims ignore their arguments.
    if Π_maybe !== nothing
        trans_fn = let P_cap = Π_maybe; (params, vars_nt) -> P_cap end
    end
    dist_eq = _resolve_dist_layer(dim_dict, Π_maybe, n, dim_name; gridless, param_context)
    return HeterogeneityDimension(:exogenous, n, grid, trans_fn;
                                   dist_eq = dist_eq, attr_grids = attr_grids)
end

# The arguments of each built-in function (a function, not a table: Helix keeps no
# mutable global that is not in the inventory of test/global_state_inventory.jl).
_builtin_field_names(builtin::AbstractString) =
    builtin == "double_exponential" ? ("n", "grid_min", "grid_max") :
    builtin == "ar1_path"           ? ("z_0", "z_1", "σ_e") : ("n", "ρ", "σ")

"""
    _builtin_fields(call, builtin, owner) -> Dict{Symbol,Any}

The arguments of a call to a built-in function, checked. Each is written
`name = value` (HX-PARSE-DIM-FIELD, `positional`), every one must be the
function's own (`unknown`), and every one of them must be given (`missing`).
The values are evaluated already (`_parse_field_call`): each is a number or an
expression in the parameters whose values the file gives, so `grid_max = a_max`
works. `owner` names the place: "State 'a'", "The path of 'Z'".
"""
function _builtin_fields(call, builtin::AbstractString, owner::AbstractString)
    allowed = _builtin_field_names(builtin)
    listing = join(("`$k`" for k in allowed), ", ")
    isempty(call.pos) ||
        helix_error(:HX_PARSE_DIM_FIELD; issue = :positional, owner, builtin, allowed = listing)
    fields  = Dict{String,Any}(String(string(k)) => v for (k, v) in call.kw)
    unknown = sort!([k for k in keys(fields) if !(k in allowed)])
    isempty(unknown) ||
        helix_error(:HX_PARSE_DIM_FIELD; issue = :unknown, owner, builtin,
                    keys = join(("`$k`" for k in unknown), ", "), allowed = listing)
    ("n" in allowed && !haskey(fields, "n")) &&
        helix_error(:HX_PARSE_DIM_N; issue = :missing, owner, builtin)
    missing_f = [k for k in allowed if !haskey(fields, k)]
    isempty(missing_f) ||
        helix_error(:HX_PARSE_DIM_FIELD; issue = :missing, owner, builtin,
                    keys = join(("`$k`" for k in missing_f), ", "), allowed = listing)
    for (k, v) in fields
        (v isa Real && isfinite(v)) ||
            helix_error(:HX_PARSE_DIM_FIELD; issue = :value, owner, builtin, key = k, s = repr(v))
    end
    # A value outside the range of a built-in ended in a raw Julia error
    # (`ρ = 1`, a grid of one point) or was accepted without effect (a negative
    # `σ`).
    bad(key, need) = helix_error(:HX_PARSE_DIM_FIELD; issue = :range, owner, builtin,
                                 key, got = fields[key], need)
    if haskey(fields, "n")
        n = fields["n"]
        (isinteger(n) && n > 0) ||
            helix_error(:HX_PARSE_DIM_N; issue = :invalid, owner, builtin, got = repr(n))
        n == 1 && bad("n", "A grid has at least 2 points.")
        fields["n"] = Int(n)
    end
    if builtin == "double_exponential"
        fields["grid_min"] < fields["grid_max"] ||
            helix_error(:HX_PARSE_DIM_BOUNDS; owner,
                        min = fields["grid_min"], max = fields["grid_max"])
    elseif builtin == "rouwenhorst_discretization"
        abs(fields["ρ"]) < 1 ||
            bad("ρ", "The persistence `ρ` lies between -1 and 1, and equals neither.")
        fields["σ"] > 0 || bad("σ", "The standard deviation `σ` is positive.")
    elseif builtin == "ar1_path"
        # The path's last period is set to `z_0`, so an explosive path passed the
        # check of its end (found 2026-12-03).
        abs(fields["z_1"]) < 1 ||
            bad("z_1", "The persistence `z_1` lies between -1 and 1, and equals neither, so that the path returns to `z_0`.")
    end
    return Dict{Symbol,Any}(Symbol(k) => v for (k, v) in fields)
end

# Whether `call` is a call to Helix's built-in `name` (a function of the model's
# own file with the same name comes first, as in `_lookup_fn`).
_is_builtin_call(call, name::Symbol) = call.f === name && _model_own_fn(name) === nothing

"""
    _state_vector(raw, dim_name, label, param_context) -> Vector{Float64}

One vector of a state's `grid:`: a call to `double_exponential`, a call to a
function of the function file, or the vector written out.
"""
function _state_vector(raw, dim_name::AbstractString, label::AbstractString,
                       param_context::Dict{Symbol,Float64})
    place = "State '$dim_name', `$label:`"
    call  = _parse_field_call(raw, place, param_context)
    call === nothing && return _parse_symbolic_vector(raw, param_context; dim = dim_name)
    if _is_builtin_call(call, :double_exponential)
        kw = _builtin_fields(call, "double_exponential", "State '$dim_name'")
        return collect(Float64, double_exponential(; kw...))
    elseif _is_builtin_call(call, :rouwenhorst_discretization)
        helix_error(:HX_PARSE_DIM_GENERATOR; issue = :under_grid, d = dim_name)
    end
    v = _call_user_fn(call, place)
    (v isa AbstractVector && all(x -> x isa Real, v)) ||
        helix_error(:HX_PARSE_SV_INVALID; issue = :fn_type, d = dim_name,
                    label, fn = call.text, got = typeof(v))
    return collect(Float64, v)
end

"""
    _state_process(raw, dim_name, param_context) -> (grid, n, attr_grids, Π, μ)

The `process:` of an exogenous state: one function call that gives the whole
state (Vasudeva, 2026-12-03). Helix has one such function,
`rouwenhorst_discretization`. A function of the function file, a Tauchen
discretization for example, returns a named tuple whose names are the keys of
the model file:

- `grid` (required): a vector of numbers, or a named tuple of vectors of one
  length for attributes that share one index, as a map under `grid:` in the
  file (`grid = (ηj = [...], ret = [...])`);
- `transition` (required): a square matrix of numbers, one row for each point;
- `equilibrium_distribution` (given when the matrix is the identity): a vector.

The bare pair `(grid, matrix)`, accepted for one day, is refused: the names say
which array is which, and one way to write it is enough. Where entrants start
is not part of it: `entry:` is stated once for the agent, for all its states.
`μ` is `nothing` when the function gives no distribution.
"""
function _state_process(raw, dim_name::AbstractString, param_context::Dict{Symbol,Float64})
    place = "State '$dim_name', `process:`"
    call  = _parse_field_call(raw, place, param_context)
    call === nothing &&
        helix_error(:HX_PARSE_DIM_GENERATOR; issue = :under_process, d = dim_name,
                    got = raw isa AbstractString ? strip(raw) : repr(raw))
    if _is_builtin_call(call, :rouwenhorst_discretization)
        kw = _builtin_fields(call, "rouwenhorst_discretization", "State '$dim_name'")
        grid, Π = rouwenhorst_discretization(; kw...)
        g = collect(Float64, grid)
        return (grid = g, n = length(g), attr_grids = NamedTuple(), Π = Matrix{Float64}(Π), μ = nothing)
    end
    result = _call_user_fn(call, place)
    bad(got) = helix_error(:HX_PARSE_DIM_GENERATOR; issue = :process_return, d = dim_name,
                           fn = call.text, got)
    isvec(v) = v isa AbstractVector && all(x -> x isa Real, v)
    result isa NamedTuple || bad("a value of type $(typeof(result))")
    allowed = (:grid, :transition, :equilibrium_distribution)
    extra = [k for k in keys(result) if !(k in allowed)]
    isempty(extra) || bad("the name(s) " * join(("`$k`" for k in extra), ", ") * ", which it does not take")
    for k in (:grid, :transition)
        haskey(result, k) || bad("no `$k`")
    end
    g = result.grid
    grid, n, attr_grids = if g isa NamedTuple
        (!isempty(g) && all(isvec, values(g))) || bad("a `grid` whose named entries are not all vectors of numbers")
        lens = unique(length.(values(g)))
        length(lens) == 1 || bad("named vectors of `grid` of unequal lengths")
        if length(g) == 1
            only(keys(g)) == Symbol(dim_name) ||
                helix_error(:HX_PARSE_SV_INVALID; issue = :rename, d = dim_name, name = only(keys(g)))
            (collect(Float64, only(values(g))), lens[1], NamedTuple())
        else
            names = sort!(collect(keys(g)))                 # as a map under `grid:` is taken
            ag = NamedTuple{Tuple(names)}(Tuple(collect(Float64, g[k]) for k in names))
            (collect(1.0:lens[1]), lens[1], ag)
        end
    else
        isvec(g) || bad("a `grid` of type $(typeof(g))")
        (collect(Float64, g), length(g), NamedTuple())
    end
    Π = result.transition
    (Π isa AbstractMatrix && all(x -> x isa Real, Π)) || bad("a `transition` of type $(typeof(Π))")
    size(Π) == (n, n) ||
        bad("a grid of $n points and a `transition` of size $(size(Π, 1))×$(size(Π, 2))")
    μ = haskey(result, :equilibrium_distribution) ? result.equilibrium_distribution : nothing
    (μ === nothing || isvec(μ)) || bad("an `equilibrium_distribution` of type $(typeof(μ))")
    return (grid = grid, n = n, attr_grids = attr_grids, Π = Matrix{Float64}(Π),
            μ = μ === nothing ? nothing : collect(Float64, μ))
end

"""
    _parse_state_grid(raw, dim_name, param_context) -> (grid, n, attr_grids)

The `grid:` of an exogenous state, as the dimension's own `grid`, its size `n`,
and the `attr_grids` NamedTuple of the names the equations read (see
`dim_attr_grids`).

- One vector: the state's name stands for its values. `attr_grids` is empty.
- Several entries `name: vector`: attributes that move together under
  one index, as `ηj`, `n` and `ret` under the age `j`. The dimension's own
  `grid` is then the index `1:n`, which no equation reads. The vectors have one
  length. They are taken in the order of their names: a YAML mapping does not
  keep the order in which the file writes them, and nothing in the solve
  depends on it.
- One entry `name: vector` is accepted when the name is the state's own, and
  refused otherwise: it would rename the state (until 2026-12-03 it did, with a
  warning).
"""
function _parse_state_grid(raw, dim_name::AbstractString, param_context::Dict{Symbol,Float64})
    if !(raw isa AbstractDict)
        grid = _state_vector(raw, dim_name, "grid", param_context)
        return (grid = grid, n = length(grid), attr_grids = NamedTuple())
    end
    isempty(raw) && helix_error(:HX_PARSE_SV_INVALID; issue = :empty, d = dim_name, raw = "{}")
    names = sort!([String(string(k)) for k in keys(raw)])
    for nm in names
        Base.isidentifier(nm) ||
            helix_error(:HX_PARSE_SV_INVALID; issue = :name, d = dim_name, name = nm)
    end
    byname = Dict(String(string(k)) => v for (k, v) in raw)
    vecs   = [_state_vector(byname[nm], dim_name, "grid: $nm", param_context) for nm in names]
    n = length(vecs[1])
    all(length(v) == n for v in vecs) ||
        helix_error(:HX_PARSE_SV_INVALID; issue = :lengths, d = dim_name,
                    lens = join(("`$nm` $(length(v))" for (nm, v) in zip(names, vecs)), ", "))
    if length(vecs) == 1
        names[1] == dim_name ||
            helix_error(:HX_PARSE_SV_INVALID; issue = :rename, d = dim_name, name = names[1])
        return (grid = vecs[1], n = n, attr_grids = NamedTuple())
    end
    ag = NamedTuple{Tuple(Symbol.(names))}(Tuple(vecs))
    return (grid = collect(1.0:n), n = n, attr_grids = ag)
end

"""
    _parse_symbolic_vector(raw, param_context; dim) -> Vector{Float64}

A vector written in the model file, as Julia writes it: the text
`"[0.0, 0.5, a_max]"`, or a YAML list. Each entry is a number or an expression
in the parameters whose values the file gives; a model variable cannot be read
here, since a grid is fixed when the file is read.

Until 2026-12-03 the text was split on commas and spaces, so `[0.5, 1 + 0.5]`
was refused and `[0 1]` was a vector.

The path of an exogenous variable written out as a vector is read here too
(Vasudeva, 2026-12-05): `place` begins the text that locates an expression, and
`fail(issue; fields...)` stops the build with the reader's own message. Both
default to the grid of state `dim` (HX-PARSE-SV-INVALID).
"""
function _parse_symbolic_vector(raw, param_context::Dict{Symbol,Float64};
                                dim::AbstractString = "?",
                                place::AbstractString = "State '$dim'",
                                fail = (issue; kw...) ->
                                    helix_error(:HX_PARSE_SV_INVALID; issue, d = dim, kw...))
    lookup = k -> haskey(param_context, k) ? param_context[k] : _model_constant(k)
    function value(ex, text)
        ex isa Real && return Float64(ex)
        try
            Float64(_eval_model_expr(ex, lookup; where = "In `$(text)`"))
        catch e
            _is_expr_refusal(e) && rethrow()
            fail(:element; s = string(ex))
        end
    end
    result = if raw isa AbstractVector
        Float64[el isa Real ? Float64(el) :
                el isa AbstractString ?
                    value(_parse_model_string(String(strip(el)), "$place, in `$(strip(el))`"), strip(el)) :
                    fail(:not_vector; raw = repr(el))
                for el in raw]
    elseif raw isa AbstractString
        s  = String(strip(raw))
        ex = _parse_model_string(s, "$place, in `$s`")
        (ex isa Expr && ex.head === :vect) || fail(:not_vector; raw = s)
        Float64[value(a, s) for a in ex.args]
    else
        fail(:not_vector; raw = repr(raw))
    end
    isempty(result) && fail(:empty; raw)
    return result
end

"""
    _matrix_text(raw) -> String

The text of a matrix as the file writes it. YAML reads an unquoted
`[1-f f; s 1-s]` as a list with one text entry, and a matrix written as a list
of rows (`[[0.9, 0.1], [0.1, 0.9]]`) as a list of lists; both are put back into
the one Julia form.
"""
function _matrix_text(raw)
    raw isa AbstractVector || return String(strip(string(raw)))
    if !isempty(raw) && all(r -> r isa AbstractVector, raw)
        return "[" * join((join(string.(r), " ") for r in raw), "; ") * "]"
    end
    return "[" * join(string.(raw), "; ") * "]"
end

"""
    _compile_symbolic_matrix(matrix_str, param_syms, dim_name; n, valued)
        -> (fn, reads_only_values::Bool)

Compiles a matrix written in the model file into a callable
`(params::NamedTuple, vars_nt::NamedTuple) -> Matrix`.

`matrix_str` is a matrix as Julia writes it: rows separated by `;` or
by a line break, cells by spaces, so `1-s` and `1 - s` are one cell and `1 -s`
is two. A cell is a number or an expression. A name in `param_syms` is looked
up in `params`; any other name is taken to be a model variable and looked up in
`vars_nt` (a name that is neither is refused by the check of the file's
expressions, HX-PARSE-EXPR-UNKNOWN).

`reads_only_values` says what the matrix reads: `true` when every name
in it is in `valued`, the parameters with a value in the file. The matrix is
then constant.

Example: `"[1-s s ; f 1-f]"` with `param_syms = {:β, :κ, …}` produces a
function equivalent to `(params, vars_nt) -> [1-vars_nt.s vars_nt.s; vars_nt.f 1-vars_nt.f]`.

The function is compiled once at model build time. ForwardDiff Dual
numbers flow through naturally when `vars_nt` carries Dual-valued fields.
"""
function _compile_symbolic_matrix(matrix_str::String,
                                   param_syms::Set{Symbol},
                                   dim_name::String;
                                  n::Union{Nothing,Int} = nothing,
                                  valued = param_syms)
    ex = _parse_model_string(matrix_str, "State '$dim_name', `transition:`")
    # The rows of the matrix, each a vector of cell expressions.
    rows = if ex isa Expr && ex.head === :vcat
        [a isa Expr && a.head === :row ? collect(Any, a.args) : Any[a] for a in ex.args]
    elseif ex isa Expr && ex.head === :hcat
        [collect(Any, ex.args)]
    elseif ex isa Expr && ex.head === :vect && length(ex.args) == 1
        [Any[ex.args[1]]]
    elseif ex isa Expr && ex.head === :vect && isempty(ex.args)
        helix_error(:HX_PARSE_MANUAL_PI; issue = :empty, d = dim_name, str = matrix_str)
    else
        helix_error(:HX_PARSE_MANUAL_PI; issue = :not_matrix, d = dim_name, str = matrix_str)
    end
    nrows = length(rows)
    ncols = length(rows[1])
    all(length(r) == ncols for r in rows) ||
        helix_error(:HX_PARSE_MANUAL_PI; issue = :ragged, d = dim_name, str = matrix_str)
    # Conformability is decidable from the text even when the entries read
    # model variables: a wrong-shaped matrix is a parse error, not a Kronecker
    # failure at solve time.
    if n !== nothing && (nrows, ncols) != (n, n)
        helix_error(:HX_PARSE_MANUAL_PI; issue = :shape, d = dim_name,
                    got = "$(nrows)×$(ncols)", n)
    end
    cell_exprs = reduce(vcat, rows)

    # Walk an AST to collect all referenced Symbols (excluding built-ins)
    function _gather_syms(ex)::Set{Symbol}
        found = Set{Symbol}()
        function walk(e)
            if e isa Symbol && e ∉ _BUILTIN_SYMS
                push!(found, e)
            elseif e isa Expr
                foreach(walk, e.head === :call ? e.args[2:end] : e.args)
            end
        end
        walk(ex)
        return found
    end

    all_refs   = mapreduce(_gather_syms, union, cell_exprs; init = Set{Symbol}())
    param_refs = Set(intersect(all_refs, param_syms))
    var_refs   = Set(setdiff(all_refs, param_syms))

    # Substitute param/var references directly into the cell ASTs so the
    # compiled function body has NO local variable declarations.  This is
    # required for RuntimeGeneratedFunctions: RGF scans for free variables to
    # avoid closures; if a name like `f` appears both as a bare symbol in the
    # matrix and as a `local f = ...` declaration, RGF treats the bare symbol as
    # a captured free variable AND also sees the local decl — Julia then throws
    # "local variable name 'f' conflicts with an argument".
    function _subst(ex)
        if ex isa Expr && ex.head === :call
            _assert_model_callable(ex.args[1], "In the transition matrix of '$dim_name'")
            return Expr(:call, ex.args[1], [_subst(a) for a in ex.args[2:end]]...)
        end
        if ex isa Symbol
            if ex in param_refs
                return :(getfield(params, $(QuoteNode(ex))))
            elseif ex in var_refs
                return :(getfield(vars_nt, $(QuoteNode(ex))))
            else
                # A Julia constant (`_BUILTIN_SYMS`: π, Inf, true, …). Every
                # other symbol is in `param_refs` or `var_refs`, which together
                # hold all the names of the cells.
                return ex
            end
        elseif ex isa Expr
            return Expr(ex.head, [_subst(a) for a in ex.args]...)
        else
            return ex
        end
    end

    subst_cells = [_subst(e) for e in cell_exprs]

    # Build the matrix Expr: [:vcat, [:row, e1, e2, ...], [:row, e3, e4, ...], ...]
    mat_expr = Expr(:vcat,
        [Expr(:row, subst_cells[(i-1)*ncols+1 : i*ncols]...) for i in 1:nrows]...)

    # Use @RuntimeGeneratedFunction (not bare eval) to avoid Julia's world-age
    # problem: eval() creates a function in the *current* world age, but calling
    # it from within the same build_model_from_yaml invocation (which compiled at
    # an older world age) triggers "method too new" errors.  RGF handles this.
    fn_expr = :(function(params, vars_nt)
        $mat_expr
    end)

    reads_only_values = isempty(var_refs) && all(in(valued), param_refs)
    return @RuntimeGeneratedFunction(fn_expr), reads_only_values
end

function _parse_prob_vector(raw, n::Int, dim_name::AbstractString, key::AbstractString;
                            param_context = nothing)
    # A call to a function of the function file (`equilibrium_distribution:
    # "type_shares()"`): called once while the file is read, it returns the
    # vector; the length/non-negativity/sums-to-1 checks below apply to it
    # unchanged.
    fnv = _user_fn_value(raw, "State '$dim_name', `$key:`"; param_context)
    if fnv !== nothing
        fnv isa AbstractVector && all(x -> x isa Real, fnv) ||
            helix_error(:HX_PARSE_PROBVEC; issue = :fn_type,
                        owner = "Dimension '$dim_name'", key,
                        fn = _dimfn_text(raw), got = typeof(fnv))
        raw = collect(Float64, fnv)
    elseif raw isa AbstractString && Base.isidentifier(strip(String(raw)))
        helix_error(:HX_PARSE_PROBVEC; issue = :bare,
                    owner = "Dimension '$dim_name'", key,
                    name = strip(String(raw)))
    end
    v = _prob_vector_entries(raw, dim_name, key, param_context)
    length(v) == n ||
        helix_error(:HX_PARSE_PROBVEC; issue = :len,
                    owner = "Dimension '$dim_name'", key, got = length(v), n)
    all(>=(-1e-12), v) ||
        helix_error(:HX_PARSE_PROBVEC; issue = :neg,
                    owner = "Dimension '$dim_name'", key)
    abs(sum(v) - 1) < 1e-8 ||
        helix_error(:HX_PARSE_PROBVEC; issue = :sum,
                    owner = "Dimension '$dim_name'", key,
                    got = round(sum(v), digits = 8))
    return collect(Float64, v)
end

"""
    _prob_vector_entries(raw, dim_name, key, param_context) -> Vector{Float64}

The entries of a probability vector written in the model file, read as a vector
of `grid:` is read (`_parse_symbolic_vector`): the text `"[1 - sH, sH]"` or a YAML
list, each entry a number or an expression in the parameters whose values the
file gives (Vasudeva, 2026-12-17). Until then only numbers were read, and a
parameter stopped the parse with HX-PARSE-PROBVEC (`not_f64`).

A parameter that the steady state calibrates (`STEADY()`, `STEADY(var)`), one
computed from the states (`HETERO()`), and a model variable have no value when
the file is read. A name of that kind stops the parse with HX-PARSE-PROBVEC
(`param`), as it does in the arguments of a function call (HX-PARSE-DIMFN-CALL,
`arg_name`). Any other entry that cannot be evaluated gives the messages of
before (`not_vec`, `not_f64`); an empty vector is left to the length check of
`_parse_prob_vector`.
"""
function _prob_vector_entries(raw, dim_name::AbstractString, key::AbstractString,
                              param_context)
    ctx   = param_context === nothing ? Dict{Symbol,Float64}() : param_context
    place = "Dimension '$dim_name', `$key:`"
    field = "Field '$dim_name.$key'"
    known(s) = haskey(ctx, s) || haskey(_EXPR_CONSTANTS, s) ||
               (try _model_constant(s); true catch; false end)
    function fail(issue; kw...)
        issue === :empty && return nothing
        if issue === :element
            ex = _parse_model_string(kw[:s], "$place, in `$(kw[:s])`")
            unknown = [s for s in unique(_free_value_symbols!(Symbol[], ex)) if !known(s)]
            isempty(unknown) ||
                helix_error(:HX_PARSE_PROBVEC; issue = :param, owner = "Dimension '$dim_name'",
                            key, s = kw[:s], name = string(first(unknown)))
        end
        (issue === :not_vector && !(raw isa AbstractVector)) &&
            helix_error(:HX_PARSE_PROBVEC; issue = :not_vec, owner = field, got = typeof(raw))
        helix_error(:HX_PARSE_PROBVEC; issue = :not_f64, owner = field, raw)
    end
    return _parse_symbolic_vector(raw, ctx; place, fail)
end



# ── The block's `entry:` section ──

"The keys of a block's `entry:` section."
const _ENTRY_SECTION_KEYS = ("mass", "growth", "distribution")

"""
    _parse_entry_section(raw, param_syms, var_syms; param_context = nothing) -> EntrySection

Parse a block's `entry:` section (`nothing` when absent). A key that is left out
takes its default; there are no default words.

- `mass`, `growth`: a number, a parameter, an expression in parameters, or a call
  to a function in the model's function file, written with its parentheses and its
  arguments (called once; it returns a number or a function `(params, vars) ->
  number`, the convention of a transition matrix). `growth: 1` is the default itself.
- `distribution`, one of two forms, told apart by the type of the value:
  - a map from state names to vectors (`_parse_entry_vector`), the shares of
    entrants by position along each named state;
  - a call to a function that returns the joint array, one axis per state in the
    order of declaration (or a function `(params, vars) -> array`).

Every value becomes `nothing` (left out) or a function `(params, vars) -> value`;
a value that reads no parameter is an `_EntryConst`. No value may read a
model variable (HX-PARSE-ENTRY, `reads_var`). Values are evaluated with the
parameters of the solve, so a parameter that the steady state calibrates may appear.
Whether a named state belongs to the block, and the length of each vector, are
checked where the entry rule is built (`_build_entry_rule`), which knows the states.
"""
function _parse_entry_section(raw, param_syms::Set{Symbol}, var_syms::Set{Symbol};
                              param_context = nothing)
    raw === nothing && return EntrySection()
    raw isa AbstractDict || helix_error(:HX_PARSE_ENTRY; issue = :not_map, got = typeof(raw))
    unknown = sort!([string(k) for k in keys(raw) if !(string(k) in _ENTRY_SECTION_KEYS)])
    isempty(unknown) ||
        helix_error(:HX_PARSE_ENTRY; issue = :key,
                    keys = join(("`$k`" for k in unknown), ", "))
    mass   = _parse_entry_scalar(get(raw, "mass", nothing), "mass", param_syms, var_syms;
                                 param_context)
    growth = _parse_entry_scalar(get(raw, "growth", nothing), "growth", param_syms, var_syms;
                                 param_context)
    joint, by_state = _parse_entry_distribution(get(raw, "distribution", nothing),
                                                param_syms, var_syms; param_context)
    return EntrySection(true, mass, growth, joint, by_state)
end

# A value of the section that calls a function of the model's own file, with
# its parentheses and its arguments in parameters, as every function-valued
# field of the model file is read (`_user_fn_value`); `nothing` when `s` is not
# a call.
_entry_factory_value(s::AbstractString, key::AbstractString; param_context = nothing) =
    _user_fn_value(s, "The `entry:` section, field `$key`"; param_context)

# The symbols an expression reads, function names excluded.
function _entry_expr_refs(ex)
    refs = Set{Symbol}()
    walk(e) = e isa Symbol ? push!(refs, e) :
              e isa Expr   ? (e.head === :call ? foreach(walk, e.args[2:end]) :
                                                 foreach(walk, e.args)) : nothing
    walk(ex)
    return refs
end

# An expression of the `entry:` section in parameters, compiled to the section's
# convention `(params, vars) -> value`. Stops on a model variable or an unknown name.
# Returns the function and whether it reads a parameter.
function _entry_param_fn(ex, key::AbstractString, text::AbstractString,
                         param_syms::Set{Symbol}, var_syms::Set{Symbol})
    refs  = _entry_expr_refs(ex)
    reads = sort!([string(r) for r in refs if r in var_syms && !(r in param_syms)])
    isempty(reads) ||
        helix_error(:HX_PARSE_ENTRY; issue = :reads_var, key, vars = join(reads, ", "))
    where = "In `entry: $key: $text`"
    function subst(e)
        if e isa Expr && e.head === :call
            _assert_model_callable(e.args[1], where)
            return Expr(:call, e.args[1], (subst(a) for a in e.args[2:end])...)
        elseif e isa Symbol
            e in param_syms    && return :(getfield(params, $(QuoteNode(e))))
            e in _BUILTIN_SYMS && return e
            helix_error(:HX_PARSE_ENTRY; issue = :unknown_sym, key, name = string(e))
        elseif e isa Expr
            return Expr(e.head, (subst(a) for a in e.args)...)
        end
        return e
    end
    body = subst(ex)
    f = @RuntimeGeneratedFunction(:(function (params, vars_nt) $body end))
    return f, any(r -> r in param_syms, refs)
end

function _parse_entry_scalar(raw, key::AbstractString, param_syms::Set{Symbol},
                             var_syms::Set{Symbol}; param_context = nothing)
    raw === nothing && return nothing
    raw isa Bool && helix_error(:HX_PARSE_ENTRY; issue = :value, key, got = repr(raw))
    const_or_default(x) = key == "growth" && x == 1.0 ? nothing : _EntryConst(x)
    raw isa Real && return const_or_default(Float64(raw))
    raw isa AbstractString || helix_error(:HX_PARSE_ENTRY; issue = :value, key, got = repr(raw))
    s = String(strip(raw))

    # A function of the model's own file, called with its parentheses and its
    # arguments (a parameter name wins).
    if !(Symbol(s) in param_syms)
        v = _entry_factory_value(s, key; param_context)
        if v !== nothing
            v isa Function && return v
            (v isa Real && !(v isa Bool)) ||
                helix_error(:HX_PARSE_ENTRY; issue = :fn_type, key, fn = _dimfn_text(s), got = typeof(v),
                            want = "a number or a function (params, vars) -> number")
            return const_or_default(Float64(v))
        end
    end

    # An expression in parameters; one with no parameter in it is a number.
    ex = _parse_model_string(s, "In `entry: $key: $s`")
    f, reads_params = _entry_param_fn(ex, key, s, param_syms, var_syms)
    reads_params || return const_or_default(Float64(f(NamedTuple(), NamedTuple())))
    return f
end

"""
    _parse_entry_distribution(raw, param_syms, var_syms; param_context = nothing) -> (joint, by_state)

The `distribution` key of the `entry:` section: `(nothing, [])` when it is left out;
`(f, [])` for the joint form, a call to a function that returns the array (or a
function `(params, vars) -> array`); `(nothing, by_state)` for the map form.
"""
function _parse_entry_distribution(raw, param_syms::Set{Symbol}, var_syms::Set{Symbol};
                                   param_context = nothing)
    none = Pair{Symbol, Function}[]
    raw === nothing && return nothing, none
    if raw isa AbstractDict
        by_state = Pair{Symbol, Function}[]
        for (k, v) in raw
            st = Symbol(strip(string(k)))
            push!(by_state, st => _parse_entry_vector(v, st, param_syms, var_syms; param_context))
        end
        sort!(by_state; by = first)          # YAML maps have no order; keep one
        return nothing, by_state
    end
    raw isa AbstractString ||
        helix_error(:HX_PARSE_ENTRY; issue = :dist_form, got = repr(raw))
    s = String(strip(raw))
    v = _entry_factory_value(s, "distribution"; param_context)
    v === nothing && helix_error(:HX_PARSE_ENTRY; issue = :dist_form, got = repr(s))
    v isa Function && return v, none
    v isa AbstractArray ||
        helix_error(:HX_PARSE_ENTRY; issue = :fn_type, key = "distribution", fn = _dimfn_text(s),
                    got = typeof(v), want = "an array or a function (params, vars) -> array")
    return _EntryConst(v), none
end

"""
    _parse_entry_vector(raw, state, param_syms, var_syms; param_context = nothing) -> Function

One value of the map form of `entry: distribution:`, the shares of entrants by
position along `state`, as a function `(params, vars) -> vector` (an `_EntryConst`
when it reads no parameter). Accepted forms:

- a list of numbers: `[1.0, 0.0, 0.0]`;
- a list whose entries are expressions in parameters (YAML reads `[1 - m, m, 0]`
  this way): each entry is compiled;
- a string holding a vector expression in parameters: `"[1 - m, m, 0]"`;
- a call to a function in the model's function file, written with its parentheses
  and its arguments, called once; it returns the vector, or a function
  `(params, vars) -> vector`.

The length, sign and sum are checked once the state is known (`_build_entry_rule`).
"""
function _parse_entry_vector(raw, state::Symbol, param_syms::Set{Symbol},
                             var_syms::Set{Symbol}; param_context = nothing)
    key = "distribution: $state"
    if raw isa AbstractVector
        all(x -> x isa Real && !(x isa Bool), raw) && return _EntryConst(Float64[x for x in raw])
        elts = Any[]
        for x in raw
            if x isa Real && !(x isa Bool)
                push!(elts, Float64(x))
            elseif x isa AbstractString
                push!(elts, _parse_model_string(String(strip(x)), "In `entry: $key`"))
            else
                helix_error(:HX_PARSE_ENTRY; issue = :vec_form, d = state, got = repr(raw))
            end
        end
        text = "[" * join((x isa AbstractString ? strip(x) : string(x) for x in raw), ", ") * "]"
        return _entry_vector_fn(Expr(:vect, elts...), key, text, param_syms, var_syms)
    end
    raw isa AbstractString ||
        helix_error(:HX_PARSE_ENTRY; issue = :vec_form, d = state, got = repr(raw))
    s = String(strip(raw))
    # A function of the model's own file, called with its parentheses and its
    # arguments; a bare name that is not a parameter stops here.
    v = Symbol(s) in param_syms ? nothing : _entry_factory_value(s, key; param_context)
    if v !== nothing || (Base.isidentifier(s) && !(Symbol(s) in param_syms))
        v === nothing && helix_error(:HX_PARSE_ENTRY; issue = :vec_fn, d = state, fn = s)
        v isa Function && return v
        (v isa AbstractVector && all(x -> x isa Real, v)) ||
            helix_error(:HX_PARSE_ENTRY; issue = :fn_type, key, fn = _dimfn_text(s), got = typeof(v),
                        want = "a vector of numbers or a function (params, vars) -> vector")
        return _EntryConst(collect(Float64, v))
    end
    (startswith(s, "[") && endswith(s, "]")) ||
        helix_error(:HX_PARSE_ENTRY; issue = :vec_form, d = state, got = repr(s))
    ex = _parse_model_string(s, "In `entry: $key: $s`")
    (ex isa Expr && ex.head in (:vect, :hcat, :vcat)) ||
        helix_error(:HX_PARSE_ENTRY; issue = :vec_form, d = state, got = repr(s))
    # `[a b c]` (a row) and `[a; b; c]` (a column) are read as the same vector.
    elts = ex.head === :vcat ?
        Any[(a isa Expr && a.head === :row) ? a.args : [a] for a in ex.args] : [ex.args]
    return _entry_vector_fn(Expr(:vect, reduce(vcat, elts; init = Any[])...), key, s,
                            param_syms, var_syms)
end

function _entry_vector_fn(ex::Expr, key::AbstractString, text::AbstractString,
                          param_syms::Set{Symbol}, var_syms::Set{Symbol})
    f, reads_params = _entry_param_fn(ex, key, text, param_syms, var_syms)
    reads_params && return f
    return _EntryConst(Float64[x for x in f(NamedTuple(), NamedTuple())])
end


# ─────────────────────────────────────────────────────────────────────────────
# §4 Validation (from ModelParser.jl)
# ─────────────────────────────────────────────────────────────────────────────

"""
    _resolve_dist_layer(dim_dict, Π_maybe, n, dim_name; gridless = false, param_context = nothing) -> dist_eq

The distribution-layer field of an exogenous dimension, from its **structurally
classified** transition. No `kind:`
tag: the regime follows from `Π`. `equilibrium_distribution` is the only field; where
entrants start is the block's `entry:` section.

- **dynamic** `Π` (it could not be evaluated without model variables): a supplied
  `equilibrium_distribution` stops the parse (a dynamic matrix moves its own
  marginal);
- **`:identity`** (frozen): `equilibrium_distribution` (μ) is **required**;
- **`:substochastic`** (leaky) and **ergodic / periodic / reducible**
  (row-stochastic): the operator determines the marginal, so a supplied
  `equilibrium_distribution` stops the parse (DECIDED, Vasudeva, 2026-11-15; until
  then it was ignored with a warning, HX-PARSE-REGIME-IGNORED). Ergodicity and
  aperiodicity of a row-stochastic matrix are validated by
  `_validate_markov_transition!`.

Returns `μ` for a frozen dimension and `Float64[]` otherwise.

`gridless`: in a gridless block every transition must be exactly the identity, and
that block's own check (HX-PARSE-GL-IDENTITY, `_expand_gridless_block`) names the
problem. A leaky or ergodic transition there is therefore not judged here: the
`equilibrium_distribution` it carries is the block's weights, not a field with no
effect.
"""
function _resolve_dist_layer(dim_dict, Π_maybe, n::Int, dim_name::AbstractString;
                             gridless::Bool = false, param_context = nothing)
    has_mu = haskey(dim_dict, "equilibrium_distribution")

    # Dynamic transition: cannot classify; ergodic-by-assumption (Regime B).
    if Π_maybe === nothing
        has_mu &&
            helix_error(:HX_PARSE_REGIME_CONFLICT; case = :dyn_mu, d = dim_name)
        return Float64[]
    end

    # Non-negativity guard (all regimes) before classifying.
    all(>=(-1e-12), Π_maybe) ||
        helix_error(:HX_PARSE_MARKOV_NEG; check = :dist, d = dim_name)

    cls = _classify_transition(Π_maybe)

    if cls === :identity
        # Frozen. The operator pins nothing; μ is the whole answer.
        has_mu ||
            helix_error(:HX_PARSE_REGIME_CONFLICT; case = :frozen_needs_mu, d = dim_name)
        return _parse_prob_vector(dim_dict["equilibrium_distribution"], n, dim_name,
                                  "equilibrium_distribution"; param_context)
    elseif cls === :substochastic
        # Leaky. Mass leaves; the block's `entry:` section says where entrants start.
        (has_mu && !gridless) &&
            helix_error(:HX_PARSE_REGIME_CONFLICT; case = :leaky_mu, d = dim_name)
        return Float64[]
    else
        # Ergodic (or periodic/reducible row-stochastic; r = 0 ⇒ M = Q).
        (has_mu && !gridless) &&
            helix_error(:HX_PARSE_REGIME_CONFLICT; case = :ergodic_mu, d = dim_name)
        _validate_markov_transition!(Π_maybe, dim_name; require_ergodic = true)
        return Float64[]
    end
end

"""
    _validate_markov_transition!(Π, dim_name; require_ergodic = true) -> Nothing

Validate that `Π` is a row-stochastic, irreducible, aperiodic Markov
transition matrix. Throws an error with a clear diagnostic message naming
the dimension and the failed check if any condition is violated. Used by
`_resolve_dist_layer` for an exogenous dimension whose `Π` does not read model
variables.

Checks:
1. Non-negativity: all entries ≥ −1e-12 (small negative tolerated for FP).
2. Row-stochasticity: each row sums to 1.0 within 1e-8.
3. Irreducibility: `(I + Π)^(n−1)` is positive elementwise (every state
   communicates with every other state; the support graph is strongly
   connected).
4. Aperiodicity: either some diagonal entry > 0 (sufficient quick-check
   via the self-loop criterion) or `Π^k > 0` for some `k ≤ n²` (full
   primitivity check).

A matrix with a row that sums to less than 1 does not reach this function:
`_resolve_dist_layer` classifies it as leaky first, and a leaky state needs the
block's `entry:` section.
"""
function _validate_markov_transition!(Π::AbstractMatrix, dim_name::AbstractString;
                                      require_ergodic::Bool = true)
    n = size(Π, 1)

    # 1. Non-negativity
    if !all(>=(-1e-12), Π)
        bad = findall(<(−1e-12), Π)
        first_bad = isempty(bad) ? "" : " (first negative at index $(bad[1]) = $(Π[bad[1]]))"
        helix_error(:HX_PARSE_MARKOV_NEG; check = :markov, d = dim_name, first_bad)
    end

    # 2. Row-stochasticity
    row_sums = vec(sum(Π, dims = 2))
    if !all(abs.(row_sums .- 1) .< 1e-8)
        bad_idx = findall(>(1e-8), abs.(row_sums .- 1))
        helix_error(:HX_PARSE_MARKOV_ROWSUM; d = dim_name, rows = bad_idx,
                    sums = round.(row_sums[bad_idx], digits = 6))
    end

    # Checks 3 & 4 establish a UNIQUE stationary distribution. They are waived
    # when the user supplies `equilibrium_distribution:` — a specified marginal
    # (e.g. a fixed saver/non-saver split under an identity transition) does not
    # need the transition to be ergodic, because the distribution is forced to
    # the supplied target rather than derived from the chain.
    require_ergodic || return nothing

    # 3 + 4 only meaningful for n > 1
    n > 1 || return nothing

    # 3. Irreducibility: (I + Π)^(n−1) > 0 elementwise
    reach = (I + Π)^(n - 1)
    if !all(>(0), reach)
        helix_error(:HX_PARSE_MARKOV_REDUCIBLE; d = dim_name)
    end

    # 4. Aperiodicity: any self-loop (sufficient) OR ∃ k ≤ n² with Π^k > 0
    if !any(>(0), diag(Π))
        # Slower full check: iterate Π^k
        P_k = Π * Π
        primitive = all(>(0), P_k)
        for _ in 3:(n^2)
            primitive && break
            P_k = P_k * Π
            primitive = all(>(0), P_k)
        end
        primitive || helix_error(:HX_PARSE_MARKOV_PERIODIC; d = dim_name)
    end

    return nothing
end

"""
    _validate_distribution_layer!(space::HetSpace) -> Nothing

Build-time well-posedness guards for the distribution layer. Cheap
and policy-independent — run once per `build_model_from_yaml`, on the facts the
block's `HetSpace` already holds. (That no kernel reads model variables in a block
with entry, and the consistency of the `entry:` section with the dimensions, are
checked where the entry rule is built — `HetSpace` construction, §6 — because the
rule cannot be built otherwise.)

Both checks run on the exogenous states alone. They may, because the exogenous
marginal does not depend on any choice: summing `D` over the asset grid gives
`m′ = (Λ_x·m + b·e_x)/g`, where `Λ_endog` has dropped out (it moves mass along the
asset grid within each exogenous state). `Q_exog` is the Kronecker product of the
stored kernels (first exogenous dimension innermost, as `exog_Π_fn`).

1. **One closed class, which holds entrants** (`HX-PARSE-LEAKY-REDUCIBLE`). Assemble
   `M_exog = Q_exog + c·e_exogᵀ`, with `c = g − (row sums of Q_exog)` the inflow that
   the default entry mass brings back from each state (`g` at the build point; with
   `g = 1`, the leak), and require exactly one closed communicating class, which
   holds entrants (Tarjan's strongly connected components via `Graphs.jl`; a class
   is closed when no edge leaves it). Two closed classes ⇒ the stationary
   distribution is not unique; entrants outside the closed class ⇒ entry dies out.
   Transient states are allowed (earlier the check required one strongly
   connected component, which refused a model where entrants never reach some
   states, e.g. all born healthy).
2. **No state of a dimension left empty** (`HX-PARSE-ENTRY-UNREACHED`, a warning;
   DECIDED, Vasudeva, 2026-11-15). The states that hold agents are exactly those
   that entrants reach along `Q_exog`. When some state of one dimension is reached at
   no coordinate of the others, no agent is ever in it, and the model solves without
   it: entry at the last age only, `j: [0, 0, 1]`, is the case. An empty joint cell
   (age 1 and sick, when all are born healthy) is normal and not reported.

Run only in a block with entry. When an exogenous kernel reads model variables, one
evaluation at the guesses says little about the steady state (a job-finding rate of
0 there would break uniqueness), so the checks are deferred to each steady state,
at its values (`validate_entry_at_steady_state!`; an informational note says so).
Ergodic/frozen-only models need no pass here — per-dimension ergodicity is already
enforced by `_validate_markov_transition!`.
"""
function _validate_distribution_layer!(space::HetSpace)
    has_entry(space) || return nothing
    if any(space.dynamic)
        helix_info(:HX_PARSE_LEAKY_CHECK_SKIPPED; dims = Tuple(leaky_dims(space)))
        return nothing
    end
    _check_entry_classes(space, space.kernels, space.entry.source_indices,
                         space.entry.source_weights, space.entry.growth_at_build)
end

"""
    validate_entry_at_steady_state!(space, heterogeneity, params, vars) -> Nothing

The checks of `_validate_distribution_layer!` at a steady state's values, for a
block with entry whose kernels read model variables. The kernels
and the entry vector are evaluated at `params` and `vars`. A no-op otherwise.
"""
function validate_entry_at_steady_state!(space::HetSpace, heterogeneity::NamedTuple,
                                         params, vars)
    (has_entry(space) && any(space.dynamic)) || return nothing
    kernels = [Matrix{Float64}(Base.invokelatest(heterogeneity[nm].trans_fn, params, vars))
               for nm in space.exog]
    step = resolve_entry(space, params, vars)
    g    = step.growth === nothing ? 1.0 : step.growth
    _check_entry_classes(space, kernels, step.rule.source_indices,
                         step.rule.source_weights, g)
end

# The two checks of `_validate_distribution_layer!` on given kernels (order of
# `space.exog`), entry vector (flat support) and normalisation `g`.
function _check_entry_classes(space::HetSpace, kernels::Vector{Matrix{Float64}},
                              e_idx::Vector{Int}, e_w::Vector{Float64}, g::Float64)
    leaky = leaky_dims(space)
    # No exogenous dimension (entry without exit along assets alone): every
    # entrant starts at the same exogenous point, so there is nothing to check.
    isempty(kernels) && return nothing
    Q_exog = kernels[1]
    for q in 2:length(kernels)
        Q_exog = kron(kernels[q], Q_exog)
    end

    n_exog  = size(Q_exog, 1)
    n_total = space.n_total
    n_endog = n_total ÷ n_exog
    e_full  = sparsevec(e_idx, e_w, n_total)
    # Exogenous slice of the joint entry distribution (endog-fastest flat layout).
    e_exog  = vec(sum(reshape(Vector(e_full), n_endog, n_exog), dims = 1))
    c       = g .- vec(sum(Q_exog, dims = 2))
    M_exog  = Q_exog .+ c * e_exog'

    gr = SimpleDiGraph(n_exog)
    @inbounds for i in 1:n_exog, j in 1:n_exog
        M_exog[i, j] > 1e-12 && add_edge!(gr, i, j)
    end
    # Unique stationary distribution ⇔ exactly one CLOSED class (a set of states
    # no agent leaves once inside, except by exiting and re-entering), and it
    # holds entrants. States outside it are transient and hold no mass in the
    # long run (e.g. "age 1, bad health" when everyone is born healthy) — allowed;
    # earlier any reducible operator was refused.
    sccs   = strongly_connected_components(gr)
    comp   = zeros(Int, n_exog)
    for (cl, members) in enumerate(sccs), v in members
        comp[v] = cl
    end
    closed = trues(length(sccs))
    for ed in edges(gr)
        comp[src(ed)] == comp[dst(ed)] || (closed[comp[src(ed)]] = false)
    end
    n_closed  = count(closed)
    entry_in  = any(closed[comp[i]] for i in 1:n_exog if e_exog[i] > 0)
    (n_closed == 1 && entry_in) ||
        helix_error(:HX_PARSE_LEAKY_REDUCIBLE; dims = Tuple(leaky), n = n_closed)

    _warn_unreached_states(space, Q_exog, e_exog)
    return nothing
end

# Check 2 of `_validate_distribution_layer!`: the exogenous states that entrants
# reach along `Q_exog` (row i → column j when Q_exog[i, j] > 0), projected on each
# exogenous dimension; a warning for every dimension with a state reached nowhere.
function _warn_unreached_states(space::HetSpace, Q_exog::AbstractMatrix,
                                e_exog::AbstractVector)
    n_exog  = size(Q_exog, 1)
    reached = e_exog .> 0
    queue   = findall(reached)
    while !isempty(queue)
        i = pop!(queue)
        @inbounds for j in 1:n_exog
            (Q_exog[i, j] > 1e-12 && !reached[j]) || continue
            reached[j] = true
            push!(queue, j)
        end
    end
    all(reached) && return nothing
    exog_sizes = Int[space.sizes[k] for k in eachindex(space.names)
                     if space.regime[k] !== :endogenous]
    ci = CartesianIndices(Tuple(exog_sizes))       # first exogenous dimension fastest
    for (q, name) in enumerate(space.exog)
        hit = falses(exog_sizes[q])
        for (i, idx) in enumerate(ci)
            reached[i] && (hit[Tuple(idx)[q]] = true)
        end
        all(hit) && continue
        empty = findall(!, hit)
        helix_warn(:HX_PARSE_ENTRY_UNREACHED; d = name, states = join(empty, ", "),
                   n = exog_sizes[q])
    end
    return nothing
end


# ─────────────────────────────────────────────────────────────────────────────
# §5 Small parsers (from ModelParser.jl)
# ─────────────────────────────────────────────────────────────────────────────

"""
    _parse_state_var_name(var_str::String) -> Symbol

Extracts the base variable name from a state declaration string. Under Dynare
timing, endogenous states are written with a `(-1)` suffix (e.g. `"a(-1)"`)
while exogenous states are bare (e.g. `"e"`).
"""
function _parse_state_var_name(var_str::String)
    s = strip(var_str)
    # `chop`, not `s[1:end-4]`: `end` counts bytes, and a name whose last
    # character takes more than one, `ã(-1)` or `β(-1)`, was cut inside that
    # character (StringIndexError; found 2026-12-07 with accented names).
    endswith(s, "(-1)") && return Symbol(chop(s; tail = 4))
    return Symbol(s)
end


# ─────────────────────────────────────────────────────────────────────────────
# §6 HetSpace — the facts of a block's state space, computed once.
#    The types `EntryRule`
#    and `HetSpace` are defined in §1, since §4 signatures name them.
# ─────────────────────────────────────────────────────────────────────────────

function _dim_pos(s::HetSpace, name::Symbol)
    k = findfirst(==(name), s.names)
    k === nothing && error("Internal: '$name' is not a heterogeneity dimension of this block " *
                           "(dimensions: $(join(s.names, ", "))).")
    return k
end

"The stored regime of dimension `name`: `:endogenous`, `:ergodic`, `:frozen` or `:leaky`."
dim_regime(s::HetSpace, name::Symbol) = s.regime[_dim_pos(s, name)]
"Whether the kernel of dimension `name` reads model variables."
is_dynamic(s::HetSpace, name::Symbol) = s.dynamic[_dim_pos(s, name)]
leaky_dims(s::HetSpace)  = s.names[s.regime .=== :leaky]
frozen_dims(s::HetSpace) = s.names[s.regime .=== :frozen]
"Whether the block has entry (mass enters each period: some dimension leaks)."
has_entry(s::HetSpace) = s.entry !== nothing

# Whether a kernel reads model variables: a static kernel (baked at parse time)
# ignores its arguments; one that reads variables fails without them.
function _kernel_reads_variables(d::HeterogeneityDimension, params::NamedTuple)
    try
        Base.invokelatest(d.trans_fn, params, NamedTuple())
        return false
    catch err
        err isa InterruptException && rethrow()
        return true
    end
end

# The kernel at the build point, as a Float64 matrix. `invokelatest`: a factory-form
# transition from the model's function file lives at a newer world than the build.
function _eval_kernel(d::HeterogeneityDimension, name::Symbol,
                      params::NamedTuple, vars::NamedTuple)
    Q = try
        Base.invokelatest(d.trans_fn, params, vars)
    catch err
        err isa InterruptException && rethrow()
        helix_error(:HX_PARSE_TRANSITION_EVAL; d = name, err = sprint(showerror, err))
    end
    return Matrix{Float64}(Q)
end

# A transition matrix that reads model variables, at the build point: the values
# under `guesses:` and `fixed:` of the initial steady state, where the search
# starts. It is held to the four checks of a matrix of numbers
# (`_validate_markov_transition!`): no negative entry, rows that sum to 1, every
# state reachable, no fixed cycle (Vasudeva, 2026-12-02). Before, such a matrix
# was taken to be ergodic whatever its values: a row that summed to 1.2 and a
# negative entry passed. A row that sums to less than 1
# is left to the check of a leaky state (HX-PARSE-LEAKY-DYNAMIC).
function _check_kernel_at_guesses(Q::AbstractMatrix, name::Symbol)
    fail(issue; kw...) = helix_error(:HX_PARSE_TRANSITION_GUESSES; d = name, issue, kw...)
    neg = findfirst(<(-1e-12), Q)
    neg === nothing || fail(:negative; i = neg[1], j = neg[2], v = Q[neg])
    cls = _classify_transition(Q)
    if cls === :other
        sums = vec(sum(Q, dims = 2))
        i = findfirst(x -> abs(x - 1) >= 1e-8, sums)
        fail(:rowsum; i, v = round(sums[i]; digits = 6))
    end
    (cls === :reducible || (cls === :identity && size(Q, 1) > 1)) && fail(:reducible)
    cls === :periodic && fail(:periodic)
    return nothing
end

"""
    HetSpace(heterogeneity, params, vars; decl_perm = 1:length(heterogeneity),
             entry_section = EntrySection(), entry_params = params) -> HetSpace

Compute the facts of a block's state space (see `HetSpace`). `heterogeneity` is in
the internal order (the parser's canonical order); `params` and `vars` are the build
point: the known parameters, and the parameters merged with the initial steady
state's `guesses`, `fixed` parameters and `fixed` values (the same point at which
the parser evaluates `Λ_exog` and `Π_exog_joint`). `decl_perm` is the parser's
canonicalisation permutation.

`entry_section` is the block's parsed `entry:` section (`EntrySection()` when there
is none). Its functions are evaluated once here, at `entry_params` (the parameters,
with the guesses of the parameters the steady state calibrates), to check that they
can be evaluated without model variables and to form `e` at the build point.

Stops with a named error when a kernel cannot be evaluated at the build point
(HX-PARSE-TRANSITION-EVAL), when a leaky kernel reads model variables
(HX-PARSE-LEAKY-DYNAMIC), or when the `entry:` section does not fit the
block (HX-PARSE-ENTRY, HX-PARSE-PROBVEC, HX-SS-ENTRY-VALUE).
"""
function HetSpace(heterogeneity::NamedTuple, params::NamedTuple, vars::NamedTuple;
                  decl_perm::AbstractVector{<:Integer} = 1:length(heterogeneity),
                  entry_section::EntrySection = EntrySection(),
                  entry_params::NamedTuple = params)
    isempty(heterogeneity) && return HetSpace()
    names = collect(Symbol, keys(heterogeneity))
    dims  = collect(HeterogeneityDimension, values(heterogeneity))
    length(decl_perm) == length(names) && isperm(decl_perm) ||
        error("Internal: decl_perm $(collect(decl_perm)) is not a permutation of " *
              "1:$(length(names)).")
    sizes   = Int[d.n for d in dims]
    endog   = Symbol[nm for (nm, d) in zip(names, dims) if d.dim_type == :endogenous]
    exog    = Symbol[nm for (nm, d) in zip(names, dims) if d.dim_type == :exogenous]
    n_endog = prod((d.n for d in dims if d.dim_type == :endogenous); init = 1)
    n_exog  = prod((d.n for d in dims if d.dim_type == :exogenous); init = 1)

    regime  = Vector{Symbol}(undef, length(dims))
    dynamic = fill(false, length(dims))
    kernels = Matrix{Float64}[]
    for (k, (name, d)) in enumerate(zip(names, dims))
        if d.dim_type != :exogenous
            regime[k] = :endogenous
            continue
        end
        if d.trans_fn === nothing
            # Only a dimension built by hand (tests) has no transition: nothing
            # moves along it and nothing leaks.
            regime[k] = :ergodic
            push!(kernels, Matrix{Float64}(undef, 0, 0))
            continue
        end
        dynamic[k] = _kernel_reads_variables(d, params)
        Q = _eval_kernel(d, name, params, vars)
        dynamic[k] && _check_kernel_at_guesses(Q, name)
        push!(kernels, Q)
        cls = _classify_transition(Q)
        regime[k] = cls === :substochastic                 ? :leaky  :
                    (cls === :identity && !dynamic[k])      ? :frozen : :ergodic
    end

    perm  = collect(Int, decl_perm)
    entry = _build_entry_rule(names, dims, regime, dynamic, kernels, perm,
                              entry_section, entry_params)

    # Frozen dimensions' marginal-forcing specs. Flat layout: the endogenous cells
    # are fastest (stride 1, length n_endog); the exogenous dimensions follow in
    # order, each with stride n_endog · ∏(sizes of the earlier exogenous dims).
    # None in a block with entry: exit and entry connect the frozen types, the
    # entrants arrive with the shares μ, and the marginal is μ without forcing
    # (the single solve on M applies).
    force_spec = NamedTuple[]
    stride     = n_endog
    for (k, d) in enumerate(dims)
        d.dim_type == :exogenous || continue
        if entry === nothing && regime[k] === :frozen && !isempty(d.dist_eq)
            push!(force_spec, (name = names[k], stride = stride, n = d.n, ν = copy(d.dist_eq)))
        end
        stride *= d.n
    end

    return HetSpace(names, perm, sizes, endog, exog,
                    n_endog, n_exog, n_endog * n_exog,
                    regime, dynamic, kernels, entry, force_spec)
end

# The default entry vector along an endogenous dimension: all entrants at the bottom
# of the grid (with a negative borrowing limit, the limit itself).
function _endog_entry_default(d::HeterogeneityDimension)
    v = zeros(Float64, d.n); v[1] = 1.0
    return v
end

# Independently-solved stationary marginal of a non-leaky exogenous dim, for the
# entry distribution: frozen ⇒ the user's μ (dist_eq); ergodic ⇒ invariant_dist of
# its static kernel `Q` (the stored build-point kernel). Must NOT be a marginal of
# the joint solve (anti-circularity).
function _independent_marginal(d::HeterogeneityDimension, name::Symbol,
                               reg::Symbol, Q::Matrix{Float64})
    if reg === :frozen
        length(d.dist_eq) == d.n ||
            helix_error(:HX_SS_DIST_SPEC; issue = :mu_len, d = name,
                        got = length(d.dist_eq), n = d.n)
        return copy(d.dist_eq)
    elseif reg === :ergodic
        size(Q) == (d.n, d.n) ||
            error("Internal: exogenous dimension '$name' has no evaluated kernel; " *
                  "its stationary distribution cannot be formed.")
        return collect(Float64, invariant_dist(Matrix(Q)))
    else
        error("Internal: unexpected regime $reg for non-leaky exogenous dim '$name'.")
    end
end

# The dimension names, sizes and the permutation in the order of declaration.
_decl_names(names::Vector{Symbol}, perm::Vector{Int}) = names[invperm(perm)]
_decl_sizes(sizes::Vector{Int},   perm::Vector{Int}) = sizes[invperm(perm)]

"""
    _entry_from_array(X, names, sizes, perm, where) -> (indices, weights)

The entry distribution `e` on its support in the flat (internal) layout, from an
array `X` with one axis per dimension **in the order of declaration** (the value of a
custom `distribution` function). `perm` is the block's `decl_perm`:
internal dimension `k` is the `perm[k]`-th declared one, so `permutedims(X, perm)` has
the internal axis order, and its column-major `vec` is the flat layout. Checks the
type, the size, the sign and the sum (HX-SS-ENTRY-VALUE, naming `where`, the point at
which the function was evaluated).
"""
function _entry_from_array(X, names::Vector{Symbol}, sizes::Vector{Int},
                           perm::Vector{Int}, where::AbstractString)
    (X isa AbstractArray && all(x -> x isa Real, X)) ||
        helix_error(:HX_SS_ENTRY_VALUE; issue = :dist_type, where, got = typeof(X))
    want = Tuple(_decl_sizes(sizes, perm))
    if size(X) != want
        dn = _decl_names(names, perm)
        helix_error(:HX_SS_ENTRY_VALUE; issue = :dist_shape, where,
                    got  = join(size(X), " × "),
                    want = join(("$(want[p]) ($(dn[p]))" for p in eachindex(want)), " × "))
    end
    Y = permutedims(X, perm)
    all(>=(-1e-12), Y) ||
        helix_error(:HX_SS_ENTRY_VALUE; issue = :dist_neg, where)
    s = sum(Y)
    abs(s - 1) < 1e-8 ||
        helix_error(:HX_SS_ENTRY_VALUE; issue = :dist_sum, where, got = round(s, digits = 8))
    v   = vec(Y)
    idx = findall(>(0), v)
    return idx, Float64[v[i] for i in idx]
end

"""
    _entry_scalar(f, params, key, where) -> Float64

The entry mass (`key = :mass`, `b ≥ 0`) or the normalization (`key = :growth`,
`g > 0`) from its function at `params`, checked (HX-SS-ENTRY-VALUE). The
function may read parameters only, so `vars` is empty.
"""
function _entry_scalar(f::Function, params, key::Symbol, where::AbstractString)
    v = Base.invokelatest(f, params, NamedTuple())
    (v isa Real && !(v isa Bool)) ||
        helix_error(:HX_SS_ENTRY_VALUE; issue = :scalar_type, where, key, got = typeof(v))
    x = Float64(v)
    ok = isfinite(x) && (key === :growth ? x > 0 : x >= 0)
    ok || helix_error(:HX_SS_ENTRY_VALUE; issue = key, where, got = x)
    return x
end

# Evaluate one function of the `entry:` section at the build point (parameters
# only). A failure here means it reads model variables, or a parameter the build
# does not know; either way it cannot be used yet.
function _entry_eval_at_build(f::Function, params::NamedTuple, key::AbstractString)
    try
        return Base.invokelatest(f, params, NamedTuple())
    catch err
        err isa InterruptException && rethrow()
        helix_error(:HX_PARSE_ENTRY; issue = :eval, key, err = sprint(showerror, err))
    end
end

# A vector of the map form at one point, checked: numbers, the state's length, no
# negative entry, a sum of one (HX-PARSE-PROBVEC, owned by the `entry:` section).
function _entry_vector_value(v, n::Int, state::Symbol, where::AbstractString)
    owner = "The `entry:` section, at $where"
    key   = "`distribution: $state`"
    (v isa AbstractVector && all(x -> x isa Real && !(x isa Bool), v)) ||
        helix_error(:HX_PARSE_PROBVEC; issue = :not_vec, owner = "$owner, $key", got = typeof(v))
    length(v) == n ||
        helix_error(:HX_PARSE_PROBVEC; issue = :len, owner, key, got = length(v), n)
    all(>=(-1e-12), v) ||
        helix_error(:HX_PARSE_PROBVEC; issue = :neg, owner, key)
    abs(sum(v) - 1) < 1e-8 ||
        helix_error(:HX_PARSE_PROBVEC; issue = :sum, owner, key,
                    got = round(sum(v), digits = 8))
    return collect(Float64, v)
end

# A frozen dimension's entrants arrive with its shares μ (independence: every type
# leaves at the same rate, so entrant shares and population shares are one fact).
# `v` is what the `entry:` section implies for it; it must agree to 1e-10.
const _ENTRY_FROZEN_TOL = 1e-10
function _check_frozen_entry(v::AbstractVector, μ::AbstractVector, state::Symbol,
                             form::Symbol)
    maximum(abs.(v .- μ)) <= _ENTRY_FROZEN_TOL && return nothing
    fmt(x) = "[" * join((string(round(xi, sigdigits = 10)) for xi in x), ", ") * "]"
    helix_error(:HX_PARSE_ENTRY; issue = form, d = state, mu = fmt(μ), got = fmt(v))
end

# The frozen dimensions' marginals of `e` given on its support (flat, internal order).
function _check_frozen_marginals(idx::Vector{Int}, w::Vector{Float64},
                                 names::Vector{Symbol}, dims::Vector{HeterogeneityDimension},
                                 regime::Vector{Symbol})
    any(==(:frozen), regime) || return nothing
    sizes = Tuple(Int[d.n for d in dims])
    ci    = CartesianIndices(sizes)
    for (k, d) in enumerate(dims)
        regime[k] === :frozen || continue
        m = zeros(d.n)
        for (i, wi) in zip(idx, w)
            m[Tuple(ci[i])[k]] += wi
        end
        _check_frozen_entry(m, d.dist_eq, names[k], :frozen_joint)
    end
    return nothing
end

# The product e = ⊗_k v_k on its support, in flat (internal) order: dimension 1
# fastest, column-major over the internal order. The weights are multiplied in the
# order of the internal dimensions, as before 2026-11-15 (results are bit-identical).
function _entry_product(vecs::Vector{Vector{Float64}}, sizes::Vector{Int})
    ci  = CartesianIndices(Tuple(sizes))
    li  = LinearIndices(Tuple(sizes))
    idx = Int[]
    wts = Float64[]
    for I in ci
        w = 1.0
        for k in eachindex(vecs)
            w *= vecs[k][Tuple(I)[k]]
            w == 0.0 && break
        end
        if w > 0
            push!(idx, li[I])
            push!(wts, w)
        end
    end
    return idx, wts
end

"""
    _build_entry_rule(names, dims, regime, dynamic, kernels, perm, section, params)
        -> Union{Nothing, EntryRule}

The block's entry rule (see `EntryRule`), or `nothing` when no agent enters: no
dimension leaks and the block has no `entry:` section. Checks, in this order:

- every state named under `distribution:` is a state of the block;
- `mass` and `growth` evaluate at the build point, in range;
- with no leaky dimension, the section is accepted only when `growth` is above 1
  (entry without exit in a growing population, Weil 1989; `b = g − 1`). A model
  file cannot reach this case: the parser refuses the section in a block with no
  leaky state (`build_model_from_yaml`; Vasudeva, 2026-11-29);
- no leaky kernel that reads model variables (v2.0). A non-leaky kernel that reads
  them is accepted beside a leaky one (OLG with labor search, for example):
  named, it takes its vector; left out, its stationary distribution at the
  steady-state values (`reads_vars`; at the build point here, for the checks);
- the joint form: the array's shape, sign and sum, and the type marginal of each
  frozen dimension equal to its `equilibrium_distribution`;
- the map form: every leaky dimension is named; each vector has the state's length,
  no negative entry, a sum of one; a named frozen dimension agrees with its
  `equilibrium_distribution` (to 1e-10).

The default `e` is the product of one vector per dimension in flat (internal) order:
the vector the section gives, or else the default of the dimension's kind — the
bottom of the grid (endogenous), the stationary distribution of its kernel
(ergodic), its `equilibrium_distribution` (frozen). Any number of leaky dimensions
compose this way.
"""
function _build_entry_rule(names::Vector{Symbol}, dims::Vector{HeterogeneityDimension},
                           regime::Vector{Symbol}, dynamic::Vector{Bool},
                           kernels::Vector{Matrix{Float64}}, perm::Vector{Int},
                           section::EntrySection, params::NamedTuple)
    leaky_pos = findall(==(:leaky), regime)
    (isempty(leaky_pos) && !section.given) && return nothing
    sizes   = Int[d.n for d in dims]
    where_b = "the parameters and the initial steady state's guesses"

    # Every named state is a state of the block.
    for (st, _) in section.by_state
        st in names ||
            helix_error(:HX_PARSE_ENTRY; issue = :unknown_state, name = st,
                        states = join(("`$x`" for x in _decl_names(names, perm)), ", "))
    end

    # The mass and the normalisation, at the build point.
    g_build = 1.0
    for (key, f) in ((:mass, section.mass), (:growth, section.growth))
        f === nothing && continue
        _entry_eval_at_build(f, params, String(key))
        x = _entry_scalar(f, params, key, where_b)
        key === :growth && (g_build = x)
    end

    # No agent leaves: agents can enter only a growing population.
    isempty(leaky_pos) && !(g_build > 1) &&
        helix_error(:HX_PARSE_ENTRY; issue = :no_exit, g = g_build)

    # A leaky kernel that reads model variables changes from period to period:
    # one evaluation cannot give its leak (v2.0). A non-leaky one beside it is
    # handled below (the default along it is formed at the steady-state values).
    for lk in leaky_pos
        dynamic[lk] && helix_error(:HX_PARSE_LEAKY_DYNAMIC; issue = :own, d = names[lk])
    end

    # ── The joint form: the section gives e whole ────────────────────────────
    if section.distribution !== nothing
        f = section.distribution
        X = _entry_eval_at_build(f, params, "distribution")
        idx, w = _entry_from_array(X, names, sizes, perm, where_b)
        _check_frozen_marginals(idx, w, names, dims, regime)
        reform = (p, v, where) -> begin
            iw = _entry_from_array(Base.invokelatest(f, p, NamedTuple()),
                                   names, sizes, perm, where)
            _check_frozen_marginals(iw..., names, dims, regime)
            iw
        end
        return EntryRule(idx, w, section.mass, section.growth, reform, g_build, false)
    end

    # ── The map form: one vector per dimension ──────────────────────────────
    named   = Dict{Symbol, Function}(section.by_state)
    missing = [names[k] for k in leaky_pos if !haskey(named, names[k])]
    isempty(missing) ||
        helix_error(:HX_PARSE_ENTRY; issue = :leaky_unnamed,
                    dims = join(("`$x`" for x in missing), ", "), d = first(missing))

    vecs = Vector{Vector{Float64}}(undef, length(dims))
    live = Int[]                                 # positions whose vector reads parameters
    vlive = Int[]                                # defaults along kernels that read variables
    q    = 0                                     # position among the exogenous dims
    for (k, d) in enumerate(dims)
        d.dim_type == :exogenous && (q += 1)
        if haskey(named, names[k])
            f = named[names[k]]
            v = _entry_eval_at_build(f, params, "distribution: $(names[k])")
            vecs[k] = _entry_vector_value(v, d.n, names[k], where_b)
            regime[k] === :frozen && _check_frozen_entry(vecs[k], d.dist_eq, names[k], :frozen_named)
            f isa _EntryConst || push!(live, k)
        elseif d.dim_type == :endogenous
            vecs[k] = _endog_entry_default(d)
        elseif d.dim_type == :exogenous
            # A kernel that reads variables: its stationary distribution at the
            # build point here (for the checks), at each steady state's values in
            # `reform`.
            vecs[k] = _independent_marginal(d, names[k], regime[k], kernels[q])
            dynamic[k] && push!(vlive, k)
        else
            error("Internal: unexpected dim_type $(d.dim_type) for dimension '$(names[k])'.")
        end
    end

    idx, w = _entry_product(vecs, sizes)
    s = sum(w)
    abs(s - 1) < 1e-8 ||
        helix_error(:HX_SS_DIST_SPEC; issue = :entry_sum,
                    d = isempty(leaky_pos) ? names[end] : names[first(leaky_pos)],
                    s = round(s, digits = 8))

    reform = (isempty(live) && isempty(vlive)) ? nothing : (p, vars, where) -> begin
        vs = copy(vecs)
        for k in live
            v = Base.invokelatest(named[names[k]], p, NamedTuple())
            vs[k] = _entry_vector_value(v, dims[k].n, names[k], where)
            regime[k] === :frozen && _check_frozen_entry(vs[k], dims[k].dist_eq, names[k], :frozen_named)
        end
        if !isempty(vlive)
            vars === nothing &&
                error("Internal: the entry of this block is formed at the steady-state " *
                      "values of model variables, and none were given.")
            for k in vlive
                Q = Matrix{Float64}(Base.invokelatest(dims[k].trans_fn, p, vars))
                vs[k] = collect(Float64, invariant_dist(Q))
            end
        end
        _entry_product(vs, sizes)
    end
    return EntryRule(idx, w, section.mass, section.growth, reform, g_build, !isempty(vlive))
end

"""
    freeze_entry(space, params, vars) -> HetSpace

The block's space with its entry vector fixed at `vars`, for the model of the path
(and of `J̄`). Only a rule that reads the steady-state values of model variables
(`reads_vars`) changes; it is evaluated at the ending steady state, so that the
path reaches it (DECIDED, Vasudeva, 2026-11-15). Any other space is
returned as it is.
"""
function freeze_entry(space::HetSpace, params, vars)
    rule = space.entry
    (rule === nothing || !rule.reads_vars) && return space
    idx, w = rule.reform(params, vars, "the steady state of the path")
    frozen = EntryRule(idx, w, rule.mass, rule.growth, nothing, rule.growth_at_build, false)
    return HetSpace(space.names, space.decl_perm, space.sizes, space.endog, space.exog,
                    space.n_endog, space.n_exog, space.n_total, space.regime,
                    space.dynamic, space.kernels, frozen, space.force_spec)
end
