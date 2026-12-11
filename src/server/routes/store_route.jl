# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# store_route.jl — POST /api/store: a file the user chose in the workspace
#
# Two kinds. A function file (`.jl`, the Model section's "Choose a file…",
# 2026-11-02) is kept with the session under its own name, and written into
# the folder of a job whose model file names it in `function_file:`
# (jobs.jl). A saved steady state: the Steady state section's "Choose a file…" button sends the `.helixss` file
# the user picked (a browser hands the page a file's contents, never its
# location). Local servers only: on our servers a model loads only Helix's own
# saved steady states (`use: saved`). The file is kept with the session under
# its own name, and copied into the folder of every job whose model file names
# it in `use:` (`stage_session_stores!`), where `use:` looks for it.

using Base64

"A bare `.helixss` file name: it is joined onto a job's folder."
store_name_ok(name::AbstractString) =
    endswith(name, Helix.HELIXSS_SUFFIX) && name == basename(name) &&
    !startswith(name, ".") && length(name) <= 200 && !occursin(r"[/\\\x00]", name)

function handle_store_upload(req::HTTP.Request)
    settings().is_local || return error_response(403, "Loading your own files needs Helix on your computer.")
    body = json_object(req)
    body === nothing && return error_response(400, "Invalid JSON body")
    sid  = string(get(body, :session_id, ""))
    name = string(get(body, :name, ""))
    session_id_ok(sid) || return error_response(400, "Invalid session_id")
    endswith(lowercase(name), ".jl") && return store_function_file(sid, name, string(get(body, :content, "")))
    store_name_ok(name) ||
        return error_response(400, "Choose a steady state saved by Helix: a file whose name ends in .helixss.")
    bytes = try base64decode(string(get(body, :content, ""))) catch
        return error_response(400, "The file could not be read.")
    end
    # Read it as `use:` will, so a wrong file is caught when it is chosen.
    # The folder made for the reading is deleted when the reading ends.
    labels = try
        mktempdir() do dir
            tmp = joinpath(dir, name)
            write(tmp, bytes)
            root = JSON3.read(first(Helix._read_helixss(tmp; arrays = false)))
            sort!([String(k) for k in keys(root.steady_states)])
        end
    catch
        return error_response(400, "$name is not a steady state saved by Helix (save_steady_state).")
    end
    stores = something(get_session_value(sid, :stores), Dict{String, Vector{UInt8}}())
    stores[name] = bytes
    set_session_value!(sid, :stores, stores)
    return json_response(200, Dict("name" => name, "labels" => labels))
end

# The `use:` locations of a model file's steady states, without a selector
# (`use: base.helixss, ending` → "base.helixss"), at the top level and in a
# calibration block.
function yaml_use_locations(yaml_dict::AbstractDict)
    out = String[]
    for host in (yaml_dict, get(yaml_dict, "calibration", nothing))
        host isa AbstractDict || continue
        ss = get(host, "steady_states", nothing)
        ss isa AbstractDict || continue
        for label in ("initial", "ending")
            spec = get(ss, label, nothing)
            spec isa AbstractDict || continue
            loc = get(spec, "use", nothing)
            loc isa AbstractString && push!(out, strip(first(split(loc, ','))))
        end
    end
    return out
end

"""
Copy the session's chosen stores that the model file names into the job's
folder. A local `use:` that names neither a chosen store, nor Helix's saved
ones, nor an absolute path stops here with HX-SITE-STORE-MISSING: through the
site, a relative location can only mean a file chosen with the button. An
absolute path is left to `use:` itself.
"""
function stage_session_stores!(dir::AbstractString, yaml_dict::AbstractDict, session_id)
    settings().is_local || return nothing          # on our servers `use:` is `saved` or refused
    stores = get_session_value(session_id, :stores)
    for loc in yaml_use_locations(yaml_dict)
        loc == Helix.SAVED_USE && continue
        isabspath(loc) && continue
        name = endswith(loc, Helix.HELIXSS_SUFFIX) ? loc : loc * Helix.HELIXSS_SUFFIX
        if stores !== nothing && haskey(stores, name)
            write(joinpath(dir, name), stores[name])
        else
            Helix.helix_error(:HX_SITE_STORE_MISSING; name = loc)
        end
    end
    return nothing
end

"""
A function file: Julia source, kept as text under its own (bare) name, which
is the name the model file gives in `function_file:` (hosting.jl
`function_file_name_ok`).
"""
function store_function_file(sid::AbstractString, name::AbstractString, content_b64::AbstractString)
    function_file_name_ok(name) ||
        return error_response(400, "A function file is named like MyModel.jl: a file name that ends in .jl, without a folder.")
    bytes = try base64decode(content_b64) catch
        return error_response(400, "The file could not be read.")
    end
    isvalid(String, bytes) || return error_response(400, "$name is not a text file.")
    files = something(get_session_value(sid, :function_files), Dict{String, String}())
    files[name] = String(bytes)
    set_session_value!(sid, :function_files, files)
    return json_response(200, Dict("name" => name))
end
