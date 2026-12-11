# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# AgentsSchema.jl — the agents-in-markets (AIM) lowering front-end.
#
# A model written in the AIM layout is lowered, dict → dict, to the legacy
# layout before the parser runs. A legacy dict passes through unchanged.
#
# The two layouts share ONE vocabulary (2026-09-18): inside a
# block or an agent the keys are identical — `agent_name`, `state_spec:` with
# `state`/`type`/`grid`/`transition`/`process`/`envelope_var`/
# `envelope_condition`, `policies:`/`policy`, `constraints:`/`multiplier`,
# `definitions:`/`defined_var`, `aggregates:`/`aggregate_var`. They differ
# only in shape: the legacy layout declares every aggregate-level variable up
# front (`aggregate_block.endogenous_vars`) and lists the equations flat; the
# AIM layout introduces each variable where it is determined (an agent's entry
# or a market) and never declares it separately.
#
# Detection: AIM iff `agents:` is a top-level key. Mixing the two layouts in
# one file is an error (HX-PARSE-SCHEMA-MIXED).
#
# Lowering:
#   agents[]  representative (no exogenous state, no grid) → one endogenous
#             variable + one equation per entry, in the order policies,
#             constraints, envelope conditions (from `state_spec:`),
#             definitions;
#             heterogeneous (an exogenous state or a `grid:`) →
#             heterogeneous_blocks[] entry, passed through verbatim after
#             validation; its `aggregates:` declare their `aggregate_var`
#             in aggregate_block.endogenous_vars (every aggregate is an
#             in-system variable). The aggregate variables
#             are appended AFTER the representative entries and the markets,
#             which is where the parser has always placed them; variable
#             order is load-bearing for the reduction fixtures.
#   markets[] → one equation + one endogenous var (`clearing_var`) each.
#   calibration parameters → parameters; steady_states → steady_states.
#   exogenous_vars (top level) → aggregate_block.exogenous_vars.
#   name, function_file, solution pass through.
#
# Checks (dict level, before hand-off): double determination
# (HX-PARSE-DECLARED-TWICE), inequality on a representative agent
# (HX-PARSE-INEQ-REP), market without a clearing variable
# (HX-PARSE-MARKET-NOVAR), unknown/missing keys (HX-PARSE-SCHEMA-KEY), the
# envelope pair on every endogenous state (HX-PARSE-WELLPOSED), and an
# advisory for symbols used but determined nowhere (HX-PARSE-UNDETERMINED).
# Squareness of the representative system holds by construction — every entry
# determines exactly one variable and contributes exactly one equation.

const _AGENTS_TOP_KEYS = ("name", "function_file", "agents", "markets",
                          "calibration", "exogenous_vars", "solution")
const _LEGACY_TOP_KEYS = ("parameters", "aggregate_block", "heterogeneous_blocks",
                          "steady_states")
const _AGENT_KEYS      = ("agent_name", "description", "state_spec", "policies",
                          "constraints", "definitions", "aggregates", "entry")
# (section, its variable field) — the same names in both layouts
const _AGENT_SECTIONS  = (("policies",    "policy"),
                          ("constraints", "multiplier"),
                          ("definitions", "defined_var"))
const _ENTRY_KEYS      = ("description", "expression")
const _MARKET_KEYS     = ("description", "clearing_var", "expression")
const _CALIBRATION_KEYS = ("parameters", "steady_states")
const _SHOCK_KEYS      = ("description", "variable", "path")
# A state entry of a heterogeneous agent (every legacy dimension key is kept).
const _STATE_KEYS      = ("description", "state", "type", "grid", "transition",
                          "process", "labels", "equilibrium_distribution",
                          "envelope_var", "envelope_condition")
# A block of the legacy layout: the keys of a heterogeneous agent.
const _LEGACY_BLOCK_KEYS = ("agent_name", "description", "state_spec", "policies",
                            "constraints", "definitions", "aggregates", "entry")
# State keys that Helix no longer reads: entry is stated once, in the block's
# `entry:` section (composable heterogeneity, 2026-11-15).
const _MOVED_STATE_KEYS = ("entry_exog", "entry_endog")
# A state entry of a representative agent: the state and its envelope, nothing
# to discretize.
const _REP_STATE_KEYS  = ("description", "state", "type", "envelope_var", "envelope_condition")

# The keys of the sections that both layouts share, checked on the lowered model
# (`_check_model_keys`; Vasudeva, 2026-11-29: until then a
# misspelled key there, such as `guesess:` or `ss_slover:`, was dropped silently).
const _MODEL_TOP_KEYS     = ("name", "function_file", "parameters", "aggregate_block",
                             "heterogeneous_blocks", "steady_states", "solution")
const _SOLUTION_KEYS      = ("method", "solver", "ss_solver", "order",
                             "computational_params", "ss_reduction",
                             "transition_reduction", "vfi_acceleration",
                             "ordered_backward", "jbi_mode", "jbi_fd_h")
