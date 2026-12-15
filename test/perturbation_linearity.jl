# perturbation_linearity.jl — a first-order response is linear in the shock and
# does not depend on the transition reduction (2026-10-30).
#
# Until 2026-10-30 `solve_perturbation` took the shock's effect on the residual,
# F_Z·dZ, and the sequentialized variables' response, M_U·dU + M_Z·dZ, as
# ½[f(+ΔZ) − f(−ΔZ)] at the full size of the shock. That leaves the third and
# higher orders: two-beta's responses were off by up to 6% of their peak,
# one-asset HANK's by 1%. Both are JVPs now. Two checks per model, each against
# the model's largest response:
#   - the referee: the same YAML with `transition_reduction: false`, where the
#     shock moves only its own equation, so the answer is the exact first-order
#     one whatever the solver does with the shock;
#   - linearity: halving the shock halves every response.
# Earlier checks compared two REDUCED builds, which share the error; the
# referee does not. RBC's technology shock enters nonlinearly (F_Z·dZ), NK's
# monetary shock reaches the core through the recovery; one-asset HANK's
# reaches the household through sequentialized prices (slow).
using Test
import Helix
import Helix: build_model_from_yaml

@isdefined(run_test) || (run_test(tags...) = true)

const _PL_ROOT = joinpath(@__DIR__, "..", "tutorials")
const _PL_SOLUTION = "solution:\n  method: \"perturbation\"\n"

function _pl_variant(src::String, edits::Pair{String,String}...)
    txt = read(src, String)
    for (a, b) in edits
        occursin(a, txt) || error("perturbation_linearity: `$a` not found in $src")
        txt = replace(txt, a => b)
    end
    p = joinpath(mktempdir(), basename(src))
    write(p, txt)
    return p
end

function _pl_irfs(path::String)
    sm = redirect_stdout(devnull) do
        Helix.solve_model(build_model_from_yaml(path))
    end
    z = only(keys(sm.irfs_by_shock))
    return sm.irfs_by_shock[z]
end

# `edits` apply to all three runs: RBC solves its steady state to 1e-12, since
# the two builds linearize at their own steady states and at the YAML's 1e-8
# those differ by about that much (measured: 1.2e-8 at 1e-8, 1.5e-14 at 1e-12).
function _pl_check(name::String, yaml::String, σ_line::String, σ_half::String;
                   edits::Tuple = (), rtol::Float64 = 1e-8)
    @testset "$name" begin
        yaml  = isempty(edits) ? yaml : _pl_variant(yaml, edits...)
        base  = _pl_irfs(yaml)
        unred = _pl_irfs(_pl_variant(yaml, _PL_SOLUTION => _PL_SOLUTION * "  transition_reduction: false\n"))
        half  = _pl_irfs(_pl_variant(yaml, σ_line => σ_half))
        names = [k for k in keys(base) if haskey(unred, k) && haskey(half, k)]
        big   = maximum(maximum(abs, base[k]) for k in names)
        worst_ref = maximum(maximum(abs.(base[k] .- unred[k])) for k in names) / big
        worst_lin = maximum(maximum(abs.(2 .* half[k] .- base[k])) for k in names) / big
        @test worst_ref <= rtol      # reduced == no reduction
        @test worst_lin <= rtol      # linear in the shock
    end
end

@testset "perturbation — linear in the shock, independent of the reduction" begin
    _pl_check("RBC (technology shock)", joinpath(_PL_ROOT, "rbc", "RBC-Tutorial.yaml"),
              "σ_e = 0.01)", "σ_e = 0.005)";
              edits = ("description: \"Convergence tolerance\"\n      value: 1.0e-8" =>
                       "description: \"Convergence tolerance\"\n      value: 1.0e-12",))
    _pl_check("NK (monetary shock)", joinpath(_PL_ROOT, "nk", "NK-Tutorial.yaml"),
              "σ_e = -0.0025)", "σ_e = -0.00125)")
    run_test(:slow) &&
        _pl_check("One-asset HANK (the household channel)",
                  joinpath(_PL_ROOT, "one-asset-hank", "OneAssetHANK-Tutorial.yaml"),
                  "σ_e = -0.0025)", "σ_e = -0.00125)")
end
