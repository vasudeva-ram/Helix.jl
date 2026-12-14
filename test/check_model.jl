# check_model.jl — the check of a model file before it is solved (chunk 2,
# Vasudeva 2026-12-03). The check is the parser: `check_model` reads the file
# as `build_model` does, compiles nothing, prints nothing, and returns the one
# finding the parser stopped at, with the section of the model file it
# concerns. The Build page of the site shows that finding.

@testset "check_model: the parser as the check before a solve" begin
    olg_yaml = joinpath(@__DIR__, "..", "tutorials", "olg", "OLG-Tutorial.yaml")
    txt = read(olg_yaml, String)
    dir = mktempdir()
    function checked(name, pairs...)
        for (old, _) in pairs
            occursin(old, txt) || error("check_model.jl: the pattern $(repr(old)) no longer occurs in the OLG tutorial — update this test")
        end
        f = joinpath(dir, name); write(f, replace(txt, pairs...))
        return check_model(f)
    end

    @testset "a file the parser accepts" begin
        r = check_model(olg_yaml)
        @test r == (ok = true,)
    end

    @testset "nothing is printed" begin
        out = mktemp() do path, io
            redirect_stdout(io) do
                check_model(olg_yaml)
                checked("quiet.yaml", "grid_min = 0.0, grid_max = 5.0" => "grid_min = 9.0, grid_max = 5.0")
            end
            flush(io); read(path, String)
        end
        @test isempty(out)
    end

    @testset "one finding, with its parts and its section" begin
        r = checked("bounds.yaml", "grid_min = 0.0, grid_max = 5.0" => "grid_min = 9.0, grid_max = 5.0")
        @test !r.ok
        @test r.id == "HX-PARSE-DIM-BOUNDS"
        @test r.title == "Grid bounds unordered"
        @test occursin("State 'a'", r.message) && occursin("grid_min = 9.0", r.message)
        @test !occursin("error code", r.message)          # the message alone, not the printed block
        @test r.section == "agents"
        @test r.todo isa Vector{String}

        # A built-in function says whose it is: the same message id belongs to
        # the exogenous variables when it is raised for a path.
        r = checked("path.yaml", "z_1 = 0.9" => "z_1 = 1.9")
        @test r.id == "HX-PARSE-DIM-FIELD" && r.section == "exogenous_vars"

        # (The test suite lets Helix read its internal layout; a user's file
        # without `agents:` is refused, so the setting is taken off here.)
        # A path that does not end at the steady-state value of its variable.
        r = checked("pathend.yaml", "z_0 = 1.0" => "z_0 = 2.0")
        @test r.id == "HX-TR-EXOG-TERMINAL" && r.section == "exogenous_vars"

        r = withenv("HELIX_INTERNAL_LAYOUT" => nothing) do
            checked("noagents.yaml", "agents:" => "agentz:")
        end
        @test r.id == "HX-PARSE-NO-AGENTS" && r.section === nothing
        @test r.means isa AbstractString && !isempty(r.todo)   # this message has both parts written
    end

    @testset "no variable is determined by two entries" begin
        # Two markets that clear in one variable; and, within a heterogeneous
        # agent, two policies of one name, or a multiplier named as a policy
        # (the second was taken silently until 2026-12-03).
        ks = read(joinpath(@__DIR__, "..", "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml"), String)
        function ks_checked(name, pairs...)
            for (old, _) in pairs
                occursin(old, ks) || error("check_model.jl: the pattern $(repr(old)) no longer occurs in the Krusell-Smith tutorial — update this test")
            end
            f = joinpath(dir, name); write(f, replace(ks, pairs...))
            return check_model(f)
        end
        r = ks_checked("twomarkets.yaml", "clearing_var: \"w\"" => "clearing_var: \"rk\"")
        @test r.id == "HX-PARSE-DECLARED-TWICE" && occursin("`markets:` entry 1 and `markets:` entry 2", r.message)
        r = ks_checked("twopolicies.yaml", "policy: \"a\"" => "policy: \"c\"")
        @test r.id == "HX-PARSE-DECLARED-TWICE" && occursin("`c` is determined by two entries", r.message)
        r = ks_checked("multpolicy.yaml", "multiplier: \"μ\"" => "multiplier: \"c\"")
        @test r.id == "HX-PARSE-DECLARED-TWICE"
        @test check_model(joinpath(@__DIR__, "..", "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml")).ok
    end

    @testset "a file that is not YAML" begin
        f = joinpath(dir, "bad.yaml"); write(f, "name: [unclosed\n  x: : :\n")
        r = check_model(f)
        # Since 0.1.1 a message of the registry, with the line (test/a2_messages.jl).
        @test !r.ok && r.id == "HX-PARSE-YAML-SYNTAX" && r.section === nothing
        @test r.title == "The file is not valid YAML"
        @test occursin("line ", r.message)
    end

    @testset "the section of each stopping message of the parser" begin
        # Every section named is one of the model file's, and the messages
        # whose place is plain are placed.
        sections = ("agents", "markets", "exogenous_vars", "parameters", "steady_states", "solution")
        for (id, entry) in Helix.MESSAGE_REGISTRY
            get(entry, "stage", "") == "parse" || continue
            s = Helix._check_section(id, (;))
            @test s === nothing || s in sections
        end
        @test Helix._check_section("HX-PARSE-EXOGPATH", (;)) == "exogenous_vars"
        @test Helix._check_section("HX-PARSE-MARKET-NOVAR", (;)) == "markets"
        @test Helix._check_section("HX-PARSE-PARAM-EVAL", (;)) == "parameters"
        @test Helix._check_section("HX-PARSE-GUESS-BOUNDS", (;)) == "steady_states"
        @test Helix._check_section("HX-PARSE-SOLUTION-UNKNOWN", (;)) == "solution"
        @test Helix._check_section("HX-PARSE-EXPR-UNKNOWN", (;)) === nothing
        @test Helix._check_section("HX-PARSE-DIMFN-CALL", (place = "The path of 'Z'",)) == "exogenous_vars"
        @test Helix._check_section("HX-PARSE-DIMFN-CALL", (place = "State 'e', `process:`",)) == "agents"
    end

    @testset "the check leaves a later build as it was" begin
        # A check is quiet and listens for the message; a build after it prints
        # and throws as before.
        f = joinpath(dir, "after.yaml"); write(f, replace(txt, "grid_min = 0.0, grid_max = 5.0" => "grid_min = 9.0, grid_max = 5.0"))
        check_model(f)
        @test_throws "error code: HX-PARSE-DIM-BOUNDS" build_model_from_yaml(f; skip_compilation = true)
    end

    @testset "more unknowns than equations in a steady state, found at the check" begin
        # A solve stops on this when the search opens (HX-SS-UNDERDET). The check
        # makes the same count from the file alone. The calibration file of the
        # one-asset HANK tutorial pins one value more than it needs (π), so one
        # pin can go; with two gone, an unknown is left without an equation.
        cal = joinpath(@__DIR__, "..", "tutorials", "one-asset-hank", "OneAssetHANK-Tutorial-Calibration.yaml")
        lines = split(read(cal, String), "\n")
        without(pins...) = begin
            keep = filter(l -> !any(p -> startswith(l, "        " * p), pins), lines)
            length(keep) == length(lines) - length(pins) || error("check_model.jl: a `fixed:` line of the one-asset calibration file was not found — update this test")
            f = joinpath(dir, "cal_" * join(first.(pins, 1)) * ".yaml"); write(f, join(keep, "\n")); f
        end
        @test check_model(cal) == (ok = true,)
        @test check_model(without("π: 0.0")) == (ok = true,)
        r = check_model(without("π: 0.0", "Y: 1.0"))
        @test !r.ok && r.id == "HX-SS-UNDERDET" && r.section == "steady_states"
        @test occursin("14 unknowns", r.message) && occursin("13 equations", r.message)
    end

    # A lead of an endogenous state is refused in the envelope condition of
    # every endogenous state, not only of the first (the two-asset model has
    # two; its second condition is the one for `a`).
    @testset "a lead of an endogenous state in the second envelope condition" begin
        tah = read(joinpath(@__DIR__, "..", "tutorials", "two-asset-hank", "TwoAssetHANK-Tutorial.yaml"), String)
        @test check_model(joinpath(@__DIR__, "..", "tutorials", "two-asset-hank", "TwoAssetHANK-Tutorial.yaml")) == (ok = true,)
        old = "(χ2 - 1) * Φ / ((1 + ra)*a(-1) + χ0))\""
        count(old, tah) == 1 || error("check_model.jl: the envelope condition for `a` of the two-asset tutorial was not found")
        f = joinpath(dir, "tah_lead.yaml"); write(f, replace(tah, old => "(χ2 - 1) * Φ / ((1 + ra)*a(+1) + χ0))\""))
        r = check_model(f)
        @test !r.ok && r.id == "HX-PARSE-ESV-LEAD"
    end
end