const _COMP_PARAM_KEYS    = ("param", "value", "description")
const _COMP_PARAM_NAMES   = ("T", "ε")
const _PARAMETER_KEYS     = ("param", "value", "description")
const _SS_SECTION_KEYS    = ("initial", "ending")
const _SS_SPEC_KEYS       = ("fixed", "guesses", "use")
const _AGG_BLOCK_KEYS     = ("endogenous_vars", "exogenous_vars", "equations")
const _AGG_VAR_KEYS       = ("variable", "description")
const _AGG_EQ_KEYS        = ("expression", "description")

"""
    is_agents_schema(yaml) -> Bool

True iff the loaded YAML dict is written in the agents-in-markets layout
(has a top-level `agents:` key).
"""
is_agents_schema(yaml) = yaml isa AbstractDict && haskey(yaml, "agents")

_desc(e) = String(get(e, "description", ""))
_S(x) = String(strip(string(x)))

function _check_keys(d::AbstractDict, allowed, where::AbstractString)
    unknown = [String(string(k)) for k in keys(d) if !(String(string(k)) in allowed)]
    isempty(unknown) ||
        helix_error(:HX_PARSE_SCHEMA_KEY; issue = :unknown, where,
                    keys = join(("`$k`" for k in sort(unknown)), ", "),
                    allowed = join(("`$k`" for k in allowed), ", "))
    return nothing
end

# Each entry of a list section: a map with keys from `allowed`. A section that is
# absent or empty passes; a section of another shape is left to the parser's own
# message for it.
function _check_entry_keys(section, allowed, where::AbstractString)
    section isa AbstractVector || return nothing
    for (i, e) in enumerate(section)
        e isa AbstractDict && _check_keys(e, allowed, "$where entry $i")
    end
    return nothing
end

"""
    _check_model_keys(yaml)

The keys of the sections that both layouts share, on the lowered model: the top
level, `solution:` and its `computational_params:`, `parameters:`,
`steady_states:` with its `initial:` and `ending:`, the aggregate block, and the
entry lists of each heterogeneous block. An unknown key stops the build with
HX-PARSE-SCHEMA-KEY, which names the key and lists the keys allowed there. The
agents and the markets of the agents layout are checked by `lower_model_yaml`,
and the states of a block by `_check_legacy_block_keys`.
"""
function _check_model_keys(yaml::AbstractDict)
    _check_keys(yaml, _MODEL_TOP_KEYS, "the top level")

    sol = get(yaml, "solution", nothing)
    if sol isa AbstractDict
        _check_keys(sol, _SOLUTION_KEYS, "`solution:`")
        cps = get(sol, "computational_params", nothing)
        _check_entry_keys(cps, _COMP_PARAM_KEYS, "`computational_params:`")
        if cps isa AbstractVector
            for (i, cp) in enumerate(cps)
                (cp isa AbstractDict && haskey(cp, "param")) || continue
                name = _S(cp["param"])
                name in _COMP_PARAM_NAMES ||
                    helix_error(:HX_PARSE_SCHEMA_KEY; issue = :comp_param, name,
                                where = "`computational_params:` entry $i",
                                allowed = join(("`$k`" for k in _COMP_PARAM_NAMES), ", "))
            end
        end
    end

    _check_entry_keys(get(yaml, "parameters", nothing), _PARAMETER_KEYS, "`parameters:`")

    ss = get(yaml, "steady_states", nothing)
    if ss isa AbstractDict
        _check_keys(ss, _SS_SECTION_KEYS, "`steady_states:`")
        for label in _SS_SECTION_KEYS
            spec = get(ss, label, nothing)
            spec isa AbstractDict &&
                _check_keys(spec, _SS_SPEC_KEYS, "`steady_states:` `$label:`")
        end
    end

    agg = get(yaml, "aggregate_block", nothing)
    if agg isa AbstractDict
        _check_keys(agg, _AGG_BLOCK_KEYS, "`aggregate_block:`")
        _check_entry_keys(get(agg, "endogenous_vars", nothing), _AGG_VAR_KEYS, "`endogenous_vars:`")
        _check_entry_keys(get(agg, "exogenous_vars", nothing),  _SHOCK_KEYS,   "`exogenous_vars:`")
        _check_entry_keys(get(agg, "equations", nothing),       _AGG_EQ_KEYS,  "`equations:`")
    end

    blocks = get(yaml, "heterogeneous_blocks", nothing)
    if blocks isa AbstractVector
        for (i, b) in enumerate(blocks)
            b isa AbstractDict || continue
            where_b = "block '$(get(b, "agent_name", i))'"
            for (section, vfield) in (_AGENT_SECTIONS..., ("aggregates", "aggregate_var"))
                _check_entry_keys(get(b, section, nothing), (vfield, _ENTRY_KEYS...),
                                  "$where_b `$section:`")
            end
        end
    end
    return nothing
