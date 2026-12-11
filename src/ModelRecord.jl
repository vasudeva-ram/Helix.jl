# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ModelRecord.jl — what the model file says about its names, for the results.
#
# The solver needs none of this: the steady-state values table groups the
# variables by the agent or market that determines them, the Paths view picks
# its first variables in the order of the file and reads rates in percentage
# points, and the parameters the file gives without a number are listed with
# what the file wrote. The lowering (AgentsSchema.jl) drops the agents, so the
# record is read here from the file as written. Its types are in
# GeneralStructures.jl (`ModelRecord`, `GridlessAgent`); the gridless agents
# are added by the parser, which is where their types are worked out.

_rec_str(x) = x === nothing ? "" : strip(string(x))
_rec_list(x) = x isa AbstractVector ? x : Any[]
_rec_name(s) = Symbol(strip(replace(_rec_str(s), r"\(\s*-1\s*\)\s*$" => "")))

"""
    model_record(yaml::AbstractDict) -> ModelRecord

Reads a model file as written (before `lower_model_yaml`) into a
[`ModelRecord`](@ref). A file in the legacy layout gives the parameters, the
fixed lists and the descriptions it has, and owners only for its exogenous
variables. Never throws on a
well-formed file: anything it cannot read is left out.
"""
function model_record(yaml::AbstractDict)
    rec = ModelRecord()
    order, owner, role, desc = rec.order, rec.owner, rec.role, rec.description
    see!(name, who, r, d) = begin
        n = _rec_name(name)
        n === Symbol("") && return
        n in order || push!(order, n)
        isempty(who) || get!(owner, n, who)
        r === nothing || get!(role, n, r)
        isempty(d) || get!(desc, n, String(d))
    end

    # ── agents ──
    for ag in _rec_list(get(yaml, "agents", nothing))
        ag isa AbstractDict || continue
        aname  = _rec_str(get(ag, "agent_name", ""))
        states = [s for s in _rec_list(get(ag, "state_spec", nothing)) if s isa AbstractDict]
        het = any(s -> _rec_str(get(s, "type", "")) == "exogenous" ||
                       haskey(s, "grid") || haskey(s, "transition") || haskey(s, "process"), states)
        for s in states
            rec.dim_description[_rec_name(get(s, "state", ""))] = _rec_str(get(s, "description", ""))
            haskey(s, "envelope_var") &&
                see!(s["envelope_var"], aname, :envelope,
                     envelope_description(_rec_str(get(s, "state", ""))))
        end
        for (sec, field, r) in (("policies", "policy", :policy),
                                ("constraints", "multiplier", :multiplier),
                                ("definitions", "defined_var", :definition))
            for e in _rec_list(get(ag, sec, nothing))
                e isa AbstractDict && haskey(e, field) || continue
                see!(e[field], aname, het ? :agent : r, _rec_str(get(e, "description", "")))
            end
        end
        for e in _rec_list(get(ag, "aggregates", nothing))
            e isa AbstractDict && haskey(e, "aggregate_var") || continue
            see!(e["aggregate_var"], aname, :aggregate, _rec_str(get(e, "description", "")))
        end
    end
    # ── markets, exogenous variables ──
    for m in _rec_list(get(yaml, "markets", nothing))
        m isa AbstractDict && haskey(m, "clearing_var") || continue
        see!(m["clearing_var"], "Markets", :clearing, _rec_str(get(m, "description", "")))
    end
    for x in _rec_list(get(yaml, "exogenous_vars", nothing))
        x isa AbstractDict && haskey(x, "variable") || continue
        see!(x["variable"], "Exogenous variables", :exogenous, _rec_str(get(x, "description", "")))
    end
    # Legacy layout: descriptions only.
    agg = get(yaml, "aggregate_block", nothing)
    if agg isa AbstractDict
        for key in ("endogenous_vars", "exogenous_vars"), v in _rec_list(get(agg, key, nothing))
            v isa AbstractDict && haskey(v, "variable") || continue
            see!(v["variable"], key == "exogenous_vars" ? "Exogenous variables" : "",
                 key == "exogenous_vars" ? :exogenous : nothing,
                 _rec_str(get(v, "description", "")))
        end
    end

    # ── parameters the file gives without a number ──
    cal = get(yaml, "calibration", nothing)
    plist = cal isa AbstractDict ? get(cal, "parameters", nothing) : get(yaml, "parameters", nothing)
    for p in _rec_list(plist)
        p isa AbstractDict && haskey(p, "param") && haskey(p, "value") || continue
        v = p["value"]
        v isa Number && continue
        s = _rec_str(v)
        tryparse(Float64, s) === nothing || continue
        tag  = _parse_steady_tag(s)
        kind = tag === :__ss_unknown__ ? :steady : tag !== nothing ? :steady_var :
               startswith(s, "HETERO(") ? :hetero : :expression
        push!(rec.params, (name = Symbol(_rec_str(p["param"])), written = String(s),
                           kind = kind, description = String(_rec_str(get(p, "description", "")))))
    end

    # ── what each steady state fixes ──
    ss = cal isa AbstractDict ? get(cal, "steady_states", nothing) : get(yaml, "steady_states", nothing)
    if ss isa AbstractDict
        for (key, dest) in (("initial", rec.fixed_initial), ("ending", rec.fixed_ending))
            blk = get(ss, key, nothing)
            blk isa AbstractDict || continue
            fx = get(blk, "fixed", nothing)
            fx isa AbstractDict && append!(dest, Symbol.(string.(keys(fx))))
        end
    end

    # ── names written as 1 + x or 1 - x anywhere in the file (rates) ──
    texts = String[]
    collect_text!(x) = x isa AbstractDict ? foreach(collect_text!, values(x)) :
                       x isa AbstractVector ? foreach(collect_text!, x) :
                       x isa AbstractString ? push!(texts, x) : nothing
    collect_text!(yaml)
    alltext = join(texts, "\n")
    for n in order
        occursin(Regex("(?<![\\w.])1\\s*[+\\-]\\s*\\Q" * string(n) * "\\E(?![\\w′])"), alltext) &&
            push!(rec.one_plus, n)
    end
    return rec
end
