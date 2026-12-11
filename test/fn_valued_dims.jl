# Function-valued fields of a state (merge blocker #3, 2026-07-08; spelling of
# decision 13, 2026-12-03).
#
# A named vector of `grid:`, `transition:` (and, sharing the code path,
# `equilibrium_distribution:`) accept a CALL to a function of the function file,
# `"olg3_beta()"`. So does a vector under the block's `entry: distribution:`
# (composable heterogeneity, stage 2b). The function is called once at parse
# time and its return value flows through the same validation as the literal
# form. Until 2026-12-03 a bare name (`"olg3_beta"`) called the function; a
# function is now always written with its parentheses, and the bare name is
# refused (HX-PARSE-DIMFN-CALL, `bare`).
#
# Method: parse OLG_3period (skip_compilation — dimension building is parse-stage)
# twice: (A) shipped literals, (B) a variant with every age-dim field supplied by
# the functions below. The resulting HeterogeneityDimension objects must be
# EXACTLY equal — same numbers in, byte-identical model out. The error paths
# (a bare name, an unresolvable name, the wrong return type) are locked in as
# well. The end-to-end regression on a full life-cycle model (a Leslie matrix
# written as functions) is run at SS level outside the fast suite.

# Parse-time functions for the variant. They live in a function file: a model
# file reaches only its own file's functions and Helix's built-ins, never
# `Main` (src/ModelExpressions.jl, 2026-10-01). The `Main` twin below proves
# the closure: same body, defined in the session, not reachable.
const _OLG3_FNS = """
olg3_beta()   = [0.98, 0.99, 0.99]
olg3_s()      = [1.0, 1.0, 0.0]
olg3_e()      = [1.0, 1.0, 0.0]
olg3_leslie() = [0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]
olg3_entry()  = [1.0, 0.0, 0.0]
olg3_badvec() = "not a vector"
"""
olg3_beta_in_main() = [0.98, 0.99, 0.99]

@testset "fn-valued dimension specs (states written by hand)" begin
    dir = mktempdir()
    write(joinpath(dir, "olg3_fns.jl"), _OLG3_FNS)

    # The registry id (and message) a refused value raised.
    function refusal(f)
        try
            f(); return ""
        catch e
            return sprint(showerror, e)
        end
    end

    @testset "_user_fn_value unit" begin
        f  = Helix._user_fn_value
        ns = Helix._new_model_namespace("olg3_fns.jl", dir)
        Base.ScopedValues.with(Helix._BUILD_NS => ns) do
            @test f(42, "x") === nothing                         # not a String
            @test f("[1, 2]", "x") === nothing                   # a vector written out
            @test f("no_such_fn_xyz", "x") === nothing           # a name that is no function → literal path
            @test f("olg3_beta()", "x") == [0.98, 0.99, 0.99]    # a call
            # A parameter with a value in the file wins over a function of the same name.
            @test f("olg3_beta", "x";
                    param_context = Dict(:olg3_beta => 1.0)) === nothing
            # A bare name that is a function is refused, not called.
            msg = refusal(() -> f("olg3_beta", "x"))
            @test occursin("HX-PARSE-DIMFN-CALL", msg)
            @test occursin("a function is called with its parentheses", msg)
            # `Main` is not reachable, nor is `Base`: bare, the name is no
            # function; called, it is not a function of the function file.
            @test f("olg3_beta_in_main", "x") === nothing
            @test f("readdir", "x") === nothing
            for call in ("olg3_beta_in_main()", "readdir()")
                msg = refusal(() -> f(call, "x"))
                @test occursin("HX-PARSE-DIMFN-CALL", msg)
                @test occursin("is not a function of the function file", msg)
            end
        end
    end

    olg_yaml = joinpath(@__DIR__, "models", "olg", "OLG_3period.yaml")
    txt = read(olg_yaml, String)
    surgery = ("          β: [0.98, 0.99, 0.99]" => "          β: \"olg3_beta()\"",
               "          s: [1.0, 1.0, 0.0]"    => "          s: \"olg3_s()\"",
               "          e: [1.0, 1.0, 0.0]"    => "          e: \"olg3_e()\"",
               "transition: \"[0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]\"" =>
                   "transition: \"olg3_leslie()\"",
               "j: [1.0, 0.0, 0.0]"           => "j: \"olg3_entry()\"")
    for (old, _) in surgery
        @assert occursin(old, txt) "OLG_3period.yaml no longer matches the fn-form surgery ($(repr(old))) — update this test"
    end
    txt2 = "function_file: \"olg3_fns.jl\"\n" * replace(txt, surgery...)

    variant = joinpath(dir, "OLG_3period_fns.yaml")
    write(variant, txt2)

    sL = build_model_from_yaml(olg_yaml; skip_compilation = true)
    sF = build_model_from_yaml(variant;  skip_compilation = true)

    @test keys(sL.heterogeneity) == keys(sF.heterogeneity)
    for k in keys(sL.heterogeneity)
        dL, dF = sL.heterogeneity[k], sF.heterogeneity[k]
        @test dL.n == dF.n
        @test dL.grid == dF.grid
        pnt = NamedTuple()
        ΠL = dL.trans_fn === nothing ? nothing : dL.trans_fn(pnt, pnt)
        ΠF = dF.trans_fn === nothing ? nothing : dF.trans_fn(pnt, pnt)
        @test isequal(ΠL, ΠF)
        @test keys(dL.attr_grids) == keys(dF.attr_grids)
        for a in keys(dL.attr_grids)
            @test dL.attr_grids[a] == dF.attr_grids[a]
        end
    end

    # The entry rule from the function equals the literal one, bit for bit.
    @test sL.space.entry.source_indices == sF.space.entry.source_indices
    @test sL.space.entry.source_weights == sF.space.entry.source_weights

    # A bare name that is a function is refused in every one of these fields
    # (until 2026-12-03 it called the function).
    for (k, (_, called)) in enumerate(surgery)
        bare = replace(txt2, called => replace(called, "()" => ""))
        @assert bare != txt2
        write(joinpath(dir, "bare_$k.yaml"), bare)
        msg = refusal(() -> build_model_from_yaml(joinpath(dir, "bare_$k.yaml"); skip_compilation = true))
        @test occursin("HX-PARSE-DIMFN-CALL", msg)
        @test occursin("a function is called with its parentheses", msg)
    end

    # Unresolvable bare identifier where a literal is never valid → clear error.
    bad1 = replace(txt2, "j: \"olg3_entry()\"" => "j: \"no_such_fn_xyz\"")
    write(joinpath(dir, "bad_entry.yaml"), bad1)
    @test_throws "HX-PARSE-ENTRY" build_model_from_yaml(joinpath(dir, "bad_entry.yaml");
                                                         skip_compilation = true)

    # Function resolves but returns the wrong type → clear error.
    bad2 = replace(txt2, "β: \"olg3_beta()\"" => "β: \"olg3_badvec()\"")
    @assert bad2 != txt2
    write(joinpath(dir, "bad_vec.yaml"), bad2)
    msg = refusal(() -> build_model_from_yaml(joinpath(dir, "bad_vec.yaml"); skip_compilation = true))
    @test occursin("HX-PARSE-SV-INVALID", msg)
    @test occursin("A grid function returns a vector of numbers", msg)
end
