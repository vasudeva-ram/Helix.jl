# userfn_namespace.jl — a model runs the user functions it was built with
# (run isolation plan, Phase 1, suspect 1; fixed 2026-09-28,
# Docs/userfn_namespace_plan.md).
#
# Until the fix, a model's `function_file` was `Base.include`d into the Helix
# module, so a function was known by its NAME, process-wide. Model B defining
# `nkpc_slope` replaced model A's `nkpc_slope` for A as well: A's Jacobian
# became B's, and rebuilding A from its own file did not undo it (the file
# cache skipped A's unchanged file). Editing one function file between two
# builds did the same to the earlier model object, and a function removed from
# the file stayed defined. Each build now reads its file into a fresh module of
# its own, and the model keeps its own table of functions.
using Test
import Helix
import Helix: build_model, get_steady_state, get_jacobian

const _UFN_SRC = joinpath(@__DIR__, "models", "user_fn_demo")
_quiet(f) = redirect_stdout(f, devnull)
# The Jacobian the steady state of a freshly solved `m` gives.
_jac(m) = _quiet(() -> get_jacobian(get_steady_state(m)))
# The exogenous paths (T = 12) the model's stored path functions produce.
_paths(m) = [Base.invokelatest(v.seq_fn, 12) for v in m.variables if v.var_type === :exogenous]

# UserFnDemo with its function file replaced by `jl` and its shock path produced
# by the file's own factory `demo_path` (so the path function comes from the
# function file too).
function _demo_dir(parent, name, jl)
    d = mkpath(joinpath(parent, name))
    yaml = read(joinpath(_UFN_SRC, "UserFnDemo.yaml"), String)
    # (the call keeps its arguments: `demo_path(z_0 = …, z_1 = …, σ_e = …)`)
    @assert occursin("path: \"ar1_path(", yaml)
    yaml = replace(yaml, "path: \"ar1_path(" => "path: \"demo_path(")
    write(joinpath(d, "UserFnDemo.yaml"), yaml)
    write(joinpath(d, "UserFnDemo.jl"), jl)
    return joinpath(d, "UserFnDemo.yaml")
end

const _JL_V1 = """
nkpc_slope(scope, Y) = scope.params.κ * Y
demo_path(; z_0, z_1, σ_e) = T -> [σ_e * z_1^(t - 1) for t in 1:T]
"""
const _JL_V2 = """
nkpc_slope(scope, Y) = 2 * scope.params.κ * Y
demo_path(; z_0, z_1, σ_e) = T -> [2 * σ_e * z_1^(t - 1) for t in 1:T]
"""

@testset "user functions: one model's definitions do not reach another" begin
    tmp = mktempdir()

    @testset "same name in two files" begin
        pA = _demo_dir(tmp, "A", _JL_V1)
        pB = _demo_dir(tmp, "B", _JL_V2)
        A   = _quiet(() -> build_model(pA))
        J_A = _jac(A)
        B   = _quiet(() -> build_model(pB))
        J_B = _jac(B)
        @test J_A != J_B                                 # the two models really differ
        @test _jac(A) == J_A                             # A after B was built
        A2 = _quiet(() -> build_model(pA))
        @test _jac(A2) == J_A                            # A rebuilt from its own file
        @test _jac(B) == J_B
        @test _paths(A) != _paths(B)
    end

    @testset "an edited file and the model built before the edit" begin
        p   = _demo_dir(tmp, "edit", _JL_V1)
        old = _quiet(() -> build_model(p))
        J_old, P_old = _jac(old), _paths(old)
        write(joinpath(dirname(p), "UserFnDemo.jl"), _JL_V2)     # edit in place
        new = _quiet(() -> build_model(p))
        @test _jac(new) != J_old                         # the rebuild sees the edit
        @test _paths(new) != P_old
        @test _jac(old) == J_old                         # the earlier model does not
        @test _paths(old) == P_old
    end

    @testset "a removed function is gone for the next build" begin
        p = _demo_dir(tmp, "removed", _JL_V1)
        _quiet(() -> build_model(p))
        # Same file, `nkpc_slope` deleted: the next build stops at the call it
        # no longer defines (HX-PARSE-EXPR-FN, src/ModelExpressions.jl), as it
        # would in a fresh session. Before 2026-10-01 the build succeeded and
        # only the solve failed.
        write(joinpath(dirname(p), "UserFnDemo.jl"),
              "demo_path(; z_0, z_1, σ_e) = T -> [σ_e * z_1^(t - 1) for t in 1:T]\n")
        err = try _quiet(() -> build_model(p)); nothing catch e; e end
        @test err !== nothing
        @test occursin("HX-PARSE-EXPR-FN", sprint(showerror, err))
        @test occursin("nkpc_slope", sprint(showerror, err))
    end
end

# A household-block user function (the EGM code path and its derivative
# helper): building a second model whose file gives `marginal_utility` a
# different body must not change the first model's steady state.
(isdefined(Main, :run_test) ? Main.run_test(:slow) : true) &&
@testset "user functions: household block (slow)" begin
    tmp = mktempdir()
    mk(name, body) = begin
        d = mkpath(joinpath(tmp, name))
        cp(joinpath(_UFN_SRC, "OneAssetUserFn_het.yaml"), joinpath(d, "OneAssetUserFn_het.yaml"))
        jl = read(joinpath(_UFN_SRC, "OneAssetUserFn.jl"), String)
        write(joinpath(d, "OneAssetUserFn.jl"),
              replace(jl, "marginal_utility(scope, c) = c^(-scope.params.γ)" => body))
        joinpath(d, "OneAssetUserFn_het.yaml")
    end
    pA = mk("A", "marginal_utility(scope, c) = c^(-scope.params.γ)")
    pB = mk("B", "marginal_utility(scope, c) = 1.1 * c^(-scope.params.γ)")
    A    = _quiet(() -> build_model(pA))
    ss_A = _quiet(() -> get_steady_state(A)).ss_ending.vars
    _quiet(() -> build_model(pB))
    @test _quiet(() -> get_steady_state(A)).ss_ending.vars == ss_A
end
