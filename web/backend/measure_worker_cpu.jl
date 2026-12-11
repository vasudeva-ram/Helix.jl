# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# measure_worker_cpu.jl — CPU seconds of one fresh worker: warm-up, first solve
# of a tutorial, and an unchanged second solve (2026-10-18). CPU is user + system time of the whole process
# (getrusage), all threads. Prints `MARK <label> <unix time> <cpu seconds>`
# lines to stderr; differences between marks give wall and CPU per phase.
#
#   HELIX_PREWARM=0 OPENBLAS_NUM_THREADS=1 julia --project=. --threads=8 \
#       --sysimage=<image> web/backend/measure_worker_cpu.jl rbc/RBC-Tutorial.yaml
#
# The macOS struct layout below (timeval = Int64 seconds + Int32 microseconds,
# padded) also matches Linux on 64-bit machines.

struct TimeVal; s::Int64; us::Int32; pad::Int32; end
struct RUsage; ut::TimeVal; st::TimeVal; rest::NTuple{14,Int64}; end
function cpu_seconds()
    r = Ref{RUsage}()
    ccall(:getrusage, Cint, (Cint, Ref{RUsage}), 0, r)
    u = r[]
    return u.ut.s + u.ut.us / 1e6 + u.st.s + u.st.us / 1e6
end
mark(label) = (println(stderr, "MARK ", label, " ", time(), " ", cpu_seconds()); flush(stderr))

mark("start")
using Helix
using Base.ScopedValues: with
mark("using")

const EXAMPLES = get(ENV, "HELIX_EXAMPLES", joinpath(@__DIR__, "..", "..", "tutorials"))
file = ARGS[1]
quiet(f) = with(f, Helix.FLOW_EVENT_SINK => ev -> nothing, Helix.HOSTED_SOLVE => true)

Helix.prewarm()
mark("prewarm")
quiet(() -> solve_model(build_model(joinpath(EXAMPLES, file))))
mark("solve1")
GC.gc(true)
mark("gc1")
quiet(() -> solve_model(build_model(joinpath(EXAMPLES, file))))
mark("solve2")
println(stderr, "MAXRSS ", Sys.maxrss() / 2^30)
