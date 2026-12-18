# `equilibrium_distribution:` written in parameters (TODO §1, the TANK entry of
# 2026-12-16, item 1; Vasudeva 2026-12-17).
#
# The field is read as a vector of `grid:` is read: the text `"[1 - sH, sH]"` or
# the YAML list `[1 - sH, sH]`, each entry a number or an expression in the
# parameters whose values the file gives. Until 2026-12-17 only numbers were
# read, and both forms stopped the build with HX-PARSE-PROBVEC (`not_f64`,
# `not_vec`). The checks on length, sign, and sum apply to the evaluated vector
# as before. A name with no value when the file is read (a parameter that the
# steady state calibrates, `STEADY()` or `STEADY(var)`, or a model variable)
# stops the build with HX-PARSE-PROBVEC (`param`), as it does in the arguments
# of a function call (HX-PARSE-DIMFN-CALL, `arg_name`).
#
# Method: the TANK tutorial (a gridless agent) writes its shares in the
# parameter `sH` (since 2026-12-17, Vasudeva), and the two-beta tutorial (an
# agent on a grid) is written here with its shares in a parameter. The model
# read from the file with the parameter equals the model read from the same
# file with the literal shares: the same minted equations (TANK), the same
# weights of the type dimension (two-beta), and the same steady state (TANK,
# solved end to end).

@testset "equilibrium_distribution: written in parameters" begin
    refusal(f) = try f(); "" catch e; sprint(showerror, e) end
    quiet(f) = redirect_stdout(f, devnull)

    tank_yaml = joinpath(@__DIR__, "..", "tutorials", "tank", "TANK-Tutorial.yaml")
    tank_txt  = read(tank_yaml, String)
    lit  = "equilibrium_distribution: \"[1 - sH, sH]\""
    ppar = "  parameters:\n"
    sH_param(value) = "    - param: \"sH\"\n      description: \"Share of hand-to-mouth households\"\n      value: $value\n"
    @assert occursin(lit, tank_txt) && occursin(sH_param("0.3"), tank_txt) "TANK-Tutorial.yaml no longer matches this test's surgery"
    function tank_variant(field; value = "0.3")
        txt = replace(tank_txt, lit => "equilibrium_distribution: $field", sH_param("0.3") => sH_param(value))
        f = joinpath(mktempdir(), "TANK-variant.yaml"); write(f, txt); f
    end
    parse(f) = quiet(() -> build_model_from_yaml(f; skip_compilation = true))
    eq_texts(spec) = [e.text for e in spec.equations]

    sL = parse(tank_variant("[0.7, 0.3]"))   # the same file with the literal shares

    @testset "TANK, the share in a parameter: the same model" begin
        for field in ("\"[1 - sH, sH]\"", "[1 - sH, sH]", "\"[0.7, 0.3]\"")
            sP = parse(tank_variant(field))
            @test eq_texts(sP) == eq_texts(sL)
        end
        # The weights the gridless agent's sums carry.
        @test "S = 0.7s__S + 0.3s__H" in eq_texts(parse(tank_yaml))
        # A share given by an expression in several parameters.
        f = tank_variant("\"[1 - sH/2 - sH/2, sH]\"")
        @test eq_texts(parse(f)) == eq_texts(sL)
    end

    @testset "TANK, the share in a parameter: the same steady state" begin
        ssL = quiet(() -> get_steady_state(build_model(tank_variant("[0.7, 0.3]"))))
        ssP = quiet(() -> get_steady_state(build_model(tank_yaml)))
        @test keys(ssL.initial.vars) == keys(ssP.initial.vars)
        @test all(ssL.initial.vars[k] == ssP.initial.vars[k] for k in keys(ssL.initial.vars))
    end

    @testset "two-beta, an agent on a grid" begin
        tb_yaml = joinpath(@__DIR__, "..", "tutorials", "two-beta", "TwoBeta-Tutorial.yaml")
        tb_txt  = read(tb_yaml, String)
        tb_lit  = "equilibrium_distribution: [0.5, 0.5]"
        @assert occursin(tb_lit, tb_txt) && occursin(ppar, tb_txt) "TwoBeta-Tutorial.yaml no longer matches this test's surgery"
        txt = replace(tb_txt, tb_lit => "equilibrium_distribution: \"[1 - sP, sP]\"",
                      ppar => "  parameters:\n    - param: \"sP\"\n      description: \"Share of patient households\"\n      value: 0.5\n")
        f = joinpath(mktempdir(), "TwoBeta-variant.yaml"); write(f, txt)
        dL, dP = parse(tb_yaml).heterogeneity[:h], parse(f).heterogeneity[:h]
        @test dP.dist_eq == dL.dist_eq == [0.5, 0.5]
    end

    @testset "the checks on length, sign, and sum apply to the evaluated vector" begin
        for (field, what) in (("\"[sH, sH]\"",            "sums to 0.6, must sum to 1"),
                              ("\"[1 + sH, -sH]\"",       "has negative entries"),
                              ("\"[1 - sH, sH, 0.0]\"",   "has length 3, expected 2"))
            msg = refusal(() -> parse(tank_variant(field)))
            @test occursin("HX-PARSE-PROBVEC", msg)
            @test occursin(what, msg)
        end
    end

    @testset "a name with no value when the file is read is refused" begin
        for (value, field, name) in (("STEADY()",  "\"[1 - sH, sH]\"", "sH"),
                                     ("STEADY(Y)", "[1 - sH, sH]",     "sH"),
                                     ("0.3",       "\"[1 - C, C]\"",   "C"))
            msg = refusal(() -> parse(tank_variant(field; value)))
            @test occursin("HX-PARSE-PROBVEC", msg)
            @test occursin("uses `$name`, which is not a parameter with a value in the model file", msg)
            @test occursin("before the steady state calibrates any parameter", msg)
            @test occursin("Dimension 'is_S'", msg)
        end
    end

    @testset "other values keep their messages" begin
        msg = refusal(() -> parse(tank_variant("\"0.5\"")))
        @test occursin("HX-PARSE-PROBVEC", msg) && occursin("expected a numeric vector, got String", msg)
        msg = refusal(() -> parse(tank_variant("[[0.7], [0.3]]")))
        @test occursin("HX-PARSE-PROBVEC", msg) && occursin("could not convert all entries to Float64", msg)
        msg = refusal(() -> parse(tank_variant("\"sH\"")))
        @test occursin("HX-PARSE-PROBVEC", msg) && occursin("is the name 'sH', which is neither a vector nor a function call", msg)
    end
end
