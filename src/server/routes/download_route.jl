# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# download_route.jl — GET /api/download/yaml and /api/download/results
# (CSV, JSON, or the steady states as a .helixss file)

function handle_download_yaml(req::HTTP.Request)
    params     = HTTP.queryparams(HTTP.URI(req.target))
    session_id = get(params, "id", nothing)
    isnothing(session_id) && return error_response(400, "Missing query param: id")

    yaml_str = get_session_value(session_id, :yaml)
    isnothing(yaml_str) &&
        return error_response(404, "No YAML found for session $session_id")

    return HTTP.Response(200,
        vcat(cors_headers(), [
            "Content-Type"        => "application/yaml",
            "Content-Disposition" => "attachment; filename=\"model.yaml\"",
        ]),
        yaml_str)
end

function handle_download_results(req::HTTP.Request)
    params     = HTTP.queryparams(HTTP.URI(req.target))
    session_id = get(params, "id", nothing)
    fmt        = get(params, "format", "json")

    isnothing(session_id) && return error_response(400, "Missing query param: id")

    solved, err = session_solved(session_id)
    isnothing(solved) && return err

    # The solve's steady states as a loadable store: `use:` reads it wherever
    # Helix runs on the user's computer (allowed on our servers too, though
    # they cannot load one back).
    fmt == "helixss" && return _download_store(session_id, solved)

    # Same offering as the Results rail (user ruling 2026-08-18): aggregate-
    # level series only. Internal `_hh_agg_*` names and het-block variables
    # (`c`, `b`, …) are excluded — their content lives in the Σ-defined
    # aggregates (`C = Σ(c)`, …) up to solver accuracy.
    het_names = Set(string(v.name) for v in solved.model.variables
                    if v.var_type in (:heterogeneous, :heterogeneous_policy))
    seq_dict = Dict(k => v for (k, v) in sequences_to_dict(solved)
                    if !startswith(k, "_") && k ∉ het_names)
    d = solved.diagnostics

    if fmt == "json"
        out = Dict{String, Any}(
            # The version that made the results, so that they can be cited.
            "helix_version"  => string(pkgversion(Helix)),
            "method"         => string(solved.method),
            "sequences"      => seq_dict,
        )
        if hasproperty(d, :n_lu_solves)
            # Perturbation is one linear solve for each shock: there are no
            # iterations, and its accuracy is the relative residual of those
            # solves. Until 0.1.1 `final_residual` held ‖ΔF₀‖ here, the size of
            # the shocks (1.30 for the Krusell–Smith tutorial beside
            # `"converged": true`), which two students read as an error.
            hasproperty(d, :linear_solve_residual) &&
                (out["linear_solve_residual"] = d.linear_solve_residual)
        else
            out["converged"]      = hasproperty(d, :converged) ? d.converged : true
            out["n_iterations"]   = hasproperty(d, :n_iterations) ? d.n_iterations : nothing
            out["final_residual"] = hasproperty(d, :final_residual) ? d.final_residual : nothing
        end
        payload = JSON3.write(out)
        return HTTP.Response(200,
            vcat(cors_headers(), [
                "Content-Type"        => "application/json; charset=utf-8",
                "Content-Disposition" => "attachment; filename=\"helix_results.json\"",
            ]),
            payload)

    elseif fmt == "csv"
        # Build CSV: first column is Period (1-indexed), then one column per variable
        var_names = sort!(collect(keys(seq_dict)))
        T = isempty(var_names) ? 0 : length(first(values(seq_dict)))

        io = IOBuffer()
        # UTF-8 BOM: without it Excel decodes Greek variable names (π, ε_i)
        # as Mac-Roman/Latin-1 mojibake.
        write(io, "\ufeff")
        println(io, join(vcat(["Period"], var_names), ","))
        for t in 1:T
            row = vcat([t], [seq_dict[k][t] for k in var_names])
            println(io, join(row, ","))
        end
        csv_str = String(take!(io))

        return HTTP.Response(200,
            vcat(cors_headers(), [
                "Content-Type"        => "text/csv; charset=utf-8",
                "Content-Disposition" => "attachment; filename=\"helix_results.csv\"",
            ]),
            csv_str)
    else
        return error_response(400, "Unknown format \"$fmt\". Use json, csv or helixss.")
    end
end

# `<model name>.helixss`, from the session's model file (letters, digits, `-`
# and `_` kept), else `steady_state.helixss`.
function _store_download_name(session_id)
    yaml = get_session_value(session_id, :yaml)
    name = try
        d = YAML.load(something(yaml, ""))
        d isa AbstractDict ? string(get(d, "name", "")) : ""
    catch
        ""
    end
    slug = strip(replace(name, r"[^A-Za-z0-9_-]+" => "-"), '-')
    return (isempty(slug) ? "steady_state" : first(slug, 80)) * Helix.HELIXSS_SUFFIX
end

function _download_store(session_id, solved)
    name = _store_download_name(session_id)
    dir  = mktempdir()
    try
        path  = Helix.save_steady_state(solved, joinpath(dir, name))
        bytes = read(path)
        return HTTP.Response(200,
            vcat(cors_headers(), [
                "Content-Type"        => "application/zip",
                "Content-Disposition" => "attachment; filename=\"$name\"",
            ]),
            bytes)
    finally
        rm(dir; recursive = true, force = true)
    end
end
