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
end
