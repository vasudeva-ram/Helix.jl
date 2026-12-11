# precompile_timed.jl — precompile the active environment as `Pkg.add` does,
# and report how long it took and how far the machine's used memory rose.
#
#   julia --project=<environment> test/install/precompile_timed.jl
#
# The precompile runs in a second Julia process, while this one samples the
# machine's memory once a second. The figure is the rise of the memory in use
# on the whole machine over its level at the start: an approximation that
# works the same way on Linux, macOS and Windows, on a machine that does
# nothing else. (On Linux and macOS the workflow also runs `time`, which
# reports the largest process exactly.)
#
# Once a minute it prints the memory in use, so that the log of a run that
# fails shows how the memory stood before the failure. When the precompile
# fails, Helix is loaded once more by itself: `Pkg.precompile` reports that a
# package failed, and loading the package reports why.
using Pkg

used_gb() = (Sys.total_memory() - Sys.free_memory()) / 2^30

base = used_gb()
peak = Ref(base)
code = """
    using Pkg
    try
        Pkg.precompile()
    catch err
        println("INSTALL-TEST precompile: Pkg.precompile failed; loading Helix by itself for the reason.")
        flush(stdout)
    end
    using Helix
    println("precompile setting: ", Helix._WORKLOAD_SETTING, Helix._WORKLOAD_REDUCED_FOR_MEMORY ? " (chosen by Helix: little memory)" : isempty(Helix._WORKLOAD_PREFERENCE) ? " (chosen by Helix)" : " (given)")
    """
cmd  = `$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $code`
t0   = time()
proc = run(pipeline(cmd; stdout = stdout, stderr = stderr); wait = false)
r(x) = round(x; digits = 1)
ticks = 0
while process_running(proc)
    sleep(1)
    u = used_gb()
    peak[] = max(peak[], u)
    global ticks += 1
    if ticks % 60 == 0
        println("INSTALL-TEST precompile: minute ", ticks ÷ 60, "; memory in use ", r(u), " of ",
                r(Sys.total_memory() / 2^30), " GB")
        flush(stdout)
    end
end
success(proc) || error("the precompile failed (the process ended with " *
                       "exit code $(proc.exitcode), signal $(proc.termsignal)); the memory in " *
                       "use reached $(r(peak[])) of $(r(Sys.total_memory() / 2^30)) GB")
println("INSTALL-TEST precompile: ", r(time() - t0), " s; the machine's used memory rose by ",
        r(peak[] - base), " GB (from ", r(base), " to ", r(peak[]), " of ",
        r(Sys.total_memory() / 2^30), " GB); ", Sys.CPU_THREADS, " threads; ", Sys.MACHINE)
