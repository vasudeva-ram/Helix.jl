# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ─────────────────────────────────────────────────────────────────────────────
# ModelParser.jl — YAML parsing and model construction
#
# Reads a model YAML file and constructs a ModelSpec. Equation compilation
# and EGM compilation are handled by ModelCompilation.jl; this file contains
# only parsing logic.
#
# Main entry point:
#   build_model_from_yaml(file_path) → ModelSpec
#
# Internal helpers:
#   _parse_ss_spec           — steady-state spec dict → SteadyStateSpec
#   _build_dimension_from_yaml — dimension dict → HeterogeneityDimension
#   _parse_state_var_name    — "a(-1)" → :a
#   _parse_bound             — "0" or "borrow_cons" → Float64 or Symbol
#   parse_heterogeneous_block — YAML dict → ParsedHetBlock
# ─────────────────────────────────────────────────────────────────────────────

using YAML
using Base.ScopedValues: with


"""
    _new_model_namespace(func_file, dir) -> ModelNamespace

The module a build looks its model's names up in, with the model's
`function_file` (a path relative to the YAML's folder `dir`, or `nothing`)
included into it. The module sees Julia's Base and Helix's exported names
(built-ins such as `rouwenhorst_discretization`).

With a function file the module is fresh and bound nowhere, so two builds
never share one — not even two builds from the same unchanged file. Every build
therefore reads the file as it is now: an edit is picked up, a removed function
is gone, and a model built earlier keeps the functions it was built with.

Without one, every build shares a single module, `Helix.ModelFunctions`, in
which nothing is ever defined (all access to it reads). Making a module moves
Julia's world age; while Helix used Enzyme (until 2026-11-01), which compiled a
model's derivative again after any world-age change, a fresh module per build
cost every rebuild of the same model its derivative compile (Krusell–Smith 7 s,
labor search 11 s; 2026-10-24). The hosted site refuses function files
and rebuilds the model on every solve. Each build still gets its own table of
user functions.

The shared module is a submodule of Helix, not one made at run time
(2026-11-02): a build that runs while Helix is being
precompiled (the precompile workload, PrecompileWorkload.jl) may evaluate only
into modules of the package being precompiled, and a module made at run time is
not one of them.
"""
function _new_model_namespace(func_file, dir::AbstractString)
    func_file === nothing &&
        return ModelNamespace(_plain_namespace(), Dict{Symbol, Function}(), nothing)
    path = abspath(joinpath(dir, func_file))
    mod  = _namespace_module(Symbol("ModelFunctions_", splitext(basename(path))[1]))
    Base.include(mod, path)
    return ModelNamespace(mod, Dict{Symbol, Function}(), path)
end

function _namespace_module(name::Symbol)
    mod = Module(name)
    Core.eval(mod, :(const Helix = $(@__MODULE__)))
    Core.eval(mod, :(using .Helix))
    # What `module … end` would define: a function file may `include` a helper
    # file of its own (resolved relative to the including file, as usual).
    Core.eval(mod, :(include(p::AbstractString) = Base.include($mod, p)))
    Core.eval(mod, :(eval(x) = Core.eval($mod, x)))
    return mod
end

"The namespace of every build without a function file (see `_new_model_namespace`)."
module ModelFunctions
const Helix = parentmodule(@__MODULE__)
using .Helix
end

_plain_namespace() = ModelFunctions

"""
    hosted_refusal(yaml) -> Union{Nothing, Tuple{Symbol, NamedTuple}}

What a hosted solve (`HOSTED_SOLVE`) refuses in a lowered model file, as a
registry id and its values; `nothing` when the file stands alone. Reads the
keys exactly where the parser reads them: the top-level `function_file:` and
the `use:` entry of each steady-state block. `use: saved` is allowed: it
reaches only Helix's own collection of saved steady states, never a file of
the user's. The web server calls it to refuse before a job exists;
`build_model_from_yaml` calls it again as the authority.
"""
function hosted_refusal(yaml)
    yaml isa AbstractDict || return nothing
    ff = get(yaml, "function_file", nothing)
    ff === nothing || return (:HX_SITE_FUNCTION_FILE, (; file = string(ff)))
    ss = get(yaml, "steady_states", nothing)
    if ss isa AbstractDict
        for label in ("initial", "ending")
            spec = get(ss, label, nothing)
            spec isa AbstractDict || continue
            use = get(spec, "use", nothing)
            (use === nothing || strip(string(use)) == SAVED_USE) && continue
            return (:HX_SITE_USE, (; label))
        end
    end
    return nothing
end

"""The module YAML expressions are evaluated in: the build's own, else Helix."""
function _eval_module()
    ns = _BUILD_NS[]
    return ns === nothing ? (@__MODULE__) : ns.mod
end


# ─────────────────────────────────────────────────────────────────────────────
# Full model construction from YAML
# ─────────────────────────────────────────────────────────────────────────────

# ── Characters Julia reads as other characters (2026-11-07) ──────────────────
# Julia's parser reads a few look-alike characters as others: the micro sign
# µ (U+00B5, what Option-m types on a Mac) as the Greek μ (U+03BC), ɛ (U+025B)
# as ε (U+03B5), both middle dots · (U+00B7, U+0387) as ⋅ (U+22C5), and the
# minus sign − (U+2212) as -. An equation `… + µ = λ` therefore names `μ`,
# while a multiplier declared as "µ" kept the micro sign, and the model
# stopped with "`μ` is not declared in the model" — two names that look the
# same. Every string of the model file, keys included, is read here the way
# Julia reads identifiers (NFC, then those five), so the two always agree.
# Display text (description, the model's name, an agent's name) is left as
# written. test/test_julia_chars.jl checks the table against Julia's own.
const _JULIA_CHARS = Dict{Char, Char}('\u00b5' => '\u03bc', '\u025b' => '\u03b5',
                                      '\u00b7' => '\u22c5', '\u0387' => '\u22c5',
                                      '\u2212' => '-')
const _DISPLAY_KEYS = ("description", "name", "agent_name")

_julia_chars(s::AbstractString) =
    map(c -> get(_JULIA_CHARS, c, c), Base.Unicode.normalize(String(s), :NFC))
_julia_chars(v::AbstractVector) = map(_julia_chars, v)
function _julia_chars(d::AbstractDict)
    out = empty(d)
    for (k, v) in d
        key = k isa AbstractString ? _julia_chars(k) : k
        out[key] = (k isa AbstractString && k in _DISPLAY_KEYS) ? v : _julia_chars(v)
    end
    return out
end
_julia_chars(x) = x

# ── Reading the file as YAML ─────────────────────────────────────────────────
# A file that breaks a rule of YAML itself (two keys on one line, a tab, a
# quotation mark left open) stopped with YAML.jl's own error, in the reader's
# terms ("expected <block end>, but found YAML.ScalarToken"). It is now a
# message of Helix that gives the line (HX-PARSE-YAML-SYNTAX); the reader's
# description goes to the log. YAML.jl counts lines from 1 and columns from 0.
function _yaml_syntax_error(e)
    mark = something(e.problem_mark, e.context_mark, Some(nothing))
    _log_line("YAML reader: " * sprint(show, e))
    mark === nothing && helix_error(:HX_PARSE_YAML_SYNTAX; at = :unknown)
    helix_error(:HX_PARSE_YAML_SYNTAX; at = :known,
                line = Int(mark.line), col = Int(mark.column) + 1)
end

_is_yaml_syntax_error(e) = e isa YAML.ParserError || e isa YAML.ScannerError

"`YAML.load_file`, with a syntax error reported as HX-PARSE-YAML-SYNTAX."
function _yaml_load_file(path::AbstractString)
    try
        return YAML.load_file(path)
    catch e
        _is_yaml_syntax_error(e) || rethrow()
        _yaml_syntax_error(e)
    end
end

"`YAML.load` of a text, with a syntax error reported as HX-PARSE-YAML-SYNTAX."
function _yaml_load(text::AbstractString)
    try
        return YAML.load(text)
    catch e
        _is_yaml_syntax_error(e) || rethrow()
        _yaml_syntax_error(e)
    end
end


"""
    build_model_from_yaml(file_path::String; skip_compilation = false,
                          internal_layout = false) -> ModelSpec

Constructs a `ModelSpec` from a YAML specification file.

`skip_compilation = true` reads and checks the file without compiling the
household block or the aggregate equations (the compiled functions are then
`nothing`). `internal_layout = true` accepts a file written in the parser's
internal form; otherwise a model file without `agents:` is refused.

Steps performed:
1. Parse the YAML file and lower it to the parser's internal form
   (`lower_model_yaml`).
2. `include` the model's `function_file` (e.g. `KrusellSmith.jl`) into a fresh
   module of this build's own (`_new_model_namespace`), making all
   model-specific Julia functions available by name to this model only.
3. Build heterogeneity dimensions from each state's `grid:`, `transition:` and
   `process:` (`_build_dimension_from_yaml`). The values are validated:
   - endogenous: a finite, strictly increasing grid vector
   - exogenous:  a `process:` call returns the grid and the transition matrix
                 together; otherwise `grid:` and `transition:` give them
4. Build `Variable` objects (endogenous → heterogeneous → exogenous). The
   `path:` of an exogenous variable calls a function by name (a function of
   the model's function file, or Helix's built-in `ar1_path`).
5. Build `ComputationalSpec` from `solution.computational_params` (defaults: T=150,
   ε=1e-12 if not provided).
6. Build `params` NamedTuple from `parameters`.
7. Compile equilibrium equations via `compile_residuals` (skipped with
   `skip_compilation = true`).
8. Parse `steady_states.initial` and (optionally) `steady_states.ending` into
   `SteadyStateSpec` objects. If only `initial` is present, `ss_ending = ss_initial`
   (transitory shock assumption).
9. Parse `solution:` block into method/solver/order fields.
10. Return a `ModelSpec`.

Layout of the parser's internal form, to which a model file with `agents:` is
lowered first:
  name:           — model name (top-level scalar)
  function_file:  — model's Julia function file (top-level scalar, optional)
  parameters:     — flat list: [{param:, value:, description?}, ...]
  aggregate_block:
    endogenous_vars:           [...] each {variable:, description?} — EVERY
                                     aggregate-level variable, the het blocks'
                                     Σ-aggregates included (their `aggregate_var`
                                     must be listed here).
    exogenous_vars:            [...] each {variable:, description?, path:}
    equations:                 [...] each {description?, expression:}
  heterogeneous_blocks:        — LIST of het-block maps.
                                 v1.0: at most one gridded block per model.
    - agent_name:              block label (e.g. "Household")
      state_spec:              [...] each {description?, state:, type:,
                                     grid: | grid: and transition: |
                                     process:, and on every
                                     endogenous state the envelope pair
                                     envelope_var: + envelope_condition:}
      policies:                [...] each {policy:, description?, expression:}
      constraints:             [...] each {multiplier:, description?, expression:}
      definitions:             [...] each {defined_var:, description?, expression:}
      aggregates:              [...] (optional) HH aggregates, each
                                     {aggregate_var:, description?, expression:}
                                     with the expression `<aggregate_var> = Σ(<expr>)`.
  steady_states:   initial: / ending: each with `fixed:` and `guesses:`
  solution:        method:, solver:, ss_solver? (default :newton),
                   computational_params: [{param:, value:, description?}, ...]
                                          (T, ε defaults provided)

`description:` is optional throughout.

# Example
```julia
mod = build_model_from_yaml("KrusellSmith.yaml")
```
"""
function build_model_from_yaml(file_path::String; skip_compilation::Bool = false,
                               internal_layout::Bool = false)
    # A model file is lowered to the parser's internal form here
    # (src/AgentsSchema.jl).
    # Look-alike characters are mapped to Julia's first (`_julia_chars`), so the
    # record and the model use the same names.
    raw  = _julia_chars(_yaml_load_file(file_path))
    # A model file has `agents:` (Vasudeva, 2026-12-02: the earlier layout,
    # which is the parser's internal form, is closed to users). A file written
    # in the internal form is read only for Helix's own use: the embedded
    # warm-up model passes `internal_layout = true`, and the test suite and the
    # corpus runners set HELIX_INTERNAL_LAYOUT=1 for their model files.
    (is_agents_schema(raw) || internal_layout || _internal_layout_allowed()) ||
        helix_error(:HX_PARSE_NO_AGENTS)
    # What the file says about its names, for the results (src/ModelRecord.jl):
    # read from the file as written, since the lowering drops the agents.
    record = model_record(raw)
    # `_workload_resize!` changes nothing outside the precompile workload, which
    # solves the tutorials on small grids (src/PrecompileWorkload.jl).
    yaml = _workload_resize!(lower_model_yaml(raw))
    # The keys of the sections both layouts share (HX-PARSE-SCHEMA-KEY).
    _check_model_keys(yaml)
    # No variable is named as a computational parameter (HX-PARSE-RESERVED-NAME).
    _check_reserved_names(yaml)
    dir  = dirname(abspath(file_path))

    # A hosted solve reads the model file and nothing else: no function file
    # is included, no saved steady state is looked up on the server's disk.
    if HOSTED_SOLVE[]
        refusal = hosted_refusal(yaml)
        refusal === nothing || helix_error(refusal[1]; refusal[2]...)
    end

    # ── 0. The model's own namespace ──────────────────────────────────────────
    # The function file goes into a fresh module (see `_new_model_namespace`),
    # bound as the build's namespace for the whole call: name lookups resolve
    # there first, and every user function the equations call is recorded in
    # the model's table (`compiled_functions.user_fns`). `invokelatest`: the rest
    # of the build must see the definitions the include just made.
    ns = _new_model_namespace(get(yaml, "function_file", nothing), dir)
    return with(_BUILD_NS => ns) do
        Base.invokelatest(_build_model_from_yaml, yaml, dir, ns; skip_compilation, record)
    end
end