end

# The names of Helix's computational parameters. The parser puts them in the set of
# parameter names, so a VARIABLE with one of them is never collected as an input
# of an agent's problem, and the compiled problem then fails at every evaluation
# (found 2026-10-31). A model parameter with one of these names is fine.
const _RESERVED_VARIABLE_NAMES = ("T", "ε", "dx", "n_v")

"""
    _check_reserved_names(yaml)

Stops with HX-PARSE-RESERVED-NAME when a variable of the lowered model is named
`T`, `ε`, `dx` or `n_v`: an aggregate variable, an exogenous variable,
or a state, policy, multiplier, envelope variable, definition
or aggregate of a heterogeneous block.
"""
function _check_reserved_names(yaml::AbstractDict)
    function chk(name, where)
        n = _S(name)
        # a state is written with its timing, as in `a(-1)`
        n = _S(replace(n, r"\(.*\)$" => ""))
        n in _RESERVED_VARIABLE_NAMES &&
            helix_error(:HX_PARSE_RESERVED_NAME; name = n, where)
        return nothing
    end
    function chk_list(section, field, where)
        section isa AbstractVector || return nothing
        for e in section
            e isa AbstractDict && haskey(e, field) && chk(e[field], where)
        end
        return nothing
    end
    agg = get(yaml, "aggregate_block", nothing)
    if agg isa AbstractDict
        chk_list(get(agg, "endogenous_vars", nothing), "variable", "`endogenous_vars:`")
        chk_list(get(agg, "exogenous_vars", nothing),  "variable", "`exogenous_vars:`")
    end
    blocks = get(yaml, "heterogeneous_blocks", nothing)
    if blocks isa AbstractVector
        for (i, b) in enumerate(blocks)
            b isa AbstractDict || continue
            where_b = "Block '$(get(b, "agent_name", i))'"
            for (section, field) in (_AGENT_SECTIONS..., ("aggregates", "aggregate_var"),
                                     ("state_spec", "state"), ("state_spec", "envelope_var"))
                chk_list(get(b, section, nothing), field, where_b)
            end
        end
    end
    return nothing
end

# A state that still gives a per-dimension entry field: point to the `entry:` section.
function _check_moved_state_keys(s::AbstractDict)
    for key in _MOVED_STATE_KEYS
        haskey(s, key) &&
            helix_error(:HX_PARSE_ENTRY; issue = :moved, key,
                        d = _S(get(s, "state", "?")))
    end
    return nothing
end

"""
    _check_legacy_block_keys(block, i)

The keys of one `heterogeneous_blocks:` entry and of each of its states, checked as
the agents layout checks an agent's (HX-PARSE-SCHEMA-KEY; DECIDED, Vasudeva,
2026-11-15). A state that still gives `entry_exog` or `entry_endog` stops with a
pointer to the block's `entry:` section (HX-PARSE-ENTRY, `moved`).
"""
function _check_legacy_block_keys(block, i::Int)
    block isa AbstractDict ||
        helix_error(:HX_PARSE_SCHEMA_KEY; issue = :not_map, where = "`heterogeneous_blocks:` entry $i")
    where_b = "block '$(get(block, "agent_name", i))'"
    _check_keys(block, _LEGACY_BLOCK_KEYS, where_b)
    for (k, st) in enumerate(_as_list(get(block, "state_spec", nothing), "$where_b `state_spec:`"))
        where_s = "$where_b, `state_spec:` entry $k"
        st isa AbstractDict || helix_error(:HX_PARSE_SCHEMA_KEY; issue = :not_map, where = where_s)
        _check_moved_state_keys(st)
        _check_keys(st, _STATE_KEYS, where_s)
    end
    return nothing
end

function _require(e::AbstractDict, key::AbstractString, where::AbstractString)
    haskey(e, key) ||
        helix_error(:HX_PARSE_SCHEMA_KEY; issue = :missing, where, key)
    return _S(e[key])
end

# The variable and the equation of one entry (of an agent's list, or a market).
# An entry that has one of the two and not the other stops here, and the message
# names the one it has (HX-PARSE-ENTRY-HALF; Vasudeva, 2026-12-05). Before, a
# variable without an equation was reported as "`` is not an equation", and an
# equation without a variable as a name that is not declared. An empty field and
# a field that is not written are the same case.
function _var_and_expr(e::AbstractDict, vfield::AbstractString, where::AbstractString)
    txt(k) = (v = get(e, k, nothing); v === nothing ? "" : _S(v))
    var = txt(vfield); expr = txt("expression")
    if isempty(var) != isempty(expr)
        helix_error(:HX_PARSE_ENTRY_HALF; where = uppercasefirst(where),
                    issue = isempty(expr) ? :no_equation : :no_variable,
                    var, expr, field = vfield)
    elseif isempty(var) && haskey(e, vfield) && haskey(e, "expression")
        helix_error(:HX_PARSE_ENTRY_HALF; where = uppercasefirst(where),
                    issue = :neither, var, expr, field = vfield)
    end
    return (_require(e, vfield, where), _require(e, "expression", where))
