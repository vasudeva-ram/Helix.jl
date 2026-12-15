# The interface of `SolvedModel` and `SteadyStateResult` (2026-12-14), and the
# perturbation solve between two different steady states.
#
#   1. Both objects hold the two steady states as `initial` and `ending`, and
#      each is the `SteadyState` itself.
#   2. The REPL displays name the fields and print no array.
#   3. With two steady states, every derivative of the perturbation solve is
#      taken at the ending steady state. The reduced and the unreduced search
#      then agree, the path ends at the ending steady state, and the response
#      to a transitory shock is the response of the model that starts at the
#      ending steady state. Before, on this RBC case, capital ended 0.197 under
#      its ending value under the reduction, and its response to the shock did
#      not die out.

using Test
using Helix

@testset "the interface of SolvedModel; perturbation between two steady states" begin
    rbc = joinpath(@__DIR__, "..", "tutorials", "rbc", "RBC-Tutorial.yaml")
    src = read(rbc, String)
    ending = "    ending:\n      fixed:\n        Z: 1.1\n      guesses:\n" *
             "        K: 7.5, (0.0, Inf)\n        K̃: 7.5, (0.0, Inf)\n        C: 1.3, (0.0, Inf)\n" *
             "        w: 1.3, (0.0, Inf)\n        rk: 0.085, (0.0, 1.0)\n\n"
    two   = "exogenous_vars:\n" => ending * "exogenous_vars:\n"
    at11  = "z_0 = 1.0," => "z_0 = 1.1,"
    quiet = "σ_e = 0.01)" => "σ_e = 0.0)"
    nored = "solution:\n" => "solution:\n  transition_reduction: false\n"
    pf    = "method: \"perturbation\"" => "method: \"perfect_foresight\""

    function with_file(f, edits...)
        s = src
        for (a, b) in edits
            @assert occursin(a, s) a
            s = replace(s, a => b; count = 1)
        end
        # In a folder of its own: the solve writes its log beside the model file.
        return mktempdir() do dir
            path = joinpath(dir, "RBC-interface.yaml")
            write(path, s)
            redirect_stdout(() -> f(path), devnull)
        end
    end
    solve(edits...) = with_file(p -> solve_model(build_model(p)), edits...)
    m(x) = maximum(abs, x)

    @testset "initial and ending are the SteadyState objects" begin
        ssr, solved = with_file() do p
            model = build_model(p)
            ssr   = get_steady_state(model)
            (ssr, Helix.solve_perturbation(ssr, get_jacobian(ssr)))
        end
        @test fieldnames(Helix.SteadyStateResult) == (:initial, :ending, :model, :spec, :diagnostics)
        @test fieldnames(Helix.SteadyState) == (:vars, :policies, :Λ, :D, :marg_value)
        @test ssr.initial isa Helix.SteadyState
        @test keys(solved.steady_states) == (:initial, :ending)
        @test solved.steady_states.initial === ssr.initial
        @test solved.steady_states.ending  === ssr.ending
        @test solved.steady_states.initial.vars.Y == ssr.initial.vars.Y

        for x in (ssr.initial, ssr, solved)
            long  = sprint(show, MIME"text/plain"(), x)
            short = sprint(show, x)
            @test count(==('\n'), long) <= 10          # the fields, not their arrays
            @test !occursin('\n', short)
            @test length(short) < 100
            @test startswith(long, string(nameof(typeof(x))))
        end
        long = sprint(show, MIME"text/plain"(), solved)
        for field in fieldnames(Helix.SolvedModel)
            field === :method || @test occursin(string(field), long)
        end
        @test occursin("perturbation", long)
        @test occursin("the same steady state", long)
    end

    @testset "perturbation between two steady states" begin
        red, red0 = solve(two, at11), solve(two, at11, quiet)
        unr, unr0 = solve(two, at11, nored), solve(two, at11, nored, quiet)
        one       = solve("Z: 1.0" => "Z: 1.1", at11)     # one steady state, at the ending one
        Ki, Ke    = red.steady_states.initial.vars.K, red.steady_states.ending.vars.K
        @test Ke - Ki > 1.0
        @test red.diagnostics.steady_state_change
        @test occursin("two different steady states", sprint(show, MIME"text/plain"(), red))

        # the reduction does not change the answer (the two searches solve
        # different linear systems, on a steady state found to 1e-8)
        for k in keys(unr0.sequences)
            @test m(red0.sequences[k] .- unr0.sequences[k]) < 1e-6
            @test m(red.sequences[k]  .- unr.sequences[k])  < 1e-6
        end
        # the path ends at the ending steady state
        @test abs(red0.sequences.K[end] - Ke) < 1e-4
        @test abs(red.sequences.K[end]  - Ke) < 1e-4
        # `irfs` is the path as its deviation from the INITIAL steady state, and
        # `Z` is the one shock, whether it only jumps to its new value (red0)
        # or also has a disturbance around it (red): its response is `irfs`
        for s in (red, red0)
            @test s.irfs.K == s.sequences.K .- Ki
            @test keys(s.irfs_by_shock) == (:Z,)
            @test s.irfs_by_shock.Z.K == s.irfs.K
        end
        @test abs(red0.irfs.K[end] - (Ke - Ki)) < 1e-4
        # the disturbance alone: its effect is the same as in the model that
        # starts at the ending steady state, and it dies out
        for k in keys(one.irfs)
            @test m((red.irfs[k] .- red0.irfs[k]) .- one.irfs[k]) < 1e-10
        end
        @test abs(red.irfs.K[end] - red0.irfs.K[end]) < 1e-4
        # the transition is linear in the displacement of the initial state:
        # first order, so it differs from the perfect-foresight path at second
        # order only (before: 0.17)
        exact = solve(two, at11, quiet, pf)
        @test exact.diagnostics.converged
        @test isempty(exact.irfs_by_shock)
        @test exact.irfs.K == exact.sequences.K .- Ki
        @test m(red0.sequences.K .- exact.sequences.K) < 0.05
    end
end
