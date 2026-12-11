# quiet_runs.jl — a quiet run (the prewarm, the prefetch worker) never touches
# the display state of a visible run (run isolation plan, Phase 3). SolveFlow
# already follows this rule for the log and the Monitor feed; these are the
# places that broke it.
using Test
import Helix
import Helix: helix_warn
using Base.ScopedValues: with
using Base.CoreLogging: with_logger, NullLogger

@testset "quiet runs leave a visible run's display state alone" begin
    @testset "message maxlog: a quiet run neither spends nor resets the quota" begin
        evs = Any[]
        kkt() = helix_warn(:HX_SS_KKT_AT_SS; maxlog = 2, n = 1, n_benign = 0)
        quietly(f) = with(Helix.FLOW_QUIET => true) do
            with_logger(f, NullLogger())
        end
        Helix._stage_reset!()                                  # a visible run starts
        with_logger(NullLogger()) do
            with(Helix.FLOW_EVENT_SINK => ev -> push!(evs, ev)) do
                quietly(() -> foreach(_ -> kkt(), 1:3))        # the prewarm warns 3×
                kkt(); kkt()                                   # the visible run: quota 2
                quietly(Helix._stage_reset!)                   # the prewarm starts a stage
                kkt()                                          # third visible: capped
            end
        end
        # Before the fix: the quiet warnings spent the quota (0 fed), then the
        # quiet reset refilled it (1 fed).
        @test count(ev -> ev.kind === :message && ev.id == "HX-SS-KKT-AT-SS", evs) == 2
        Helix._stage_reset!()
    end

    @testset "branch count: a quiet build does not overwrite a visible build's" begin
        path = joinpath(mktempdir(), "quiet_build.yaml")
        write(path, Helix._PREWARM_YAML)                       # a branching household block
        Helix._LAST_HET_BRANCHES[] = 99                        # a visible build's count
        with(Helix.FLOW_QUIET => true) do
            with_logger(NullLogger()) do
                Helix.build_model_from_yaml(path)
            end
        end
        @test Helix._LAST_HET_BRANCHES[] == 99
        Helix._LAST_HET_BRANCHES[] = 1
    end
end