end

function _as_list(x, where::AbstractString)
    x === nothing && return Any[]
    x isa AbstractVector ||
        helix_error(:HX_PARSE_SCHEMA_KEY; issue = :not_list, where, got = typeof(x))
    return collect(x)
end

_lhs_of(expr::AbstractString) = String(strip(first(split(expr, "="; limit = 2))))

# Every entry is one determined variable; `owners` remembers where each name
# was determined so the second declaration can name the first.
function _claim!(owners::Dict{String,String}, name::AbstractString, where::AbstractString)
    n = String(name)
    haskey(owners, n) &&
        helix_error(:HX_PARSE_DECLARED_TWICE; name = n, first = owners[n], second = where)
    owners[n] = String(where)
    return n
end

"""
    envelope_description(state) -> String

The minted description of an envelope variable: the envelope condition
carries no `description:` of its own (the state entry already describes the
state), so the variable's plot label is minted here. It labels the VARIABLE
(∂V/∂state), which is what appears in a figure legend, not the condition.
"""
envelope_description(state::AbstractString) = "Envelope variable w.r.t. $(strip(state))"

# ── States ──────────────────────────────────────────────────────────────────
# Validates one `state_spec:` entry and returns (state, type, has_grid).
# An endogenous state carries exactly one envelope pair (`envelope_var:` +
# `envelope_condition:`, the condition reading `<envelope_var> = <expr>`); an
# exogenous state carries none. The grid keys must match the type.
function _check_state(s, where::AbstractString, allowed)
    s isa AbstractDict ||
        helix_error(:HX_PARSE_SCHEMA_KEY; issue = :not_map, where)
    _check_moved_state_keys(s)
    _check_keys(s, allowed, where)
    st  = _require(s, "state", where)
    typ = _require(s, "type", where)
    typ in ("endogenous", "exogenous") ||
        helix_error(:HX_PARSE_DIM_TYPE; got = typ, d = st)
    # Which of `grid:`, `transition:` and `process:` a state takes is checked
    # where the state is built (`_build_dimension_from_yaml`).
    has_g = haskey(s, "grid")
    has_ev = haskey(s, "envelope_var"); has_ec = haskey(s, "envelope_condition")
    if typ == "endogenous"
        (has_ev && has_ec) ||
            helix_error(:HX_PARSE_WELLPOSED; b = uppercasefirst(where),
                        issue = (has_ev || has_ec) ? :half : :missing, s = st)
        ev = _S(s["envelope_var"]); ec = _S(s["envelope_condition"])
        _lhs_of(ec) == ev ||
            helix_error(:HX_PARSE_WELLPOSED; b = uppercasefirst(where), issue = :form, s = st, ev, got = ec)
    else
        (has_ev || has_ec) &&
            helix_error(:HX_PARSE_WELLPOSED; b = uppercasefirst(where), issue = :exog, s = st)
    end
    return (state = st, type = typ, has_grid = has_g)
end

