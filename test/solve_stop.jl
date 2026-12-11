# solve_stop.jl — solve_model stops on SS failure and returns the
# SteadyStateResult; a failed initial SS skips the ending search.
# (Settled 2026-08-13: the stop is control flow, delivered as a warning —
# HX-SS-SOLVE-STOPPED — never a throw; web and REPL users alike keep the
# floored point + diagnostics in hand.)
#
# Vehicle: the embedded synthetic mini-KS (SolveFlow._PREWARM_YAML) with
# `ss_reduction: false` and bounds on `rk` in the initial steady state that
# leave its steady-state value out, so no search can converge. (Until
# 2026-12-01 the unreduced search failed by itself; Levenberg–Marquardt, which
# now starts with the Newton step, solves it.)
# An `ending:` block (shocked Z) makes it two-SS so the skip path runs.

@testset "solve_model stop-on-SS-failure + ending-SS skip" begin
    logdir = mktempdir()
    withenv("HELIX_LOG_DIR" => logdir) do
        dir  = mktempdir()
        yaml = replace(Helix._PREWARM_YAML,
                       "steady_states:\n  initial:" =>
                       "steady_states:\n  ending:\n    fixed:\n      Z: 1.05\n    guesses:\n      w: 1.3, (0.0, Inf)\n      K̃: 7.5, (0.0, Inf)\n      rk: 0.085, (0.0, 1.0)\n  initial:";
                       count = 1)
        @assert occursin("      rk: 0.085, (0.0, 1.0)\n\nsolution:", yaml)
        yaml = replace(yaml, "      rk: 0.085, (0.0, 1.0)\n\nsolution:" =>
                             "      rk: 0.3, (0.25, 1.0)\n\nsolution:"; count = 1)
        yaml = replace(yaml, "solution:" => "solution:\n  ss_reduction: false"; count = 1)
        # The path of Z ends at its value in the ending steady state (checked at
        # the parse since 2026-12-02).
        @assert occursin("ar1_path(z_0 = 1.0,", yaml)
        yaml = replace(yaml, "ar1_path(z_0 = 1.0," => "ar1_path(z_0 = 1.05,"; count = 1)
        path = joinpath(dir, "mini_stop.yaml")
        write(path, yaml)
        spec = build_model(path)
        @test spec.ss_initial !== spec.ss_ending      # genuinely two-SS
        @test spec.compspec.reduce_ss == false

        result = solve_model(spec)

        # The pipeline stopped after the SS stage and handed back the
        # diagnostic object — not a SolvedModel, and never a throw.
        @test result isa Helix.SteadyStateResult
        @test !result.diagnostics.initial.converged
        @test !result.diagnostics.ending.converged

        # The ending search was skipped, not run from the floored point's
        # calibration: its diagnostics mirror the initial failure and the
        # stage logged the skip one-liner.
        @test result.diagnostics.ending === result.diagnostics.initial
        log = read(solve_log_path(), String)
        @test occursin("[HX-RUN-SS-SKIP] Skipped — the initial steady state did not converge", log)
        @test occursin("WARN  [HX-SS-SOLVE-STOPPED]", log)
        @test !occursin("── Jacobian", log)           # never reached the Jacobian stage
    end
end
