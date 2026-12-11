# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# Serve.jl — `Helix.serve()`: the Helix website on the user's own computer.
#
# `serve()` starts the server (`Helix.Server.run(mode = :local)`) in a second
# Julia process and waits for it. A second process, because:
#   - each solve on the server redirects the whole process's standard output
#     into the job's log (src/server/jobs.jl), which inside the user's session
#     would take over their REPL;
#   - the server needs threads for the solve and spare ones that keep answering
#     the browser (`--threads=auto,3`), and a session's thread count is fixed
#     when Julia starts;
#   - a solve that exhausts memory ends its process, and the user's session
#     should survive it.
#
# Stopping. The second process is started detached, so the terminal's Ctrl+C
# reaches only this one; `serve()` then stops the server and prints one line
# (in a script, Julia ends the process on Ctrl+C, and the line is printed as
# it exits).
# The server's standard input is a pipe held by this process: when the pipe
# closes — `serve()` returned, or this session ended in any way, including a
# closed terminal window — the server ends itself (`_serve_child`). No server
# is left running without the session that started it.
#
# The server's own output (its start-up lines, a failed job's stack trace) goes
# to a log file, named when the server fails to start.

import Sockets

const _SERVE_PORTS = 20        # ports tried from the one asked for
const _SERVE_START_TIMEOUT = 10 * 60   # seconds for the server to answer

"Is `port` free on 127.0.0.1?"
function _port_free(port::Integer)
    try
        s = Sockets.listen(Sockets.ip"127.0.0.1", port)
        close(s)
        return true
    catch
        return false
    end
end

"The first free port from `port` on, or `nothing` when the next `_SERVE_PORTS` are all taken."
function _free_port(port::Integer)
    for p in port:(port + _SERVE_PORTS - 1)
        _port_free(p) && return Int(p)
    end
    return nothing
end

"Open `url` in the user's browser; false when that could not be done."
function _open_browser(url::AbstractString)
    try
        if Sys.isapple()
            run(pipeline(`open $url`; stdout = devnull, stderr = devnull))
        elseif Sys.iswindows()
            run(pipeline(`cmd /c start "" $url`; stdout = devnull, stderr = devnull))
        else
            run(pipeline(`xdg-open $url`; stdout = devnull, stderr = devnull))
        end
        return true
    catch
        return false
    end
end

"""
Wait `seconds` without handing the thread to another task (see `serve`, on
Ctrl+C), then let the event loop run once, so that the state of the server's
process is up to date.
"""
function _serve_sleep(seconds)
    Libc.systemsleep(seconds)
    yield()
    return nothing
end

"The server's `/api/health` answer as (status, solver state), or `nothing` while it does not answer."
function _serve_health(url::AbstractString)
    try
        r = HTTP.get("$url/api/health"; readtimeout = 5, connect_timeout = 5, retry = false,
                     status_exception = false)
        m = match(r"\"solver\"\s*:\s*\"(\w+)\"", String(r.body))
        return (r.status, m === nothing ? "" : String(m[1]))
    catch
        return nothing
    end
end

"The last `n` lines of the server's log, for the message when it fails to start."
function _log_tail(path::AbstractString, n::Int = 20)
    isfile(path) || return ""
    lines = readlines(path)
    return join(lines[max(1, end - n + 1):end], "\n")
end

"""
What the second process runs (`serve()` starts it with `-e`): the server in
local mode, ended when this process's standard input closes, which happens
when the session that called `serve()` returns from it or ends.
"""
function _serve_child()
    # On the interactive pool, which solves do not use, so that the server
    # ends promptly even while a solve keeps every other thread busy.
    Threads.@spawn :interactive begin
        try
            read(stdin)
        catch
        end
        exit(0)
    end
    Server.run(; mode = :local)
    return nothing
end