# ── One agent ───────────────────────────────────────────────────────────────
# Representative: appends to `endog`/`eqs`. Heterogeneous: returns the legacy
# block dict and appends its aggregate variables to `agg_vars`.
function _lower_agent!(agent, i::Int, endog, eqs, agg_vars, owners,
                       rep_exprs::Vector{Tuple{String,String}},
                       het_own::Dict{String,Tuple{String,String}} = Dict{String,Tuple{String,String}}(),
                       het_exprs::Vector{NTuple{3,String}} = NTuple{3,String}[],
                       own_by_agent::Dict{String,Set{String}} = Dict{String,Set{String}}())
    agent isa AbstractDict ||
        helix_error(:HX_PARSE_SCHEMA_KEY; issue = :not_map, where = "agents entry $i")
    # Every agent has a name (Vasudeva, 2026-12-02): the messages and the
    # results say which agent an equation or a variable belongs to.
    aname = _S(something(get(agent, "agent_name", nothing), ""))
    isempty(aname) && helix_error(:HX_PARSE_AGENT_NAME; issue = :missing, i)
    where_a = "agent '$aname'"
    _check_keys(agent, _AGENT_KEYS, where_a)

    # Representative or heterogeneous is read off the states: an exogenous
    # state or a grid makes a distribution to track; a representative agent's
    # states are its own lagged choices and carry only the envelope pair.
    states = _as_list(get(agent, "state_spec", nothing), "$where_a `state_spec:`")
    kinds  = [let where_s = "$where_a, `state_spec:` entry $k"
                  s isa AbstractDict || helix_error(:HX_PARSE_SCHEMA_KEY; issue = :not_map, where = where_s)
                  typ = String(string(get(s, "type", "")))
                  (typ == "exogenous" || haskey(s, "grid") || haskey(s, "transition") ||
                   haskey(s, "process"))
              end for (k, s) in enumerate(states)]
    is_het = any(kinds)

    if !is_het
        haskey(agent, "aggregates") &&
            helix_error(:HX_PARSE_SCHEMA_KEY; issue = :rep_aggregates, where = where_a)
        # No distribution, so no entrants (composable heterogeneity).
        haskey(agent, "entry") &&
            helix_error(:HX_PARSE_ENTRY; issue = :rep, b = aname)
        env_entries = Tuple{String,String,String}[]   # (var, condition, description)
        for (k, s) in enumerate(states)
            where_s = "$where_a, `state_spec:` entry $k"
            info = _check_state(s, where_s, _REP_STATE_KEYS)
            push!(env_entries, (_S(s["envelope_var"]), _S(s["envelope_condition"]),
                                envelope_description(info.state)))
        end
        # Emission order: policies, constraints, envelope conditions,
        # definitions (the legacy parser's declaration order is load-bearing).
        for (sec, vfield) in _AGENT_SECTIONS
            for (j, e) in enumerate(_as_list(get(agent, sec, nothing), "$where_a `$sec:`"))
                where_e = "$where_a, `$sec:` entry $j"
                _check_keys(e, (vfield, _ENTRY_KEYS...), where_e)
                var, expr = _var_and_expr(e, vfield, where_e)
                if sec == "constraints" && occursin(r"(>=|<=|[<>])", expr)
                    helix_error(:HX_PARSE_INEQ_REP; where = where_e, expr, mult = var)
                end
                _check_equation(expr, where_e)
                _claim!(owners, var, where_e)
                push!(endog, Dict{Any,Any}("variable" => var, "description" => _desc(e)))
                push!(eqs,   Dict{Any,Any}("expression" => expr, "description" => _desc(e)))
                push!(rep_exprs, (expr, where_e))
            end
            if sec == "constraints"
                for (k, (ev, ec, dsc)) in enumerate(env_entries)
                    where_s = "$where_a, `state_spec:` entry $k"
                    _claim!(owners, ev, where_s)
                    push!(endog, Dict{Any,Any}("variable" => ev, "description" => dsc))
                    push!(eqs,   Dict{Any,Any}("expression" => ec, "description" => dsc))
                    push!(rep_exprs, (ec, where_s))
                end
            end
        end
        return nothing
    end

    # Heterogeneous agent → legacy block, same vocabulary, validated.
    blk = Dict{Any,Any}("agent_name" => aname)
    # The names of the agent's own problem (`het_own`): a state, an envelope
    # variable, a policy, a multiplier, a definition. Each takes a value for
    # every individual agent, so no other agent and no market may read it
    # (HX-PARSE-AGENT-SCOPE, checked in `lower_model_yaml`).
    mine = get!(own_by_agent, aname, Set{String}())
    # Within the agent each of these names is given once: two entries for one
    # name would give it two equations (HX-PARSE-DECLARED-TWICE; until
    # 2026-12-03 the second entry was taken silently; Vasudeva's rule: no
    # variable is the associated variable of more than one equation).
    # A state is not such an entry: the state `a(-1)` and the policy `a` are
    # one variable at two dates, so a state is passed with `where_e = nothing`.
    own_where = Dict{String,String}()
    function own!(name, what, where_e)
        n = _S(replace(_S(name), r"\(.*\)$" => ""))
        isempty(n) && return nothing
        if where_e !== nothing
            haskey(own_where, n) &&
                helix_error(:HX_PARSE_DECLARED_TWICE; name = n, first = own_where[n], second = where_e)
            own_where[n] = where_e
        end
        get!(het_own, n, (aname, what)); push!(mine, n)
        return nothing
    end
    for (k, s) in enumerate(states)
        where_s = "$where_a, `state_spec:` entry $k"
        _check_state(s, where_s, _STATE_KEYS)
        haskey(s, "state")        && own!(s["state"], "a state", nothing)
        haskey(s, "envelope_var") && own!(s["envelope_var"], "an envelope variable", where_s)
        haskey(s, "envelope_condition") &&
            push!(het_exprs, (_S(s["envelope_condition"]),
                              "$where_a, `state_spec:` entry $k", aname))
    end
    blk["state_spec"] = states
    for (sec, vfield) in _AGENT_SECTIONS
        haskey(agent, sec) || continue
        lst = Any[]
        for (j, e) in enumerate(_as_list(agent[sec], "$where_a `$sec:`"))
            where_e = "$where_a, `$sec:` entry $j"
            _check_keys(e, (vfield, _ENTRY_KEYS...), where_e)
            var, expr = _var_and_expr(e, vfield, where_e)
            if sec == "definitions"
                lhs = _lhs_of(expr)
                lhs == var ||
                    helix_error(:HX_PARSE_SCHEMA_KEY; issue = :lhs_mismatch, where = where_e,
                                var, lhs)
            end
            _check_equation(expr, where_e; inequality = (sec == "constraints"))
            own!(var, sec == "policies" ? "a policy" :
                      sec == "constraints" ? "a multiplier" : "a definition", where_e)
            push!(het_exprs, (_S(expr), where_e, aname))
            push!(lst, e)
        end
        blk[sec] = lst
    end
    if haskey(agent, "aggregates")
        lst = Any[]
        for (j, e) in enumerate(_as_list(agent["aggregates"], "$where_a `aggregates:`"))
            where_e = "$where_a, `aggregates:` entry $j"
            _check_keys(e, ("aggregate_var", _ENTRY_KEYS...), where_e)
            var, expr = _var_and_expr(e, "aggregate_var", where_e)
            lhs  = _lhs_of(expr)
            lhs == var ||
                helix_error(:HX_PARSE_SCHEMA_KEY; issue = :lhs_mismatch, where = where_e, var, lhs)
            _check_equation(expr, where_e)
            _claim!(owners, var, where_e)
            push!(het_exprs, (_S(expr), where_e, aname))
            push!(lst, e)
            push!(agg_vars, Dict{Any,Any}("variable" => var, "description" => _desc(e)))
        end
        blk["aggregates"] = lst
    end
    # The `entry:` section passes through unchanged; its keys are checked where
    # both layouts read it (Heterogeneity.jl, `_parse_entry_section`).
    haskey(agent, "entry") && (blk["entry"] = agent["entry"])
    return blk
