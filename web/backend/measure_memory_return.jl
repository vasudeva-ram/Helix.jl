# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# measure_memory_return.jl — what a worker's memory after a solve consists of,
# and how much a full collection plus glibc's malloc_trim gives back
# (2026-10-18). Linux only (malloc_trim is glibc's; the cgroup files are
# read for the container's view). Run inside the hosted image, e.g.
#
#   docker run --rm --cpus=8 --memory=7g --memory-swap=7g -e HELIX_PREWARM=0 helix:sys2 \
#       sh -c 'export JULIA_CPU_TARGET=$(cat /etc/julia-cpu-target); exec julia --project=. \
#              --sysimage=/helix/helix.so --threads=8 web/backend/measure_memory_return.jl \
#              one-asset-hank/OneAssetHANK-Tutorial.yaml'

using Helix
using Base.ScopedValues: with

function memory_line()
    stat = Dict(split(l)[1] => parse(Int, split(l)[2]) for l in readlines("/sys/fs/cgroup/memory.stat"))
    current = parse(Int, strip(read("/sys/fs/cgroup/memory.current", String)))
    rss = parse(Int, split(only(filter(l -> startswith(l, "VmRSS"), readlines("/proc/self/status"))))[2]) * 1024
    g(x) = round(x / 2^30, digits = 2)
    return "container $(g(current)) | anon $(g(stat["anon"])) | file $(g(stat["file"])) | " *
           "process RSS $(g(rss)) | Julia live heap $(g(Base.gc_live_bytes())) | JIT code $(g(Base.jit_total_bytes()))"
end
step(label) = (println("STEP ", rpad(label, 30), memory_line()); flush(stdout))
trim() = ccall(:malloc_trim, Cint, (Csize_t,), 0)

const EXAMPLES = get(ENV, "HELIX_EXAMPLES", joinpath(@__DIR__, "..", "..", "tutorials"))
solve(file) = with(Helix.FLOW_EVENT_SINK => ev -> nothing, Helix.HOSTED_SOLVE => true) do
    solve_model(build_model(joinpath(EXAMPLES, file)))
end

file = ARGS[1]
step("start")
Helix.prewarm();                 step("warm")
GC.gc(true); trim();             step("warm, collected + trimmed")
t = @elapsed (s = solve(file));  step("after solve ($(round(t, digits = 1)) s)")
t = @elapsed GC.gc(true);        step("after full GC ($(round(t, digits = 1)) s)")
t = @elapsed (r = trim());       step("after malloc_trim ($(round(t, digits = 1)) s, ret $r)")
println("RESULT object $(round(Base.summarysize(s) / 2^30, digits = 3)) GB"); flush(stdout)
s = nothing; GC.gc(true); trim(); step("result dropped, GC + trim")
t = @elapsed (s = solve(file));  step("after 2nd solve ($(round(t, digits = 1)) s)")
GC.gc(true); trim();             step("2nd, GC + trim")
