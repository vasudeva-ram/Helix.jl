# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# CheckModel.jl — the check of a model file before it is solved.
#
# The check IS the parser (Vasudeva, 2026-12-02 and 12-03): `check_model` reads
# the file exactly as `build_model` does, stops before anything is compiled,
# and returns what the parser found. A file that passes is one the parser
# accepts; there is no second set of rules. One stop of the solve is brought
# forward: the count of unknowns against equations in each steady state
# (HX-SS-UNDERDET), which a solve reaches when the search opens and which
# needs nothing compiled (`_read_for_check`). The parser stops at its first
# refusal, so a failed check carries one finding. The Build page of the site
# shows it (src/server/routes/build_route.jl), and it can be called at the
# REPL.

# (`_CHECK_SINK`, where `helix_error` leaves the id and the values of the
# message it throws, is defined in SolveFlow.jl beside the other scoped values.)

"""
    check_model(file) -> NamedTuple

Reads the model file as `build_model` does, without compiling or solving
anything, and returns what the parser found:

- `(ok = true,)` when the parser accepts the file;
- `(ok = false, id, title, message, means, todo, section)` when it refuses it:
  the id of the message (`"HX-PARSE-DIM-BOUNDS"`), its title, the message with
  the names of this model, what it means, what to do (a vector of sentences),
  and the section of the model file it concerns (`"agents"`, `"markets"`,
  `"exogenous_vars"`, `"parameters"`, `"steady_states"`, `"solution"`), or
  `nothing` when it belongs to no one section.

A file that is not valid YAML, or an error that is not one of Helix's
messages, gives `id = nothing` and `means = nothing`, with the error's text as
the message.

The parser stops at the first problem it finds, so one call returns one
finding. Nothing is printed.
"""
function check_model(file::AbstractString)
    return _checked(() -> _read_for_check(String(file)))
end

# What a check does with a file: the parser's read, with nothing compiled, and
# then the count of each steady state's unknowns against its equations. A solve
# makes that count when the search of the steady state opens (`_find_ss_search`,
# src/SteadyState.jl), with the same structure (`analyze_ss_structure`); here it
# is made from the file alone, so that a missing `fixed:` value is found before
# anything is compiled. The ending steady state is counted as the solve counts
# it: the parameters that the initial steady state calibrates are known there
# (`_guess_valued_spec_final`; the structure depends on which names are known,
# not on their values). A steady state read from a results file (`use:`) is not
# searched, so it is not counted. The analysis writes its own notes (equations
# set aside for an over-pinned `fixed:`) to the log; a check prints nothing.
function _read_for_check(file::String)
    spec = build_model_from_yaml(file; skip_compilation = true)
    count(sp, ss) = Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do
        st = analyze_ss_structure(sp, ss)
        a, b = length(st.lm_endog_vars), length(st.steady_param_keys)
        m = length(st.lm_eq_indices)
        a + b > m && helix_error(:HX_SS_UNDERDET; n = a + b, a, b, m)
    end
    spec.ss_initial.use === nothing && count(spec, spec.ss_initial)
    if spec.ss_ending !== spec.ss_initial && spec.ss_ending.use === nothing
        count(_guess_valued_spec_final(spec, nothing), spec.ss_ending)
    end
    return spec
end

# Runs `f` quietly as a check: `(ok = true,)` when it returns, the finding when
# it throws. The site stages the model's files under it too, so that a refusal
# raised there (a function file on our servers) is shown in the same way.
function _checked(f)
    sink = Ref{Any}(nothing)
    try
        with(f, FLOW_QUIET => true, _CHECK_SINK => sink)
        return (ok = true,)
    catch e
        e isa InterruptException && rethrow()
        found = sink[]
        if found === nothing
            # Not one of Helix's messages: a file that is not YAML, or an error
            # Helix did not foresee. Its text is all there is to show.
            yaml = occursin("YAML", string(typeof(e)))
            return (ok = false, id = nothing,
                    title   = yaml ? "The file is not valid YAML" : "The model file could not be read",
                    message = sprint(showerror, e), means = nothing, todo = String[],
                    section = nothing)
        end
        id, kwargs = found
        entry = registry_entry(id)
        todo  = entry === nothing ? String[] : String[string(s) for s in get(entry, "do", String[])]
        return (ok = false, id = _registry_id(id),
                title   = something(_render_headline(entry; kwargs...), "The model file was refused"),
                message = _render_body(entry; kwargs...),
                means   = entry === nothing ? nothing : get(entry, "means", nothing),
                todo    = todo,
                section = _check_section(_registry_id(id), kwargs))
    end
end

# The section of the model file a refusal concerns, or `nothing`. A message
# that can arise in several sections has none, unless the values it was raised
# with say where (a built-in function names its owner: "State 'a'", "The path
# of 'Z'"). Written as a function, not a table: Helix keeps no global that is
# not in the inventory of test/global_state_inventory.jl.
function _check_section(id::AbstractString, kwargs)
    for key in (:owner, :place)
        haskey(kwargs, key) || continue
        w = string(kwargs[key])
        startswith(w, "The path")  && return "exogenous_vars"
        startswith(w, "State")     && return "agents"
        occursin("`entry:`", w)    && return "agents"
    end
    k = replace(id, "HX-PARSE-" => "")
    k == "ENTRY-HALF" &&
        return startswith(string(get(kwargs, :where, "")), "`markets:`") ? "markets" : "agents"
    (k in ("EXOGPATH", "PATH-EVAL") || startswith(id, "HX-TR-EXOG-")) && return "exogenous_vars"
    k == "MARKET-NOVAR"                                              && return "markets"
    k in ("SOLUTION-UNKNOWN", "COMP-PARAM")                          && return "solution"
    k in ("PARAM-EVAL", "PARAM-ENTRY", "PARAM-VARIABLE", "HETERO-FAIL",
          "STEADY-EMBED", "ENDING-PARAM")                            && return "parameters"
    (k in ("SS-MISSING", "STEADY-UNPINNED", "EXOG-NOVALUE", "TRANSITION-GUESSES") ||
     startswith(k, "USE-") || startswith(k, "GUESS-") || startswith(k, "FIXED-") ||
     id in ("HX-SITE-USE", "HX-SITE-STORE-MISSING", "HX-SS-UNDERDET")) && return "steady_states"
    (any(p -> startswith(k, p), ("DIM-", "GL-", "MARKOV-", "LEAKY-", "HET-", "AGG-", "AGENT-")) ||
     k in ("SV-INVALID", "MANUAL-PI", "PROBVEC", "REGIME-CONFLICT", "TRANSITION-EVAL",
           "ENTRY", "GRID-UNMOVED", "EGM-SPEC", "MIXED-GRIDS", "ESV-LEAD", "NEEDS-EQ",
           "SIGMA-PLACEMENT", "RA-HET-MISMATCH", "CONSTRAINT-UPPER", "CONSTRAINT-FORM",
           "INEQ-REP", "ENDOG-STATES"))                              && return "agents"
    return nothing
end
