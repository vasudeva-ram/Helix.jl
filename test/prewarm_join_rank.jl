# prewarm_join_rank.jl — a model without a household block does not wait for
# the background warm-up (TODO.md NEXT UP, "The background Enzyme warm-up slows
# a cold first solve of a model that barely uses Enzyme").
#
# The Jacobian stage joined an in-flight warm-up for every model. A model
# without a household block shares nothing with it (its Jacobian is the direct
# block alone), so the join only made it wait: cold RBC 136 s with the warm-up
# in flight against 52 s without, 92 s of it in the wait (2026-10-31, 4
# threads, while the warm-up was Enzyme's compile). Here a stand-in warm-up is
# held in flight while RBC is solved: the solve must finish without it.
using Test
import Helix

@testset "a model without a household block does not wait for the warm-up" begin
    path = joinpath(@__DIR__, "..", "tutorials", "rbc", "RBC-Tutorial.yaml")
    real = Helix._PREWARM_TASK[]          # the suite runs with HELIX_PREWARM=0;
    real === nothing || wait(real)        # a real warm-up, if any, finishes first
    release = Base.Event()
    standin = Threads.@spawn wait(release)
    saved = Helix._PREWARM_TASK[]
    try
        Helix._PREWARM_TASK[] = standin
        @test Helix.is_rank(redirect_stdout(() -> Helix.build_model(path), devnull))
        solve = Threads.@spawn redirect_stdout(devnull) do
            Helix.solve_model(Helix.build_model(path))
        end
        finished = timedwait(() -> istaskdone(solve), 600) === :ok
        @test finished
        @test finished && !istaskfailed(solve)
        @test !istaskdone(standin)          # it finished while the warm-up was "running"
    finally
        notify(release)
        wait(standin)
        Helix._PREWARM_TASK[] = saved
    end
end