function _build_model_from_yaml(yaml, dir::AbstractString, ns::ModelNamespace;
                                skip_compilation::Bool,
                                record::ModelRecord = ModelRecord())
    # Every expression of the file is checked against the model's own names and
    # the functions Helix allows (src/ModelExpressions.jl) once, before the
    # first equation is compiled into code. Parsing comes first so that its
    # structural messages (a missing envelope pair, a bad grid) speak first;
    # nothing evaluated before that point can run model text as code (values
    # go through `_eval_model_expr`, function names through `_lookup_fn`).
    # The check reads the file as written: the parser expands parts of `yaml`.
    yaml_as_written = deepcopy(yaml)
    expressions_checked = Ref(false)
    # Names that the file does not show: the named vectors of a state whose
    # `process:` function returns them (`grid = (β = [...], is_P = [...])`).
    # They are added once the states are built.
    names_from_process = Symbol[]
    check_expressions() = expressions_checked[] ||
        (check_model_expressions(yaml_as_written, ns; extra_names = names_from_process);
         expressions_checked[] = true)

    # ── 1. Parse parameters ───────────────────────────────────────────────────
    # Economic (model) parameters — evaluated in declaration order so that each
    # expression can reference parameters defined above it.
    #
    # Parameters are split into four groups:
    #  - known_params:    concrete Float64 values (no NaN anywhere)
    #  - unknown_params:  STEADY() — searched by the LM during SS finding, UNLESS the
    #                     param is pinned via an expression in the SS `fixed:` block
    #                     (then it's resolved there and treated as a concrete known).
    #  - deferred_params: STEADY(var) — param ↦ variable name. During the SS search the
    #                     param is bound dynamically to `var`'s current value; after the
    #                     solve it's promoted to a concrete known (= `var`'s SS value).
    #  - hetero_deferred: HETERO(expr) — evaluated after heterogeneity is built → known_params
    params_raw = yaml["parameters"]
    params_raw isa AbstractDict &&
        helix_error(:HX_PARSE_SHAPE; form = :params_dict,
                    keys = collect(keys(params_raw)))
    # An empty `parameters:` section is read as `nothing`: a model without parameters.
    model_params_list = something(params_raw, Any[])
    param_context     = Dict{Symbol, Float64}()   # grows as params are resolved

    known_pnames  = Symbol[]
    known_pvalues = Float64[]
    unknown_params  = Dict{Symbol, @NamedTuple{guess::Float64, lb::Float64, ub::Float64}}()
    deferred_params = Dict{Symbol, Symbol}()    # param ↦ variable name (STEADY(var))
    hetero_deferred = Tuple{Symbol, String}[]   # (param_name, expr_str) for HETERO() params

    declared_params = Set{Symbol}()
    for (i, p) in enumerate(model_params_list)
        # An entry without a name or a value, or a name declared twice, ended in
        # a raw `KeyError` or "duplicate field name".
        p isa AbstractDict || helix_error(:HX_PARSE_PARAM_ENTRY; issue = :not_map, i)
        _blank(get(p, "param", nothing)) && helix_error(:HX_PARSE_PARAM_ENTRY; issue = :no_name, i)
        pname = Symbol(strip(string(p["param"])))
        _blank(get(p, "value", nothing)) &&
            helix_error(:HX_PARSE_PARAM_ENTRY; issue = :no_value, name = pname)
        pname in declared_params && helix_error(:HX_PARSE_PARAM_ENTRY; issue = :twice, name = pname)
        push!(declared_params, pname)
        raw   = p["value"]
        val, tag = _resolve_param_value(raw, param_context, pname)
        if tag === :static
            push!(known_pnames, pname)
            push!(known_pvalues, val)
            param_context[pname] = val
        elseif tag === :ss_unknown
            # Guess/bounds for STEADY() params are read from guesses: block later
            # (or the param is pinned in the SS fixed: block — then no guess is needed).
            # Store a placeholder entry now; filled in after parsing the SS specs.
            unknown_params[pname] = (guess = NaN, lb = -Inf, ub = Inf)
        elseif tag isa Tuple && tag[1] === :deferred_var
            deferred_params[pname] = tag[2]
        elseif tag isa Tuple && tag[1] === :hetero
            push!(hetero_deferred, (pname, tag[2]))
        end
    end

    # known_params is rebuilt after HETERO params are resolved (below, post-heterogeneity)

    # Computational parameters (with defaults) — live under solution.computational_params
    defaults = Dict("T" => 150, "ε" => 1e-12)
    solution_raw = something(get(yaml, "solution", nothing), Dict())
    comp_list = something(get(solution_raw, "computational_params", nothing), [])
    for (i, p) in enumerate(comp_list)
        (p isa AbstractDict && !_blank(get(p, "param", nothing)) && !_blank(get(p, "value", nothing))) ||
            helix_error(:HX_PARSE_COMP_PARAM; issue = :entry, i)
    end
    cs = Dict(p["param"] => p["value"] for p in comp_list)
    # `T: 150.5`, `T: "long"`, `T: 0` and `ε: -1` ended in raw Julia errors, and
    # `ε: NaN` was accepted.
    T_raw = get(cs, "T", defaults["T"])
    (T_raw isa Real && !(T_raw isa Bool) && isinteger(T_raw) && T_raw >= 2) ||
        helix_error(:HX_PARSE_COMP_PARAM; issue = :T, got = repr(T_raw))
    T  = Int(T_raw)
    ε_raw = get(cs, "ε", defaults["ε"])
    (ε_raw isa Real && !(ε_raw isa Bool) && isfinite(ε_raw) && ε_raw > 0) ||
        helix_error(:HX_PARSE_COMP_PARAM; issue = :eps, got = repr(ε_raw))
    ε  = Float64(ε_raw)
    # A setting that takes `true` or `false`.
    _onoff(key) = (v = get(solution_raw, key, true);
                   v isa Bool || helix_error(:HX_PARSE_COMP_PARAM; issue = :bool, key, got = repr(v));
                   v)
    # Opt-outs of the two reductions (both default true). `ss_reduction: false`
    # solves the full SS system without sequential substitution;
    # `transition_reduction: false` skips the MTK transition reduction
    # (full-endogenous Newton instead). Useful to isolate model behaviour
    # from reduction issues.
    reduce_ss         = _onoff("ss_reduction")
    reduce_transition = _onoff("transition_reduction")
    # Safeguarded Anderson acceleration of the SS household VFI. On/off only —
    # the safeguard tuning is deliberately NOT a YAML knob.
    # Default ON since 2026-07-11: corpus-validated across all 8 converging HA
    # examples (find_ss OFF vs ON: identical SS to ≤1.9e-8, 2.4×–45× faster).
    # Opt out per model with `solution: vfi_acceleration: false`, per session
    # with `set_vfi_accel!(false)` or HELIX_VFI_ACCEL=0.
    vfi_accel = _onoff("vfi_acceleration")
    # Ordered (slice-by-slice) backward induction over a nilpotent exogenous dim
    # in the SS household solve (OrderedBackward.jl).
    # "auto" (default) applies it when the structural eligibility test passes;
    # "off" only logs that it would apply; "on" additionally warns when requested
    # but ineligible. Accepts true/false as aliases for on/off.
    ordered_backward = let raw = get(get(yaml, "solution", Dict()), "ordered_backward", "auto")
        s = lowercase(string(raw))
        s in ("auto",)         ? :auto :
        s in ("on", "true")    ? :on   :
        s in ("off", "false")  ? :off  :
        helix_error(:HX_PARSE_SOLUTION_UNKNOWN; key = :ordered_backward, got = raw)
    end
    # JBI construction mode (2026-08-23). :ad (default) differentiates
    # BackwardIteration with ForwardDiff Duals — exact selected-branch
    # derivatives, correct when the SS sits off any constraint-kink manifold.
    # :fd_secant replaces ONLY the JBI leg with central finite differences at
    # shock scale: on models whose SS sits ON a kink manifold (two-asset:
    # ~50% of D-mass at the liquid constraint) the on-kink AD derivative is
    # unrepresentative of the shocked neighborhood the transition solver
    # traverses (measured 230× Jacobian collapse within 25bp), and the
    # shock-scale secant is the derivative the solver actually needs. JFI,
    # the direct term, and assembly are identical in both modes.
    jbi_mode = let raw = get(get(yaml, "solution", Dict()), "jbi_mode", "ad")
        s = lowercase(string(raw))
        s == "ad"        ? :ad :
        s == "fd_secant" ? :fd_secant :
        helix_error(:HX_PARSE_SOLUTION_UNKNOWN; key = :jbi_mode, got = raw)
    end
    jbi_fd_h = Float64(get(get(yaml, "solution", Dict()), "jbi_fd_h", 2.5e-3))

    # param_names used by both compile_residuals and the MTK het-block compiler.
    # Must include ALL parameter names (known, unknown, and deferred) so that
    # symbols like β (a STEADY() unknown) are not mistakenly classified as
    # aggregate variables by _extract_aggregate_vars.
    # param_names is rebuilt after known_params is finalized (post-HETERO evaluation).
    # For now, seed it with what we already know so compile_het_block (called below)
    # gets the complete set. HETERO names are added via hetero_deferred below.
    param_names = Set{Symbol}(known_pnames)
    union!(param_names, keys(unknown_params))
    union!(param_names, keys(deferred_params))
    union!(param_names, pname for (pname, _) in hetero_deferred)
    union!(param_names, Set([:T, :ε, :dx, :n_v]))

    # ── 2. Build heterogeneity dimensions ─────────────────────────────────────
    # YAML key: heterogeneous_blocks — a LIST of block maps (each `- agent_name: …`).
    # States use Dynare timing: endogenous states written as "a(-1)", exogenous
    # states as bare "e".
    het_blocks_raw = get(yaml, "heterogeneous_blocks", [])
    het_blocks_raw isa AbstractVector ||
        helix_error(:HX_PARSE_SHAPE; form = :blocks_not_list,
                    got = typeof(het_blocks_raw))
    # The keys of each block and each state, as the agents layout checks them
    # (DECIDED, Vasudeva, 2026-11-15: until then the legacy layout ignored an
    # unknown key there without a word). A block lowered from the agents layout
    # has passed the same lists already.
    for (i, b) in enumerate(het_blocks_raw)
        _check_legacy_block_keys(b, i)
    end

    # Partition blocks: gridded (full EGM household machinery, at most ONE in
    # v1.0) vs gridless (every ESV declared without a grid — expanded into
    # per-state aggregate equations, no distribution machinery). Classification + v1.0 guards +
    # well-posedness live in _classify_het_block.
    block_classes  = [_classify_het_block(b) for b in het_blocks_raw]
    gridded_blocks = [b for (b, c) in zip(het_blocks_raw, block_classes) if c === :gridded]
    gridless_blocks = [b for (b, c) in zip(het_blocks_raw, block_classes) if c === :gridless]
    length(gridded_blocks) <= 1 ||
        helix_error(:HX_PARSE_HET_ONEGRIDDED; n = length(gridded_blocks),
                    names = join((string(get(b, "agent_name", "?")) for b in gridded_blocks), ", "))
    het_block  = isempty(gridded_blocks) ? Dict() : gridded_blocks[1]

    # ── 2a. Expand gridless blocks into per-state aggregate equations ─────────
    # (v1.0 backend: stack into the outer Newton — the block's Jacobian lands
    # entirely in the direct part.)
    # Pure dict→dict source transform: minted equations/vars are appended to
    # `aggregate_block` BEFORE ordinary parsing, so everything downstream
    # (MTK reduction, SS assembly, transition stack) runs unchanged.
    # Σ-aggregates — gridded OR gridless — are ordinary in-system variables:
    # each `aggregates:` entry names its `aggregate_var`, which the file
    # declares in `aggregate_block.endogenous_vars` like every other
    # aggregate-level variable (2026-09-18).
    # Which backend computes it (distribution machinery vs weighted sum) is
    # invisible to the user. Gridless: every aggregate becomes a weighted-sum
    # equation over the block's states.
    agg0 = get!(yaml, "aggregate_block", Dict())
    declared_vars = Dict{Symbol,String}(
        Symbol(v["variable"]) => String(get(v, "description", ""))
        for v in something(get(agg0, "endogenous_vars", []), []))
    gridless_sigma_names = Set{Symbol}()
    if !isempty(gridless_blocks)
        # Minted per-state names must not collide with user-declared aggregate
        # variables (or each other): a duplicate Variable would flow through
        # silently otherwise.
        taken = Set{String}()
        for key in ("endogenous_vars", "exogenous_vars")
            for v in something(get(agg0, key, []), [])
                push!(taken, String(v["variable"]))
            end
        end
        for gb in gridless_blocks
            # A block whose states carry no grid has no distribution for entrants
            # to join.
            haskey(gb, "entry") &&
                helix_error(:HX_PARSE_ENTRY; issue = :gridless, b = get(gb, "agent_name", "?"))
            gl = _expand_gridless_block(gb, param_names, param_context)
            push!(record.gridless, gl.agent)
            for v in gl.endog_var_dicts
                name = String(v["variable"])
                name ∈ taken &&
                    helix_error(:HX_PARSE_HET_MINT_CLASH;
                                b = get(gb, "agent_name", "?"), name)
                push!(taken, name)
            end
            for name in sort!(collect(gl.sigma_names))
                # A model file declares an aggregate by its entry, so this holds for
                # every model file (a fault here is a fault of the translation).
                haskey(declared_vars, name) ||
                    error("internal: the agent without a grid '$(get(gb, "agent_name", "?"))' " *
                          "aggregates `$name`, which the parser's inner form does not declare")
            end
            union!(gridless_sigma_names, gl.sigma_names)
            append!(get!(agg0, "equations", []), gl.eq_dicts)
            append!(get!(agg0, "endogenous_vars", []), gl.endog_var_dicts)
        end
    end
    dims_raw   = get(het_block, "state_spec", [])
    dim_names  = Tuple(_parse_state_var_name(d["state"]) for d in dims_raw)
    # The block's `entry:` section, parsed at step 3c, where the entry rule is built.
    entry_raw  = get(het_block, "entry", nothing)
    # Pass param_names (to distinguish params from aggregate vars in symbolic
    # expressions) and param_context (to evaluate parameter-valued grids).
    dim_values = Tuple(_build_dimension_from_yaml(d, param_names, param_context)
                       for d in dims_raw)
    # Canonical dimension order: endogenous states first, then exogenous, each
    # in declaration order. The flat state layout (Λ_exog Kronecker, force and
    # reinjection specs, figure reshapes) assumes this order; canonicalizing
    # here means a YAML may list its states in any order (2026-08-28). A reordering is noted in the log only.
    canon = sortperm(collect(1:length(dims_raw));
                     by = i -> (dim_values[i].dim_type == :endogenous ? 0 : 1, i))
    if canon != collect(1:length(dims_raw))
        helix_warn(:HX_PARSE_DIM_ORDER;
                   declared = join(string.(dim_names), ", "),
                   used     = join(string.(dim_names[canon]), ", "))
        dim_names  = dim_names[canon]
        dim_values = dim_values[canon]
    end
    heterogeneity = NamedTuple{dim_names}(dim_values)

    # An agent with a grid needs an exogenous state that moves agents between the
    # points of the grid (DECIDED Vasudeva 2026-11-27): with no exogenous
    # state, or only identity-matrix ones, agents with the same position make the
    # same choices for ever and the model does not determine the distribution.
    # A frozen (identity) dimension is the only one that carries `dist_eq`; a
    # leaky, ergodic or dynamic one moves agents (a deterministic life cycle — a
    # leaky age matrix — passes).
    let endo = [String(k) for (k, d) in pairs(heterogeneity) if d.dim_type == :endogenous],
        exo  = [d for d in values(heterogeneity) if d.dim_type == :exogenous]
        if !isempty(endo) && all(d -> !isempty(d.dist_eq), exo)
            helix_error(:HX_PARSE_GRID_UNMOVED; issue = isempty(exo) ? :none : :identity,
                        b = get(het_block, "agent_name", "the household"),
                        grid = join(("`$g`" for g in endo), ", "))
        end
    end

    # Representative-agent (RA) detection: zero heterogeneity dimensions.
    # The empty NamedTuple is the canonical encoding of "no household block".
    is_rank_model = isempty(heterogeneity)

    # ── 2b. Evaluate HETERO() params now that heterogeneity is available ──────
    # HETERO params are processed in declaration order so that one can reference
    # another declared above it (earlier HETERO results are added to param_context).
    for (pname, expr_str) in hetero_deferred
        val = _eval_hetero_expr(expr_str, heterogeneity, param_context, pname)
        push!(known_pnames, pname)
        push!(known_pvalues, val)
        param_context[pname] = val
    end

    known_params = NamedTuple{Tuple(known_pnames)}(Tuple(known_pvalues))

    # ── 3. Build Variable objects: endogenous → heterogeneous → exogenous ─────
    # Aggregate variables live under "aggregate_block" at the top level.
    agg_section = get(yaml, "aggregate_block", Dict())

    # Parse the gridded block's `aggregates:` and rewrite into the vocabulary
    # the rest of the parser already understands. Each entry names its
    # `aggregate_var`, an in-system variable the file declares in
    # `aggregate_block.endogenous_vars` (checked here). For each HHAggregate
    # this synthesizes:
    #   • a het aux_var entry (for any RHS that isn't a bare policy/aux-var
    #     name — element-wise grid eval; covers Σ over bare exogenous states)
    #   • an agg-block sigma equation `<name> = Σ(<sigma_target>)`
    #   • the sigma_target itself, returned for caller-side sigma_vars unioning
    # so downstream sigma_vars classification, SSAnalyzer, ForwardIteration,
    # and residual evaluation all run unchanged.
    hh_aggregates_raw = get(het_block, "aggregates", [])
    hh_aggregates     = HHAggregate[_parse_hh_aggregate(e) for e in hh_aggregates_raw]
    declared_sigma    = Set{Symbol}(a.name for a in hh_aggregates)
    for a in hh_aggregates
        haskey(declared_vars, a.name) ||
            error("internal: the agent '$(get(het_block, "agent_name", "Household"))' " *
                  "aggregates `$(a.name)`, which the parser's inner form does not declare")
    end
    # Het-block `definitions:` are in-system EGM intermediates — not present in
    # the value_fn result — so `aggregates:` expressions referencing them are
    # resolved by parse-time inlining (see _inline_het_definitions). Explicit
    # `var = <expr>` definitions inline; others are marked :__implicit__ and
    # error only if actually referenced in an aggregate.
    het_defs = Dict{Symbol,Any}()
    for d in get(het_block, "definitions", [])
        haskey(d, "defined_var") || continue   # malformed entries error later in EGM parse
        sym = Symbol(d["defined_var"])
        ast = try Meta.parse(String(get(d, "expression", ""))) catch; nothing end
        het_defs[sym] = (ast isa Expr && ast.head == :(=) &&
                         ast.args[1] == sym) ? ast.args[2] : :__implicit__
    end
    if !isempty(het_defs)
        hh_aggregates = HHAggregate[
            HHAggregate(a.name, _inline_het_definitions(a.rhs_str, het_defs))
            for a in hh_aggregates]
    end
    # Names ForwardIteration can aggregate directly: the policies (they appear
    # as matrices in the value_fn result). A Σ target outside this set — an
    # expression, or a bare exogenous state as in `Ls = Σ(e)` — gets a
    # synthesized target instead.
    direct_sigma_targets = Set{Symbol}(Symbol(p["policy"])
                                       for p in get(het_block, "policies", []))
    hh_synth          = _synthesize_from_hh_aggregates(hh_aggregates, direct_sigma_targets)

    # Variable order: declaration order, with the Σ-aggregates supplied by the
    # heterogeneous agents LAST, in block order then `aggregates:` order (the
    # placement convention). Every other
    # variable — including the per-state copies a gridless block mints — keeps
    # its place. A name declared twice is an error: two `Variable`s of the same
    # name would otherwise flow through silently.
    declared_raw = get(agg_section, "endogenous_vars", [])
    seen_decl = Set{Symbol}()
    for v in declared_raw
        sym = Symbol(v["variable"])
        # A model file that declares a name twice stops earlier, at
        # HX-PARSE-DECLARED-TWICE; a duplicate here is a fault of the translation.
        sym in seen_decl && error("internal: the parser's inner form declares `$sym` twice")
        push!(seen_decl, sym)
    end
    sigma_order = Symbol[]
    for b in het_blocks_raw, a in get(b, "aggregates", [])
        a isa AbstractDict && haskey(a, "aggregate_var") &&
            push!(sigma_order, Symbol(strip(String(a["aggregate_var"]))))
    end
    sigma_set  = Set{Symbol}(sigma_order)
    decl_by_name = Dict{Symbol,Any}(Symbol(v["variable"]) => v for v in declared_raw)
    endog_vars = Variable[
        Variable(Symbol(v["variable"]), :endogenous, get(v, "description", ""))
        for v in declared_raw if Symbol(v["variable"]) ∉ sigma_set
    ]
    for name in sigma_order
        v = decl_by_name[name]
        push!(endog_vars, Variable(name, :endogenous, get(v, "description", "")))
    end

    # Hard cutover: the only legal location for
    # `Σ(...)` is inside `heterogeneous_block.aggregates:`. Detect any leftover
    # `Σ(...)` in user-written aggregate-block equations and error with a
    # migration hint. The check happens *before* synthesized equations are
    # mixed in, so we only see user-authored content here.
    for e in get(agg_section, "equations", [])
        expr = String(get(e, "expression", ""))
        if occursin("Σ(", expr)
            helix_error(:HX_PARSE_SIGMA_PLACEMENT; eq = strip(expr))
        end
    end

    # Aggregate equation strings needed to classify het vars
    # Equations are nested inside aggregate_block
    eq_raw     = vcat(get(agg_section, "equations", []), hh_synth.eq_dicts)
    eq_strings = String[String(e["expression"]) for e in eq_raw]

    # Heterogeneous variables come from heterogeneous_block.policies and aux_vars.
    # Classification: vars classified as :heterogeneous are aggregated via Σ() into xMat;
    # all others are :heterogeneous_policy (policy-only, never enter xMat directly).
    #
    # Every aggregate's sigma equation lives in `eq_strings`, so
    # `_find_sigma_vars(eq_strings)` picks up its target; the union with
    # `hh_synth.sigma_targets` keeps the classification independent of the
    # equation scan.
    policies_list = get(het_block, "policies", [])

    sigma_vars = union(_find_sigma_vars(eq_strings), hh_synth.sigma_targets)

    # RA validation: ensure the model is consistently representative-agent.
    if is_rank_model
        isempty(sigma_vars) ||
            helix_error(:HX_PARSE_RA_HET_MISMATCH; case = :sigma, vars = sigma_vars)
        if !isempty(het_blocks_raw)
            ha_fields = ("policies", "constraints", "aggregates")
            present = filter(k -> haskey(het_block, k), ha_fields)
            isempty(present) ||
                helix_error(:HX_PARSE_RA_HET_MISMATCH; case = :fields,
                            fields = collect(present))
        end
    else
        # An aggregate name is defined by exactly one block.
        hh_agg_names = Set{Symbol}(a.name for a in hh_aggregates)
        agg_clash = intersect(hh_agg_names, gridless_sigma_names)
        isempty(agg_clash) ||
            helix_error(:HX_PARSE_AGG_CLASH; names = sort!(collect(agg_clash)))
    end

    hetero_vars = map(policies_list) do p
        sym   = Symbol(p["policy"])
        desc  = get(p, "description", "")
        vtype = sym ∈ sigma_vars ? :heterogeneous : :heterogeneous_policy
        Variable(sym, vtype, desc)
    end

    # The Σ targets synthesized from the agent's `aggregates:` (historically
    # "het aux vars"): expressions over policy matrices + exog grids, computed
    # inside the wrapped value_fn and returned alongside the policy matrices.
    # Format: "_hh_agg_N = n * e"  — name extracted from LHS of expression.
    # The entries carry a description tag so they're identifiable when
    # introspecting the parsed model. (The legacy key `aux_vars:`, with which a
    # file wrote such an entry by hand, is no longer read, 2026-12-04.)
    het_aux_raw = hh_synth.aux_entries
    het_aux_vars = map(het_aux_raw) do entry
        expr_str = String(entry["expression"])
        desc     = get(entry, "description", "")
        parts    = split(expr_str, "="; limit=2)
        length(parts) == 2 ||
            helix_error(:HX_PARSE_NEEDS_EQ; field = :aux_var, expr = expr_str)
        sym   = Symbol(strip(parts[1]))
        vtype = sym ∈ sigma_vars ? :heterogeneous : :heterogeneous_policy
        (sym, vtype, desc, String(strip(parts[2])))
    end
    het_aux_var_objs = [Variable(sym, vtype, desc) for (sym, vtype, desc, _) in het_aux_vars]

    # OpaqueBlock, aux/aggregate path: detect + register inline user
    # functions in het aux-var and synthesized-aggregate-target RHS expressions, so
    # `_transform_het_aux_ast` emits them as per-cell broadcasts with an injected
    # RuntimeScope. These compile post-policy and ride ForwardDiff-through (no EGM
    # symbolic Jacobian). Allowed args: policy vars, exog attributes, params, aux-var
    # names, numeric literals. `invokelatest`: the function_file was `Base.include`d
    # in this same call at a newer world (same reason as the het-block detector).
    let aux_rhs_strs = String[rhs for (_, _, _, rhs) in het_aux_vars]
        if !isempty(aux_rhs_strs)
            aux_allowed = Set{Symbol}(Symbol(p["policy"]) for p in policies_list)
            union!(aux_allowed, (sym for (sym, _, _, _) in het_aux_vars))
            # Aggregate values are in a Σ target's scope too (see the value_fn
            # wrapper below), so they are legal user-function arguments here.
            union!(aux_allowed, (v.name for v in endog_vars))
            union!(aux_allowed, (Symbol(v["variable"])
                                 for v in get(agg_section, "exogenous_vars", [])))
            for (k, d) in pairs(heterogeneity)
                d.dim_type == :exogenous || continue
                union!(aux_allowed, keys(dim_attr_grids(k, d)))
            end
            Base.invokelatest(detect_user_functions, aux_rhs_strs, aux_allowed, param_names)
        end
    end

    exog_vars = map(get(agg_section, "exogenous_vars", [])) do v
        sym  = Symbol(v["variable"])
        desc = get(v, "description", "")
        seq  = if haskey(v, "path")
            pv = v["path"]
            if pv isa Number && !(pv isa Bool)
                # Constant path: `path: 0.0` → T-dim vector of `pv` repeated.
                # Useful for shocks held at their steady-state value (zero or
                # otherwise) — saves writing a one-off `flat_path` factory.
                c = Float64(pv)
                let c = c
                    (T::Integer) -> fill(c, T)
                end
            elseif pv isa AbstractVector ||
                   (pv isa AbstractString && startswith(strip(pv), "["))
                # A path written out (Vasudeva, 2026-12-05): a YAML list, or a
                # vector as Julia writes it, read as the vector of a grid is.
                # One number for each period of the transition, `T - 1`
                # numbers; the length is checked in `_check_exog_paths`.
                _WrittenPath(_parse_symbolic_vector(pv, param_context;
                    place = "The path of '$sym'",
                    fail  = (issue; kw...) -> helix_error(:HX_PARSE_EXOGPATH; issue, sym, kw...)))
            elseif pv isa AbstractString
                # A path is a call: `ar1_path(z_0 =
                # 1.0, z_1 = 0.9, σ_e = 0.01)`, or a function of the function
                # file, `my_path()`. The call returns the path as a function of
                # the number of periods.
                place = "The path of '$sym'"
                call  = _parse_field_call(pv, place, param_context)
                call === nothing &&
                    helix_error(:HX_PARSE_EXOGPATH; issue = :not_call, sym, got = strip(pv))
                fn_T = _is_builtin_call(call, :ar1_path) ?
                           ar1_path(; _builtin_fields(call, "ar1_path", place)...) :
                           _call_user_fn(call, place)
                fn_T isa Function ||
                    helix_error(:HX_PARSE_EXOGPATH; issue = :not_fn, sym, call = call.text,
                                got = typeof(fn_T))
                fn_T
            else
                helix_error(:HX_PARSE_EXOGPATH; issue = :type, sym, got = typeof(pv))
            end
        else
            nothing
        end
        Variable(sym, :exogenous, desc, seq)
    end

    # Het-block aux vars classified as :heterogeneous go into main_var_list (xMat rows).
    het_aux_het_objs = filter(v -> v.var_type == :heterogeneous,      het_aux_var_objs)
    het_aux_pol_objs = filter(v -> v.var_type == :heterogeneous_policy, het_aux_var_objs)

    main_var_list  = [endog_vars...,
                      filter(v -> v.var_type == :heterogeneous, hetero_vars)...,
                      het_aux_het_objs...,
                      exog_vars...]
    main_var_names = Tuple(v.name for v in main_var_list)
    n_endog        = length(endog_vars)
    n_v            = length(main_var_list)   # only :heterogeneous (not :heterogeneous_policy) in xMat

    # ── 3b. Parse steady-state specs (early — feeds HH-block compile) ─────────
    # SS specs must be parsed *before* `compile_het_block` so that any `STEADY()`
    # parameter pinned in `fixed:` can flow into `compile_known_params` and be
    # substituted as a literal value by Symbolics. Otherwise such a param sits
    # as a symbolic placeholder through HH compile, and when it appears in a
    # transcendental position (e.g. an `n^ν` exponent) Symbolics' simplifier
    # can leak `gensym` intermediates into the compiled function — see
    # `_scan_symbolic_exponents` for the full story.
    #
    # SS spec parsing depends only on:
    #   - `known_params`         (finalised after HETERO eval above)
    #   - `main_var_names`       (just built)
    #   - `keys(unknown_params)` (from parameter parse)
    # so it is safe to run here, ahead of any compilation step.
    haskey(yaml, "steady_states") ||
        helix_error(:HX_PARSE_SS_MISSING; missing = :section)
    ss_section     = yaml["steady_states"]
    haskey(ss_section, "initial") ||
        helix_error(:HX_PARSE_SS_MISSING; missing = :initial)
    model_varnames = Set(main_var_names)
    steady_pnames  = Set(keys(unknown_params))   # STEADY() param names — routes `fixed:` entries
    # A key of the initial `fixed:` block may pin a variable or a STEADY()
    # parameter, or name a helper quantity; it may not be the name of any other
    # parameter (DECIDED, Vasudeva, 2026-11-15).
    _check_fixed_names_no_plain_param(ss_section["initial"], setdiff(param_names, steady_pnames))
    ss_initial = _parse_ss_spec(ss_section["initial"], known_params, model_varnames,
                                steady_pnames; yaml_dir = dir, label = :initial)
    # A parameter keeps one value for the whole simulation (DECIDED, Vasudeva,
    # 2026-11-15): the ending steady state may not pin or guess one. The ending
    # search and the path take every STEADY() value from the initial steady state
    # (`all_resolved`, SteadyState.jl); a permanent change is an exogenous variable.
    haskey(ss_section, "ending") && _check_ending_names_no_param(ss_section["ending"], param_names)
    ss_ending  = haskey(ss_section, "ending") ?
                     _parse_ss_spec(ss_section["ending"], known_params, model_varnames,
                                    steady_pnames; yaml_dir = dir, label = :ending) :
                     ss_initial

    # Every exogenous variable has a value in each steady state (Vasudeva,
    # 2026-12-02). No equation determines it, and without a `fixed:` value it was
    # taken to be 0 without a word: the RBC tutorial without `Z: 1.0` was reported
    # solved at K = 1.2e8. A steady state provided
    # with `use:` carries its own values.
    for (spec, which) in ((ss_initial, "initial"), (ss_ending, "ending"))
        (which == "ending" && !haskey(ss_section, "ending")) && continue
        spec.use === nothing || continue
        for v in exog_vars
            haskey(spec.fixed, v.name) ||
                helix_error(:HX_PARSE_EXOG_NOVALUE; name = v.name, which)
        end
    end

    # The paths of the exogenous variables (Vasudeva, 2026-12-02): a variable
    # without `path:` stays at its steady-state value, and every path ends at
    # the value of its variable in the ending steady state.
    exog_vars = _check_exog_paths(exog_vars, ss_ending, T)
    # An equation in which every name has a value in the file must hold with
    # those values (Vasudeva, 2026-12-02).
    for (spec_k, which) in ((ss_initial, "initial"), (ss_ending, "ending"))
        (which == "ending" && !haskey(ss_section, "ending")) && continue
        _check_pinned_equations(eq_strings, known_params, spec_k, ss_initial.fixed_params,
                                deferred_params, which, ε)
    end
    main_var_list  = [endog_vars...,
                      filter(v -> v.var_type == :heterogeneous, hetero_vars)...,
                      het_aux_het_objs...,
                      exog_vars...]

    # Fill in guess/bounds for STEADY() params from the initial SS guesses block. A
    # param that is pinned in the initial `fixed:` block (→ ss_initial.fixed_params)
    # is a concrete known, not an LM unknown, so it needs no guess. A spec that
    # provides its steady state (`use:`) takes every STEADY() value from the store,
    # so it needs no guess either. The ending steady state names no parameter.
    for (pname, _) in unknown_params
        pinned_initial = ss_initial.use !== nothing || haskey(ss_initial.fixed_params, pname)
        guess_raw = something(get(something(ss_section["initial"], Dict()), "guesses", Dict()), Dict())
        if haskey(guess_raw, string(pname))
            g, lb, ub = _parse_guess_entry(guess_raw[string(pname)])
            unknown_params[pname] = (guess = g, lb = lb, ub = ub)
        end
        (isnan(unknown_params[pname].guess) && !pinned_initial) &&
            helix_error(:HX_PARSE_STEADY_UNPINNED; p = pname)
    end

    # A steady state provided with `use:` has no pins or guesses, but the build
    # reads numbers where the guesses would be: the household compile's grid
    # check, the steady-state and transition reductions' reference point
    # (anything absent counts as 1.0 — which sent the two-asset household down
    # a different, failing derivation and kept an extra transition unknown),
    # and an exogenous transition matrix written in model variables (labor
    # search's [1-f f; s 1-s]). The provided point's values become those
    # guesses; a provided steady state never searches, so they are read only
    # as reference values.
    if ss_initial.use !== nothing
        use_values = _use_build_values(ss_initial, Set(String.(main_var_names)),
                                       Set(String.(collect(keys(unknown_params)))), known_params)
        was_transitory = ss_ending === ss_initial
        ss_initial = _with_provided_guesses(ss_initial, use_values, Set(main_var_names))
        was_transitory && (ss_ending = ss_initial)
        for (pname, u) in unknown_params
            haskey(use_values, pname) && isnan(u.guess) &&
                (unknown_params[pname] = (guess = use_values[pname], lb = u.lb, ub = u.ub))
        end
    end

    # ── 3c. The block's HetSpace: the facts of its state space, computed once ──
    # Layout, the regime and `dynamic` flag of each dimension, the entry rule and
    # the frozen-marginal forcing specs (Heterogeneity.jl §6). The kernels are
    # evaluated at the build point — the known parameters merged with the initial
    # steady state's guesses and fixed values, the same point as step 8 — never
    # with empty arguments. Built before the household compile, which needs to know
    # whether a dimension leaks. The distribution-layer guards run here too, so a
    # malformed entry or leak stops the build before anything is compiled.
    build_point = merge(known_params, ss_initial.guesses,
                        ss_initial.fixed_params, ss_initial.fixed)
    # The `entry:` section's values read parameters only. They are checked
    # once at the parameters (with the guesses of the calibrated ones and the values
    # of the `STEADY(var)` ones at the build point), and evaluated with the
    # parameters of the solve thereafter.
    entry_section = _parse_entry_section(entry_raw, param_names, model_varnames;
                                         param_context)
    entry_params  = let ks = Symbol[], vs = Any[]
        for (p, u) in unknown_params
            isfinite(u.guess) && (push!(ks, p); push!(vs, u.guess))
        end
        for (p, v) in deferred_params
            haskey(build_point, v) && (push!(ks, p); push!(vs, build_point[v]))
        end
        merge(known_params, NamedTuple{Tuple(ks)}(Tuple(vs)), ss_initial.fixed_params)
    end
    # The file's expressions are checked before a transition matrix that reads
    # model variables is evaluated at the guesses, so that a name declared
    # nowhere is refused by name (HX-PARSE-EXPR-UNKNOWN) and not by the failed
    # evaluation.
    for d in values(heterogeneity)
        append!(names_from_process, keys(d.attr_grids))
    end
    check_expressions()
    space = HetSpace(heterogeneity, known_params, build_point; decl_perm = canon,
                     entry_section, entry_params)
    # A model file's `entry:` section needs a state along which agents leave.
    # Entry without exit in a growing population (`growth` above 1, Weil 1989)
    # is not part of this version (Vasudeva, 2026-11-23 and 2026-11-29); the
    # machinery keeps the case (`_build_entry_rule`), a model file cannot reach it.
    (has_entry(space) && isempty(leaky_dims(space))) &&
        helix_error(:HX_PARSE_ENTRY; issue = :no_exit, g = space.entry.growth_at_build)
    _validate_distribution_layer!(space)

    # Compile-time-known parameters: concrete `value:` entries + any STEADY()
    # pinned to the same value in both SS specs. Feeds `compile_het_block` so
    # Symbolics can substitute literal numbers wherever possible during the
    # household-block solve.
    compile_known_params = _build_compile_known_params(known_params, ss_initial, ss_ending,
                                                         deferred_params)

    # Targeted warning for the one Symbolics rough edge we cannot fix in
    # generated code (gensym leakage in `^` exponents with symbolic exponents).
    # No-op when the household block is absent / RA, or when every risky-by-status
    # parameter avoids the exponent slot.
    _scan_symbolic_exponents(het_block,
                              unknown_params, deferred_params,
                              compile_known_params)

    # ── The build banner (banner first) ───────────────────────────────────────
    # Everything the census needs is known HERE, before any compile — the
    # user sees the model instantly; the het compile follows with its own
    # pre-line/✓. Post-hoc _print_model_summary is retired.
    _print_build_banner(
        name       = get(yaml, "name", "Helix Model"),
        n_endog    = length(endog_vars), n_exog = length(exog_vars),
        exog_names = String[string(v.name) for v in exog_vars],
        n_eq       = length(eq_strings),
        block_name = get(het_block, "agent_name",
                         is_rank_model ? "Representative Agent" : "Household"),
        het        = heterogeneity,
        policies   = Symbol[Symbol(p["policy"]) for p in policies_list],
        aggregates = sort!(collect(declared_sigma)),
        method     = String(get(get(yaml, "solution", Dict()), "method",
                                "perturbation")),
        T          = T)

    # ── EGM function: compiled from the YAML symbolic blocks ──────────────────
    # RA models skip this entirely — no household block, no value function.
    hh_agg_inputs = Symbol[]   # populated in the HA branch below
    # The terms under an even power in the equations the agent's block solves
    # by Newton (term, equation), noted by the compile (`_note_two_roots!`).
    even_power_terms = Tuple{String,String}[]
    inner_value_fn, reset_egm_warmstart!, snapshot_egm_warmstart,
        restore_egm_warmstart!, env_var_keys, initial_value_fn = if is_rank_model
        nothing, () -> nothing, () -> nothing, (_s) -> nothing, (), nothing
    else
        # Every household block is written symbolically and compiled here. (The
        # hand-written `EGM_function:` path and the canned CRRA_C path were
        # withdrawn 2026-08-28.)
        has_symbolic = haskey(het_block, "policies") && haskey(het_block, "constraints")
        has_symbolic || helix_error(:HX_PARSE_EGM_SPEC; issue = :neither)

        begin
            parsed_block  = parse_heterogeneous_block(het_block, heterogeneity)
            check_expressions()
            hh_agg_inputs = _extract_agg_vars_from_block(parsed_block, param_names)
            if skip_compilation
                # Reduction-only path: skip the heavy EGM compile (8+ min for
                # TwoAsset). hh_agg_inputs is still populated above from the
                # cheap symbolic parse. The returned stubs satisfy the ModelSpec
                # field types but error if invoked at runtime.
                (nothing, () -> nothing, () -> nothing, (_s) -> nothing, (), nothing)
            else
                # Use `compile_known_params` (= `known_params` + STEADY() values pinned
                # to the same value in both SS specs) so Symbolics can substitute
                # pinned-STEADY values as literals at compile time. See
                # `_build_compile_known_params` and `_scan_symbolic_exponents`.
                _t_egm = time()
                # Pre-line/✓ around the compile (no ticker survives codegen). Warm rebuilds show the real
                # ~0.1 s cost; the ✓ always prints.
                bname_disp = get(het_block, "agent_name", "Household")
                _compile_preline("Compiling heterogeneous agent '$bname_disp'")
                _flow_quiet() || (_LAST_HET_BRANCHES[] = 1)   # quiet builds leave it alone
                compiled_egm = compile_het_block(parsed_block, heterogeneity,
                                                  compile_known_params, param_names;
                                                  ref_values = _het_ref_values(ss_initial, unknown_params),
                                                  has_leaky = !isempty(leaky_dims(space)))
                _compile_preline_done()
                _rec_phase!(:egm_compile, _t_egm)
                nb = _LAST_HET_BRANCHES[]
                helix_print(:HX_RUN_BUILD_HETCOMP; b = bname_disp,
                            detail = nb > 1 ? :branching : :single, n = nb,
                            t = round(time() - _t_egm, digits = 1), indent = 2)
                _flow_println("")
                # EGM strategy lines (the MTK∥Symbolics race-catcher) go to the
                # log now — internal nomenclature is banned from the screen;
                # the log keeps the only race detector's output.
                for line in _egm_strategy_log[]
                    _log_line("[egm-strategy] " * line)
                end
                # The terms under an even power in the equations left to Newton
                # (`_note_two_roots!`, ModelCompilation.jl), for the look at the
                # accepted steady state.
                for l in _egm_strategy_log[]
                    occursin(_TWO_ROOTS_TAG, l) || continue
                    note = split(String(last(split(l, _TWO_ROOTS_TAG; limit = 2))), _TWO_ROOTS_SEP; limit = 2)
                    length(note) == 2 || continue
                    t = (String(note[1]), String(note[2]))
                    t in even_power_terms || push!(even_power_terms, t)
                end
                _egm_strategy_log[] = String[]
                (compiled_egm.value_fn, compiled_egm.reset_warmstart!,
                 compiled_egm.snapshot_warmstart, compiled_egm.restore_warmstart!,
                 compiled_egm.env_var_keys, compiled_egm.initial_value)
            end
        end
    end

    # Wrap value_fn to append het-block aux-var matrices to the result NamedTuple.
    # Each aux var is evaluated as a broadcasting expression over policy matrices
    # (from the inner result) and exogenous dimension grids (from the model).
    # If there are no aux vars the wrapper is a transparent pass-through.
    # In RA mode `inner_value_fn` is `nothing` and `het_aux_vars` is empty, so
    # `value_fn` ends up `nothing` — call sites must guard with `isnothing(...)`.
    value_fn = if isempty(het_aux_vars)
        inner_value_fn
    else
        policy_syms = Set{Symbol}(v.name for v in hetero_vars)
        # Equation-facing exogenous symbols are the ATTRIBUTES of each exogenous
        # dim, not the dim names — a bundled dim (e.g. OLG age `j` carrying β/s/e)
        # contributes its attribute symbols, while the index `j` itself never
        # appears in equations. Mirrors the household-block classification in
        # parse_heterogeneous_block; the aux-var wrapper needs the same set so a
        # distributional aggregate like `N = Σ(e·n)` can broadcast `e` from
        # exog_grids. (Without this a bundled attribute hits the closed-world
        # error path → UndefVarError at runtime.)
        exog_syms   = Set{Symbol}()
        for (k, d) in pairs(heterogeneity)
            d.dim_type == :exogenous || continue
            union!(exog_syms, keys(dim_attr_grids(k, d)))
        end
        # Σ-target scope (2026-09-18): besides policies, exogenous
        # attributes and parameters, a target may read the period's AGGREGATE
        # values (`aggs`, taken off `xVals` by row) and the beginning-of-period
        # ENDOGENOUS STATE grids (`sgrid`; `x(-1)` for an endogenous dim `x`).
        # This is what the two-asset portfolio-adjustment cost needs — a
        # function of the choice `a`, the state `a(-1)` and the aggregate
        # return `ra`. No new derivative channel: `aggs` carries xVals' eltype,
        # so under the backward-Jacobian AD pass the target's ∂/∂aggregate is
        # differentiated through exactly like its ∂/∂policy; the forward
        # Jacobian treats the target as data, as it does every Σ summand.
        agg_syms = Set{Symbol}(v.name for v in endog_vars)
        union!(agg_syms, (v.name for v in exog_vars))
        endog_dim_names = Symbol[k for (k, d) in pairs(heterogeneity)
                                 if d.dim_type == :endogenous]
        state_syms = Set{Symbol}(endog_dim_names)
        compiled = [(sym, _compile_het_aux_expr(rhs, policy_syms, exog_syms, param_names;
                                                 agg_syms, state_syms))
                    for (sym, _, _, rhs) in het_aux_vars]
        aux_fns  = [(sym, c.fn) for (sym, c) in compiled]
        agg_used = Tuple(sort!(unique!(Symbol[s for (_, c) in compiled for s in c.aggs]);
                               by = string))
        # The state grids are static: build the `(∏ n_endog) × (∏ n_exog)`
        # broadcast matrices once, in the layout the policy matrices use
        # (endogenous dims fastest, canonical order), only if a target reads one.
        sgrid = if any(!isempty(c.states) for (_, c) in compiled)
            dim_sizes = Int[heterogeneity[k].n for k in endog_dim_names]
            grids     = Any[heterogeneity[k].grid for k in endog_dim_names]
            n_e_tot   = prod((d.n for (_, d) in pairs(heterogeneity)
                              if d.dim_type == :exogenous); init = 1)
            _build_endog_grid_mats(grids, dim_sizes, Tuple(endog_dim_names), n_e_tot, Float64)
        else
            NamedTuple()
        end
        # xVals rows of the referenced aggregates, resolved on first use: the
        # main variable order is final only after this wrapper is built.
        agg_rows = Ref{Union{Nothing, Vector{Int}}}(nothing)
        function _aggs_at(xVals, model)
            isempty(agg_used) && return NamedTuple()
            rows = agg_rows[]
            if rows === nothing
                vn   = var_names(model)
                rows = Int[something(findfirst(==(s), vn)) for s in agg_used]
                agg_rows[] = rows
            end
            return NamedTuple{agg_used}(ntuple(i -> xVals[rows[i]], length(rows)))
        end

        function(value_next::NamedTuple, xVals, model; slice = nothing)
            # Sliced call (ordered backward pass): forward the kwarg (only the
            # branching-path closure defines it — the eligibility detector
            # guarantees that path) and SKIP the aux append. The het aux
            # broadcasts assume full-width exogenous grids, and the ordered
            # driver never reads aux keys from sliced results — the final
            # consumed result is the whole-grid verification sweep, which
            # passes through here with `slice === nothing` and gets the aux
            # matrices as usual.
            slice === nothing ||
                return inner_value_fn(value_next, xVals, model; slice)
            result = inner_value_fn(value_next, xVals, model)
            # value_next is a per-env-var NamedTuple. Read
            # eltype from a representative matrix.
            TF  = eltype(first(values(value_next)))
            # `n_a` = total flattened endogenous-grid cell count (∏ over *all* endog
            # dims), NOT just the first dim: the policy matrices in `result` are
            # `(∏ n_endog_dims) × n_e`, and the exog-grid broadcast each aux fn builds
            # must match that row count. Read it straight off the result so it is right
            # for N≥2 (the old `heterogeneity[first key].n` silently assumed N=1).
            n_a = size(first(values(result)), 1)
            n_e = size(first(values(result)), 2)
            aggs = _aggs_at(xVals, model)
            if !isempty(sgrid) && size(first(values(sgrid))) != (n_a, n_e)
                error("Helix internal: Σ-target state grid is $(size(first(values(sgrid)))) " *
                      "but the policy matrices are ($n_a, $n_e)")
            end
            extra = NamedTuple{Tuple(sym for (sym, _) in aux_fns)}(
                Tuple(fn(result, model, TF, n_a, n_e, aggs, sgrid) for (_, fn) in aux_fns))
            return merge(result, extra)
        end
    end

    check_expressions()

    # ── 4. The full list of variables ──────────────────────────────────────────
    # The policy-only variables come AFTER the main ones, so `var_names(model)`
    # (which leaves them out) always returns exactly the first n_v entries.
    policy_only_vars = filter(v -> v.var_type == :heterogeneous_policy, hetero_vars)
    all_var_list  = [main_var_list..., policy_only_vars..., het_aux_pol_objs...]
    all_var_names = Tuple(v.name for v in all_var_list)
    variables     = NamedTuple{all_var_names}(Tuple(all_var_list))

    # ── 5. Compile equations ──────────────────────────────────────────────────
    # eq_strings and param_names already defined above

    max_lag, max_lead = detect_max_lag_lead(eq_strings, main_var_names)

    # Detect inline user runtime functions in the aggregate equations. Each becomes a `:user_runtime` OpaqueBlock,
    # differentiated AD-through; `main_residuals_fn` injects a `RuntimeScope` as
    # the leading argument at every call site. Empty set ⇒ compile is unchanged.
    user_fns, user_fn_blocks =
        detect_user_functions(eq_strings, Set(all_var_names), param_names)
    isempty(user_fn_blocks) ||
        helix_print(:HX_RUN_PARSE_USERFN; n = length(user_fn_blocks),
                    names = join(sort(collect(user_fns)), ", "))

    _t_res = time()
    # Pre-line/✓ around the whole aggregate-side tail (residual compile,
    # exog transition fns, distribution-layer validation): this stretch ran
    # silently after the het ✓ line — ~16 s of the cold KS build with nothing
    # on screen (2026-08-17). Closed just before ModelSpec
    # assembly (after `_validate_distribution_layer!`).
    skip_compilation || _compile_preline("Compiling aggregate equations")
    user_fn_objs = Dict{Symbol,Function}(b.name => b.evaluator for b in user_fn_blocks)
    main_residuals_fn = skip_compilation ? nothing :
                        compile_residuals(eq_strings, main_var_names, param_names;
                                          max_lag_override  = max_lag,
                                          max_lead_override = max_lead,
                                          user_fns          = user_fns,
                                          user_fn_objs      = user_fn_objs,
                                          heterogeneity     = heterogeneity)
    _rec_phase!(:residual_compile, _t_res)

    # ε_vfi = ε/10⁴ (was ε/100 until 2026-07-11). The residual-eval noise floor
    # is ≈ C·ε_vfi/(1−λ) with measured C up to ~13 (KS); at ε/100 that floor
    # sat ABOVE ε itself, and SS solves only ever converged because the earlier
    # drifting FD columns deep-polished the value function beyond ε_vfi as a
    # side effect of an order-dependence bug. The fix of that bug removed that
    # subsidy; tightening ε_vfi restores honest convergence (tightening is the
    # safe direction w.r.t. the FD step δ). ε_egm moves in lockstep — the
    # per-cell inner-Newton floor must stay below the VFI policy criterion or
    # inner noise blocks VFI convergence on models with Newton links.
    compspec = ComputationalSpec(T, ε, n_v, n_endog, max_lag, max_lead,
                                 ε / 1e4,    # ε_vfi   — VFI floor
                                 ε / 1e5,    # ε_egm   — EGM Newton floor
                                 sqrt(ε),    # ε_inner — y-iteration / GMRES (Eisenstat-Walker √ε)
                                 reduce_ss,
                                 reduce_transition,
                                 vfi_accel,
                                 ordered_backward,
                                 jbi_mode,
                                 jbi_fd_h)

    # Wrap main equation strings in Equation objects
    equations_tuple = Tuple(Equation(e, :equilibrium) for e in eq_strings)

    # Bundle all compiled functions into a single typed NamedTuple field
    compiled_functions = (
        main_residuals_fn    = main_residuals_fn,
        value_fn             = value_fn,
        reset_egm_warmstart! = reset_egm_warmstart!,
        # Preserve-and-reinstate the EGM warm start, so a residual eval can start
        # from a KNOWN state without going cold. Used by the FD steady-state
        # Jacobian (see `_fd_jacobian_columns!`). RANK / hand-written-EGM paths
        # are no-ops.
        snapshot_egm_warmstart  = snapshot_egm_warmstart,
        restore_egm_warmstart!  = restore_egm_warmstart!,
        # The household warm start as find_ss left it at the (ending) steady
        # state — recorded by find_ss on convergence, reinstated by every
        # consumer that evaluates the model off the steady state (get_jacobian,
        # solve_perturbation, NewtonRaphsonHANK). See `_restore_ss_warmstart!`.
        ss_warmstart            = Ref{Any}(nothing),
        even_power_terms        = even_power_terms,
        env_var_keys         = env_var_keys,
        # Cold-start marginal values for the SS search (branching-path household
        # blocks: "keep holdings, consume income"); `nothing` → V ≡ 1.
        initial_value_fn     = initial_value_fn,
        # The model's own user functions (name → function), from its own module;
        # every evaluator reads bodies from here (see `ModelNamespace`).
        user_fns             = ns.fns,
        # The user functions its aggregate equations call (names). (Until
        # 2026-11-01 the household Jacobian picked Enzyme's world by them.)
        aggregate_user_fns   = user_fns,
    )

    # ── 7. Parse solution block ───────────────────────────────────────────────
    sol = get(yaml, "solution", Dict())
    # The default is perturbation (Vasudeva, 2026-11-29).
    method_str = get(sol, "method", "perturbation")
    method = if method_str == "perfect_foresight"
        :perfect_foresight
    elseif method_str == "perturbation"
        :perturbation
    else
        helix_error(:HX_PARSE_SOLUTION_UNKNOWN; key = :method, got = method_str)
    end
    # Transition inner solver. "lm" = damped least-squares via augmented sparse
    # QR of [J̄; √λ·I] — the σ/(σ²+λ) spectral filter that sends machine-zero
    # modes of J̄ to 0 instead of amplifying them by 1/σ; the solver of choice
    # when the transition Jacobian is numerically singular (e.g. the terminal-
    # truncation/transversality mode of long-window asset models). The lu-based
    # solvers auto-switch to :lm when they detect a singular J̄ anyway (see
    # NewtonRaphsonHANK), so "lm" here mainly makes that choice explicit.
    solver_str = get(sol, "solver", "gmres")
    solver = if solver_str == "gmres"
        :gmres
    elseif solver_str == "adaptive_richardson"
        :adaptive_richardson
    elseif solver_str == "chord"
        :chord
    elseif solver_str == "lm"
        :lm
    else
        helix_error(:HX_PARSE_SOLUTION_UNKNOWN; key = :solver, got = solver_str)
    end
    # Default is `:newton`. After MTK structural reduction the SS system is
    # square, so Newton is well-posed and 5-10× faster than LM in the common
    # case. find_ss automatically falls back to LM if Newton fails (singular
    # Jacobian, stall, or non-convergence) — see SteadyState.jl. Explicit
    # `ss_solver: lm` in the YAML disables the fallback chain and runs LM only.
    ss_solver_str = get(sol, "ss_solver", "newton")
    ss_solver = if ss_solver_str == "broyden"
        :broyden
    elseif ss_solver_str == "lm"
        :lm
    elseif ss_solver_str == "newton"
        :newton
    elseif ss_solver_str == "anderson"
        :anderson
    else
        helix_error(:HX_PARSE_SOLUTION_UNKNOWN; key = :ss_solver, got = ss_solver_str)
    end
    order = Int(get(sol, "order", 1))
    order == 1 ||
        helix_warn(:HX_PARSE_PERT_ORDER; n = order)

    # ── 8. Precompute SS-evaluated exogenous Kronecker factor ─────────────────
    # trans_fn for each exog dim may depend on aggregate variables (e.g. s, f).
    # Evaluate at the initial steady-state fixed values to get Float64 matrices
    # for Λ_exog and Π_exog_joint.  Static dims (rouwenhorst, etc.) ignore vars_nt.
    endog_dim_list     = [(n, d) for (n, d) in pairs(heterogeneity) if d.dim_type == :endogenous]
    exog_dim_list      = [(n, d) for (n, d) in pairs(heterogeneity) if d.dim_type == :exogenous]
    n_endog_states_pre = isempty(endog_dim_list) ? 1 : prod(d.n for (_, d) in endog_dim_list)

    # Build a NamedTuple of "SS variable values" by merging known_params with the
    # initial SS fixed values (e.g. s=0.1, f=0.4).  Passed as vars_nt when
    # evaluating dynamic trans_fns so symbolic expressions like [1-s s; f 1-f]
    # resolve to Float64 constants for the SS-phase matrices.
    # `guesses:` values serve as fallbacks for ENDOGENOUS variables referenced in
    # a dynamic trans_fn (e.g. a matching-model `f` that no `fixed:` entry pins):
    # these build-time matrices only seed regime classification and initialization —
    # the SS solve re-evaluates Λ_exog from live iterate values every iteration
    # (SteadyState.jl `exog_Λ_fn` call) and again at the converged point. `fixed:`
    # entries override guesses where both exist.
    ss_vars_nt = merge(known_params, ss_initial.guesses,
                       ss_initial.fixed_params, ss_initial.fixed)

    Λ_exog = spdiagm(0 => ones(Float64, n_endog_states_pre))
    for (_, dim) in exog_dim_list
        Π_SS   = Matrix{Float64}(dim.trans_fn(known_params, ss_vars_nt))
        Λ_exog = kron(sparse(copy(Π_SS')), Λ_exog)
    end

    # ── 9. Precompute joint exogenous transition and per-dim grid vectors ─────
    # Π_exog_joint: kron(Π_K, …, kron(Π_2, Π_1)), row-stochastic, size n_e_joint².
    # Ordering matches Λ_exog: first dim in exog_dim_list is innermost (fastest).
    # exog_grids: for each exog dim name, a length-n_e_joint vector where entry k
    # is the grid value of that dim at joint exog state k. Built via CartesianIndices
    # so the decomposition is mechanical and never requires hand-written index math.
    if isempty(exog_dim_list)
        Π_exog_joint = Matrix{Float64}(I, 1, 1)
        exog_grids   = Dict{Symbol, Vector{Float64}}()
    else
        Π_joint = Matrix{Float64}(exog_dim_list[1][2].trans_fn(known_params, ss_vars_nt))
        for i in 2:length(exog_dim_list)
            Π_i     = Matrix{Float64}(exog_dim_list[i][2].trans_fn(known_params, ss_vars_nt))
            Π_joint = kron(Π_i, Π_joint)
        end
        Π_exog_joint = Π_joint

        exog_sizes = Tuple(d.n for (_, d) in exog_dim_list)   # e.g. (7, 2)
        ci         = CartesianIndices(exog_sizes)
        # Iterate ci directly but wrap in vec(): for a 2D CartesianIndices,
        # a comprehension over it preserves shape (7×2 Matrix).  vec() flattens
        # back to a Vector regardless of how many exogenous dimensions there are.
        exog_grids = Dict{Symbol, Vector{Float64}}()
        for (k, (name, dim)) in enumerate(exog_dim_list)
            # A dimension may carry several equation-facing attributes (e.g. an OLG
            # age index bundling β, s, e — all functions of age). They share this
            # dim's joint-layout axis `k`, so every attribute is decomposed with the
            # SAME `Tuple(idx)[k]`. A plain single-attribute dim yields one entry
            # keyed by its own name (dim_attr_grids' fallback) — byte-identical to
            # the previous one-entry-per-dim behaviour.
            for (attr_name, attr_vec) in pairs(dim_attr_grids(name, dim))
                exog_grids[attr_name] = vec(Float64[attr_vec[Tuple(idx)[k]] for idx in ci])
            end
        end
    end

    # ── 10. Compile per-period exog transition functions ───────────────────────
    # exog_Π_fn(params, vars_nt) → Matrix: joint row-stochastic exog transition.
    # exog_Λ_fn(params, vars_nt) → SparseMatrixCSC{Float64}: Kronecker Λ factor.
    # For static-only models (all trans_fns are constant closures) these are
    # constant closures themselves.  For models with dynamic transitions (e.g.
    # Ω with [1-s s; f 1-f]) these recompute per-period from xVals.
    # Called with Float64 vars_nt at SS time and in pre-computations; called with
    # TF-typed vars_nt (possibly ForwardDiff Dual) inside the EGM closure.
    exog_Π_fn = if isempty(exog_dim_list)
        (params, vars_nt) -> Matrix{Float64}(I, 1, 1)
    else
        let dims = exog_dim_list
            (params, vars_nt) -> begin
                Π = dims[1][2].trans_fn(params, vars_nt)
                for i in 2:length(dims)
                    Π = kron(dims[i][2].trans_fn(params, vars_nt), Π)
                end
                Matrix(Π)
            end
        end
    end

    # Element type follows the transition entries: Float64 for Float64 inputs (the
    # historical matrix, bit for bit), ForwardDiff Duals when a dynamic matrix
    # (entries referencing model variables) is evaluated at Dual inputs — how the
    # Jacobian and the Newton JVP carry ∂Λ/∂variables (the labor-search f, s).
    exog_Λ_fn = if isempty(exog_dim_list)
        let _Λ = Λ_exog; (params, vars_nt) -> _Λ end
    else
        let dims = exog_dim_list, n_pre = n_endog_states_pre
            (params, vars_nt) -> begin
                Λ = spdiagm(0 => ones(Float64, n_pre))
                for (_, dim) in dims
                    Π  = dim.trans_fn(params, vars_nt)
                    TΠ = promote_type(Float64, eltype(Π))
                    Λ  = kron(sparse(Matrix{TΠ}(copy(Π'))), Λ)
                end
                Λ
            end
        end
    end

    compiled_functions = merge(compiled_functions,
                               (exog_Π_fn = exog_Π_fn, exog_Λ_fn = exog_Λ_fn))

    model_name = get(yaml, "name", "Helix Model")
    default_block_name = is_rank_model ? "Representative Agent" : "Household"
    block_name = get(het_block, "agent_name", default_block_name)

    # Steady-state structural analysis is LAZY:
    # build stops after compilation, and each SS stage derives its structure
    # when it opens (in get_SteadyStates; SSAssembler's nothing-
    # fallback covers any other path). The fields stay on ModelSpec so a
    # caller may still inject a precomputed structure.
    ss_structure_initial = nothing
    ss_structure_ending  = nothing

    # (The distribution-layer well-posedness guards ran with the HetSpace, step 3c.)

    # Close the aggregate-compile pre-line (opened before compile_residuals).
    if !skip_compilation
        _compile_preline_done()
        _flow_println("  ✓ Aggregate equations compiled  ($(round(time() - _t_res, digits = 1)) s)")
    end

    # Light heuristic warning. If the model has any leaky (Regime C) dimension AND
    # no model parameter name contains "indicator", warn that terminal-period
    # payoffs likely need to be wired in via an indicator vector keyed on the
    # leaky dim. False positives are acceptable — better a noisy hint than a
    # silent terminal-period bug.
    leaky = leaky_dims(space)
    if !isempty(leaky)
        has_indicator = any(p -> occursin("indicator", lowercase(string(p))),
                            keys(known_params))
        # Surface = log: a pure name heuristic that the launch
        # OLG tutorial legitimately trips — a breadcrumb, not a screen warning.
        has_indicator ||
            helix_warn(:HX_PARSE_LEAKY_INDICATOR; dims = leaky)
    end

    return ModelSpec(variables, equations_tuple, compspec, known_params,
                     unknown_params, deferred_params,
                     compiled_functions, ss_initial, ss_ending,
                     heterogeneity, space, Λ_exog, Π_exog_joint, exog_grids,
                     method, solver, ss_solver, order,
                     model_name, block_name,
                     ss_structure_initial, ss_structure_ending, hh_agg_inputs,
                     hh_aggregates, record)
end


# ─────────────────────────────────────────────────────────────────────────────
# Internal helpers
# ─────────────────────────────────────────────────────────────────────────────

"""
    _parse_hh_aggregate(entry::AbstractDict) -> HHAggregate

Parse a single `heterogeneous_block.aggregates:` YAML entry of the form

```yaml
- aggregate_var: "A"
  description: "Aggregate asset demand"
  expression: "A = Σ(a)"
```

`aggregate_var` names the variable the sum determines; the file declares that
variable in `aggregate_block.endogenous_vars:` like every other
aggregate-level variable, and its description lives there.

Validates:
- Required keys: `aggregate_var`, `expression`.
- `expression` is `<aggregate_var> = Σ(<rhs>)`.
- RHS parses as a `Σ(<expr>)` call (the `<expr>` may be an arbitrary household
  expression — `a`, `e * c^(-σ)`, etc.; full validity of the inner expression
  is deferred to compilation).

Returns an `HHAggregate(name, rhs_str)` where `rhs_str` is the canonical
Julia-syntax string of the expression inside `Σ(…)`.
"""
function _parse_hh_aggregate(entry::AbstractDict) :: HHAggregate
    haskey(entry, "aggregate_var") ||
        helix_error(:HX_PARSE_AGG_MALFORMED; owner = "heterogeneous agent",
                    issue = :missing_var)
    haskey(entry, "expression") ||
        helix_error(:HX_PARSE_AGG_MALFORMED; owner = "heterogeneous agent",
                    issue = :missing_expression)

    expr_str = String(entry["expression"])

    parts = split(expr_str, "="; limit = 2)
    length(parts) == 2 ||
        helix_error(:HX_PARSE_AGG_MALFORMED; owner = "heterogeneous agent",
                    issue = :no_eq, expr = expr_str)

    lhs_str = strip(String(parts[1]))
    rhs_str = strip(String(parts[2]))
    name    = Symbol(strip(String(entry["aggregate_var"])))
    Symbol(lhs_str) == name ||
        helix_error(:HX_PARSE_AGG_MALFORMED; owner = "heterogeneous agent",
                    issue = :name_mismatch, name, lhs = lhs_str)

    rhs_ast = try
        Meta.parse(rhs_str)
    catch
        helix_error(:HX_PARSE_AGG_MALFORMED; owner = "heterogeneous agent",
                    issue = :bad_rhs, name, rhs = rhs_str)
    end

    if !(rhs_ast isa Expr && rhs_ast.head === :call &&
         rhs_ast.args[1] === :Σ && length(rhs_ast.args) == 2)
        helix_error(:HX_PARSE_AGG_MALFORMED; owner = "heterogeneous agent",
                    issue = :not_sigma, name, rhs = rhs_str)
    end

    inner_str = string(rhs_ast.args[2])
    return HHAggregate(name, inner_str)
end


"""
    _synthesize_from_hh_aggregates(hh_aggregates::Vector{HHAggregate},
                                    direct_targets = nothing)
        -> NamedTuple{(:aux_entries, :eq_dicts, :sigma_targets), …}

For each `HHAggregate(name, rhs_str)`, return YAML-shaped dict entries that,
when merged into the parser's intermediate state, let the existing pipeline
handle the aggregates with no further changes. No variable entry is minted:
the file declares each `aggregate_var` in `aggregate_block.endogenous_vars:`,
which is where its description lives.

Strategy: rather than write a new compile pipeline for arbitrary `Σ(<expr>)`,
we **rewrite** each HHAggregate into vocabulary the parser already understands:

- **Bare policy/aux-var RHS** (e.g. `A = Σ(a)`) → `sigma_target = a` (an
  existing HH policy / aux_var). No aux-var synthesis needed; ForwardIteration
  already aggregates `a`. We just emit the agg-block sigma equation `A = Σ(a)`.
  This direct path applies only when the bare
  symbol is in `direct_targets` (the caller-supplied set of policy + het
  aux_var names) — those are exactly the matrices present in the value_fn
  result that ForwardIteration knows how to aggregate.
- **Everything else** — expression RHS (`U_marg = Σ(e * c^(-σ))`) *and* bare
  symbols outside `direct_targets`, e.g. a bare exogenous state or dim
  attribute (`Ls = Σ(e)`) → synthesize a het aux_var
  `_hh_agg_<name> = <rhs_str>` (element-wise on the HH grid via the existing
  aux_var compile pipeline; `_transform_het_aux_ast` broadcasts exog grids to
  matrices, so a state-only RHS compiles fine). `sigma_target` becomes the
  synthesized name. Emit the agg-block sigma equation
  `<name> = Σ(_hh_agg_<name>)`.

`direct_targets === nothing` (the default, used by direct unit-test calls)
preserves the historical behavior of trusting every bare symbol. The parser
always passes the real set — before 2026-07-30 a bare exogenous-state target
took the direct path, leaked an unaggregatable symbol into the system, and
died three ways at once (UndefVarError in the residual RGF, "could not
convert" in SSAnalyzer, MTK unbalance → unreduced LM fallback).

Every aggregate enters the residual system: its sigma equation is emitted
unconditionally. The variable itself (`aggregate_var`) is declared by the file
in `aggregate_block.endogenous_vars`, so no variable entry is minted here.

The returned `sigma_targets` set contains every aggregate's sigma_target —
the caller unions this into `sigma_vars` so the targets are classified
`:heterogeneous` independently of the equation scan.

After the synthesis is merged into `eq_raw` and `het_aux_raw`,
the rest of the parser, SSAnalyzer, ForwardIteration, residual evaluation, etc.
all run unchanged — declared `<name>` is just another endog var produced by a
sigma equation, exactly the same shape as `KS = Σ(a)` in legacy KS.
"""
function _synthesize_from_hh_aggregates(hh_aggregates::Vector{HHAggregate},
                                          direct_targets::Union{Nothing,Set{Symbol}}
                                          = nothing)
    aux_entries     = AbstractDict[]
    eq_dicts        = AbstractDict[]
    sigma_targets   = Set{Symbol}()

    for agg in hh_aggregates
        rhs_ast = Meta.parse(agg.rhs_str)
        # A bare symbol may only be aggregated directly if ForwardIteration will
        # find it in the value_fn result — i.e. it names a policy or a het
        # aux_var (`direct_targets`). Anything else — a bare exogenous state or
        # dim attribute, e.g. `Ls = Σ(e)` — must route through the synthesized
        # aux-var path, whose compiler broadcasts exog grids to matrices.
        # `direct_targets === nothing` (direct unit-test calls) keeps the
        # historical trust-the-symbol behavior.
        sigma_target = if rhs_ast isa Symbol &&
                          (direct_targets === nothing || rhs_ast ∈ direct_targets)
            rhs_ast
        else
            synth_name = Symbol("_hh_agg_", agg.name)
            push!(aux_entries, Dict(
                "expression"  => "$(synth_name) = $(agg.rhs_str)",
                "description" => "(synthesized for HH aggregate '$(agg.name)')",
            ))
            synth_name
        end
        push!(sigma_targets, sigma_target)
        push!(eq_dicts, Dict("expression" => "$(agg.name) = Σ($(sigma_target))"))
    end

    return (aux_entries   = aux_entries,
            eq_dicts      = eq_dicts,
            sigma_targets = sigma_targets)
end


"""
    _inline_het_definitions(rhs_str::String,
                             defs::Dict{Symbol,Any}) -> String

Inlines het-block `definitions:` into an `aggregates:` RHS expression at parse
time. Definitions are in-system intermediates of the EGM policy solve; they
are **not** present in the value_fn result, so the post-policy aggregation
path cannot reference them at runtime. But a definition *is* an equation
`var = <expr>`, so referencing one inside `Σ(·)` is well-defined by textual
substitution — `Ls = Σ(n*e)` with the definition `n = 1` aggregates
`(1) * e`. Substitution iterates to a fixed point so chained definitions
(`T_l` referencing `Omega`) resolve; a cycle (or depth > 10) errors.

`defs` maps each definition symbol to its RHS `Expr`/`Symbol`/`Number`, or to
`:__implicit__` for definitions not written in explicit `var = <expr>` form
(inseparable/transcendental definitions can be *solved* by the EGM system but
cannot be inlined) — referencing one of those in `aggregates:` errors.

Returns the (possibly unchanged) expression string.
"""
function _inline_het_definitions(rhs_str::String, defs::Dict{Symbol,Any})
    isempty(defs) && return rhs_str
    subst(x) = x
    function subst(s::Symbol)
        haskey(defs, s) || return s
        defs[s] === :__implicit__ &&
            helix_error(:HX_PARSE_AGG_INLINE_IMPLICIT; s)
        rhs = defs[s]
        return rhs isa Union{Expr, Symbol} ? :( ($rhs) ) : rhs
    end
    subst(e::Expr) = Expr(e.head, map(subst, e.args)...)

    ast = Meta.parse(rhs_str)
    for _ in 1:10
        new_ast = subst(ast)
        new_ast == ast && return string(new_ast)
        ast = new_ast
    end
    helix_error(:HX_PARSE_AGG_INLINE_CYCLIC; n = 10, rhs = rhs_str)
end


"""
    _parse_number(v) -> Int or Float64

Converts a YAML scalar to a Julia number. Integer YAML values become `Int`;
floating-point values become `Float64`.
"""
_parse_number(v::Integer)      = Int(v)
_parse_number(v::AbstractFloat) = Float64(v)
_parse_number(v)                = v   # fallback (e.g. strings, though unusual)


"""
    _parse_field_call(raw, place, param_context) -> Union{Nothing, NamedTuple}

Reads a field of the model file that calls a function (Vasudeva, 2026-12-02):
`name(argument, name = value, …)`, with a function of
the model's own file or one of Helix's built-ins. Returns `(f, pos, kw, text)`:
the function's name, its positional and keyword arguments with their values,
and the call as written.

- Each argument is a number or an expression in the parameters of
  `param_context` (those with a value in the model file). The function is
  called once, while the file is read, before the steady state calibrates any
  parameter.
- A call always has its parentheses: `my_grid()`. A bare name that is a
  function stops the parse (HX-PARSE-DIMFN-CALL, `bare`); until 2026-12-03 it
  called the function, and a misspelled name was read as a value.
- `nothing` when the value is not a call: a number, a vector or a matrix, an
  expression (arithmetic, a mathematical function), a name that is no
  function. The caller then reads the value as written.
- A call to anything else stops the parse (HX-PARSE-DIMFN-CALL, `notfound`).

`place` names the field in the messages: "State 'a', `grid:`", "The `entry:`
section, field `mass`", "The path of 'Z'".
"""
function _parse_field_call(raw, place::AbstractString, param_context)
    raw isa AbstractString || return nothing
    s = String(strip(String(raw)))
    if Base.isidentifier(s)
        sym = Symbol(s)
        (param_context !== nothing && haskey(param_context, sym)) && return nothing
        (_model_own_fn(sym) !== nothing || sym in HELIX_BUILTIN_FNS) || return nothing
        helix_error(:HX_PARSE_DIMFN_CALL; issue = :bare, place, call = s, fn = s)
    end
    # Cheap shape test first, so vectors and matrices never reach the parser here.
    occursin(r"^[\p{L}_][\p{L}\p{M}\p{N}_!]*\s*\(.*\)$"s, s) || return nothing
    where = "$place, `$s`"
    ex = _parse_model_string(s, where)
    (ex isa Expr && ex.head === :call && ex.args[1] isa Symbol) || return nothing
    f = ex.args[1]
    (haskey(_EXPR_ARITH, f) || haskey(_EXPR_MATH, f) || f in _EXPR_MARKERS) && return nothing
    (_model_own_fn(f) !== nothing || f in HELIX_BUILTIN_FNS) ||
        helix_error(:HX_PARSE_DIMFN_CALL; issue = :notfound, place, fn = string(f), call = s)
    lookup(sym) = (param_context !== nothing && haskey(param_context, sym)) ?
                  param_context[sym] :
                  helix_error(:HX_PARSE_DIMFN_CALL; issue = :arg_name, place, call = s,
                              name = string(sym))
    val(a) = _eval_model_expr(a, lookup; where)
    pos = Any[]; kw = Pair{Symbol,Any}[]
    for a in ex.args[2:end]
        if a isa Expr && a.head === :parameters          # `f(x; n = 3)`
            for p in a.args
                (p isa Expr && p.head === :kw && p.args[1] isa Symbol) ||
                    helix_error(:HX_PARSE_DIMFN_CALL; issue = :arg_form, place, call = s)
                push!(kw, p.args[1] => val(p.args[2]))
            end
        elseif a isa Expr && a.head === :kw               # `f(n = 3)`
            a.args[1] isa Symbol ||
                helix_error(:HX_PARSE_DIMFN_CALL; issue = :arg_form, place, call = s)
            push!(kw, a.args[1] => val(a.args[2]))
        else
            push!(pos, val(a))
        end
    end
    return (f = f, pos = pos, kw = kw, text = s)
end

"""
    _call_user_fn(call, place) -> Any

Calls the function of the model's own file that `call` names
(`_parse_field_call`), once, with the arguments written. A built-in named in a
field that does not take it stops the parse (HX-PARSE-DIMFN-CALL,
`builtin_here`); a function that throws, with HX-PARSE-DIMFN-THREW.
"""
function _call_user_fn(call, place::AbstractString)
    fn = _model_own_fn(call.f)
    fn === nothing &&
        helix_error(:HX_PARSE_DIMFN_CALL; issue = :builtin_here, place, fn = string(call.f),
                    call = call.text)
    try
        return Base.invokelatest(fn, call.pos...; call.kw...)
    catch e
        e isa InterruptException && rethrow()
        helix_error(:HX_PARSE_DIMFN_THREW; place, fn = call.text, err = sprint(showerror, e))
    end
end

"""
    _user_fn_value(raw, place; param_context = nothing) -> Union{Nothing, Any}

The one place where a value of the model file that calls a function of the
function file is turned into that function's return value (Vasudeva 2026-11-28:
"handled just like any other custom function — take arguments"). Used by the
fields of a state (`transition:`, `equilibrium_distribution:`) and by the values
of the block's `entry:` section. `nothing` when the value is not a call
(`_parse_field_call`). The caller checks the type of what is returned.
"""
function _user_fn_value(raw, place::AbstractString; param_context = nothing)
    call = _parse_field_call(raw, place, param_context)
    return call === nothing ? nothing : _call_user_fn(call, place)
end

# How a function-valued field names its function in a message: the call as written.
_dimfn_text(v) = String(strip(string(v)))


# ─────────────────────────────────────────────────────────────────────────────
# detect_user_functions — find inline user-declared runtime functions in
# aggregate equations and package each as a `:user_runtime` OpaqueBlock.
#
# A call `f(args…)` in an `expression:` is a *user runtime function* iff its head
# `f` is (a) not a model variable (those are lag/lead notation, e.g. `K(-1)`),
# (b) not a built-in operator / math function, and (c) resolves via `_lookup_fn`
# to a function the model's own `function_file` defines — never `Base`, `Core`,
# Helix or `Main` (src/ModelExpressions.jl). Anything else is left to the existing passthrough
# in `transform_expr` (bit-identical behaviour), so this detection can never
# hijack a `div`/`mod`-style Base call.
#
# V1 scope: aggregate `equations:` only. Inputs must be *atomic* — a variable
# (optionally lag/lead shifted), a parameter, or a numeric literal; nested calls
# and arithmetic sub-expressions are rejected (lift them into the body or an aux
# equation). Output shape is inferred and verified at runtime.
# ─────────────────────────────────────────────────────────────────────────────

# Built-in heads that are NOT user functions (operators + native math + reserved).
const _USERFN_EXCLUSIONS = Set{Symbol}(union(BROADCAST_OPS,
                                             Set(keys(NATIVE_MATH_FNS)),
                                             _BUILTIN_SYMS,
                                             Set([:Σ])))

# Is `arg` an atomic user-function argument? Returns the `InputRef` it contributes
# (or `nothing` for a literal), or throws if the argument is not atomic.
function _userfn_arg_inputref(arg, fname::Symbol,
                              var_names::Set{Symbol}, param_names::Set{Symbol})
    if arg isa Number
        return nothing                                   # literal — no input
    elseif arg isa Symbol
        if arg in var_names
            return InputRef(arg, 0)
        elseif arg in param_names
            return nothing                               # param — supplied via scope
        else
            helix_error(:HX_PARSE_USERFN_ARG; issue = :unknown, fname, arg)
        end
    elseif arg isa Expr && arg.head === :call && length(arg.args) == 2 &&
           arg.args[1] isa Symbol && arg.args[1] in var_names
        # Lag/lead: var(±n)
        off = _try_parse_int_arg(arg.args[2])
        off === nothing &&
            helix_error(:HX_PARSE_USERFN_ARG; issue = :offset, fname, arg)
        return InputRef(arg.args[1]::Symbol, off)
    else
        helix_error(:HX_PARSE_USERFN_ARG; issue = :compound, fname, arg)
    end
end

"""
    detect_user_functions(eq_strings, var_names, param_names)
        -> (user_fns::Set{Symbol}, blocks::Vector{OpaqueBlock})

Scan aggregate equation strings for inline user runtime functions, validate each
call (atomic arguments, resolvable, no name collision), and return the set of
user-function names plus an `OpaqueBlock` (`origin = :user_runtime`, `diff =
ad_through`) describing each distinct `(name, arity)`. Empty results ⇒ the model
uses no user functions and the residual compile is bit-identical to before.
"""
function detect_user_functions(eq_strings::Vector{String},
                               var_names::Set{Symbol},
                               param_names::Set{Symbol})
    user_fns = Set{Symbol}()
    blocks   = OpaqueBlock[]
    seen     = Set{Tuple{Symbol,Int}}()

    function walk(ex)
        ex isa Expr || return
        if ex.head === :call && ex.args[1] isa Symbol
            h    = ex.args[1]::Symbol
            args = ex.args[2:end]
            is_lag_lead = h in var_names && length(args) == 1 &&
                          _try_parse_int_arg(args[1]) !== nothing
            if !is_lag_lead && !(h in var_names) && !(h in _USERFN_EXCLUSIONS)
                # Candidate — resolve and gate on parent module. A probe, so it
                # must not raise: `_lookup_fn` reports through `helix_error`,
                # which writes to the log and the Monitor before it throws, and
                # every `a >= 0` showed the reader a false HX-PARSE-FN-RESOLVE.
                fn = _model_own_fn(h)
                if fn !== nothing
                    pm = parentmodule(fn)
                    if pm === _eval_module() || pm === (@__MODULE__) || pm === Main
                        # Confirmed user runtime function.
                        h in param_names &&
                            helix_error(:HX_PARSE_USERFN_CLASH; name = h)
                        inputs = InputRef[]
                        for a in args
                            ir = _userfn_arg_inputref(a, h, var_names, param_names)
                            ir === nothing || push!(inputs, ir)
                        end
                        push!(user_fns, h)
                        key = (h, length(args))
                        if !(key in seen)
                            push!(seen, key)
                            # Register the DISTINCT opaque proxy (`ufproxy_<h>`) so MTK
                            # sees a square system (`out = ufproxy_h(args…)`, opaque)
                            # and reduces around the call; `_sym_to_str` translates it
                            # back to `h`, and the SS / transition-expand evaluators
                            # run the real `fn` with an injected scope.
                            _register_user_fn(h, length(args), fn)
                            push!(blocks, OpaqueBlock(h, inputs,
                                      [OutputSpec(Symbol("_uf_", h), :infer)],
                                      fn, ad_through, :user_runtime))
                        end
                    end
                end
            end
        end
        for a in ex.args
            walk(a)
        end
    end

    for s in eq_strings
        ast = try Meta.parse(strip(s)) catch; continue end
        walk(ast)
    end
    return user_fns, blocks
end


"""
    _parse_steady_tag(s::String) -> Union{Nothing, Symbol}

Detects `STEADY(var_name)` and `STEADY()` tags in a parameter value string.

Returns:
- `nothing`          if `s` is not a STEADY tag
- `:__ss_unknown__`  if `s == "STEADY()"` (parameter added to LM unknowns)
- `Symbol(var_name)` if `s == "STEADY(var_name)"` (parameter takes SS value of var)
"""
function _parse_steady_tag(s::AbstractString)
    s = strip(s)
    m = match(r"^STEADY\(\s*(\w*)\s*\)$", s)
    isnothing(m) && return nothing
    var_str = strip(m.captures[1])
    return isempty(var_str) ? :__ss_unknown__ : Symbol(var_str)
end


"""
    _substitute_context(expr, context::Dict{Symbol,Float64})

Recursively walks a Julia AST and substitutes Symbol occurrences that are keys
in `context` with their Float64 values. Used to evaluate parameter expressions
that reference previously-defined parameters.
"""
function _substitute_context(expr, context::Dict{Symbol,Float64})
    expr isa Symbol && return get(context, expr, expr)
    expr isa Expr   && return Expr(expr.head,
                                   [_substitute_context(a, context) for a in expr.args]...)
    return expr
end


"""
    _eval_expr_with_context(expr_str::String, context::Dict{Symbol,Float64}) -> Float64

Parses `expr_str` as a Julia expression, substitutes known parameter values
from `context`, and evaluates the result.  User functions (prefixed with `\$`
or bare) are looked up in the build's own module, where the function file was
included (`_new_model_namespace`).

The `\$func_name` prefix is supported as a documentation convention — it is
stripped before parsing.
"""
function _eval_expr_with_context(expr_str::AbstractString, context::Dict{Symbol,Float64})
    # Strip optional $ prefix from user-function calls
    cleaned = replace(expr_str, r"\$(\w+)" => s"\1")
    ast     = Meta.parse(cleaned)
    subst   = _substitute_context(ast, context)
    _guard_free_symbols(subst)
    return Float64(_eval_model_expr(subst, _model_constant;
                                    where = "In `$(strip(expr_str))`"))
end

# Bare names left in VALUE position after context substitution. Callee names
# (`exp`, `log`, a user function) are skipped: they are meant to resolve in
# the module.
function _free_value_symbols!(acc::Vector{Symbol}, expr)
    if expr isa Symbol
        push!(acc, expr)
    elseif expr isa Expr
        args = expr.args
        if expr.head === :call && !isempty(args) && args[1] isa Symbol
            args = args[2:end]
        end
        for a in args
            _free_value_symbols!(acc, a)
        end
    end
    return acc
end

# A model name that is NOT in the context must never fall through to a Julia
# global of the same name. `I` is `LinearAlgebra.I`, `π` is `Base.pi`, `ℯ` is
# Euler's number — and `Float64(...)` converts all of them silently, so a
# `fixed:` chain that mentions investment `I` or inflation `π` before that
# entry has resolved (dictionary order) would be evaluated against the wrong
# object and poison every entry downstream (found 2026-09-22 on the calibration chain of a
# two-asset model: mc = −0.035, α = −10.5). Throwing `UndefVarError`
# instead makes the multi-pass resolution defer the entry, which is what an
# unresolved reference is. Names that the evaluation module ITSELF defines (a
# constant from the model's function file) still resolve; `Inf`/`NaN` are literals.
"""
    _model_constant(s::Symbol) -> value

A name that is not a model value: a constant the model's own function file
defines, or else `UndefVarError` (which the multi-pass `fixed:` resolver reads
as "not resolved yet").
"""
function _model_constant(s::Symbol)
    ns = _BUILD_NS[]
    if ns !== nothing && Base.invokelatest(isdefined, ns.mod, s) &&
       Base.binding_module(ns.mod, s) === ns.mod
        return Base.invokelatest(getfield, ns.mod, s)
    end
    throw(UndefVarError(s))
end

function _guard_free_symbols(expr)
    m = _eval_module()
    for s in _free_value_symbols!(Symbol[], expr)
        s in (:Inf, :NaN) && continue
        (isdefined(m, s) && Base.binding_module(m, s) === m) && continue
        throw(UndefVarError(s))
    end
    return nothing
end


"""
    _eval_hetero_expr(expr_str, heterogeneity, param_context, param_name) -> Float64

Evaluates a `HETERO(...)` expression with heterogeneity dimension objects and
known parameters bound by name.

Each dimension (e.g. `a`, `e`) is bound to its `HeterogeneityDimension` struct,
giving access to `.n` and `.grid`; `sum`, `maximum`, `minimum`, `length`,
`first` and `last` reduce a grid. Parameters in `param_context` are bound as
Float64 scalars. Evaluated by `_eval_model_expr`, never `Core.eval`.

Example expression: `"a.n * e.n"`
"""
function _eval_hetero_expr(expr_str::String,
                            heterogeneity::NamedTuple,
                            param_context::Dict{Symbol, Float64},
                            param_name::Symbol)
    body = try
        Meta.parse(expr_str)
    catch
        helix_error(:HX_PARSE_HETERO_FAIL; issue = :parse, p = param_name,
                    s = expr_str)
    end

    # Dimension objects by name (`a.n`, `a.grid`), then the known parameters.
    dims   = Dict{Symbol, Any}(pairs(heterogeneity))
    lookup = s -> haskey(param_context, s) ? param_context[s] : _model_constant(s)

    try
        result = _eval_model_expr(body, lookup; dims,
                                  where = "The value of parameter `$(param_name)`")
        return Float64(result)
    catch e
        _is_expr_refusal(e) && rethrow()
        helix_error(:HX_PARSE_HETERO_FAIL; issue = :eval, p = param_name,
                    s = expr_str, dims = join(keys(heterogeneity), ", "),
                    params = join(keys(param_context), ", "), err = e)
    end
end


"""
    _resolve_param_value(raw_value, context, param_name) -> (Float64, tag)

Resolves a single parameter value from its raw YAML form.

Returns a tuple `(value, tag)` where:
- `tag = :static`              — numeric or expression; value is a resolved Float64
- `tag = :ss_unknown`          — `STEADY()`: value is NaN, param added to the SS-search
  set (an LM unknown — *unless* it's pinned via an expression in the SS `fixed:`
  block, in which case it becomes a concrete known dropped from the LM).
- `tag = (:deferred_var, sym)` — `STEADY(sym)`: value is NaN; during the SS search the
  param is bound dynamically to the current value of variable `sym` (its LM-iterate
  value, `fixed:` value, or sequentially-resolved value); after the SS is found it is
  promoted to a concrete known (= `sym`'s converged value). Used e.g. for Taylor-rule
  reference levels: `pi_ss: STEADY(pi)`, then write the rule with `pi/pi_ss`.
- `tag = (:hetero, expr_str)`  — `HETERO(expr)`: deferred until heterogeneity is built

`STEADY(...)` may only be the *entire* parameter value, not embedded in a larger
expression — to *derive* a parameter from steady-state variable values (a function
of them, not just `= var`), declare it `STEADY()` and pin it via an expression in
the SS `fixed:` block (e.g. `α: "(r + δ)*K/mc"`, with `r`, `K`, `mc` also pinned).
"""
function _resolve_param_value(raw_value, context::Dict{Symbol,Float64}, param_name::Symbol)
    # Numeric literal → immediate resolution
    if raw_value isa Number
        return (Float64(raw_value), :static)
    end

    s = strip(String(raw_value))

    # HETERO(...) tag — deferred until after heterogeneity dimensions are built
    if startswith(s, "HETERO(") && endswith(s, ")")
        expr_str = strip(chop(s; head = 7, tail = 1))   # not s[8:end-1]: `HETERO(1 + ã)` (2026-12-07)
        return (NaN, (:hetero, expr_str))
    end

    # STEADY tags: `STEADY()` → LM unknown; `STEADY(var)` → bound to `var` at SS time.
    tag = _parse_steady_tag(s)
    if tag === :__ss_unknown__
        return (NaN, :ss_unknown)
    elseif !isnothing(tag)
        return (NaN, (:deferred_var, tag))
    end

    # `STEADY(...)` embedded inside a larger expression is not allowed (it can only
    # be the entire parameter value). Catch it here with a helpful message rather
    # than letting `Core.eval` fail with an obscure `UndefVarError: STEADY`.
    if occursin(r"\bSTEADY\s*\(", s)
        helix_error(:HX_PARSE_STEADY_EMBED; p = param_name, s)
    end

    # Expression — evaluate with known param context
    try
        val = _eval_expr_with_context(s, context)
        return (val, :static)
    catch e
        _is_expr_refusal(e) && rethrow()
        helix_error(:HX_PARSE_PARAM_EVAL; p = param_name, s, err = e)
    end
end


"""
    _check_fixed_names_no_plain_param(initial_dict, plain_names)

Stops the parse (HX-PARSE-FIXED-PARAM) when a key of the initial steady state's
`fixed:` block is the name of a parameter that is not a `STEADY()` parameter. Until
2026-11-15 such a key was silently an intermediate quantity: the `fixed:`
expressions that read the name saw the `fixed:` value, while the model kept the
value under `parameters:`, so one name had two values (DECIDED, Vasudeva,
2026-11-15). A `STEADY()` parameter may still be pinned there; helper names that are
not parameters are unaffected.
"""
function _check_fixed_names_no_plain_param(initial_dict, plain_names::Set{Symbol})
    initial_dict isa AbstractDict || return nothing
    d = something(get(initial_dict, "fixed", Dict()), Dict())
    d isa AbstractDict || return nothing
    hits = sort!([string(k) for k in keys(d) if Symbol(strip(string(k))) in plain_names])
    isempty(hits) ||
        helix_error(:HX_PARSE_FIXED_PARAM; names = join(("`$h`" for h in hits), ", "))
    return nothing
end

"""
    _check_ending_names_no_param(ending_dict, param_names)

Stops the parse (HX-PARSE-ENDING-PARAM) when the `fixed:` or `guesses:` of the
`ending:` steady state names a parameter, `STEADY()` or plain. A parameter keeps one
value for the whole simulation (DECIDED, Vasudeva, 2026-11-15). Until then a
`STEADY()` parameter pinned there was used by the ending search while the path kept
the initial value, a plain one was silently an intermediate quantity, and a
`STEADY()` guess given there became the guess of the initial search.
"""
function _check_ending_names_no_param(ending_dict, param_names::Set{Symbol})
    ending_dict isa AbstractDict || return nothing
    for sec in ("fixed", "guesses")
        d = something(get(ending_dict, sec, Dict()), Dict())
        d isa AbstractDict || continue
        hits = sort!([string(k) for k in keys(d) if Symbol(strip(string(k))) in param_names])
        isempty(hits) ||
            helix_error(:HX_PARSE_ENDING_PARAM; section = sec,
                        names = join(("`$h`" for h in hits), ", "))
    end
    return nothing
end

"""
    _parse_guess_entry(raw_value) -> (guess::Float64, lb::Float64, ub::Float64)

Parses a single entry from the `guesses:` block of a steady-state spec.

Supports two forms:
1. Numeric (e.g. `0.04`) → `(0.04, -Inf, +Inf)`
2. String with optional bounds (e.g. `"0.04, (0, 1.0)"`). Either bracket may be
   written on either side, `(` or `[` and `)` or `]`, and both mean the same:
   the search may sit on a bound (it clamps its starting point into `[lb, ub]`
   and penalizes a point outside). A bound that must not be reached, such as a
   zero under a logarithm, is written a little inside the limit, as in
   `(1e-6, 1.0)`. `Inf` or `-Inf` are allowed as bound values. (Until 2026-11-29
   this docstring said that `(` made a bound exclusive; the code never did so.)

Examples:
- `"0.04"` → `(0.04, -Inf, Inf)`
- `"0.04, (0, Inf)"` → `(0.04, 0.0, Inf)`
- `"0.99, (0.8, 0.999]"` → `(0.99, 0.8, 0.999)`
"""
function _parse_guess_entry(raw_value)
    # Plain numeric
    if raw_value isa Number
        return (Float64(raw_value), -Inf, Inf)
    end

    s = strip(String(raw_value))

    # Try plain float first
    v = tryparse(Float64, s)
    !isnothing(v) && return (v, -Inf, Inf)

    # Expect "value, (lb, ub)" or "value, [lb, ub)" etc.
    m = match(r"^([^,]+),\s*([\(\[])([^,]+),\s*([^\)\]]+)([\)\]])$", s)
    isnothing(m) &&
        helix_error(:HX_PARSE_GUESS_SYNTAX; s)

    # A part that is not a number (`abc, (0, 1)`) ended in a raw `ArgumentError`.
    num(t) = tryparse(Float64, strip(t))   # reads `Inf`, `+Inf` and `-Inf` too
    guess = num(m.captures[1]); lb = num(m.captures[3]); ub = num(m.captures[4])
    (guess === nothing || lb === nothing || ub === nothing) &&
        helix_error(:HX_PARSE_GUESS_SYNTAX; s)

    return (guess, lb, ub)
end

# The bounds of a guess in order, and the guess between them (Vasudeva,
# 2026-12-02). Before, `(5, 1)` and a guess outside its bounds were accepted
# and the start of the search was moved without a word.
function _check_guess_bounds(name, guess::Float64, lb::Float64, ub::Float64)
    isnan(guess) && return nothing
    lb < ub ||
        helix_error(:HX_PARSE_GUESS_BOUNDS; issue = :order, name, guess, lb, ub)
    lb <= guess <= ub ||
        helix_error(:HX_PARSE_GUESS_BOUNDS; issue = :outside, name, guess, lb, ub)
    return nothing
end

"""
    _WrittenPath(values)

The path of an exogenous variable written out in the model file, as a vector
with one number for each period of the transition (Vasudeva, 2026-12-05). It is
called as every path is, with the number of periods, and returns its numbers;
`_check_exog_paths` checks that there are `T - 1` of them.
"""
struct _WrittenPath <: Function
    values::Vector{Float64}
end
(p::_WrittenPath)(::Integer) = copy(p.values)

"""
    _check_exog_paths(exog_vars, ss_ending, T) -> Vector{Variable}

The paths of the exogenous variables, checked while the file is read (Vasudeva,
2026-12-02). Returns the variables, each with a path.

- A path written out as a vector has `T - 1` numbers (HX-PARSE-EXOGPATH), also
  when the ending steady state is provided with `use:`.
- A variable without `path:` stays at its value in the ending steady state.
  Before, it stopped the solve at the transition (HX-TR-EXOG-NOSEQ).
- Every path is evaluated once, over the `T - 1` periods of the transition. A
  function that throws, or that does not return one number for each period,
  stops the build (HX-PARSE-PATH-EVAL).
- The last value of a path must equal the value of its variable in the ending
  steady state, which is the initial one when the file writes no `ending:`
  (HX-TR-EXOG-TERMINAL). Before, only a perfect-foresight solve made this check,
  after the steady state and the Jacobian; a perturbation solve went on, and the
  variables never returned to the steady state.


That no path moves is not an error (Vasudeva, 2026-12-03): the model is solved
as usual, and its paths are flat lines at the steady state.

An ending steady state provided with `use:` holds its values in a file that is
read at the solve, so nothing is checked here and the solve's own checks apply.
"""
function _check_exog_paths(exog_vars, ss_ending, T::Int)
    n = T - 1
    # A path written out has one number for each period. Checked before the
    # `use:` return below, since nothing at the solve checks its length.
    for v in exog_vars
        v.seq_fn isa _WrittenPath && length(v.seq_fn.values) != n &&
            helix_error(:HX_PARSE_EXOGPATH; issue = :length, sym = v.name,
                        got = length(v.seq_fn.values), n, T)
    end
    ss_ending.use === nothing || return exog_vars
    result = map(exog_vars) do v
        haskey(ss_ending.fixed, v.name) || return v      # refused before this point
        ss_val = Float64(ss_ending.fixed[v.name])
        if v.seq_fn === nothing
            return Variable(v.name, :exogenous, v.description,
                            let c = ss_val; (T::Integer) -> fill(c, T) end)
        end
        path = try
            Base.invokelatest(v.seq_fn, n)
        catch err
            err isa InterruptException && rethrow()
            helix_error(:HX_PARSE_PATH_EVAL; issue = :threw, name = v.name,
                        err = sprint(showerror, err))
        end
        (path isa AbstractVector && length(path) == n && all(x -> x isa Real, path)) ||
            helix_error(:HX_PARSE_PATH_EVAL; issue = :shape, name = v.name, n,
                        got = path isa AbstractVector ? "a vector of $(length(path)) entries" :
                                                        "a value of type $(typeof(path))")
        check_exog_terminal_consistency(NamedTuple{(v.name,)}((path,)),
                                        (vars = NamedTuple{(v.name,)}((ss_val,)),))
        return v
    end
    return collect(result)
end

# `name(-1)` and `name(+1)` read as `name`: the steady-state form of an expression.
function _steady_form(ex)
    ex isa Expr || return ex
    if ex.head === :call && ex.args[1] isa Symbol && length(ex.args) == 2 &&
       _is_lag_lead(ex.args[2])
        return ex.args[1]
    end
    return Expr(ex.head, map(_steady_form, ex.args)...)
end

"""
    _check_pinned_equations(eq_strings, known_params, ss_spec, fixed_params_initial,
                            deferred_params, which, ε)

An equation in which every name has a value in the model file must hold with
those values (HX-PARSE-FIXED-CONTRADICTS). A name has a value when it is a
parameter with a value, a `STEADY()` parameter or a variable under `fixed:`, or a
`STEADY(variable)` parameter whose variable is under `fixed:`.

The steady-state analysis leaves such an equation out of the search, because it
holds no unknown (`analyze_ss_structure`: "it constrains nothing"). That is
right for an identity, such as an equation that reads `1 = 1` in the steady
state. It was wrong for a contradiction: with the equation `Ls = 1` and
`fixed: Ls: 0.7`, the search reported "✓ Converged" with `Ls` = 0.7.
An equation that still holds an unknown is not
looked at here; when the pins contradict it, the check of the set-aside
equations after the search finds it (HX-SS-TALL-RESOLVE).

The tolerance is the one the search applies to its own residuals, `ε`. An
expression that cannot be evaluated here (a function of the function file, a
name without a value) leaves its equation to the search.
"""
function _check_pinned_equations(eq_strings, known_params::NamedTuple, ss_spec,
                                 fixed_params_initial::NamedTuple,
                                 deferred_params::AbstractDict, which::AbstractString, ε::Real)
    ss_spec.use === nothing || return nothing
    vals = Dict{Symbol,Float64}()
    for nt in (known_params, fixed_params_initial, ss_spec.fixed_params, ss_spec.fixed),
        (k, v) in pairs(nt)
        v isa Real && isfinite(v) && (vals[k] = Float64(v))
    end
    for (p, var) in deferred_params
        haskey(ss_spec.fixed, var) && (vals[p] = Float64(ss_spec.fixed[var]))
    end
    lookup(name) = vals[name]
    for eq in eq_strings
        cs, signs = _equation_signs(eq)
        length(signs) == 1 || continue
        sides = try
            (_steady_form(Meta.parse(String(cs[1:signs[1]-1]))),
             _steady_form(Meta.parse(String(cs[signs[1]+1:end]))))
        catch
            continue
        end
        refs = Set{String}()
        foreach(side -> _collect_refs!(refs, side), sides)
        names = Symbol[Symbol(r) for r in refs if !haskey(_EXPR_CONSTANTS, Symbol(r))]
        all(n -> haskey(vals, n), names) || continue
        l, r = try
            (Float64(_eval_model_expr(sides[1], lookup)), Float64(_eval_model_expr(sides[2], lookup)))
        catch
            continue
        end
        (isfinite(l) && isfinite(r) && !(abs(l - r) < ε)) || continue
        pinned = sort!([n for n in names if haskey(ss_spec.fixed, n) || haskey(ss_spec.fixed_params, n)])
        pins = isempty(pinned) ? "its parameters" :
               join(("`$n` = $(vals[n])" for n in pinned), ", ")
        helix_error(:HX_PARSE_FIXED_CONTRADICTS; eq = strip(eq), which, pins, lhs = l, rhs = r)
    end
    return nothing
end

# Whether this process may read a model file written in the parser's internal
# form: the test suite and the corpus runners (see `build_model_from_yaml`).
_internal_layout_allowed() = get(ENV, "HELIX_INTERNAL_LAYOUT", "") == "1"

# A value that the file leaves empty: absent, `null`, or blank text.
_blank(x) = x === nothing || (x isa AbstractString && isempty(strip(x)))


"""
    _eval_fixed_expr(raw_value, context::Dict{Symbol,Float64}, entry_name) -> Float64

Evaluates a single `fixed:` block entry (either a numeric literal or a Julia
expression string) using `context` as the environment of already-known values.
"""
function _eval_fixed_expr(raw_value, context::Dict{Symbol,Float64}, entry_name)
    if raw_value isa Number
        return Float64(raw_value)
    end
    s = String(strip(String(raw_value)))
    # Exceptions propagate: the caller's multi-pass loop retries an entry
    # whose references are not yet resolved, and reports a genuine
    # evaluation failure (HX-PARSE-FIXED-EVAL) only once no pass makes
    # progress. Reporting here fired once per attempt (25 ERROR lines on a
    # 25-entry chain that then built fine).
    return _eval_expr_with_context(s, context)
end


"""
    _parse_ss_spec(spec_dict, params, model_varnames, steady_param_names;
                   yaml_dir = pwd(), label = :initial) -> SteadyStateSpec

Converts a YAML steady-state sub-dictionary into a `SteadyStateSpec`.

Supports expressions in `fixed:` entries (evaluated in dependency order via
multi-pass, with earlier entries and `params` available as context). Each
`fixed:` entry is routed by its name:
- a **model variable** (in `model_varnames`)            → `ss_spec.fixed`
- a **`STEADY()` parameter** (in `steady_param_names`)  → `ss_spec.fixed_params`
  (the param is then a concrete known: dropped from the LM, no `guesses:` entry
  needed; the value may be an expression over other `fixed:` entries / params,
  e.g. `α: "(r + δ)*K/mc"`)
- anything else                                         → intermediate
  calculation variable: contributes to the evaluation `context` but is not
  stored anywhere.

`guesses:` entries may include bounds in the form `"value, (lb, ub)"` (see
`_parse_guess_entry`).

A `use:` entry names a pre-computed steady state to verify and accept instead
of searching — `use: <location>` or `use: <location>, <initial|ending>` (the
selector picks an entry of a two-steady-state store; without it the store's
same-label entry is used). Relative locations resolve against the YAML file's
directory (`yaml_dir`); the stored path is absolute.
"""
function _parse_ss_spec(spec_dict, params, model_varnames::Set{Symbol},
                         steady_param_names::Set{Symbol};
                         yaml_dir::AbstractString = pwd(),
                         label::Symbol = :initial)
    # An empty `initial:` / `ending:` block parses as `nothing` in YAML (easy
    # to hit by removing a lone `use:` line) — treat as an empty spec rather
    # than crashing on `get(nothing, ...)`.
    spec_dict = something(spec_dict, Dict())
    # An empty `fixed:` / `guesses:` section parses as `nothing` in YAML —
    # treat it the same as an absent key.
    fixed_raw = something(get(spec_dict, "fixed",   Dict()), Dict())
    guess_raw = something(get(spec_dict, "guesses", Dict()), Dict())

    # Build context starting from all known params (all are concrete — no NaN).
    context = Dict{Symbol,Float64}(pairs(params))

    # Process fixed entries in dependency order via multi-pass evaluation.
    # YAML loads dicts without guaranteed order, so a single forward pass can
    # fail when entry B references entry A that hasn't been processed yet.
    # We keep retrying unresolved entries each round until all succeed or a
    # full round produces no progress (genuine cycle or missing reference).
    fixed_keys_list  = Symbol[];  fixed_vals_list  = Float64[]   # model variables
    fparam_keys_list = Symbol[];  fparam_vals_list = Float64[]   # pinned STEADY() params

    pending = collect(pairs(fixed_raw))   # (k_str, raw_val) pairs not yet resolved
    last_err = Dict{String, Any}()        # the exception each pending entry last raised
    while !isempty(pending)
        n_before = length(pending)
        still_pending = []
        for (k_str, raw_val) in pending
            k = Symbol(k_str)
            val = try
                _eval_fixed_expr(raw_val, context, k_str)
            catch e
                _is_expr_refusal(e) && rethrow()      # refused, not unresolved
                last_err[k_str] = e
                push!(still_pending, (k_str, raw_val))
                continue
            end
            context[k] = val
            if k in model_varnames
                push!(fixed_keys_list, k);  push!(fixed_vals_list, val)
            elseif k in steady_param_names
                push!(fparam_keys_list, k); push!(fparam_vals_list, val)
            end
        end
        pending = still_pending
        if length(pending) == n_before
            # No progress. An entry whose failure is NOT an unresolved name
            # (a domain error, a bad call) is a genuine evaluation failure
            # and is reported as such; otherwise the unresolved set is a
            # missing reference or a cycle.
            for (k_str, raw_val) in pending
                e = last_err[k_str]
                e isa UndefVarError && continue
                helix_error(:HX_PARSE_FIXED_EVAL; name = k_str,
                            expr = String(strip(String(raw_val))), err = e)
            end
            helix_error(:HX_PARSE_FIXED_CYCLE;
                        unresolved = join([k for (k, _) in pending], ", "),
                        available = join(sort(collect(keys(context))), ", "))
        end
    end

    fixed_keys = Tuple(fixed_keys_list)
    fixed_vals = Tuple(fixed_vals_list)
    fixed_nt   = NamedTuple{fixed_keys}(fixed_vals)
    fparam_nt  = NamedTuple{Tuple(fparam_keys_list)}(Tuple(fparam_vals_list))

    # Process guesses: extract value + bounds
    guess_keys_list = Symbol[]
    guess_vals_list = Float64[]
    lb_list         = Float64[]
    ub_list         = Float64[]

    for (k_str, raw_val) in guess_raw
        k            = Symbol(k_str)
        _blank(raw_val) && helix_error(:HX_PARSE_GUESS_SYNTAX; s = "$k_str:")
        guess, lb, ub = _parse_guess_entry(raw_val)
        _check_guess_bounds(k_str, guess, lb, ub)
        push!(guess_keys_list, k)
        push!(guess_vals_list, guess)
        push!(lb_list, lb)
        push!(ub_list, ub)
    end

    # A name under `fixed:` and under `guesses:` is held at its `fixed:` value
    # (Vasudeva, 2026-12-02: the guess is ignored, a message says so, and the
    # solve goes on).
    both = sort!([string(k) for k in guess_keys_list
                  if k in fixed_keys_list || k in fparam_keys_list])
    isempty(both) ||
        helix_info(:HX_PARSE_GUESS_FIXED; which = label,
                   names = join(("`$n`" for n in both), ", "))

    guess_keys = Tuple(guess_keys_list)
    guesses_nt = NamedTuple{guess_keys}(Tuple(guess_vals_list))
    lb_nt      = NamedTuple{guess_keys}(Tuple(lb_list))
    ub_nt      = NamedTuple{guess_keys}(Tuple(ub_list))

    # use: — a pre-computed steady state to verify and accept instead of
    # searching. Syntax: `use: <location>` or `use: <location>, <selector>`
    # where <selector> is `initial` or `ending` (for two-steady-state stores;
    # without it, the store's same-label entry is used). The location is
    # stored absolute (resolved against the YAML dir); suffix resolution
    # (`.helixss` / `.helix`) happens at load time in `_load_use_ss`.
    use_raw = get(spec_dict, "use", nothing)
    use = if use_raw === nothing
        nothing
    else
        s     = String(strip(String(use_raw)))
        parts = split(s, ","; limit = 2)
        loc   = String(strip(parts[1]))
        isempty(loc) &&
            helix_error(:HX_PARSE_USE_MALFORMED; issue = :empty)
        # No selector → this block's own label, stored explicitly: two blocks
        # that both read `use: X` must stay distinct specs (an all-NamedTuple
        # SteadyStateSpec is egal by content, and `ss_ending === ss_initial`
        # is how a transitory model is recognised).
        which = length(parts) == 2 ? Symbol(strip(parts[2])) : label
        which === nothing || which in (:initial, :ending) ||
            helix_error(:HX_PARSE_USE_MALFORMED; issue = :selector, which, s)
        # `use: saved` — the collection's steady state that fits this model's
        # shape (`_load_saved_ss`); kept as the keyword, not resolved as a
        # path. It always serves this block's own label.
        if loc == SAVED_USE
            length(parts) == 2 &&
                helix_error(:HX_PARSE_USE_MALFORMED; issue = :saved_selector, s)
            (SAVED_USE, label)
        else
            (isabspath(loc) ? loc : abspath(joinpath(yaml_dir, loc)), which)
        end
    end

    # A steady-state block is one of two things — never both: either the user
    # PROVIDES the steady state (`use:`), or Helix SEARCHES for one from their
    # `fixed:` pins and `guesses:`. Mixing them means the block is being
    # misunderstood, so error loudly rather than silently prefer one.
    if use !== nothing && (!isempty(fixed_raw) || !isempty(guess_raw))
        helix_error(:HX_PARSE_USE_EXCLUSIVE)
    end

    return SteadyStateSpec(fixed_nt, guesses_nt, lb_nt, ub_nt, fparam_nt, use)
end


# The steady-state pins and guesses the household grid check evaluates at:
# the initial spec's fixed variable
# values, its guesses, its pinned STEADY() parameters, and the guesses of the
# calibrated STEADY() parameters. Anything absent defaults to 1.0 there.
function _het_ref_values(ss_initial, unknown_params)
    out = Dict{Symbol,Float64}()
    for nt in (ss_initial.guesses, ss_initial.fixed, ss_initial.fixed_params), (k, v) in pairs(nt)
        v isa Real && isfinite(v) && (out[k] = Float64(v))
    end
    for (k, u) in pairs(unknown_params)
        g = u.guess
        g isa Real && isfinite(g) && !haskey(out, k) && (out[k] = Float64(g))
    end
    return out
end

"""
    _use_build_values(ss_initial, vars, steady, known_params) -> Dict{Symbol,Float64}

When the initial steady state is provided (`use:`), the values the build
reads in place of its pins and guesses: every variable of the provided point
and its STEADY() parameters (known parameters always come from the model
file). Empty when the initial steady state is searched. The store is the one
the solve will verify: the location, or for `use: saved` the collection's
entry chosen by the same shape rule (`_load_saved_ss`). An unreadable store
or one that fits nothing stops the build here, with the message the solve
would give.
"""
function _use_build_values(ss_initial, vars::Set{String}, steady::Set{String}, known_params)
    out = Dict{Symbol,Float64}()
    ss_initial.use === nothing && return out
    loc, which = ss_initial.use
    pl = if loc == SAVED_USE
        _load_saved_ss(vars, steady, known_params, :initial)
    else
        try
            _load_use_ss(loc, :initial, which)
        catch err
            helix_error(:HX_SS_USE_BADFILE; label = "initial", path = loc,
                        err = sprint(showerror, err))
        end
    end
    for (k, v) in pl.vars
        isfinite(v) && (out[k] = v)
    end
    for k in steady
        v = get(pl.params, Symbol(k), NaN)
        isfinite(v) && (out[Symbol(k)] = v)
    end
    return out
end

"""
    _with_provided_guesses(ss_spec, use_values, var_names) -> SteadyStateSpec

`ss_spec` with the provided point's variable values as its guesses, unbounded
(the bounds of an absent guess). Only the build reads them: a provided steady
state is verified, never searched.
"""
function _with_provided_guesses(ss_spec::SteadyStateSpec, use_values::AbstractDict,
                                var_names::Set{Symbol})
    ks = Tuple(sort!([k for k in keys(use_values) if k in var_names]))
    isempty(ks) && return ss_spec
    guesses = NamedTuple{ks}(Tuple(use_values[k] for k in ks))
    lbs     = NamedTuple{ks}(Tuple(-Inf for _ in ks))
    ubs     = NamedTuple{ks}(Tuple(Inf for _ in ks))
    return SteadyStateSpec(ss_spec.fixed, guesses, lbs, ubs, ss_spec.fixed_params, ss_spec.use)
end

"""
    _build_compile_known_params(known_params, ss_initial, ss_ending,
                                 deferred_params) -> NamedTuple

Returns the set of parameters whose value is **concrete at household-block
compile time** — the substitution set fed to Symbolics inside `compile_het_block`
so it can invert household FOCs against literal numbers rather than symbolic
placeholders.

Includes:
- All concrete YAML `value:` entries (everything already in `known_params`).
- **Status #3 — `STEADY()` pinned via `fixed:`:** any `STEADY()` parameter pinned
  to the **same** value in *both* the initial and ending SS `fixed:` blocks
  (i.e. present in `ss_initial.fixed_params` and `ss_ending.fixed_params` with
  the same numeric value).
- **Status #5 — `STEADY(var)` deferred over a pinned `var`:** any `STEADY(var)`
  parameter whose target variable is itself pinned to the **same** value in
  both SS `fixed:` blocks (i.e. `var` is in `ss_initial.fixed` and
  `ss_ending.fixed` with the same value). In that case the deferred param's
  SS value is literally `fixed[var]`, identical in every SS phase, so it can
  be substituted at compile time exactly like a Status #3 pin.

A `STEADY()` or `STEADY(var)` whose value differs between SS specs (e.g.
pinned-initial-but-not-ending, or pinned to different values across phases)
**cannot** be substituted literally at compile time — the compiled function is
shared between SS phases and the value would be ambiguous — so it stays
symbolic and reaches `compile_het_block` via the normal Symbolics-variable path.

The motivation is that Symbolics' simplifier can leak `gensym` intermediates
(e.g. `##318`) into the generated RuntimeGeneratedFunction body when a symbolic
parameter sits in a transcendental position such as a `^` exponent. Substituting
as much as possible at compile time minimizes the surface where this happens.
See also `_scan_symbolic_exponents` for the targeted warning.
"""
function _build_compile_known_params(known_params::NamedTuple,
                                      ss_initial::SteadyStateSpec,
                                      ss_ending::SteadyStateSpec,
                                      deferred_params::AbstractDict{Symbol,Symbol})::NamedTuple
    initial_fp = ss_initial.fixed_params
    ending_fp  = ss_ending === ss_initial ? initial_fp : ss_ending.fixed_params
    initial_fv = ss_initial.fixed                                               # pinned MODEL variables
    ending_fv  = ss_ending === ss_initial ? initial_fv : ss_ending.fixed

    pinned_keys = Symbol[]
    pinned_vals = Float64[]

    # Status #3: STEADY() pinned via `fixed:` in both specs to the same value.
    for k in keys(initial_fp)
        haskey(ending_fp, k) || continue
        initial_fp[k] == ending_fp[k] || continue
        push!(pinned_keys, k)
        push!(pinned_vals, Float64(initial_fp[k]))
    end

    # Status #5: STEADY(var) where `var` is itself a model variable pinned to
    # the same value in both SS specs. The deferred param then resolves to a
    # literal at every SS evaluation — identical compile-time semantics to
    # Status #3, so we substitute it the same way.
    for (p, v) in deferred_params
        haskey(initial_fv, v) || continue
        haskey(ending_fv,  v) || continue
        initial_fv[v] == ending_fv[v] || continue
        push!(pinned_keys, p)
        push!(pinned_vals, Float64(initial_fv[v]))
    end

    isempty(pinned_keys) && return known_params
    pinned_nt = NamedTuple{Tuple(pinned_keys)}(Tuple(pinned_vals))
    return merge(known_params, pinned_nt)
end


"""
    _scan_symbolic_exponents(het_block, unknown_params, deferred_params,
                              compile_known_params) -> nothing

Walks household-block equation strings (`policies[*].expression`, `constraints[*].expression`,
the envelope conditions on the state entries) and looks for occurrences of any `STEADY()` or
`STEADY(var)` parameter not in `compile_known_params` in the **exponent position** of a
`^` call. Emits a warning (HX-PARSE-SYM-EXP) for each equation where one is found.

Background — why this is checked at all:

The household block is compiled by handing each FOC to `Symbolics.solve_for`,
which inverts the equation algebraically for the FOC's unknown. Parameters
concrete at compile time (`compile_known_params`) are substituted as literal
numbers; everything else remains a symbolic `Symbolics.variable(...)`.

When a symbolic parameter appears as the **exponent** of `^`, e.g.
`λ * w * e = ω * n^ν` with `ν` symbolic, Symbolics' simplifier (engaged when
solving for `n`) takes a `log/exp` rewrite path. Under some combinations of
nested substitutions, the simplifier introduces fresh intermediate symbols
named via `gensym` (`##318`, `##412`, …) and — due to a rough edge in
Symbolics' simplifier ↔ codegen boundary — **fails to inline those
intermediates** before producing the final expression. `Symbolics.toexpr`
faithfully copies the gensym into a Julia AST, which then becomes the body of
a `@RuntimeGeneratedFunction` registered in the `Helix` module. At runtime
Julia looks up that gensym in `Helix`'s global scope, doesn't find it, and
throws `UndefVarError: ##NNN not defined in Helix`.

This is a known Symbolics issue that Helix cannot work around in generated
code; there is no exposed knob for forcing `let`-binding emission, and turning
off `simplify` would lose the algebraic simplifications we actually need.

Why a warning (not an error): the heuristic is conservative — there are
positions Symbolics happens to handle cleanly even with a symbolic exponent,
so a hard error would be too aggressive. But when it *does* fail, the runtime
error is opaque enough that you cannot diagnose it without reading Helix
internals; the warning here gives you the diagnosis up front.

Symbolic-but-not-risky positions (linear/multiplicative/additive use of the
same parameter elsewhere — `β * Va`, `ω * n`, `r * a`, `w * n * e`) are
**unaffected** and continue to compile cleanly. The check is narrowly targeted
at the `^` exponent slot.
"""
function _scan_symbolic_exponents(het_block::AbstractDict,
                                   unknown_params::AbstractDict,
                                   deferred_params::AbstractDict,
                                   compile_known_params::NamedTuple)
    # Risky-at-HH-compile params: any STEADY() / STEADY(var) parameter that did
    # NOT get substituted at compile time (i.e. is not in `compile_known_params`).
    # A STEADY(var) whose target `var` is pinned to the same value in both SS
    # specs IS in `compile_known_params` (per `_build_compile_known_params`), so
    # it gets safely subtracted off here — matching Status #3 / Status #5
    # equivalence.
    safe_keys     = Set{Symbol}(keys(compile_known_params))
    risky_params  = setdiff(union(Set{Symbol}(keys(unknown_params)),
                                   Set{Symbol}(keys(deferred_params))),
                            safe_keys)
    isempty(risky_params) && return nothing

    # Collect every household-block equation string (FOCs + constraints + env conds).
    eq_strs = String[]
    for entry in get(het_block, "policies", [])
        haskey(entry, "expression") && push!(eq_strs, String(entry["expression"]))
    end
    for entry in get(het_block, "constraints", [])
        haskey(entry, "expression") && push!(eq_strs, String(entry["expression"]))
    end
    for entry in _envelope_entries(het_block)
        push!(eq_strs, String(entry["expression"]))
    end

    # Self-contained AST walker — collect every Symbol appearing inside the
    # **second argument** of any `^` call (the exponent).
    function _collect_in_exponent!(expr, found::Set{Symbol})
        expr isa Expr || return
        if expr.head === :call && length(expr.args) == 3 && expr.args[1] === :^
            _collect_all_syms!(expr.args[3], found)
        end
        for a in expr.args
            _collect_in_exponent!(a, found)
        end
    end
    function _collect_all_syms!(expr, found::Set{Symbol})
        if expr isa Symbol
            push!(found, expr)
        elseif expr isa Expr
            for a in expr.args
                _collect_all_syms!(a, found)
            end
        end
    end

    for eq_str in eq_strs
        ast = try Meta.parse(strip(eq_str)) catch; continue end
        exponent_syms = Set{Symbol}()
        _collect_in_exponent!(ast, exponent_syms)
        offenders = sort(collect(intersect(exponent_syms, risky_params)))
        isempty(offenders) && continue

        offender_list = join(("`$(string(o))`" for o in offenders), ", ")
        # Shrunk to the registry template: the full
        # teaching text lives on the Errors page (means/do of HX-PARSE-SYM-EXP).
        helix_warn(:HX_PARSE_SYM_EXP; eq = strip(eq_str), list = offender_list)
    end
    return nothing
end


"""
    _classify_het_block(block_dict) -> :gridded | :gridless

Classifies a `heterogeneous_blocks:` entry and runs parse-time structural
checks.

Routing signal: an endogenous state ("ESV") declared with NO `grid:`
is gridless. A block is `:gridless` when it has ≥1 ESV and
ALL of them are gridless; `:gridded` otherwise (including blocks with no
states, which the RA validation downstream handles).

Checks (parse errors):
- **No gridded/gridless ESV mixing** within one block (v1.0).
- **Well-posedness** (uniform, all blocks with ESVs): every endogenous state
  carries exactly one envelope pair (`envelope_var:` + `envelope_condition:`)
  and no exogenous state carries one. (#FOCs = #choices holds by
  construction — each `policies:` entry names its choice.)

Further gridless guards (identity Π, `equilibrium_distribution` presence)
run where the transition matrix is actually built.
"""
function _classify_het_block(block_dict)
    bname  = string(get(block_dict, "agent_name", "?"))
    states = get(block_dict, "state_spec", [])
    _validate_envelope_pairs!(states, bname)
    endog  = [d for d in states if Symbol(get(d, "type", "")) === :endogenous]
    isempty(endog) && return :gridded
    has_grid(d) = haskey(d, "grid")
    n_gridless  = count(!has_grid, endog)
    if 0 < n_gridless < length(endog)
        helix_error(:HX_PARSE_MIXED_GRIDS; b = bname,
                    n_gridless, n = length(endog))
    end
    return n_gridless == length(endog) ? :gridless : :gridded
end

# Every endogenous state carries exactly one envelope pair (`envelope_var:` +
# `envelope_condition:`, the condition reading `<envelope_var> = <expr>`); no
# exogenous state carries one. This is the well-posedness of the unified
# Bellman accounting — one continuation derivative per state.
function _validate_envelope_pairs!(states, bname::AbstractString)
    for d in states
        st  = string(get(d, "state", "?"))
        typ = Symbol(get(d, "type", ""))
        has_ev = haskey(d, "envelope_var"); has_ec = haskey(d, "envelope_condition")
        if typ === :endogenous
            (has_ev && has_ec) ||
                helix_error(:HX_PARSE_WELLPOSED; b = "Agent '$bname'",
                            issue = (has_ev || has_ec) ? :half : :missing, s = st)
            ev = strip(string(d["envelope_var"]))
            ec = strip(string(d["envelope_condition"]))
            strip(first(split(ec, "="; limit = 2))) == ev ||
                helix_error(:HX_PARSE_WELLPOSED; b = "Agent '$bname'", issue = :form, s = st,
                            ev, got = ec)
        elseif has_ev || has_ec
            helix_error(:HX_PARSE_WELLPOSED; b = "Agent '$bname'", issue = :exog, s = st)
        end
    end
    return nothing
end

"""
    _envelope_entries(block_dict) -> Vector{Dict}

The block's envelope conditions in endogenous-state declaration order, one per
endogenous state, each as `Dict("envelope_var", "expression", "description")`
— the shape the compile paths consume. Assumes `_validate_envelope_pairs!`
has run (it runs in `_classify_het_block`, first thing for every block).
"""
function _envelope_entries(block_dict)
    out = Dict{Any,Any}[]
    for d in get(block_dict, "state_spec", [])
        Symbol(get(d, "type", "")) === :endogenous || continue
        push!(out, Dict{Any,Any}("envelope_var" => strip(string(d["envelope_var"])),
                                 "expression"   => strip(string(d["envelope_condition"])),
                                 "description"  => envelope_description(string(d["state"]))))
    end
    return out
end

"""
    _rewrite_symbols(ex, mapping) -> rewritten expression

AST-walk symbol rename/substitution for gridless-block expansion. Every
`Symbol` in `ex` found in `mapping` is replaced by its value (a per-state
`Symbol` for block-local variables, a `Float64` literal for state-vector
attributes). Lag/lead forms `v(-1)`/`v(+1)` are `Expr(:call, :v, ±1)`, so
renaming the call-head symbol carries the timing through unchanged.
Non-local call heads (user functions like `phi(...)`) are never in the
mapping and pass through untouched.
"""
_rewrite_symbols(ex::Symbol, mapping) = get(mapping, ex, ex)
_rewrite_symbols(ex::Expr, mapping) =
    Expr(ex.head, (_rewrite_symbols(a, mapping) for a in ex.args)...)
_rewrite_symbols(ex, mapping) = ex

# Call heads that are arithmetic/comparison operators, never time shifts:
# `-(2)` folds to a literal, but e.g. a hand-built `Expr(:call, :+, 1)` must
# not be read as "shift `+` forward".
const _SHIFT_OP_HEADS = Set{Symbol}([
    :+, :-, :*, :/, :^, ://, :÷, :%, :(==), :!=, :≠, :<, :<=, :≤, :>, :>=, :≥])

# `h(±n)` is a time shift iff `h` is a (time-varying) variable: not an
# operator, not frozen (params / state-vector attributes), and not a function
# a model may call (so `log(2)` stays a function call): the expression
# checker's arithmetic, comparisons and mathematical functions, Helix's own,
# and the model's function file. Nothing else can be called from a model file
# (b1c411d). Until 2026-10-31 any function of Base or of `Main` counted, so a
# variable named `div` or `inv`, or one the session had defined as a function,
# kept its timing when an envelope was shifted.
_is_fn_head(h::Symbol) =
    haskey(_EXPR_ARITH, h) || haskey(_EXPR_MATH, h) || h in _EXPR_COMPARE ||
    h in (:Σ, :STEADY, :HETERO) || _model_own_fn(h) !== nothing
_is_time_shift(ex::Expr, frozen::Set{Symbol}) =
    ex.head === :call && length(ex.args) == 2 && ex.args[1] isa Symbol &&
    ex.args[2] isa Integer && !(ex.args[1] in _SHIFT_OP_HEADS) &&
    !(ex.args[1] in frozen) && !_is_fn_head(ex.args[1])

"""
    _shift_time(ex, k, frozen) -> expression shifted k periods forward

Shifts every time-indexed symbol in `ex` by `k` periods: bare `v` → `v(+k)`,
`v(n)` → `v(n+k)` (collapsing to bare `v` at shift 0). Symbols in `frozen`
(parameters, state-vector attributes, the dim name) and numeric literals are
time-invariant; operator/function call heads are not shifted (their arguments
are). Foundation of the gridless envelope shift+substitute step: an envelope
condition holds at every t, so its +k shift is a valid equation.
"""
function _shift_time(ex::Symbol, k::Int, frozen::Set{Symbol})
    (ex in frozen || ex in _SHIFT_OP_HEADS) && return ex
    return k == 0 ? ex : Expr(:call, ex, k)
end
function _shift_time(ex::Expr, k::Int, frozen::Set{Symbol})
    if _is_time_shift(ex, frozen)
        h, n = ex.args[1], Int(ex.args[2]) + k
        return n == 0 ? h : Expr(:call, h, n)
    end
    ex.head === :call &&
        return Expr(:call, ex.args[1],
                    (_shift_time(a, k, frozen) for a in ex.args[2:end])...)
    return Expr(ex.head, (_shift_time(a, k, frozen) for a in ex.args)...)
end
_shift_time(ex, k::Int, frozen::Set{Symbol}) = ex   # literals, LineNumberNodes

"""
    _substitute_env_leads(ex, env_rhs, frozen) -> (rewritten, hit::Bool)

Replaces every envelope LEAD `V(n≥1)` in `ex` with the envelope's RHS shifted
forward n periods (`env_rhs :: Dict{Symbol,expr}`, RHS at time t). One pass —
the caller iterates until no envelope lead remains (cross-envelope chains) and
errors on non-convergence (recursive envelopes). Contemporaneous/lagged
envelope references are left alone: they are anchored by the envelope's own
live equation and carry no terminal-truncation hazard.

This is the terminal-anchor cure (diagnosed 2026-07-25): the split
FOC `price = V(+1)/(1+r(+1))` at t = T−1 references only the PADDED ending-SS
envelope constant — no live terminal state — producing one machine-zero kernel
direction per exog state. Substituting the shifted envelope turns the lag in
its flow term contemporaneous (e.g. `y(+1)/k`), keeping the terminal state
live: exactly the combined-Euler form a modeler writes by hand. Done deterministically HERE, at expansion time — never
delegated to MTK reduction, whose substitution choices are a performance
concern, not a correctness guarantee.
"""
function _substitute_env_leads(ex::Expr, env_rhs::Dict{Symbol,Any},
                               frozen::Set{Symbol})
    if _is_time_shift(ex, frozen) && haskey(env_rhs, ex.args[1]) && ex.args[2] >= 1
        return _shift_time(env_rhs[ex.args[1]], Int(ex.args[2]), frozen), true
    end
    hit  = false
    args = map(ex.args) do a
        a2, h = _substitute_env_leads(a, env_rhs, frozen)
        hit |= h
        a2
    end
    return Expr(ex.head, args...), hit
end
_substitute_env_leads(ex, env_rhs, frozen) = ex, false

# Canonical single-line stringification for minted equations. string(ex) of a
# parsed `lhs = rhs` bakes the parser's `begin #= none:N =# … end` RHS wrapper
# into the stored string; `_ast_to_sym` (SSAnalyzer) bails on `:block` heads,
# so a wrapped compound-LHS equation silently fails MTK conversion, unbalances
# the system, and collapses the ENTIRE SS reduction to the unreduced fallback
# (diagnosed 2026-07-28). Strip LineNumberNodes and unwrap
# single-expression blocks before stringifying.
function _strip_lineblocks(ex::Expr)
    if ex.head === :block
        real = [a for a in ex.args if !(a isa LineNumberNode)]
        length(real) == 1 && return _strip_lineblocks(real[1])
    end
    Expr(ex.head, (_strip_lineblocks(a) for a in ex.args
                   if !(a isa LineNumberNode))...)
end
_strip_lineblocks(ex) = ex
_flat_eq_str(ex) = string(_strip_lineblocks(ex))

# Any remaining envelope lead? (loop-termination test for the caller)
_has_env_lead(ex::Expr, envs, frozen) =
    (_is_time_shift(ex, frozen) && ex.args[1] in envs && ex.args[2] >= 1) ||
    any(a -> _has_env_lead(a, envs, frozen), ex.args)
_has_env_lead(ex, envs, frozen) = false

# Does `sym` occur live (bare or lagged — dated ≤ t) in `ex`? Terminal-anchor
# diagnostic: a substituted FOC with no live occurrence of its choice cannot
# pin the choice at t = T−1, where all leads are padded ending-SS constants.
_has_live_occurrence(ex::Symbol, sym::Symbol, frozen) = ex === sym
_has_live_occurrence(ex::Expr, sym::Symbol, frozen) =
    (_is_time_shift(ex, frozen) && ex.args[1] === sym) ? ex.args[2] <= 0 :
    any(a -> _has_live_occurrence(a, sym, frozen), ex.args)
_has_live_occurrence(ex, sym, frozen) = false

# Is a per-state equation copy identically `0 = 0` after the state's numeric
# attributes were substituted? Decided by a deterministic two-point identity
# test: evaluate lhs − rhs with every remaining symbol mapped to a fixed
# hash-derived value (two independent salts); only EXACT floating zeros count,
# so a literal-zero type gate (`(1 - 1.0)*b`) collapses the copy while any
# live symbol survives. Time-shifted variables `v(k)` take the value of `v`.
# Unknown function heads or domain errors bail to `nothing` → conservatively
# treated as non-vacuous (the copy is kept verbatim).
const _VACUITY_SALTS = (0x9e3779b97f4a7c15, 0x2545f4914f6cdd1d)
function _vacuous_eq(ex)
    ex = _strip_lineblocks(ex)   # Meta.parse wraps `=` RHS in a :block
    (ex isa Expr && ex.head === :(=)) || return false
    diff = Expr(:call, :-, ex.args[1], ex.args[2])
    for salt in _VACUITY_SALTS
        v = try
            _eval_at_test_point(diff, salt)
        catch
            nothing
        end
        (v isa Float64 && v == 0.0) || return false
    end
    return true
end

function _eval_at_test_point(ex, salt::UInt64)
    ex isa Number && return Float64(ex)
    if ex isa Symbol
        # Deterministic pseudo-draw in (0.5, ~1.79): positive, away from the
        # special values 0 and 1, stable across runs.
        return 0.5 + (hash((ex, 0), salt) % UInt64(4096)) / 3181.0
    end
    ex isa Expr || return nothing
    if ex.head === :call
        f = ex.args[1]
        if f isa Symbol && length(ex.args) == 2 && ex.args[2] isa Integer &&
           !(f in (:+, :-, :*, :/, :^, :log, :exp, :sqrt, :abs))
            # Time shift v(k): a DISTINCT unknown per (variable, date) — an
            # Euler like `R*λ = R*λ(+1)` is an equation, not an identity.
            return 0.5 + (hash((f, Int(ex.args[2])), salt) % UInt64(4096)) / 3181.0
        end
        args = Any[_eval_at_test_point(a, salt) for a in ex.args[2:end]]
        any(a -> a === nothing, args) && return nothing
        f === :+    && return sum(args)
        f === :-    && return length(args) == 1 ? -args[1] : args[1] - args[2]
        f === :*    && return prod(args)
        f === :/    && return args[1] / args[2]
        f === :^    && return args[1] ^ args[2]
        f === :log  && return log(args[1])
        f === :exp  && return exp(args[1])
        f === :sqrt && return sqrt(args[1])
        f === :abs  && return abs(args[1])
        return nothing
    end
    return nothing
end

"""
    _expand_gridless_block(block_dict, param_syms, param_context)
        -> (eq_dicts, endog_var_dicts, sigma_names, agent)

Compiles a gridless heterogeneous block (every ESV declared without a grid)
into per-state aggregate equations — the v1.0 "stack into the outer Newton"
backend. Pure dict→dict transform:
the returned entries are appended to `aggregate_block.equations` /
`.endogenous_vars` before ordinary parsing, so MTK reduction, SS assembly,
and the transition stack run unchanged and the block's Jacobian lands
entirely in the direct part.

Per exogenous state `s` (label `ℓ`):
- every block equation (definitions, constraints, policies, envelope conditions) is
  replicated with block-local symbols `v` renamed `v__ℓ` (lags/leads carry
  through) and state-vector attributes substituted by their per-state values;
- every block-local variable is minted as an endogenous aggregate var `v__ℓ`.

`Σ(expr)` aggregates become explicit weighted sums over the dim's
`equilibrium_distribution` weights: `name = Σ_s w_s * expr__s`, one in-system
equation per `aggregate_var`. The variable itself is declared by the file in
`aggregate_block.endogenous_vars` like every other aggregate-level variable
(the caller checks this); the user never sees which backend computes it.
`sigma_names` is the set of these `aggregate_var` names, and `agent` is the
block's `GridlessAgent` record for the results.

Provenance: each minted equation/variable carries a
`"[<block> · <label>]"` description prefix; `labels:` (dim-level, optional)
names the states, defaulting to `s1..sn`.

Multiple exogenous dims (2026-07-28): the block's state space is the
cartesian PRODUCT of its exog dims — labels compose with "_" (single dim
keeps its labels verbatim), per-state attributes come from the owning dim's
coordinate, and joint weights are the OUTER PRODUCT of the per-dim
`equilibrium_distribution`s (an independence convention; correlated joint
weights are expressed by bundling attributes on one dim and enumerating the
joint support). The joint Kronecker transition is identity iff every factor
is — checked per dim.

v1.0 restrictions enforced here (parse errors): identity transition matrix
per exog dim (dynamic transition matrices rejected — not evaluable at parse
time and not identity); attribute names unique across dims; equality
constraints only (no KKT in gridless blocks).
"""
function _expand_gridless_block(block_dict,
                                 param_syms::Set{Symbol},
                                 param_context::Dict{Symbol,Float64})
    bname  = string(get(block_dict, "agent_name", "gridless"))
    states = get(block_dict, "state_spec", [])
    endog_states = [d for d in states if Symbol(get(d, "type", "")) === :endogenous]
    exog_states  = [d for d in states if Symbol(get(d, "type", "")) === :exogenous]
    isempty(exog_states) &&
        helix_error(:HX_PARSE_GL_NOEXOG; b = bname)
    esv_names = Symbol[_parse_state_var_name(d["state"]) for d in endog_states]

    # ── Exogenous dims: reuse the standard dim builder per dim (validates
    # grids, transition, and the equilibrium_distribution regime logic
    # — identity Π REQUIRES the distribution, which is exactly the gridless
    # weight vector). MULTIPLE dims allowed (2026-07-28, user): the joint
    # state space is their cartesian product; joint weights are the OUTER
    # PRODUCT of per-dim equilibrium_distributions — an INDEPENDENCE
    # convention. Correlated weights across attributes are expressed by
    # bundling the attributes on ONE dim (named entries under `grid:`) and
    # enumerating the joint support explicitly — the strictly more general
    # form. The joint transition is the Kronecker product over dims, which is
    # identity iff EVERY factor is — so identity is checked per dim.
    dim_infos = map(exog_states) do dd
        dname = Symbol(_parse_state_var_name(dd["state"]))
        dim   = _build_dimension_from_yaml(dd, param_syms, param_context; gridless = true)
        n_d   = dim.n
        Π = try
            dim.trans_fn(NamedTuple(), NamedTuple())
        catch
            nothing
        end
        # A transition that cannot be evaluated at parse time is dynamic (a
        # function of aggregate variables) — and a genuinely dynamic Π is not
        # identity: agents mix, the ESV carries a real distribution, and the
        # model is the gridded problem. Rejected outright.
        Π === nothing &&
            helix_error(:HX_PARSE_GL_IDENTITY; issue = :dynamic, b = bname, d = dname)
        # EXACT identity required — not ≈. Any off-diagonal mass, however
        # small, means agents mix across states: within-state histories
        # diverge, the ESV acquires a genuine distribution, and the model is
        # the gridded problem. A near-identity Π is a DIFFERENT model (slow
        # mixing), not a numerical variant of this one.
        (Π isa AbstractMatrix && Π == LinearAlgebra.I(n_d)) ||
            helix_error(:HX_PARSE_GL_IDENTITY; issue = :not_identity, b = bname, d = dname)
        weights = dim.dist_eq
        (weights === nothing || length(weights) != n_d) &&
            helix_error(:HX_PARSE_GL_EQDIST; b = bname, d = dname, n = n_d)
        labels_raw = get(dd, "labels", ["s$i" for i in 1:n_d])
        length(labels_raw) == n_d ||
            helix_error(:HX_PARSE_GL_LABELS; issue = :count, b = bname, d = dname,
                        n_labels = length(labels_raw), n = n_d)
        labels = String[string(l) for l in labels_raw]
        all(Base.isidentifier, labels) ||
            helix_error(:HX_PARSE_GL_LABELS; issue = :invalid, b = bname, d = dname,
                        labels)
        length(unique(labels)) == length(labels) ||
            helix_error(:HX_PARSE_GL_LABELS; issue = :duplicate, b = bname, d = dname,
                        labels)
        (name = dname, n = n_d, weights = collect(Float64, weights),
         labels = labels, attrs = dim_attr_grids(dname, dim))
    end

    # Attribute names must be unique ACROSS dims — each becomes a per-state
    # numeric literal in the same expression namespace.
    attr_names = Set{Symbol}()
    for di in dim_infos, a in keys(di.attrs)
        a in attr_names &&
            helix_error(:HX_PARSE_GL_ATTR_CLASH; b = bname, a)
        push!(attr_names, a)
    end

    # ── Joint state space: cartesian product over the dims ───────────────────
    # Single dim keeps its labels verbatim (back-compat with every existing
    # gridless model); N > 1 composes labels with "_" (e.g. "C_young").
    ND = length(dim_infos)
    joint_states = map(vec(collect(CartesianIndices(Tuple(di.n for di in dim_infos))))) do idx
        parts = Tuple(idx)
        st_attrs = Dict{Symbol,Float64}()
        for k in 1:ND, (a, avec) in pairs(dim_infos[k].attrs)
            st_attrs[a] = Float64(avec[parts[k]])
        end
        (label  = join((dim_infos[k].labels[parts[k]] for k in 1:ND), "_"),
         weight = prod(dim_infos[k].weights[parts[k]] for k in 1:ND),
         attrs  = st_attrs)
    end
    length(unique(st.label for st in joint_states)) == length(joint_states) ||
        helix_error(:HX_PARSE_GL_LABELS; issue = :joint, b = bname)

    # ── Collect block-local symbols (renamed per state) ───────────────────────
    policies_l    = get(block_dict, "policies", [])
    constraints_l = get(block_dict, "constraints", [])
    env_conds_l   = _envelope_entries(block_dict)
    defs_l        = get(block_dict, "definitions", [])
    aggs_l        = get(block_dict, "aggregates", [])

    _def_lhs(d) = haskey(d, "defined_var") ? Symbol(d["defined_var"]) :
        let ex = Meta.parse(String(d["expression"]))
            ex isa Expr && ex.head === :(=) && ex.args[1] isa Symbol ||
                helix_error(:HX_PARSE_NEEDS_EQ; field = :definition,
                            b = bname, expr = d["expression"])
            ex.args[1]
        end

    choices = Symbol[Symbol(p["policy"]) for p in policies_l]
    mults   = Symbol[Symbol(c["multiplier"]) for c in constraints_l]
    envs    = Symbol[Symbol(e["envelope_var"]) for e in env_conds_l]
    defsyms = Symbol[_def_lhs(d) for d in defs_l]
    local_syms = union(Set(choices), Set(mults), Set(envs), Set(defsyms),
                       Set(esv_names))

    for c in constraints_l
        expr = String(c["expression"])
        (occursin(">=", expr) || occursin("<=", expr) || occursin("≥", expr) ||
         occursin("≤", expr)) &&
            helix_error(:HX_PARSE_GL_KKT; b = bname, expr = strip(expr))
    end

    # ── Envelope shift+substitute (terminal-anchor compile step) ──────────────
    # Envelope LEADS in block equations are replaced by the envelope RHS
    # shifted forward, at expansion time — see _substitute_env_leads. The
    # envelope conditions themselves stay live in-system equations (their t-dated states
    # anchor them; demotion-to-reporter is a post-launch optimization), so a
    # split-surface block compiles to the same system as the hand-written
    # combined-Euler form plus the envelope definition.
    frozen = union(param_syms, attr_names,
                   Set{Symbol}(di.name for di in dim_infos))
    env_rhs = Dict{Symbol,Any}()
    for e in env_conds_l
        ev = Symbol(e["envelope_var"])
        ex = Meta.parse(String(e["expression"]))
        (ex isa Expr && ex.head === :(=) && ex.args[1] === ev) ||
            helix_error(:HX_PARSE_GL_ENVELOPE; issue = :form, b = bname, ev,
                        got = strip(String(e["expression"])))
        rhs = ex.args[2]
        # Meta.parse wraps the RHS of `=` in a block with a LineNumberNode;
        # unwrap so substituted expressions stringify single-line.
        if rhs isa Expr && rhs.head === :block
            real = [a for a in rhs.args if !(a isa LineNumberNode)]
            length(real) == 1 ||
                helix_error(:HX_PARSE_GL_ENVELOPE; issue = :multi, b = bname, ev)
            rhs = real[1]
        end
        env_rhs[ev] = rhs
    end
    env_set = Set(keys(env_rhs))
    maxpass = length(env_rhs) + 1
    function _subst_expr(ex, where_)
        passes = 0
        while _has_env_lead(ex, env_set, frozen)
            passes += 1
            passes > maxpass &&
                helix_error(:HX_PARSE_GL_ENVELOPE; issue = :recursive, b = bname,
                            where = where_, n = maxpass)
            ex, _ = _substitute_env_leads(ex, env_rhs, frozen)
        end
        return ex
    end
    _substituted(entries, section) = map(entries) do e
        ex0 = Meta.parse(String(e["expression"]))
        ex  = _subst_expr(ex0, "$section '$(strip(String(e["expression"])))'")
        ex === ex0 ? e : merge(Dict{Any,Any}(e), Dict("expression" => _flat_eq_str(ex)))
    end
    defs_l        = _substituted(defs_l,        "definition")
    constraints_l = _substituted(constraints_l, "constraint")
    envlead_choices = Symbol[]
    policies_l    = map(policies_l) do p
        ex0 = Meta.parse(String(p["expression"]))
        _has_env_lead(ex0, env_set, frozen) || return p
        choice = Symbol(p["policy"])
        push!(envlead_choices, choice)
        ex = _subst_expr(ex0, "policy '$choice'")
        merge(Dict{Any,Any}(p), Dict("expression" => _flat_eq_str(ex)))
    end

    # Terminal-anchor diagnostic (block-wide): at t = T−1 every lead is a
    # padded ending-SS constant, so a choice whose FOC carries envelope leads
    # must occur live (bare/lagged) SOMEWHERE among the block's in-system
    # equations to pin its terminal value — but not necessarily in its own
    # FOC. Anchoring is a property of the stacked system, not of any single
    # equation: the budget constraint anchors a bond whose envelope
    # (Vb = λ(1+r)) carries no b(-1), while a capital-style envelope's flow
    # term (MPK·y/k(-1)) re-supplies a live k to the FOC itself under the
    # shift. Anchor candidates: definitions, constraints, all FOCs (post-
    # substitution), envelope equations (live in-system), and the block's
    # Σ-aggregates (in-system weighted sums). Numeric type-gating (e.g. is_R·b with
    # is_R = 0 in one state's copy) can defeat this parse-level heuristic;
    # such degeneracies surface downstream as MTK unbalance / underdetermined
    # SS, which fail loudly.
    if !isempty(envlead_choices)
        anchor_exprs = Any[Meta.parse(String(e["expression"]))
                           for e in vcat(defs_l, constraints_l, policies_l,
                                         env_conds_l)]
        for a in aggs_l
            ex = Meta.parse(String(a["expression"]))
            (ex isa Expr && ex.head === :(=) && ex.args[1] isa Symbol) &&
                push!(anchor_exprs, ex.args[2])
        end
        for choice in envlead_choices
            any(a -> _has_live_occurrence(a, choice, frozen), anchor_exprs) ||
                helix_warn(:HX_PARSE_GL_ANCHOR; b = bname, choice)
        end
    end

    # ── Mint per-state equations and variables ────────────────────────────────
    # Type-dependent constraint sets (active-set normalization, 2026-08-04):
    # a constraint copy that is identically `0 = 0` after the state's numeric
    # attributes were substituted is a constraint this state does not face —
    # its gradient is zero, it contributes nothing to any FOC, and its
    # multiplier is indeterminate. The canonical, allocation-invariant
    # resolution of constrained optimization is to pin that state's multiplier
    # to zero, so the vacuous row is replaced by `<multiplier>__ℓ = 0`. This
    # lets a block enter a restriction like `(1 - is_R)*b = 0` (multiplier μ)
    # in its raw form — TANK's market-access condition — with the same surface
    # as any other constraint. A vacuous POLICY copy has no such resolution
    # (nothing pins its choice; the model is underdetermined) and errors with
    # the constraint idiom as the suggested fix. Gridded blocks never enter
    # this path, so the EGM/KKT machinery is untouched.
    eq_dicts        = Dict{Any,Any}[]
    endog_var_dicts = Dict{Any,Any}[]
    seen_vars       = Set{Symbol}()
    n_vacuous       = Dict{Int,Int}()   # constraint index → # vacuous copies

    for st in joint_states
        mapping = Dict{Symbol,Any}(v => Symbol(string(v), "__", st.label)
                                   for v in local_syms)
        for (a, val) in st.attrs
            mapping[a] = val
        end
        prov = "[$bname · $(st.label)]"
        for (section, entries) in (("definition", defs_l), ("constraint", constraints_l),
                                   ("policy", policies_l), ("env_cond", env_conds_l))
            for (ei, e) in enumerate(entries)
                ex  = _rewrite_symbols(Meta.parse(String(e["expression"])), mapping)
                dsc = strip(string(prov, " ", get(e, "description", section)))
                if section == "constraint" && _vacuous_eq(ex)
                    n_vacuous[ei] = get(n_vacuous, ei, 0) + 1
                    mult = mapping[Symbol(e["multiplier"])]
                    push!(eq_dicts, Dict(
                        "expression"  => "$mult = 0",
                        "description" => strip(string(prov, " multiplier ",
                            e["multiplier"], " = 0 — constraint not faced in ",
                            "this state (", get(e, "description", "constraint"),
                            ")"))))
                    continue
                elseif section == "policy" && _vacuous_eq(ex)
                    helix_error(:HX_PARSE_GL_VACUOUS_FOC; b = bname,
                                choice = e["policy"], state = st.label)
                end
                push!(eq_dicts, Dict("expression" => _flat_eq_str(ex), "description" => dsc))
            end
        end
        for v in sort!(collect(local_syms))
            sv = mapping[v]
            sv in seen_vars && continue
            push!(seen_vars, sv)
            push!(endog_var_dicts,
                  Dict("variable" => string(sv), "description" => "$prov $v"))
        end
    end
    for (ei, n) in n_vacuous
        n == length(joint_states) &&
            helix_warn(:HX_PARSE_GL_VACUOUS_CON; b = bname,
                       expr = strip(String(constraints_l[ei]["expression"])),
                       mult = constraints_l[ei]["multiplier"])
    end

    # ── Σ-aggregates → explicit weighted sums ─────────────────────────────────
    # One in-system equation per `aggregate_var`; the variable is declared by
    # the file in `aggregate_block.endogenous_vars` (the caller checks).
    sigma_names = Set{Symbol}()
    for a in aggs_l
        haskey(a, "aggregate_var") ||
            helix_error(:HX_PARSE_AGG_MALFORMED; owner = "Gridless agent '$bname'",
                        issue = :missing_var)
        ex = Meta.parse(String(a["expression"]))
        (ex isa Expr && ex.head === :(=) && ex.args[1] isa Symbol &&
         ex.args[2] isa Expr && ex.args[2].head === :call &&
         ex.args[2].args[1] === :Σ && length(ex.args[2].args) == 2) ||
            helix_error(:HX_PARSE_AGG_MALFORMED; owner = "Gridless agent '$bname'",
                        issue = :malformed, expr = a["expression"])
        name, inner = ex.args[1], ex.args[2].args[2]
        name == Symbol(strip(String(a["aggregate_var"]))) ||
            helix_error(:HX_PARSE_AGG_MALFORMED; owner = "Gridless agent '$bname'",
                        issue = :name_mismatch, name = a["aggregate_var"], lhs = name)
        push!(sigma_names, name)
        terms = map(joint_states) do st
            mapping = Dict{Symbol,Any}(v => Symbol(string(v), "__", st.label)
                                       for v in local_syms)
            for (at, val) in st.attrs
                mapping[at] = val
            end
            :($(st.weight) * $(_rewrite_symbols(inner, mapping)))
        end
        rhs = length(terms) == 1 ? terms[1] : Expr(:call, :+, terms...)
        expr_str = string(Expr(:(=), name, rhs))
        push!(eq_dicts, Dict("expression"  => expr_str,
                             "description" => "[$bname] Σ-aggregate $name " *
                                              "(weights = equilibrium_distribution)"))
    end

    # The record of the types, for the results (GridlessAgent): the copies of
    # each variable are named Symbol(v, "__", label).
    agent = GridlessAgent(bname, Symbol.(esv_names),
                          Symbol[di.name for di in dim_infos],
                          String[st.label for st in joint_states],
                          Float64[st.weight for st in joint_states],
                          Dict{Symbol,Vector{Float64}}(
                              a => Float64[st.attrs[a] for st in joint_states]
                              for a in keys(joint_states[1].attrs)),
                          choices)

    return (eq_dicts        = eq_dicts,
            endog_var_dicts = endog_var_dicts,
            sigma_names     = sigma_names,
            agent           = agent)
end



"""
    _parse_bound(bound_str::AbstractString) -> Union{Float64, Symbol}

Parses the RHS of a complementarity constraint into a Float64 literal or
a Symbol (parameter name, e.g. `"borrow_cons"`).
"""
function _parse_bound(bound_str::AbstractString)
    parsed = tryparse(Float64, bound_str)
    !isnothing(parsed) && return parsed
    parsed_int = tryparse(Int, bound_str)
    !isnothing(parsed_int) && return Float64(parsed_int)
    return Symbol(bound_str)
end


"""
    parse_heterogeneous_block(het_block_yaml, heterogeneity) -> ParsedHetBlock

Parses the `heterogeneous_block` YAML sub-dictionary into a `ParsedHetBlock`.
"""
function parse_heterogeneous_block(het_block_yaml::Dict, heterogeneity::NamedTuple)
    endog_state_syms = [k for (k, d) in pairs(heterogeneity) if d.dim_type == :endogenous]
    # Equation-facing exogenous symbols are the ATTRIBUTES of each exogenous
    # dimension, not the dimension names. A single dim may bundle several (e.g. an
    # OLG age index carrying β, s, e); a plain dim contributes one attribute equal
    # to its own name (via dim_attr_grids' fallback). The dimension itself stays a
    # single transition unit — only its broadcast symbols fan out here, and they
    # key `exog_grids` and the EGM `exog_nt` consistently.
    exog_state_syms = Symbol[]
    for (k, d) in pairs(heterogeneity)
        d.dim_type == :exogenous || continue
        append!(exog_state_syms, keys(dim_attr_grids(k, d)))
    end

    isempty(endog_state_syms) &&
        helix_error(:HX_PARSE_HET_STRUCTURE; issue = :no_endog,
                    b = get(het_block_yaml, "agent_name", "Household"))
    N = length(endog_state_syms)
    # Not more than two endogenous states with a grid in this version. A third passed the parse and stopped inside the steady-state
    # solve of the agent's problem (HX-SS-BRANCH-NDIM).
    N <= 2 ||
        helix_error(:HX_PARSE_ENDOG_STATES; n = N,
                    b = get(het_block_yaml, "agent_name", "Household"),
                    states = join(("`$s`" for s in endog_state_syms), ", "))
    # Convention: ESV1 (the back-compat scalar fields) is the first endogenous
    # state in the YAML / NamedTuple iteration order. Multi-ESV models (N>1)
    # consume `endog_states` etc. directly.
    endog_state = endog_state_syms[1]

    policies_raw = get(het_block_yaml, "policies", [])
    isempty(policies_raw) &&
        helix_error(:HX_PARSE_HET_STRUCTURE; issue = :no_policies,
                    b = get(het_block_yaml, "agent_name", "Household"))
    policy_vars = [Symbol(p["policy"]) for p in policies_raw]
    focs        = [String(get(p, "expression", "")) for p in policies_raw]

    # Each endogenous state needs exactly one matching policy variable
    # (same name). Collect them in `endog_state_syms` order so downstream
    # multi-ESV code can index by ESV position.
    endog_policy_vars = Symbol[]
    for s in endog_state_syms
        matches = [v for v in policy_vars if v == s]
        length(matches) == 1 ||
            helix_error(:HX_PARSE_HET_STRUCTURE; issue = :policy_match,
                        b = get(het_block_yaml, "agent_name", "Household"),
                        s, n = length(matches), policy_vars)
        push!(endog_policy_vars, s)
    end
    endog_policy_var = endog_policy_vars[1]   # back-compat scalar

    # Envelope conditions ride on the state entries (`envelope_var:` +
    # `envelope_condition:` on every endogenous state); `_envelope_entries`
    # returns them in ESV order — env_conds[i] is the envelope condition for
    # ESV i. Constraints and envelopes are required for symbolic compilation
    # (the MTK `compile_het_block` path).
    env_conds = Tuple{Symbol, String}[(Symbol(e["envelope_var"]), String(e["expression"]))
                                      for e in _envelope_entries(het_block_yaml)]
    length(env_conds) == N ||
        helix_error(:HX_PARSE_WELLPOSED;
                    b = "Agent '$(get(het_block_yaml, "agent_name", "Household"))'",
                    issue = :count, n_endog = N, n_env = length(env_conds))
    env_var  = env_conds[1][1]    # back-compat scalar
    env_cond = env_conds[1][2]    # back-compat scalar

    constraints_raw = get(het_block_yaml, "constraints", [])
    eq_constraints   = Tuple{String, Symbol}[]
    comp_constraints = Tuple{String, Symbol, Any}[]

    for c in constraints_raw
        # `≥` reads as `>=`. An upper bound (`<=`, `≤`) is refused: until
        # 2026-11-29 it was read as a lower bound without a word.
        expr_str = replace(String(c["expression"]), "≥" => ">=")
        lag_sym  = Symbol(c["multiplier"])
        (occursin("<=", expr_str) || occursin("≤", expr_str)) &&
            helix_error(:HX_PARSE_CONSTRAINT_UPPER;
                        b = get(het_block_yaml, "agent_name", "Household"),
                        expr = strip(expr_str))
        if occursin(">=", expr_str)
            sep   = ">="
            parts = split(expr_str, sep; limit=2)
            # The policy of an endogenous state stands alone on the left. Both
            # rules stopped the build in the household compile before
            # (HX-BUILD-COMP-MALFORMED, HX-BUILD-COMP-NONESV); the file alone
            # decides them.
            lhs_str = strip(String(parts[1]))
            lhs_ast = try Meta.parse(lhs_str) catch; nothing end
            lhs_ast isa Symbol ||
                helix_error(:HX_PARSE_CONSTRAINT_FORM; issue = :lhs, lhs = lhs_str,
                            b = get(het_block_yaml, "agent_name", "Household"),
                            expr = strip(expr_str))
            lhs_ast in endog_policy_vars ||
                helix_error(:HX_BUILD_COMP_NONESV; k = length(comp_constraints) + 1,
                            v = lhs_ast, policies = endog_policy_vars,
                            expr = expr_str, mult = lag_sym)
            bound_val = _parse_bound(strip(String(parts[2])))
            push!(comp_constraints, (expr_str, lag_sym, bound_val))
        else
            # A strict inequality was read as an equation without `=`, and
            # stopped in the compile (HX-BUILD-EQ-MALFORMED).
            m_strict = match(r"[<>]", expr_str)
            m_strict === nothing ||
                helix_error(:HX_PARSE_CONSTRAINT_FORM; issue = :strict, op = m_strict.match,
                            b = get(het_block_yaml, "agent_name", "Household"),
                            expr = strip(expr_str))
            push!(eq_constraints, (expr_str, lag_sym))
        end
    end

    # Optional 'definitions:' block: in-system intermediate equations that enter the
    # EGM policy-solving system (NOT the post-policy `aux_vars` path). Same schema as
    # the other sections: each entry pairs an explicit `defined_var:` (the unknown
    # the equation introduces) with an `expression:`. The explicit `defined_var:`
    # (vs. an LHS convention) lets inseparable/transcendental definitions be expressed.
    definitions_raw = get(het_block_yaml, "definitions", [])
    definitions = Tuple{Symbol, String}[]
    for d in definitions_raw
        haskey(d, "defined_var") ||
            helix_error(:HX_PARSE_HET_STRUCTURE; issue = :defined_var,
                        b = get(het_block_yaml, "agent_name", "Household"))
        haskey(d, "expression") ||
            helix_error(:HX_PARSE_HET_STRUCTURE; issue = :expression,
                        b = get(het_block_yaml, "agent_name", "Household"),
                        name = d["defined_var"])
        push!(definitions, (Symbol(d["defined_var"]), String(d["expression"])))
    end

    # MTK-compiler vector fields. `endog_states` and `endog_policy_vars` are
    # length-N; `env_conds` is length-N (one per ESV). For N=1, all reduce to
    # length-1 vectors matching the back-compat scalar fields.
    endog_states = collect(endog_state_syms)

    # Reject `a(+k)` for any endogenous state `a`. Lead references to ESVs in
    # the household block are ambiguous (carry next-period policies into this
    # period? what condition would solve for them?) and unused by any current
    # model. Lead references to other variables (e.g. `Va(+1)` for envelope
    # expectations) are allowed and required.
    _reject_endog_state_leads(focs, eq_constraints, comp_constraints,
                                String[c for (_, c) in env_conds], endog_state_syms)

    # A lag or lead of a variable from outside the agent (an aggregate) was read
    # as the current period, without a message (students' final projects,
    # 2026-12-09). Refused until the agent's block carries the shift (Vasudeva,
    # 2026-12-11).
    _reject_aggregate_shifts(
        vcat(focs, String[s for (s, _) in eq_constraints],
             String[s for (s, _, _) in comp_constraints],
             String[c for (_, c) in env_conds], String[e for (_, e) in definitions]),
        Set{Symbol}(vcat(endog_state_syms, exog_state_syms, policy_vars,
                         Symbol[v for (v, _) in env_conds],
                         Symbol[m for (_, m) in eq_constraints],
                         Symbol[m for (_, m, _) in comp_constraints],
                         Symbol[v for (v, _) in definitions])),
        String(get(het_block_yaml, "agent_name", "Household")))

    return ParsedHetBlock(env_var, endog_state, exog_state_syms,
                          policy_vars, endog_policy_var,
                          eq_constraints, comp_constraints, focs, env_cond,
                          endog_states, endog_policy_vars, env_conds, definitions)
end


"""
    _reject_aggregate_shifts(eq_strs, own, agent) -> Nothing

Walks the equations of an agent on a grid and stops (HX-PARSE-AGENT-AGG-SHIFT)
at the first lag or lead `X(±k)` of a name that is not the agent's own (`own`:
its states, policies, multipliers, envelope variables and defined variables).
Such a name is an aggregate variable, which the agent's block reads at the
current period only; the shift was dropped without a message before. The
agent's own names have their own rules (`a(-1)`, `Va(+1)`, HX-PARSE-ESV-LEAD).
"""
function _reject_aggregate_shifts(eq_strs::Vector{String}, own::Set{Symbol},
                                    agent::AbstractString)
    function walk(expr, eq_str)
        expr isa Expr || return
        if expr.head == :call && length(expr.args) == 2 &&
                expr.args[1] isa Symbol && expr.args[2] isa Integer &&
                expr.args[2] != 0 && !(expr.args[1] in own)
            k = expr.args[2]; s = expr.args[1]
            helix_error(:HX_PARSE_AGENT_AGG_SHIFT; eq = eq_str, b = agent, s,
                        ref  = k > 0 ? "$(s)(+$(k))" : "$(s)($(k))",
                        kind = k > 0 ? :lead : :lag,
                        aux  = string(s, k > 0 ? "F" : "L"))
        end
        foreach(a -> walk(a, eq_str), expr.args)
    end
    for eq_str in eq_strs
        isempty(eq_str) && continue
        for part in split(eq_str, r"<=|>=|="; limit = 2)
            ast = try Meta.parse(strip(String(part))) catch; continue end
            walk(ast, eq_str)
        end
    end
    return nothing
end


"""
    _reject_endog_state_leads(focs, eq_constraints, comp_constraints, env_conds,
                                endog_state_syms) -> Nothing

Walks every household-block equation string (the envelope condition of every
endogenous state included) and throws if any lead reference
`a(+k)` (k > 0) to an endogenous state appears. Other lead references (e.g.
`Va(+1)`) are untouched.
"""
function _reject_endog_state_leads(focs::Vector{String},
                                     eq_constraints::Vector{Tuple{String,Symbol}},
                                     comp_constraints::Vector{Tuple{String,Symbol,Any}},
                                     env_conds::Vector{String},
                                     endog_state_syms::AbstractVector{Symbol})
    state_set = Set{Symbol}(endog_state_syms)

    function walk(expr, eq_label)
        expr isa Expr || return
        if expr.head == :call && length(expr.args) == 2 &&
                expr.args[1] isa Symbol && expr.args[2] isa Integer &&
                expr.args[2] > 0 && expr.args[1] in state_set
            helix_error(:HX_PARSE_ESV_LEAD; eq = eq_label,
                        ref = "$(expr.args[1])(+$(expr.args[2]))",
                        s = expr.args[1])
        end
        for a in expr.args
            walk(a, eq_label)
        end
    end

    function walk_str(eq_str)
        isempty(eq_str) && return
        for part in split(eq_str, "="; limit = 2)
            try walk(Meta.parse(strip(String(part))), eq_str) catch e
                rethrow(e)
            end
        end
    end

    foreach(walk_str, focs)
    foreach(((s, _),)   -> walk_str(s), eq_constraints)
    foreach(((s, _, _),) -> walk_str(s), comp_constraints)
    foreach(walk_str, env_conds)
    return nothing
end
