# serve_check.jl — `Helix.serve()` in an installed copy of Helix, with the real
# website.
#
#   HELIX_SITE_DIR=<the built website> \
#     julia --project=<environment> test/install/serve_check.jl
#
# Starts `Helix.serve(browser = false)` in a second Julia process, as a user's
# script would; fetches the website's first page and the server's health
# answer; solves the RBC tutorial through the server; stops it; and checks
# that no server is left answering. On Linux and macOS the stop is the
# interrupt that Ctrl+C sends, and the output must end with "Helix stopped."
# and hold no error. Windows gives a script no way to send Ctrl+C to another
# process, so there the process is ended outright; the server must still go,
# since it ends itself when the process that started it is gone.
ENV["HELIX_PREWARM"] = "0"
using Helix
import Sockets
const HTTP, JSON3 = Helix.HTTP, Helix.JSON3   # dependencies of Helix, not of the environment

s = Sockets.listen(Sockets.ip"127.0.0.1", 0)
port = Int(Sockets.getsockname(s)[2]); close(s)
url  = "http://127.0.0.1:$port"
out  = joinpath(mktempdir(), "serve.out")
code = "using Helix; Helix.serve(browser = false, port = $port); println(\"returned\")"
cmd  = `$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $code`
t0   = time()
proc = run(pipeline(cmd; stdout = out, stderr = out); wait = false)
fail(msg) = (process_running(proc) && kill(proc); error(msg * "\n--- output of Helix.serve():\n" * read(out, String)))

while process_running(proc) && !occursin("Helix is running at $url", read(out, String)) && time() - t0 < 900
    sleep(0.5)
end
occursin("Helix is running at $url", read(out, String)) || fail("Helix.serve() did not start")
t_start = time() - t0

page = HTTP.get(url; status_exception = false, retry = false)
(page.status == 200 && occursin("<html", lowercase(String(page.body)))) || fail("the first page was not served")
health = JSON3.read(HTTP.get("$url/api/health").body)
(health.mode == "local" && health.capabilities.function_files) || fail("the server is not in local mode")

rbc = read(joinpath(pkgdir(Helix), "tutorials", "rbc", "RBC-Tutorial.yaml"), String)
free_before = Sys.free_memory()
t1  = time()
job = JSON3.read(HTTP.post("$url/api/solve", ["Content-Type" => "application/json"],
                           JSON3.write(Dict("yaml" => rbc, "session_id" => "install-test"))).body).job_id
status = "queued"
while status in ("queued", "running") && time() - t1 < 900
    sleep(0.5)
    global status = String(JSON3.read(HTTP.get("$url/api/jobs/$job").body).status)
end
status == "done" || fail("RBC did not solve through the server (status $status)")
t_solve = time() - t1
free_after = Sys.free_memory()

# Where the solve's time went (LAUNCH.md v4 chunk 7: on GitHub's Windows machine
# the same solve took 75 to 640 s from run to run, 2026-12-07, and a passing
# run kept nothing to read): the stages with their seconds, the end of the
# solve's log, and the memory free before and after.
events = String(HTTP.get("$url/api/jobs/$job/events?from=0"; readtimeout = 30).body)
for m in eachmatch(r"event: stage_done\ndata: (\{.*\})", events)
    d = JSON3.read(m[1])
    println("INSTALL-TEST serve stage ", get(d, :stage, "?"), ": ", get(d, :seconds, "?"), " s")
end
logtext = String(HTTP.get("$url/api/jobs/$job/log").body)
println("INSTALL-TEST serve solve log (last 15 lines):")
foreach(l -> println("  ", l), last(split(rstrip(logtext), '\n'), 15))
println("INSTALL-TEST serve memory free: ", round(free_before / 2^30; digits = 2), " GB before the solve, ",
        round(free_after / 2^30; digits = 2), " GB after; threads ", Sys.CPU_THREADS)

if Sys.iswindows()
    kill(proc)
else
    kill(proc, Base.SIGINT)
end
wait(proc)
text = read(out, String)
if !Sys.iswindows()
    (occursin("Helix stopped.", text) && occursin("returned", text)) || fail("no clean stop")
    any(w -> occursin(w, text), ("ERROR", "fatal", "signal (")) && fail("the stop printed an error")
end
gone = false
for _ in 1:60
    global gone = try
        HTTP.get("$url/api/health"; retry = false, connect_timeout = 2, readtimeout = 2); false
    catch
        true
    end
    gone && break
    sleep(0.5)
end
gone || error("a server was left answering at $url after Helix.serve() ended")

r(x) = round(x; digits = 1)
println("INSTALL-TEST serve: started in ", r(t_start), " s; RBC solved through the server in ",
        r(t_solve), " s; stopped", Sys.iswindows() ? " (process ended; the server went with it)" :
        " on the interrupt with \"Helix stopped.\"")
