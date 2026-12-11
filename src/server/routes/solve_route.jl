# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# solve_route.jl — the jobs API.
#
#   POST /api/solve            — submit a solve; returns {job_id, session_id}
#                                immediately (202). The solve runs as a
#                                background job on the serial runner.
#   GET  /api/jobs/<id>        — status snapshot (poll fallback).
#   GET  /api/jobs/<id>/events — SSE stream: replays buffered events from
#                                `?from=N` / Last-Event-ID, then live-tails to
#                                the terminal `done` event. Reconnect-safe.
#   GET  /api/jobs/<id>/log    — the raw log file, during and after the run.
#   POST /api/jobs/<id>/stop   — stop the job: a queued one is retired now, a
#                                running one stops at its next check
#                                (cooperative — see jobs.jl). Returns the
#                                outcome; the terminal status arrives on the
#                                job's own event stream.
#   GET  /api/stages           — the SolveFlow stage enum the Monitor renders.
#
# The job machinery itself lives in ../jobs.jl.

"""POST /api/solve — validate, register, enqueue. Never blocks on the solve."""
function handle_solve_submit(req::HTTP.Request)
    body = json_object(req)
    body === nothing && return error_response(400, "Invalid JSON body")

    yaml_str = get(body, :yaml, nothing)
    isnothing(yaml_str) && return error_response(400, "Missing field: yaml")
    session_id = string(get(body, :session_id, _new_job_id()))
    session_id_ok(session_id) || return error_response(400, "Invalid session_id")

    # Refused before a job exists (hosting.jl): on our servers a function
    # file or `use:`; in both modes a function-file name with a folder; a
    # file too large to read; a full queue.
    refusal = submit_refusal(string(yaml_str))
    refusal === nothing || return refusal

    # Store the YAML immediately so download works even if the solve fails.
    set_session_value!(session_id, :yaml, string(yaml_str))

    job = submit_job!(string(yaml_str), session_id)
    return json_response(202, Dict(
        "job_id"     => job.id,
        "session_id" => session_id,
        "status"     => string(job.status),
    ))
end

_job_id_from_path(path::AbstractString) = begin
    m = match(r"^/api/jobs/([0-9a-f]+)(?:/|$)", path)
    m === nothing ? nothing : String(m[1])
end

"""GET /api/jobs/<id> — snapshot with per-stage timings derived from events."""
function handle_job_status(req::HTTP.Request, job_id::String)
    job = get_job(job_id)
    job === nothing && return error_response(404, "Unknown job: $job_id")

    events = lock(() -> copy(job.events), job.cond)
    stages = Dict{String, Any}[]
    for ev in events
        if ev["type"] == "stage"
            push!(stages, Dict("stage" => ev["stage"], "title" => ev["title"],
                               "status" => "running", "seconds" => nothing))
        elseif ev["type"] == "stage_done"
            i = findlast(s -> s["stage"] == ev["stage"], stages)
            i === nothing || (stages[i]["status"] = "done"; stages[i]["seconds"] = ev["seconds"])
        end
    end
    return json_response(200, Dict(
        "job_id"         => job.id,
        "session_id"     => job.session_id,
        "status"         => string(job.status),
        "queue_position" => job.status === :queued ? queue_position(job) : nothing,
        "stages"         => stages,
        "n_events"       => length(events),
        "error"          => job.error,
    ))
end

"""POST /api/jobs/<id>/stop — ask the job to stop. Idempotent; never blocks on the solve."""
function handle_job_stop(req::HTTP.Request, job_id::String)
    job = get_job(job_id)
    job === nothing && return error_response(404, "Unknown job: $job_id")
    outcome = stop_job!(job)
    return json_response(200, Dict(
        "job_id"  => job.id,
        "outcome" => string(outcome),        # cancelled | stopping | done | failed
        "status"  => string(job.status),
    ))
end

"""GET /api/jobs/<id>/log — the raw log, text/plain, at whatever point the run is."""
function handle_job_log(req::HTTP.Request, job_id::String)
    job = get_job(job_id)
    job === nothing && return error_response(404, "Unknown job: $job_id")
    body = isfile(job.log_path) ? read(job.log_path, String) : ""
    return HTTP.Response(200,
        vcat(cors_headers(), ["Content-Type" => "text/plain; charset=utf-8"]),
        body)
end

"""GET /api/stages — the stage list the Monitor renders.

Serves the SolveFlow enum minus `prechecks`: the check of the model runs while
the user is still on the Build tab (its own route, POST /api/precheck); the
Monitor's list starts at Model setup.
"""
function handle_stages(req::HTTP.Request)
    stages = [Dict("stage" => string(k), "title" => String(v))
              for (k, v) in pairs(Helix.SOLVE_STAGE_TITLES) if k !== :prechecks]
    return json_response(200, Dict("stages" => stages))
end

# ── SSE event stream ─────────────────────────────────────────────────────────

function _sse_write_event(stream::HTTP.Stream, ev::Dict{String, Any})
    payload = Dict{String, Any}(k => v for (k, v) in ev if k != "type")
    write(stream, "id: $(ev["seq"])\n")
    write(stream, "event: $(ev["type"])\n")
    write(stream, "data: $(JSON3.write(payload))\n\n")
    flush(stream)
    return nothing
end

"""GET /api/jobs/<id>/events — replay from the requested seq, then live-tail."""
function handle_job_events_stream(stream::HTTP.Stream)
    req  = stream.message
    body = read_body_capped(stream)   # a GET: normally empty
    body isa Vector{UInt8} || (close(stream.stream); return nothing)
    req.body = body
    closeread(stream)

    uri    = HTTP.URI(req.target)
    job_id = _job_id_from_path(uri.path)
    job    = job_id === nothing ? nothing : get_job(job_id)

    if job === nothing
        HTTP.setstatus(stream, 404)
        for (k, v) in cors_headers()
            HTTP.setheader(stream, k => v)
        end
        startwrite(stream)
        write(stream, JSON3.write(Dict("error" => "Unknown job: $(something(job_id, "?"))")))
        return
    end

    # Resume point: SSE reconnects send Last-Event-ID; explicit ?from=N wins.
    after = 0
    params = HTTP.queryparams(uri)
    if haskey(params, "from")
        after = something(tryparse(Int, params["from"]), 0)
    else
        last_id = HTTP.header(req, "Last-Event-ID", "")
        isempty(last_id) || (after = something(tryparse(Int, last_id), 0))
    end
    # A resume point past the buffer (bogus client state) would never drain.
    after = lock(() -> clamp(after, 0, length(job.events)), job.cond)

    HTTP.setstatus(stream, 200)
    HTTP.setheader(stream, "Content-Type"  => "text/event-stream")
    HTTP.setheader(stream, "Cache-Control" => "no-cache")
    HTTP.setheader(stream, "Connection"    => "keep-alive")
    for (k, v) in cors_headers()
        HTTP.setheader(stream, k => v)
    end
    startwrite(stream)

    try
        while true
            events, terminal = wait_events(job, after; timeout_s = 15.0)
            for ev in events
                _sse_write_event(stream, ev)
            end
            after += length(events)
            terminal && break
            if isempty(events)
                # Keepalive comment so proxies don't drop the idle connection.
                write(stream, ": keepalive\n\n")
                flush(stream)
            end
        end
    catch
        # Client went away — the job keeps running; a reconnect replays.
    end
    return nothing
end