end

# ── Every entry is an equation ───────────────────────────────────────────────
# The `=` signs of an expression that stand outside every bracket and are not
# part of `>=`, `<=`, `==` or `!=`: the positions where the two sides meet.
function _equation_signs(expr::AbstractString)
    cs = collect(expr); signs = Int[]; depth = 0
    for (i, c) in enumerate(cs)
        if c in ('(', '[', '{')
            depth += 1
        elseif c in (')', ']', '}')
            depth -= 1
        elseif c == '=' && depth == 0
            prev = i > 1 ? cs[i-1] : ' '
            next = i < length(cs) ? cs[i+1] : ' '
            (prev in ('>', '<', '=', '!') || next == '=') || push!(signs, i)
        end
    end
    return cs, signs
end

# An entry's expression has one `=` sign, with an expression on each side
# (HX-PARSE-EQUATION-FORM). Before, an entry without `=` passed the parse and
# stopped in the compile (HX-BUILD-EQ-MALFORMED).
# `inequality = true` lets the inequality constraint of a heterogeneous agent
# pass: its form is checked where it is read (`parse_heterogeneous_block`).
# An envelope condition is checked by `_check_state` (HX-PARSE-WELLPOSED).
function _check_equation(expr, where::AbstractString; inequality::Bool = false)
    e = _S(expr)
    inequality && occursin(r">=|<=|≥|≤|>|<", e) && return nothing
    cs, signs = _equation_signs(e)
    fail(issue) = helix_error(:HX_PARSE_EQUATION_FORM; where = uppercasefirst(where),
                              expr = e, issue)
    isempty(signs) && fail(:none)
    length(signs) > 1 && fail(:several)
    i = signs[1]
    (isempty(strip(String(cs[1:i-1]))) || isempty(strip(String(cs[i+1:end])))) && fail(:empty)
    return nothing
end

# ── One name, one meaning ────────────────────────────────────────────────────
# `owners` holds every variable that an entry determines (name => the entry);
# `het_own` holds the names of each heterogeneous agent's own problem.
#   • A variable that an entry determines cannot also be a name of a
#     heterogeneous agent's problem, as in `c = Σ(c)` (HX-PARSE-DECLARED-TWICE;
#     it was a raw "duplicate field name" error).
#   • A parameter cannot have the name of a variable (HX-PARSE-PARAM-VARIABLE;
#     the model was solved, and the variable's response was exactly zero).
function _check_names_declared_once(params, owners::Dict{String,String},
                                    het_own::Dict{String,Tuple{String,String}})
    place(n) = (a = het_own[n]; "agent '$(a[1])' ($(a[2]))")
    for n in sort!(collect(keys(het_own)))
        haskey(owners, n) &&
            helix_error(:HX_PARSE_DECLARED_TWICE; name = n, first = place(n), second = owners[n])
    end
    params isa AbstractVector || return nothing
    for p in params
        (p isa AbstractDict && haskey(p, "param")) || continue
        n = _S(p["param"])
        haskey(owners, n) &&
            helix_error(:HX_PARSE_PARAM_VARIABLE; name = n, where = owners[n])
        haskey(het_own, n) &&
            helix_error(:HX_PARSE_PARAM_VARIABLE; name = n, where = place(n))
    end
    return nothing
end

