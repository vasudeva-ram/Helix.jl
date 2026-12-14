# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# build_route.jl — POST /api/precheck
#
# The check of the Build page. It is the parser (Vasudeva, 2026-12-02 and
# 12-03): the model's files are staged as a solve stages them, and
# `Helix.check_model` reads the file as `build_model` does, without compiling
# or solving anything. The answer is `{ok: true}`, or `{ok: false, finding}`
# with the one message the parser stopped at: its id, title, message, what it
# means, what to do, and the section of the model file it concerns (or none).
# The eleven checks written by hand for this route are gone with their folder:
# every rule has one copy, in the parser.

const CHECK_DIR = Ref("")    # made by `run`

function handle_precheck(req::HTTP.Request)
    body = json_object(req)
    body === nothing && return error_response(400, "Invalid JSON body")

    yaml_str = get(body, :yaml, nothing)
    isnothing(yaml_str) && return error_response(400, "Missing field: yaml")
    session_id = string(something(get(body, :session_id, nothing),
                                  HTTP.header(req, "X-Helix-Session", ""), ""))
    (isempty(session_id) || session_id_ok(session_id)) ||
        return error_response(400, "Invalid session_id")

    dir = mktempdir(CHECK_DIR[])
    r = try
        # HOSTED_SOLVE: on our servers the parser refuses a function file and
        # `use:` at the check as it does at the solve.
        with(Helix.HOSTED_SOLVE => !settings().is_local) do
            Helix._checked() do
                yaml_dict = Helix._yaml_load(string(yaml_str))
                # A few bytes of YAML anchors can stand for millions of entries (hosting.jl).
                yaml_too_large(yaml_dict) &&
                    Helix.helix_error(:HX_SITE_TOO_LARGE; limit = "$(settings().max_yaml_nodes) entries")
                path = _stage_files!(dir, string(yaml_str), session_id)
                Helix._read_for_check(path)
            end
        end
    finally
        rm(dir; force = true, recursive = true)
    end

    r.ok && return json_response(200, Dict("ok" => true))
    return json_response(200, Dict("ok" => false, "finding" => Dict(
        "id" => r.id, "title" => r.title, "message" => r.message,
        "means" => r.means, "do" => r.todo, "section" => r.section)))
end
