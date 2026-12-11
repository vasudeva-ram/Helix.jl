# trace_workload.jl — the workload a Helix sysimage is built from (2026-10-17).
# build.jl runs this file in an ordinary Julia process with --trace-compile and
# compiles the recorded signatures into the image.
#
# Running the workload in the image-writing process instead (`script =`) would
# also save each model's own generated code, but Helix code run there
# segfaulted (a call through a null address): first Enzyme's warm-up, then,
# with Enzyme kept out, RBC's steady-state Newton search. A replayed trace
# cannot recreate code generated at run time (RuntimeGeneratedFunctions), so
# the image holds Helix's machinery and the packages' code, not the tutorials'
# own functions. (Helix used Enzyme until 2026-11-01.)
#
# Workload: the solver warm-up and full solves of the tutorials named in
# HELIX_SYSIMAGE_TUTORIALS, as the server's job runner does them.

using Helix
using Base.ScopedValues: with

const ROOT = normpath(joinpath(@__DIR__, "..", ".."))
const TUTORIALS = filter(!isempty, strip.(split(get(ENV, "HELIX_SYSIMAGE_TUTORIALS",
    "rbc/RBC-Tutorial.yaml,krusell_smith/KrusellSmith-Tutorial.yaml"), ",")))

say(x...) = (println("[trace] ", x...); flush(stdout))

t0 = @elapsed Helix.prewarm()
say("prewarm: $(round(t0, digits = 1)) s  (error: $(Helix._PREWARM_ERR[]))")
for file in TUTORIALS
    local t = @elapsed with(Helix.FLOW_EVENT_SINK => ev -> nothing,
                      Helix.SOLVE_CANCEL    => Ref(false),
                      Helix.HOSTED_SOLVE    => true) do
        solve_model(build_model(joinpath(ROOT, "tutorials", file)))
        nothing
    end
    say("$file: $(round(t, digits = 1)) s  maxrss $(round(Sys.maxrss() / 2^30, digits = 2)) GB")
end