# An entry of a representative agent, or a market, reads one value in each
# period. It cannot read a name of a heterogeneous agent's own problem, which
# takes a value for every individual agent; it reads the agent's aggregates
# (Vasudeva, 2026-12-02). Before, `c` in a market equation was read as the sum
# of `c` without a word.
function _check_agent_scope(rep_exprs::Vector{Tuple{String,String}},
                            owners::Dict{String,String},
                            het_own::Dict{String,Tuple{String,String}})
    isempty(het_own) && return nothing
    for (expr, where) in rep_exprs
        ast = try Meta.parse(expr) catch; nothing end
        ast === nothing && continue
        refs = Set{String}()
        _collect_refs!(refs, ast)
        for r in sort!(collect(refs))
            (haskey(het_own, r) && !haskey(owners, r)) || continue
            agent, what = het_own[r]
            helix_error(:HX_PARSE_AGENT_SCOPE; name = r, what, agent,
                        where = uppercasefirst(where))
        end
    end
    return nothing
end

# The same rule between two heterogeneous agents (Vasudeva, 2026-12-02): an
# entry of one may not read a name from inside the problem of the other. The
# body of Σ(...) is read too, since it is the agent's own. A name that both
# agents declare belongs to each of them in its own entries.
function _check_agent_scope_het(het_exprs::Vector{NTuple{3,String}},
                                owners::Dict{String,String},
                                het_own::Dict{String,Tuple{String,String}},
                                own_by_agent::Dict{String,Set{String}})
    length(own_by_agent) > 1 || return nothing
    others = Dict(a => Dict{String,Tuple{String,String}}() for a in keys(own_by_agent))
    for (a, _) in own_by_agent, (b, names) in own_by_agent
        a == b && continue
        for n in names
            n in own_by_agent[a] || haskey(owners, n) || get!(others[a], n, (b, ""))
        end
    end
    for (expr, where, agent) in het_exprs
        isempty(others[agent]) && continue
        e   = replace(expr, "≥" => ">=", "≤" => "<=")
        ast = try Meta.parse(e) catch; nothing end
        ast === nothing && continue
        refs = Set{String}()
        _collect_refs!(refs, ast; sigma = true)
        for r in sort!(collect(refs))
            haskey(others[agent], r) || continue
            other = others[agent][r][1]
            what  = get(het_own, r, (other, "a name"))
            what  = what[1] == other ? what[2] : "a name"
            helix_error(:HX_PARSE_AGENT_SCOPE; name = r, what, agent = other,
                        where = uppercasefirst(where))
        end
    end
    return nothing
end

# ── Undetermined-symbol advisory ─────────────────────────────────────────────
# Walk a representative-level expression: bare symbols and `name(±k)` lag/lead
# calls are variable references; any other call head is a function and is
# skipped; the body of Σ(...) is household-local and skipped.
_is_lag_lead(a) = a isa Integer ||
    (a isa Expr && a.head === :call && length(a.args) == 2 &&
     a.args[1] in (:+, :-) && a.args[2] isa Integer)

function _collect_refs!(acc::Set{String}, ex; sigma::Bool = false)
    if ex isa Symbol
        push!(acc, String(ex))
    elseif ex isa Expr
        if ex.head === :call
            f = ex.args[1]; args = ex.args[2:end]
            # `sigma = true` reads the body of Σ(...) too: the entries of a
            # heterogeneous agent, where the body is that agent's own.
            (f === :Σ && !sigma) && return nothing
            if f isa Symbol && length(args) == 1 && _is_lag_lead(args[1])
                push!(acc, String(f))
            else
                foreach(a -> _collect_refs!(acc, a; sigma), args)
            end
        else
            foreach(a -> _collect_refs!(acc, a; sigma), ex.args)
        end
    end
    return nothing
end

function _undetermined(rep_exprs::Vector{Tuple{String,String}}, known::Set{String})
    found = Dict{String,String}()   # name => first site
    for (expr, where) in rep_exprs
        ast = try Meta.parse(expr) catch; nothing end
        ast === nothing && continue
        refs = Set{String}()
        _collect_refs!(refs, ast)
        for r in refs
            (r in known || haskey(found, r)) && continue
            r in ("Inf", "NaN", "pi", "π", "ℯ", "true", "false") && continue
            found[r] = where
        end
    end
    return found
end