"""
    Helix.serve(; port = 2048, browser = true)

Run the Helix website on this computer. `serve` starts a Helix server that
answers only to this computer, prints its address, opens the browser at that
address, and then waits. Models are solved on this computer. Press Ctrl+C to
stop the server.

- `port`: the port of the address. If it is taken, the next free port is used,
  and the printed address shows it.
- `browser = false`: print the address without opening a browser.

The server runs in a second Julia process, so this session's own output and
variables are not touched by a solve.
"""
function serve(; port::Integer = 2048, browser::Bool = true)
    site = Server.site_dir()
    isempty(site) && error(
        "Helix.serve() did not find the built website. In an installed copy of Helix it " *
        "comes with the package, so this installation is incomplete: install Helix again " *
        "with `Pkg.add(\"Helix\")`. In a checkout of the Helix repository, build the website " *
        "first: run `npm install` and `npm run build` in the folder `web/frontend`.")
    p = _free_port(port)
    p === nothing && error(
        "Helix.serve() found no free port from $port to $(port + _SERVE_PORTS - 1). " *
        "Give another port, for example `Helix.serve(port = 3048)`.")
    url = "http://127.0.0.1:$p"

    log = joinpath(mktempdir(; prefix = "helix_serve_"), "server.log")
    # The same Julia, the same packages and the same settings as this session:
    # the load path and the active project are passed on, so the second process
    # finds this Helix and its package image.
    proj = Base.active_project()
    code = "ENV[\"HELIX_PREWARM\"] = \"0\"; using Helix; Helix._serve_child()"
    cmd = `$(Base.julia_cmd()) --startup-file=no --threads=auto,3 -e $code`
    cmd = addenv(cmd,
                 "JULIA_LOAD_PATH" => join(Base.load_path(), Sys.iswindows() ? ';' : ':'),
                 "HELIX_HOST"      => "127.0.0.1",
                 "HELIX_PORT"      => string(p),
                 "HELIX_SITE_DIR"  => site)
    proj === nothing || (cmd = addenv(cmd, "JULIA_PROJECT" => proj))
    input = Pipe()
    logio = open(log, "w")
    proc = run(pipeline(detach(cmd); stdin = input, stdout = logio, stderr = logio); wait = false)
    close(logio)
    close(input.out)

    println("Starting Helix."); flush(stdout)
    # Ctrl+C. Julia throws the InterruptException into whichever task is
    # running on the main thread when the signal arrives. If this task waits in
    # the scheduler (`wait(proc)`, `sleep`), that is some other task, or none:
    # tried 2026-12-07, the exception then ended the process with "fatal: error
    # thrown and no exception handler available", in one start of three even
    # with `Base.disable_sigint` around the sleep. (Letting Julia end the
    # process itself on Ctrl+C prints a signal report and a backtrace.) So
    # this task never waits in the scheduler: `_serve_sleep` blocks the thread
    # itself, and the exception arrives here, inside the `try`.
    isinteractive() || Base.exit_on_sigint(false)
    stopped_by_user = false
    try
        # 1. Wait for the server to answer, and for its solver to be ready.
        t0 = time()
        state = nothing
        while process_running(proc) && time() - t0 < _SERVE_START_TIMEOUT
            state = _serve_health(url)
            (state !== nothing && state[2] != "warming") && break
            _serve_sleep(0.5)
        end
        if !process_running(proc)
            error("The Helix server stopped while it was starting. The last lines of its " *
                  "log ($log):\n" * _log_tail(log))
        end
        state === nothing && error(
            "The Helix server did not answer within $(_SERVE_START_TIMEOUT ÷ 60) minutes. " *
            "The last lines of its log ($log):\n" * _log_tail(log))

        # 2. Say where it is, and open the browser there.
        println()
        println("  Helix is running at $url")
        println("  Keep this window open while you use Helix. Press Ctrl+C here to stop Helix.")
        println()
        if browser && !_open_browser(url)
            println("  The browser could not be opened from here. Open $url in your browser.")
            println()
        end
        flush(stdout)

        # 3. Wait until the user stops it, or the server ends by itself.
        while process_running(proc)
            _serve_sleep(0.2)
        end
    catch err
        err isa InterruptException || rethrow()
        stopped_by_user = true
    finally
        # Closing the pipe asks the server to end; it is killed if it has not
        # done so within a few seconds (a solve in a long compile).
        close(input)
        t0 = time()
        while process_running(proc) && time() - t0 < 5
            sleep(0.1)
        end
        process_running(proc) && kill(proc)
    end
    if stopped_by_user
        println("\nHelix stopped.")
    else
        println("\nThe Helix server stopped by itself. The last lines of its log ($log):")
        println(_log_tail(log))
    end
    return nothing
end
