# solve_cancel.jl — cooperative cancellation ("Stop solve", 2026-08-28).
#
# `Helix.SOLVE_CANCEL` is a task-scoped flag the solve polls at stage
# boundaries and at the heartbeat poke points; when raised, the next check
# throws `SolveCancelled`. Two properties matter and are pinned here:
#
#   1. Off by default: with no scope set, the checks are no-ops and a solve is
#      untouched (the REPL never pays for this).
#   2. A stop raised MID-SEARCH surfaces — the steady-state search wraps its
#      residual evaluations in swallow-all `catch` blocks (a throw becomes a
#      1e6 residual), and a cancellation must pass through them rather than be
#      digested as a bad point. The test raises the flag from inside the
#      FLOW_EVENT_SINK when the initial-SS stage begins, so the throw happens
#      inside the household sweep, under those catches.
#
# Vehicle: the embedded synthetic mini-KS (SolveFlow._PREWARM_YAML).

using Base.ScopedValues: with

@testset "SOLVE_CANCEL — checks are no-ops without a scope, throw with one" begin
    @test Helix.SOLVE_CANCEL[] === nothing
    @test Helix._cancel_check!() === nothing
    @test Helix._ss_hb_poke!() === nothing
    @test Helix._tr_hb_poke!() === nothing

    flag = Ref(false)
    with(Helix.SOLVE_CANCEL => flag) do
        @test Helix._cancel_check!() === nothing     # raised later, not yet
        flag[] = true
        @test_throws Helix.SolveCancelled Helix._cancel_check!()
        @test_throws Helix.SolveCancelled Helix._ss_hb_poke!()
        @test_throws Helix.SolveCancelled Helix._tr_hb_poke!()
        @test_throws Helix.SolveCancelled Helix._stage_begin(:model_setup)
    end
    @test Helix._cancel_check!() === nothing         # scope gone, flag irrelevant

    # The unwrapper sees through the wrappers a throw inside a threaded region
    # arrives in.
    @test Helix._is_cancelled(Helix.SolveCancelled())
    @test !Helix._is_cancelled(ErrorException("x"))
    t = Threads.@spawn throw(Helix.SolveCancelled())
    wrapped = try; wait(t); nothing; catch e; e; end
    @test wrapped isa TaskFailedException
    @test Helix._is_cancelled(wrapped)
    @test Helix._is_cancelled(CompositeException([ErrorException("x"), wrapped]))
    @test !Helix._is_cancelled(CompositeException([ErrorException("x")]))
    @test occursin("stopped", sprint(showerror, Helix.SolveCancelled()))
end

@testset "SOLVE_CANCEL — a stop raised mid-search surfaces through the SS catches" begin
    logdir = mktempdir()
    withenv("HELIX_LOG_DIR" => logdir) do
        dir  = mktempdir()
        path = joinpath(dir, "mini_cancel.yaml")
        write(path, Helix._PREWARM_YAML)
        spec = build_model(path)

        # Raise the flag the moment the initial-SS stage opens: the first check
        # after that is a heartbeat poke inside the household sweep, i.e.
        # inside the residual evaluation the search wraps in `catch`.
        flag   = Ref(false)
        stages = Symbol[]
        sink   = ev -> (ev.kind === :stage_begin && (push!(stages, ev.stage);
                        ev.stage === :ss_initial && (flag[] = true)); nothing)
        err = with(Helix.SOLVE_CANCEL => flag, Helix.FLOW_EVENT_SINK => sink) do
            try
                solve_model(spec)
                nothing
            catch e
                e
            end
        end
        @test err !== nothing
        @test Helix._is_cancelled(err)
        @test :ss_initial in stages
        @test !(:jacobian in stages)       # nothing after the stopped stage ran
    end

    # The same model solves normally without the scope — the flag left no
    # global trace (the check reads a ScopedValue, not a Ref).
    @test Helix.SOLVE_CANCEL[] === nothing
end

@testset "SOLVE_CANCEL — a stop raised during the Jacobian stage lands inside it" begin
    # The J̄ assembly has its own check points (JBI columns, JFI seeds), so a
    # stop pressed during Jacobian does not wait for Transition solve to open.
    logdir = mktempdir()
    withenv("HELIX_LOG_DIR" => logdir) do
        dir  = mktempdir()
        path = joinpath(dir, "mini_cancel_jac.yaml")
        write(path, Helix._PREWARM_YAML)
        spec = build_model(path)
        ss   = get_steady_state(spec)
        flag   = Ref(false)
        stages = Symbol[]
        sink   = ev -> (ev.kind === :stage_begin && (push!(stages, ev.stage);
                        ev.stage === :jacobian && (flag[] = true)); nothing)
        err = with(Helix.SOLVE_CANCEL => flag, Helix.FLOW_EVENT_SINK => sink) do
            try; get_jacobian(ss); nothing; catch e; e; end
        end
        @test err !== nothing
        @test Helix._is_cancelled(err)
        @test stages == [:jacobian]
    end
end

@testset "HX-RUN-STOPPED — the stopped closer renders and feeds" begin
    txt = Helix.helix_msg(:HX_RUN_STOPPED)
    @test endswith(txt, "■ User stopped the model solve.")   # helix_msg carries the id prefix
    evs = Any[]
    with(Helix.FLOW_EVENT_SINK => ev -> push!(evs, ev)) do
        @test_nowarn Helix.helix_print(:HX_RUN_STOPPED)
    end
    @test count(ev -> ev.kind === :message && ev.id == "HX-RUN-STOPPED", evs) == 1
end
