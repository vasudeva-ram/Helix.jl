# prewarm_autostart.jl — the automatic warm-up starts only in an
# interactive session with threads, and says so (Vasudeva, 2026-10-31).
#
# A script's first solve follows `using Helix` at once, and the warm-up only
# competes with it (Krusell–Smith as a script: 163 s with it, 145 s without).
# Both automatic kick-off points (`__init__` and the prefetch worker) ask
# `_auto_prewarm_wanted()`. The suite runs as a script, so it is false here
# whatever HELIX_PREWARM says.
using Test
import Helix

@testset "the automatic warm-up: interactive sessions only, announced" begin
    @test !isinteractive()
    wanted = Helix._auto_prewarm_wanted
    saved = get(ENV, "HELIX_PREWARM", nothing)
    try
        ENV["HELIX_PREWARM"] = "1"
        @test !wanted()                                         # this script
        # `workload`: whether Helix's package image holds compiled tutorials.
        @test  wanted(interactive = true,  nthreads = 4, workload = false)
        @test !wanted(interactive = true,  nthreads = 4, workload = true)   # already in the image
        @test !wanted(interactive = false, nthreads = 4, workload = false)  # a script
        @test !wanted(interactive = true,  nthreads = 1, workload = false)  # would block the REPL
        ENV["HELIX_PREWARM"] = "0"
        @test !wanted(interactive = true,  nthreads = 4, workload = false)  # opted out
    finally
        saved === nothing ? delete!(ENV, "HELIX_PREWARM") : (ENV["HELIX_PREWARM"] = saved)
    end

    # The notice printed when it starts: registered, complete, and naming the
    # way to turn it off.
    @test Helix.registry_entry(:HX_JAC_PREWARM) !== nothing
    txt = Helix._display_text(:HX_JAC_PREWARM, "info"; wrap = false)
    @test occursin("background", txt)
    @test occursin("ENV[\"HELIX_PREWARM\"] = \"0\"", txt)
    @test !occursin(r"\{\w+\}", txt)
end
