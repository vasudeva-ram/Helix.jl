# userfn_aggregate_jacobian.jl — a user function in an aggregate equation of a
# household model reaches the Jacobian (TODO NEXT UP 6, found 2026-09-28).
#
# `test/models/user_fn_demo/OneAssetUserFn.yaml` (`L = labor_demand(Y)`, unreduced)
# failed in `get_jacobian` with "no method matching labor_demand … method too
# new": Enzyme compiled the household Jacobian in the calling task's world,
# older than the build that included the function file. The household Jacobian
# now runs in the latest world for a model with a user function in an
# aggregate equation (`_household_jacobians`, 2026-10-31; for every model since
# 2026-11-01, when Helix stopped using Enzyme). Fixed, the one-asset model's Jacobian
# equals the unmodified model's to the bit. Here the same on the small model
# of Helix's warm-up: `Ld = pass_through(Ls)` against `Ld = Ls`, where Ls is a
# household aggregate (so the row is differentiated through the household).
using Test
import Helix

@testset "a user function in an aggregate equation of a household model" begin
    dir = mktempdir()
    write(joinpath(dir, "fns.jl"), "pass_through(scope, x) = x\n")
    unreduced(y) = replace(y, "  solver: \"gmres\"\n" =>
                              "  solver: \"gmres\"\n  transition_reduction: false\n")
    ref = unreduced(Helix._PREWARM_YAML)
    with_fn = replace(ref,
        "name: \"helix-prewarm (synthetic)\"" => "name: \"user fn in an aggregate\"\nfunction_file: \"fns.jl\"",
        "- expression: \"Ld = Ls\"" => "- expression: \"Ld = pass_through(Ls)\"")
    @test occursin("transition_reduction: false", ref)
    @test occursin("pass_through(Ls)", with_fn) && occursin("function_file", with_fn)
    write(joinpath(dir, "ref.yaml"), ref)
    write(joinpath(dir, "with_fn.yaml"), with_fn)

    jac(file) = redirect_stdout(devnull) do
        Helix.get_jacobian(Helix.get_steady_state(Helix.build_model(joinpath(dir, file))))
    end
    J_ref = jac("ref.yaml")
    J_fn  = jac("with_fn.yaml")
    @test size(J_fn) == size(J_ref)
    @test J_fn == J_ref
end
