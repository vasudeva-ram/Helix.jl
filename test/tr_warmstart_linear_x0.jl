# tr_warmstart_linear_x0.jl — the 2026-08-28 transition-driver defaults:
#   (1) find_ss records the household warm start; get_steady_state exposes it.
#   (2) NewtonRaphsonHANK warmstart=:keep and :reset both converge on KS to the
#       same path (KS is robust to cold seeds — the two-asset case is the slow
#       test); the driver rejects an unknown policy.
#   (3) the production solve starts from the perturbation path (2026-09-17;
#       the driver's own first-order first step is gone) and converges in no
#       more iterations than the driver started from the flat path.
#   (4) save_steady_state persists the warm start; the store hands it back.
using Test, LinearAlgebra, SparseArrays
import Helix
import Helix: build_model_from_yaml, get_steady_state, getSteadyStateJacobian,
              build_residual_fn, build_transition_reduction, generate_exog_paths,
              NewtonRaphsonHANK, vars_of_type

const _KS_YAML = joinpath(@__DIR__, "models", "krusell_smith", "KrusellSmith_compiled.yaml")

@testset "transition driver — warm start + first-order first step (KS)" begin
    spec = build_model_from_yaml(_KS_YAML)
    ss   = get_steady_state(spec)
    mod  = ss.model
    cf   = mod.compiled_functions

    @testset "find_ss records the household warm start" begin
        @test hasproperty(cf, :ss_warmstart)
        @test cf.ss_warmstart[] !== nothing
        @test Helix._restore_ss_warmstart!(mod) === true
    end

    J   = Helix.get_jacobian(ss)
    T1  = mod.compspec.T - 1
    exog_paths = generate_exog_paths(mod, T1)
    tr     = build_transition_reduction(spec)
    has_tr = !isempty(tr.sequential_steps)
    trk = has_tr ? tr : nothing
    x0  = Helix._flat_x0(mod, trk, ss.ss_ending)

    @testset "the production solve starts from the perturbation path" begin
        flat = NewtonRaphsonHANK(x0, J, exog_paths, mod, ss.ss_initial, ss.ss_ending;
                                 solver = :gmres, max_iter = 50, tr = trk)
        prod = Helix.solve_transition(ss, J)
        @test flat.converged && prod.diagnostics.converged
        @test prod.diagnostics.n_iterations <= flat.n_iterations
        xf  = has_tr ? Helix.expand_x_full(flat.x, exog_paths, mod, tr, ss.ss_initial, ss.ss_ending) : flat.x
        n_e = mod.compspec.n_endog
        for (j, k) in enumerate(vars_of_type(mod, :endogenous))
            k in (:K, :r) || continue
            @test maximum(abs.(prod.sequences[k] .- xf[j:n_e:end])) < 1e-6
        end
    end

    @testset "keep and reset converge to the same path; bad policy rejected" begin
        rk = NewtonRaphsonHANK(x0, J, exog_paths, mod, ss.ss_initial, ss.ss_ending;
                               solver = :gmres, max_iter = 50, tr = trk, warmstart = :keep)
        rr = NewtonRaphsonHANK(x0, J, exog_paths, mod, ss.ss_initial, ss.ss_ending;
                               solver = :gmres, max_iter = 50, tr = trk, warmstart = :reset)
        @test rk.converged && rr.converged
        @test maximum(abs.(rk.x .- rr.x)) < 1e-6
        @test rk.n_iterations <= rr.n_iterations + 1    # a warm start never costs iterations
        @test_throws ArgumentError NewtonRaphsonHANK(x0, J, exog_paths, mod, ss.ss_initial,
                                                     ss.ss_ending; tr = trk, warmstart = :warm)
    end

    @testset "perturbation → nonlinear continuation: solve_transition(spec, solved)" begin
        pert = Helix.solve_perturbation(ss, J)
        @test isempty(pert.policies)                       # perturbation stores no policies
        nonlin = Helix.solve_transition(spec, pert)
        @test nonlin isa Helix.SolvedModel
        @test nonlin.diagnostics.converged
        @test !isempty(nonlin.policies)
        # same path as the from-scratch nonlinear solve, and close to the linear one
        full = Helix.solve_transition(ss, J)
        for k in (:K, :r)
            @test maximum(abs.(nonlin.sequences[k] .- full.sequences[k])) < 1e-8
            dev_lin = maximum(abs.(pert.sequences[k] .- full.sequences[k]))
            dev_ss  = maximum(abs.(full.sequences[k] .- full.sequences[k][end]))
            @test dev_lin < 0.2 * dev_ss                   # first-order ≈ nonlinear on KS
        end
    end

    @testset "save_steady_state persists the warm start; use= restores it" begin
        dir = mktempdir()
        store = Helix.save_steady_state(ss, joinpath(dir, "ks"))
        pl = Helix._load_use_ss(store, :ending, nothing)
        @test hasproperty(pl, :egm) && pl.egm !== nothing
        pl0 = Helix._load_use_ss(store, :initial, nothing)
        # One steady state (a transitory shock): `use` reads only the `initial`
        # label, so it carries the snapshot too (2026-11-29, cache review item 4).
        # With two steady states only the ending label carries it.
        @test (pl0.egm !== nothing) == (ss.ss_initial === ss.ss_ending)
        # structural equality with the in-memory snapshot
        snap = cf.ss_warmstart[]
        flat(s) = s isa Tuple ? [s] : s
        for (a, b) in zip(flat(snap), flat(pl.egm)), (sa, sb) in zip(a, b)
            if sa === nothing
                @test sb === nothing
            else
                @test all(isapprox(sa[i], sb[i]) for i in eachindex(sa))
            end
        end
        cf.reset_egm_warmstart!()
        ss_use = get_steady_state(spec; use = ss)
        @test ss_use.diagnostics.ending.converged
        @test cf.ss_warmstart[] !== nothing
    end
end
