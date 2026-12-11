# plain_namespace_guard.jl — the module shared by builds without a function
# file stays empty (TODO §1, "Follow-ups from the per-model user-function
# namespace" (5); Vasudeva, before launch).
#
# Since 6a5f46c every build without a function file evaluates its model in one
# module (`_plain_namespace`, ModelParser.jl; made once per process until
# 2026-11-02, now the submodule `Helix.ModelFunctions`). That is
# safe only while nothing is ever defined in it: a change that wrote into it
# would let one build's definitions reach every later build, silently. Here
# several models are built in one process, without a function file and with
# one, and the shared module must still hold only what `_namespace_module` put
# there, while every build keeps a table of user functions of its own.
using Test
import Helix

const _PNS_PLAIN = [joinpath(@__DIR__, "..", "tutorials", f)
                    for f in ("rbc/RBC-Tutorial.yaml", "nk/NK-Tutorial.yaml")]
const _PNS_UFN = joinpath(@__DIR__, "models", "user_fn_demo", "UserFnDemo.yaml")

# The module's own names (compiler-generated `#…` names left out).
_pns_names(mod) = sort!(filter(n -> !startswith(string(n), '#'),
                               names(mod; all = true, imported = true)))

@testset "the namespace shared by builds without a function file stays empty" begin
    quiet(f) = redirect_stdout(f, devnull)
    build(path) = quiet(() -> Helix.build_model(path))

    first_build = build(_PNS_PLAIN[1])
    mod = Helix._plain_namespace()
    expected = sort([nameof(mod), :Helix, :include, :eval])
    @test _pns_names(mod) == expected
    # Since 2026-11-02 the module is a submodule of Helix (`module ModelFunctions`),
    # with Julia's own `include` and `eval`; no build may add a method to them.
    n_include, n_eval = length(methods(mod.include)), length(methods(mod.eval))

    models = [first_build, build(_PNS_PLAIN[2]), build(_PNS_UFN), build(_PNS_PLAIN[1])]

    # Still one module, still holding nothing but its own furniture.
    @test Helix._plain_namespace() === mod
    @test _pns_names(mod) == expected
    @test length(methods(mod.include)) == n_include
    @test length(methods(mod.eval)) == n_eval

    # Each build its own table; only the build with a function file has
    # entries, and none of them lives in the shared module.
    tables = [m.compiled_functions.user_fns for m in models]
    @test all(tables[i] !== tables[j] for i in eachindex(tables) for j in eachindex(tables) if i < j)
    @test isempty(tables[1]) && isempty(tables[2]) && isempty(tables[4])
    @test !isempty(tables[3])
    @test all(parentmodule(f) !== mod for f in values(tables[3]))
end
