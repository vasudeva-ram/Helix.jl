# twoasset_jacobian_jvp.jl (slow, ~10 min) — the assembled two-asset steady-state
# Jacobian J̄ applied to a direction equals the true directional derivative of
# the residual at the steady state, in BOTH reduction modes. Promoted from
# bench/scratch_jbi/jbi_column_probe_twoasset.jl (WS-A close-out, 2026-08-27:
# "JBI/JFI/assembly/reduction EXACT, cos 1.0 both modes"). Uses a FRESH
# steady state (a deserialized one does not carry the household warm start —
# see Docs/transition_warmstart.md).
using Test, LinearAlgebra, SparseArrays, Random
import ForwardDiff
import Helix
import Helix: build_model_from_yaml, get_steady_state, build_transition_reduction,
              getSteadyStateJacobian, getSteadyStateJacobianReduced, build_residual_fn,
              vars_of_type

@testset "two-asset HANK — J̄·v == JVP of the residual at the SS (both reduction modes)" begin
    yaml = joinpath(@__DIR__, "models", "two-asset-hank", "TwoAsset_compiled.yaml")
    spec = build_model_from_yaml(yaml)
    ss   = get_steady_state(spec)
    @test ss.diagnostics.ending.converged
    mod  = ss.model
    T1   = mod.compspec.T - 1
    ek   = vars_of_type(mod, :exogenous)
    flat = NamedTuple{Tuple(ek)}(Tuple(fill(Float64(ss.ss_ending.vars[k]), T1) for k in ek))
    rng  = MersenneTwister(11)

    function check(J, rf, x_ss, tag)
        Helix._restore_ss_warmstart!(mod)
        f0 = Vector{Float64}(rf(x_ss, flat))
        @test norm(f0) < 1e-6
        for trial in 1:2
            v = randn(rng, length(x_ss)); v ./= norm(v)
            Helix._restore_ss_warmstart!(mod)
            jvp = ForwardDiff.derivative(t -> Vector(rf(x_ss .+ t .* v, flat)), 0.0)
            Jv  = J * v
            cosθ = dot(jvp, Jv) / (norm(jvp) * norm(Jv))
            @info "$tag trial $trial" cosθ rel = norm(jvp - Jv) / norm(jvp)
            @test cosθ > 0.999
            @test norm(jvp - Jv) < 1e-2 * norm(jvp)
        end
    end

    tr = build_transition_reduction(spec)
    @test !isempty(tr.sequential_steps)
    Helix._restore_ss_warmstart!(mod)
    J_on = getSteadyStateJacobianReduced(ss.ss_ending, mod, tr)
    rf_on = build_residual_fn(mod, ss.ss_ending, ss.ss_ending; tr = tr)
    sk = tr.genuine_var_keys
    x_on = Float64[ss.ss_ending.vars[sk[j]] for t in 1:T1 for j in eachindex(sk)]
    check(J_on, rf_on, x_on, "reduction ON")

    Helix._restore_ss_warmstart!(mod)
    J_off = getSteadyStateJacobian(ss.ss_ending, mod)
    rf_off = build_residual_fn(mod, ss.ss_ending, ss.ss_ending)
    ek2 = collect(vars_of_type(mod, :endogenous))
    x_off = Float64[ss.ss_ending.vars[ek2[j]] for t in 1:T1 for j in eachindex(ek2)]
    check(J_off, rf_off, x_off, "reduction OFF")

    # ── The household kernel, column by column (A2, 2026-12-12; promoted from
    # bench/scratch_jbi/jbi_column_probe_twoasset.jl). Column k of the
    # production backward-iteration Jacobian is the response of every tracked
    # policy, at every date and grid point, to variable k one period before the
    # end. It must equal the ForwardDiff derivative of `BackwardIteration`
    # along that same unit direction. The check above sees the kernel only
    # through J̄·v, after the distribution has averaged it.
    @testset "household kernel: a JBI column == the JVP of BackwardIteration" begin
        st  = ss.ss_ending
        tk  = Helix._hh_forward_layout(st, mod).track_keys
        ne  = length(ek2)
        back(xv) = (ps = Helix.BackwardIteration(xv, flat, mod, st);
                    vcat([vcat([vec(m) for m in ps[k]]...) for k in tk]...))
        Helix._restore_ss_warmstart!(mod)
        JBI, _ = Helix.getIntdJacobians(st, x_off, flat, mod)
        for v in (:w, :rb, :ra)
            k = findfirst(==(v), ek2)
            @test k !== nothing
            k === nothing && continue
            dir = zeros(length(x_off)); dir[end - ne + k] = 1.0
            Helix._restore_ss_warmstart!(mod)
            jv  = ForwardDiff.derivative(t -> back(x_off .+ t .* dir), 0.0)
            col = Vector(JBI[:, k])
            rel = maximum(abs, col .- jv) / maximum(abs, jv)
            @info "JBI column $v" rel size = maximum(abs, jv)
            @test rel < 1e-8
        end
    end

    # ── The branch chosen at each grid point (A2, 2026-12-12). In August 2026
    # the accepted steady state held a layer of 543 grid points on the branch
    # where the liquid asset's constraint binds, with a negative multiplier
    # (down to -0.069 of λ): a branch that fails its own condition. The
    # selection is looked at once at the accepted point: no chosen branch may
    # bind a constraint with a negative multiplier, and the grid points where no
    # branch passed (the unconstrained branch asked just outside its knots, a
    # tie at the kink) must stay few and nearly empty of households.
    @testset "branch selection at the steady state: no binding branch with a negative multiplier" begin
        st = ss.ss_ending
        xV = Float64[st.vars[k] for k in Helix.var_names(spec)]
        Helix._restore_ss_warmstart!(mod)
        Helix._debug_branch_select[] = Any[]
        try
            mod.compiled_functions.value_fn(st.value, xV, mod)
        finally
            global snaps_a2 = Helix._debug_branch_select[]
            Helix._debug_branch_select[] = nothing
            Helix._restore_ss_warmstart!(mod)
        end
        @test !isempty(snaps_a2)
        s = snaps_a2[end]
        D = reshape(st.D, size(s.chosen))
        worst, nofeas, mass = 0.0, 0, 0.0
        for j in axes(s.chosen, 2), i in axes(s.chosen, 1)
            b = s.chosen[i, j]
            if !any(@view s.feas[i, j, :])
                nofeas += 1; mass += D[i, j]
            end
            for (k, μ) in enumerate(s.comp_lag_syms)
                s.binding_patterns[b][k] && (worst = min(worst, s.branch_results[b][μ][i, j]))
            end
        end
        @info "branch selection at the two-asset steady state" worst nofeas mass
        @test worst >= -1e-8
        @test nofeas <= 50
        @test mass < 2e-3
    end

    # ── The steady state through the `use:` verifier (A2, 2026-12-12). The
    # search accepts a point on the reduced rows. The verifier takes the saved
    # point as given, solves the household block once, and evaluates every
    # equation with no reduction, no probe and no solver: an independent
    # check that the accepted point solves the whole model.
    @testset "the accepted steady state passes the `use:` verifier" begin
        loc  = joinpath(mktempdir(), "twoasset_ss")
        Helix.save_steady_state(ss, loc)
        s0   = spec.ss_ending
        sswp = Helix.SteadyStateSpec(s0.fixed, s0.guesses, s0.lower_bounds,
                                     s0.upper_bounds, s0.fixed_params, (loc, nothing))
        ss2, _, diag2 = Helix.find_ss(spec, sswp, "ending")
        @test diag2.converged
        hk = Set(vars_of_type(spec, :heterogeneous))
        s1 = ss.ss_ending
        @test all(ss2.vars[k] == s1.vars[k] for k in keys(s1.vars) if k ∉ hk)
        @test all(isapprox(ss2.vars[k], s1.vars[k]; rtol = 1e-7, atol = 1e-7) for k in hk)
        @test isapprox(ss2.D, s1.D; rtol = 1e-6)
    end
end