"""
    lower_model_yaml(yaml::AbstractDict) -> Dict

Lower a model dict written in the agents-in-markets layout to the legacy
layout the parser consumes. A legacy dict (no top-level `agents:`) is
returned unchanged. Pure dict → dict; raises an HX-PARSE-* error on
a malformed file. Exported so the web prechecks can call it without touching
the parser.
"""
function lower_model_yaml(yaml::AbstractDict)
    is_agents_schema(yaml) || return yaml

    mixed = [k for k in _LEGACY_TOP_KEYS if haskey(yaml, k)]
    isempty(mixed) ||
        helix_error(:HX_PARSE_SCHEMA_MIXED; keys = join(("`$k:`" for k in mixed), ", "))
    _check_keys(yaml, _AGENTS_TOP_KEYS, "the top level")

    out    = Dict{Any,Any}()
    endog  = Any[]; eqs = Any[]; agg_vars = Any[]; blocks = Any[]
    owners = Dict{String,String}()
    rep_exprs = Tuple{String,String}[]

    for k in ("name", "function_file", "solution")
        haskey(yaml, k) && (out[k] = yaml[k])
    end

    # ── agents ──
    het_own      = Dict{String,Tuple{String,String}}()   # name => (agent, what it is)
    het_exprs    = NTuple{3,String}[]                    # (expression, its place, its agent)
    own_by_agent = Dict{String,Set{String}}()            # agent => the names of its problem
    agent_names  = Dict{String,Int}()                    # name => entry of `agents:`
    for (i, agent) in enumerate(_as_list(yaml["agents"], "`agents:`"))
        blk = _lower_agent!(agent, i, endog, eqs, agg_vars, owners, rep_exprs, het_own,
                            het_exprs, own_by_agent)
        blk === nothing || push!(blocks, blk)
        aname = _S(agent["agent_name"])
        haskey(agent_names, aname) &&
            helix_error(:HX_PARSE_AGENT_NAME; issue = :twice, name = aname,
                        i = agent_names[aname], j = i)
        agent_names[aname] = i
    end

    # ── markets ──
    for (i, m) in enumerate(_as_list(get(yaml, "markets", nothing), "`markets:`"))
        where_m = "`markets:` entry $i"
        _check_keys(m, _MARKET_KEYS, where_m)
        haskey(m, "clearing_var") ||
            helix_error(:HX_PARSE_MARKET_NOVAR; n = i, desc = _desc(m))
        var, expr = _var_and_expr(m, "clearing_var", where_m)
        _check_equation(expr, where_m)
        _claim!(owners, var, where_m)
        push!(endog, Dict{Any,Any}("variable" => var, "description" => _desc(m)))
        push!(eqs,   Dict{Any,Any}("expression" => expr, "description" => _desc(m)))
        push!(rep_exprs, (expr, where_m))
    end

    # ── exogenous variables ──
    shocks = Any[]
    for (i, s) in enumerate(_as_list(get(yaml, "exogenous_vars", nothing), "`exogenous_vars:`"))
        where_s = "`exogenous_vars:` entry $i"
        _check_keys(s, _SHOCK_KEYS, where_s)
        var = _require(s, "variable", where_s)
        _claim!(owners, var, where_s)
        push!(shocks, Dict{Any,Any}((String(string(k)) => v) for (k, v) in s))
    end

    # ── calibration ──
    calib = get(yaml, "calibration", nothing)
    calib === nothing && (calib = Dict{Any,Any}())
    calib isa AbstractDict ||
        helix_error(:HX_PARSE_SCHEMA_KEY; issue = :not_map, where = "`calibration:`")
    _check_keys(calib, _CALIBRATION_KEYS, "`calibration:`")
    out["parameters"] = get(calib, "parameters", Any[])
    haskey(calib, "steady_states") && (out["steady_states"] = calib["steady_states"])

    # ── assemble the legacy dicts ──
    # The heterogeneous agents' aggregate variables are declared last (see the
    # header: the parser's historical placement, load-bearing for reduction).
    append!(endog, agg_vars)
    agg = Dict{Any,Any}("endogenous_vars" => endog, "equations" => eqs)
    isempty(shocks) || (agg["exogenous_vars"] = shocks)
    out["aggregate_block"] = agg
    isempty(blocks) || (out["heterogeneous_blocks"] = blocks)

    # ── names (Vasudeva, 2026-12-02) ──
    _check_names_declared_once(out["parameters"], owners, het_own)
    _check_agent_scope(rep_exprs, owners, het_own)
    _check_agent_scope_het(het_exprs, owners, het_own, own_by_agent)

    # ── advisory: symbols used at the aggregate level but determined nowhere ──
    known = Set{String}(keys(owners))
    for p in (out["parameters"] isa AbstractVector ? out["parameters"] : Any[])
        p isa AbstractDict && haskey(p, "param") && push!(known, _S(p["param"]))
    end
    for cp in get(get(yaml, "solution", Dict()), "computational_params", Any[])
        cp isa AbstractDict && haskey(cp, "param") && push!(known, _S(cp["param"]))
    end
    union!(known, ("T", "ε", "dx", "n_v"))
    und = _undetermined(rep_exprs, known)
    if !isempty(und)
        names = sort(collect(keys(und)))
        helix_warn(:HX_PARSE_UNDETERMINED;
                   names = join(("`$n`" for n in names), ", "),
                   where = und[names[1]])
    end
    return out
end
