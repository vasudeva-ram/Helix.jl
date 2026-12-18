# chunk2_refusals.jl — LAUNCH.md v4, chunk 2 (2026-12-02): the first refusals
# that follow the audit of the model file (Docs/chunk2_audit.md) and Vasudeva's
# rulings on it (Docs/chunk2_record.md). Each case is the Krusell–Smith tutorial
# with one change, and each must stop in the parse, before the household compile.
#
#   (a) a parameter entry without a name or a value, and a parameter declared
#       twice (HX-PARSE-PARAM-ENTRY);
#   (b) a parameter with the name of a variable (HX-PARSE-PARAM-VARIABLE);
#   (c) an agent without a name, and two agents with one name
#       (HX-PARSE-AGENT-NAME);
#   (d) a name from inside a heterogeneous agent's problem, read by another
#       agent or a market (HX-PARSE-AGENT-SCOPE), or determined a second time
#       (HX-PARSE-DECLARED-TWICE);
#   (e) an exogenous variable without a steady-state value
#       (HX-PARSE-EXOG-NOVALUE);
#   (f) `T`, `ε` and the on/off settings of `solution:` (HX-PARSE-COMP-PARAM);
#   (g) a guess: its text, its bounds, and a name that is also under `fixed:`
#       (HX-PARSE-GUESS-SYNTAX, HX-PARSE-GUESS-BOUNDS, HX-PARSE-GUESS-FIXED);
#   (h) a character that is not ASCII before the `]` of a grid or a matrix, and
#       the ranges of the built-ins (HX-PARSE-DIM-FIELD);
#   (i) stops that the file alone decides, moved from the compile to the parse:
#       an entry that is not an equation (HX-PARSE-EQUATION-FORM), the form of
#       an inequality constraint (HX-PARSE-CONSTRAINT-FORM, HX-BUILD-COMP-NONESV),
#       a third endogenous state with a grid (HX-PARSE-ENDOG-STATES);
#   (j) the paths of the exogenous variables, checked at the parse: the end of a
#       path against the ending steady state under both methods
#       (HX-TR-EXOG-TERMINAL), a variable without `path:`; and a file
#       in which no variable moves, which is solved (flat responses);
#   (k) a transition matrix that reads model variables, at the guesses
#       (HX-PARSE-TRANSITION-GUESSES);
#   (l) one heterogeneous agent reading a name of another (HX-PARSE-AGENT-SCOPE);
#   (m) an equation in which every name has a value in the file, and which does
#       not hold with those values (HX-PARSE-FIXED-CONTRADICTS);
#   (n) a file without `agents:` (HX-PARSE-NO-AGENTS), and a file with `agents:`
#       beside other top-level sections (HX-PARSE-SCHEMA-MIXED);
#   (o) an entry with a variable and no equation, or an equation and no
#       variable (HX-PARSE-ENTRY-HALF).

@testset "Chunk 2 — refusals and messages" begin
    ks  = joinpath(@__DIR__, "..", "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml")
    src = read(ks, String)
    dir = dirname(ks)

    # Build a changed copy; `pairs` are literal replacements that must each apply.
    function variant(f, pairs::Pair...)
        text = src
        for (a, b) in pairs
            occursin(a, text) || error("chunk2_refusals: anchor not found: $a")
            text = replace(text, a => b; count = 1)
        end
        path = joinpath(dir, "_chunk2_tmp_$(rand(UInt32)).yaml")
        write(path, text)
        try
            f(path)
        finally
            rm(path; force = true)
        end
    end
    parse_only(path) = build_model_from_yaml(path; skip_compilation = true)

    @testset "the unchanged file passes" begin
        variant() do path
            @test parse_only(path) isa Helix.ModelSpec
        end
    end

    @testset "(a) parameter entries" begin
        # no value
        variant("      value: 0.33\n" => "") do path
            @test_throws "HX-PARSE-PARAM-ENTRY" parse_only(path)
            @test_throws "`α` has no value" parse_only(path)
        end
        variant("      value: 0.33\n" => "      value:\n") do path
            @test_throws "`α` has no value" parse_only(path)
        end
        # no name
        variant("    - param: \"δ\"\n" => "    - description: \"x\"\n") do path
            @test_throws "has no name" parse_only(path)
        end
        # declared twice
        variant("    - param: \"δ\"\n" => "    - param: \"α\"\n") do path
            @test_throws "`α` is declared twice" parse_only(path)
        end
    end

    @testset "(b) a parameter with the name of a variable" begin
        add(name) = "    - param: \"δ\"\n" =>
                    "    - param: \"$name\"\n      value: 3.0\n    - param: \"δ\"\n"
        # a variable that an entry determines; an exogenous variable; a policy,
        # a state and a multiplier of the heterogeneous agent
        for (name, place) in (("Y", "agent 'Firm', `definitions:` entry 2"),
                              ("w", "`markets:` entry 1"),
                              ("K", "agent 'Household', `aggregates:` entry 1"),
                              ("Z", "`exogenous_vars:` entry 1"),
                              ("c", "agent 'Household' (a policy)"),
                              ("a", "agent 'Household' (a state)"),
                              ("μ", "agent 'Household' (a multiplier)"),
                              ("Va", "agent 'Household' (an envelope variable)"))
            variant(add(name)) do path
                @test_throws "HX-PARSE-PARAM-VARIABLE" parse_only(path)
                @test_throws "`$name` is a parameter, and $place declares" parse_only(path)
            end
        end
        # a parameter with a new name is accepted
        variant(add("Y_ss")) do path
            @test parse_only(path) isa Helix.ModelSpec
        end
    end

    @testset "(c) agent names" begin
        variant("  - agent_name: \"Firm\"\n" => "  - description: \"The firm\"\n") do path
            @test_throws "HX-PARSE-AGENT-NAME" parse_only(path)
            @test_throws "Entry 2 of `agents:` has no name" parse_only(path)
        end
        variant("  - agent_name: \"Firm\"\n" => "  - agent_name: \"\"\n") do path
            @test_throws "Entry 2 of `agents:` has no name" parse_only(path)
        end
        variant("  - agent_name: \"Firm\"\n" => "  - agent_name: \"Household\"\n") do path
            @test_throws "Entries 1 and 2 of `agents:` are both named 'Household'" parse_only(path)
        end
    end

    @testset "(d) names from inside a heterogeneous agent's problem" begin
        # a market reads the policy `c`
        variant("expression: \"Ld = Ls\"" => "expression: \"Ld = Ls + 0*c\"") do path
            @test_throws "HX-PARSE-AGENT-SCOPE" parse_only(path)
            @test_throws "`markets:` entry 1 reads `c`, which is a policy of agent 'Household'" parse_only(path)
        end
        # a definition of the firm reads the multiplier `μ`, and a lagged state
        variant("expression: \"r = rk - δ\"" => "expression: \"r = rk - δ + 0*μ\"") do path
            @test_throws "reads `μ`, which is a multiplier of agent 'Household'" parse_only(path)
        end
        variant("expression: \"r = rk - δ\"" => "expression: \"r = rk - δ + 0*a(-1)\"") do path
            @test_throws "reads `a`, which is a state of agent 'Household'" parse_only(path)
        end
        # the aggregates of the agent are read as before
        variant("expression: \"Ld = Ls\"" => "expression: \"Ld = Ls + 0*C\"") do path
            @test parse_only(path) isa Helix.ModelSpec
        end
        # an aggregate with the name of a policy: a raw "duplicate field name" before
        variant("aggregate_var: \"C\"\n        expression: \"C = Σ(c)\"" =>
                "aggregate_var: \"c\"\n        expression: \"c = Σ(c)\"") do path
            @test_throws "HX-PARSE-DECLARED-TWICE" parse_only(path)
        end
    end

    @testset "(e) an exogenous variable without a steady-state value" begin
        variant("      fixed:\n        Z: 1.0\n" => "") do path
            @test_throws "HX-PARSE-EXOG-NOVALUE" parse_only(path)
            @test_throws "`Z` has no value in the initial steady state" parse_only(path)
        end
        variant("        Z: 1.0\n" => "        Zz: 1.0\n") do path
            @test_throws "HX-PARSE-EXOG-NOVALUE" parse_only(path)
        end
        # an ending steady state gives the value too
        ending = "    ending:\n      guesses:\n        w: 1.3\n        K̃: 7.5\n        rk: 0.085\n"
        variant("exogenous_vars:\n" => ending * "exogenous_vars:\n") do path
            @test_throws "`Z` has no value in the ending steady state" parse_only(path)
        end
        ending_ok = "    ending:\n      fixed:\n        Z: 1.0\n      guesses:\n        w: 1.3\n        K̃: 7.5\n        rk: 0.085\n"
        variant("exogenous_vars:\n" => ending_ok * "exogenous_vars:\n") do path
            @test parse_only(path) isa Helix.ModelSpec
        end
    end

    @testset "(f) T, ε and the on/off settings" begin
        for bad in ("150.5", "\"long\"", "0", "1", "-3", "true")
            variant("      value: 150\n" => "      value: $bad\n") do path
                @test_throws "HX-PARSE-COMP-PARAM" parse_only(path)
                @test_throws "`T` is" parse_only(path)
            end
        end
        for bad in ("-1", "0", ".nan", ".inf", "\"tight\"")
            variant("      value: 1.0e-8\n" => "      value: $bad\n") do path
                @test_throws "HX-PARSE-COMP-PARAM" parse_only(path)
                @test_throws "`ε` is" parse_only(path)
            end
        end
        for key in ("ss_reduction", "transition_reduction", "vfi_acceleration")
            variant("  solver: \"gmres\"\n" => "  solver: \"gmres\"\n  $key: \"yes\"\n") do path
                @test_throws "`$key` under `solution:` is \"yes\"" parse_only(path)
            end
            variant("  solver: \"gmres\"\n" => "  solver: \"gmres\"\n  $key: false\n") do path
                @test parse_only(path) isa Helix.ModelSpec
            end
        end
        variant("      value: 150\n" => "      value: 3\n") do path
            @test parse_only(path).compspec.T == 3
        end
        # `T: 2` leaves one period, in which an AR(1) path cannot return to the
        # steady state: the check of the path's end stops it (section (j))
        variant("      value: 150\n" => "      value: 2\n") do path
            @test_throws "HX-TR-EXOG-TERMINAL" parse_only(path)
        end
    end

    @testset "(g) guesses" begin
        w = "        w: 1.3, (0.0, Inf)\n"
        for bad in ("abc, (0, 1)", "1.3, (zero, Inf)", "1.3, (0.0, lots)")
            variant(w => "        w: $bad\n") do path
                @test_throws "HX-PARSE-GUESS-SYNTAX" parse_only(path)
            end
        end
        variant(w => "        w:\n") do path
            @test_throws "HX-PARSE-GUESS-SYNTAX" parse_only(path)
        end
        # the bounds out of order, or equal
        for bad in ("1.3, (5.0, 1.0)", "1.3, (1.3, 1.3)")
            variant(w => "        w: $bad\n") do path
                @test_throws "HX-PARSE-GUESS-BOUNDS" parse_only(path)
                @test_throws "The lower bound must be smaller than the upper bound." parse_only(path)
            end
        end
        # the guess outside its bounds
        for bad in ("1.3, (2.0, 5.0)", "1.3, (0.0, 1.0)")
            variant(w => "        w: $bad\n") do path
                @test_throws "The guess must lie between its bounds." parse_only(path)
            end
        end
        # a guess on a bound is accepted
        variant(w => "        w: 1.3, (1.3, Inf)\n") do path
            @test parse_only(path).ss_initial.lower_bounds.w == 1.3
        end
        # the same name under `fixed:` and `guesses:`: the guess is not used,
        # a message says so, and the build goes on
        variant("        Z: 1.0\n" => "        Z: 1.0\n        w: 1.2\n") do path
            spec = parse_only(path)
            @test spec.ss_initial.fixed.w == 1.2
            io = IOBuffer()
            Base.CoreLogging.with_logger(Base.CoreLogging.SimpleLogger(io)) do
                parse_only(path)
            end
            out = replace(String(take!(io)), r"\s+" => " ")
            @test occursin("HX-PARSE-GUESS-FIXED", out)
            @test occursin("The initial steady state has `w` under `fixed:` and also under `guesses:`", out)
            @test occursin("the value of its guess is not used", out)
        end
    end

    @testset "(h) grids and matrices" begin
        rouw = "        process: \"rouwenhorst_discretization(n = 7, ρ = 0.966, σ = 0.283)\"\n"
        manual(grid, Π) = "        grid: \"$grid\"\n        transition: \"$Π\"\n"
        # a character that is not ASCII before `]`: a raw StringIndexError before
        variant(rouw => manual("[0.5, 1.5]", "[1-α α; α 1-α]")) do path
            @test parse_only(path) isa Helix.ModelSpec
        end
        variant(rouw => manual("[α, 2*α]", "[0.9 0.1; 0.1 0.9]")) do path
            @test parse_only(path) isa Helix.ModelSpec
        end
        # the ranges of the built-ins
        for (a, b, what) in (("ρ = 0.966,", "ρ = 1,",    "`ρ = 1` of `rouwenhorst_discretization`"),
                             ("ρ = 0.966,", "ρ = -1.2,", "`ρ = -1.2` of `rouwenhorst_discretization`"),
                             ("σ = 0.283)", "σ = -0.3)", "`σ = -0.3` of `rouwenhorst_discretization`"),
                             ("σ = 0.283)", "σ = 0)",    "`σ = 0` of `rouwenhorst_discretization`"),
                             ("(n = 7,",    "(n = 1,",   "`n = 1` of `rouwenhorst_discretization`"),
                             ("(n = 200,",  "(n = 1,",   "`n = 1` of `double_exponential`"))
            variant(a => b) do path
                @test_throws "HX-PARSE-DIM-FIELD" parse_only(path)
                @test_throws what parse_only(path)
            end
        end
    end

    @testset "(i) stops moved from the compile to the parse" begin
        # an entry that is not an equation
        for (a, b, where, issue) in (
                ("expression: \"λ = c^(-γ)\"", "expression: \"λ - c^(-γ)\"",
                 "Agent 'Household', `policies:` entry 1", "It has no `=` sign."),
                ("expression: \"Ld = Ls\"", "expression: \"Ld - Ls\"",
                 "`markets:` entry 1", "It has no `=` sign."),
                ("expression: \"Ld = Ls\"", "expression: \"Ld = Ls = 1\"",
                 "`markets:` entry 1", "It has more than one `=` sign."),
                ("expression: \"Ld = Ls\"", "expression: \"Ld =\"",
                 "`markets:` entry 1", "One side of its `=` sign is empty."),
                ("expression: \"r = rk - δ\"", "expression: \"r - rk + δ\"",
                 "Agent 'Firm', `definitions:` entry 1", "It has no `=` sign."),
                ("expression: \"c + a = (1 + r)*a(-1) + (w*e*n)\"", "expression: \"c + a - (1 + r)*a(-1)\"",
                 "Agent 'Household', `constraints:` entry 1", "It has no `=` sign."))
            variant(a => b) do path
                @test_throws "HX-PARSE-EQUATION-FORM" parse_only(path)
                @test_throws where parse_only(path)
                @test_throws issue parse_only(path)
            end
        end
        # an envelope condition that is not an equation was stopped in the parse already
        variant("envelope_condition: \"Va = λ * (1 + r)\"" => "envelope_condition: \"Va - λ * (1 + r)\"") do path
            @test_throws "HX-PARSE-WELLPOSED" parse_only(path)
        end
        # the form of an inequality constraint
        bc = "expression: \"a >= 0\""
        for (bad, what) in (("a > 0", "is written with `>`."),
                            ("a < 5", "is written with `<`."),
                            ("0 >= a", "has `0` on the left of `>=`"),
                            ("a + c >= 0", "has `a + c` on the left of `>=`"))
            variant(bc => "expression: \"$bad\"") do path
                @test_throws "HX-PARSE-CONSTRAINT-FORM" parse_only(path)
                @test_throws what parse_only(path)
            end
        end
        # a bound on a variable that is not the policy of an endogenous state
        variant(bc => "expression: \"c >= 0\"") do path
            @test_throws "HX-BUILD-COMP-NONESV" parse_only(path)
        end
        # `≥` and a bound that is a parameter or a negative number are read as before
        for good in ("a ≥ 0", "a >= -1.5", "a >= δ")
            variant(bc => "expression: \"$good\"") do path
                @test parse_only(path) isa Helix.ModelSpec
            end
        end
        # a third endogenous state with a grid
        extra(name, env) = "      - description: \"x\"\n        state: \"$name(-1)\"\n        type: \"endogenous\"\n" *
            "        grid: \"double_exponential(n = 5, grid_min = 0.0, grid_max = 1.0)\"\n" *
            "        envelope_var: \"$env\"\n        envelope_condition: \"$env = λ\"\n"
        prod = "      - description: \"Labor productivity\"\n"
        variant(prod => extra("b2", "Vb2") * extra("b3", "Vb3") * prod) do path
            @test_throws "HX-PARSE-ENDOG-STATES" parse_only(path)
            @test_throws "Agent 'Household' has 3 endogenous states with a grid (`a`, `b2`, `b3`)" parse_only(path)
        end
    end

    @testset "(j) the paths of the exogenous variables" begin
        pf = "method: \"perturbation\"" => "method: \"perfect_foresight\""
        # the end of a path against the steady state, under both methods
        for extra in ((), (pf,))
            variant("z_0 = 1.0," => "z_0 = 1.1,", extra...) do path
                @test_throws "HX-TR-EXOG-TERMINAL" parse_only(path)
                @test_throws "'Z' ends at 1.1" parse_only(path)
            end
            # a constant path away from the steady-state value
            variant("    path: \"ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)\"\n" =>
                    "    path: 2.0\n", extra...) do path
                @test_throws "HX-TR-EXOG-TERMINAL" parse_only(path)
            end
        end
        # an ending steady state: the path ends at ITS value
        ending(z) = "    ending:\n      fixed:\n        Z: $z\n      guesses:\n        w: 1.3\n        K̃: 7.5\n        rk: 0.085\n"
        variant("exogenous_vars:\n" => ending(1.1) * "exogenous_vars:\n") do path
            @test_throws "HX-TR-EXOG-TERMINAL" parse_only(path)     # the path returns to 1.0
        end
        variant("exogenous_vars:\n" => ending(1.1) * "exogenous_vars:\n",
                "z_0 = 1.0," => "z_0 = 1.1,") do path
            @test parse_only(path) isa Helix.ModelSpec
        end
        # a variable without `path:` stays at its steady-state value
        nopath = "    path: \"ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)\"\n" => ""
        variant(nopath, pf) do path
            spec = parse_only(path)
            @test spec.variables.Z.seq_fn(5) == fill(1.0, 5)
        end
        variant(nopath, "exogenous_vars:\n" => ending(1.1) * "exogenous_vars:\n") do path
            spec = parse_only(path)                      # two steady states: a permanent change
            @test spec.variables.Z.seq_fn(5) == fill(1.1, 5)
        end
        # No path that moves, with one steady state: the model is solved as
        # usual, and its responses are flat lines at the steady state
        # (Vasudeva, 2026-12-03). On the RBC tutorial, under perturbation.
        rbc  = joinpath(@__DIR__, "..", "tutorials", "rbc", "RBC-Tutorial.yaml")
        rsrc = read(rbc, String)
        for (a, b) in (("    path: \"ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)\"\n" => ""),
                       ("σ_e = 0.01)" => "σ_e = 0.0)"))
            @assert occursin(a, rsrc)
            path = joinpath(dirname(rbc), "_chunk2_tmp_$(rand(UInt32)).yaml")
            write(path, replace(rsrc, a => b; count = 1))
            try
                solved = solve_model(build_model(path))
                @test !isempty(solved.irfs)
                @test all(v -> maximum(abs, v) < 1e-8, values(solved.irfs))
                @test isempty(solved.irfs_by_shock)
                @test maximum(abs, solved.sequences.K .- solved.steady_states.ending.vars.K) < 1e-8
            finally
                rm(path; force = true)
                for f in readdir(dirname(rbc))
                    startswith(f, "_chunk2_tmp_") && rm(joinpath(dirname(rbc), f); force = true)
                end
            end
        end
        # A path is a number, a vector or a call (decision 13, 2026-12-03; the
        # vector 2026-12-05). A function of
        # the function file is called with its parentheses and returns the path
        # as a function of the number of periods; until then `path:` named a
        # function of T, and the arguments of a built-in sat under `path_params:`.
        arp  = "    path: \"ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)\"\n"
        fns  = joinpath(dir, "_chunk2_tmp_fns.jl")
        write(fns, """
            c2_path(; bump) = (T::Int) -> 1.0 .+ bump .* 0.5 .^ (0:T-1)
            c2_path0() = (T::Int) -> 1.0 .+ 0.01 .* 0.5 .^ (0:T-1)
            c2_old(T::Int) = 1.0 .+ 0.01 .* 0.5 .^ (0:T-1)
            c2_vec() = [1.01, 1.0]
            """)
        ff = "name: \"Krusell" => "function_file: \"_chunk2_tmp_fns.jl\"\nname: \"Krusell"
        try
            variant(ff, arp => "    path: \"c2_path(bump = 0.01)\"\n") do path
                # (`invokelatest`: the function file was included during this call)
                @test Base.invokelatest(parse_only(path).variables.Z.seq_fn, 3) == [1.01, 1.005, 1.0025]
            end
            variant(ff, arp => "    path: \"c2_path0()\"\n") do path
                # (`invokelatest`: the function file was included during this call)
                @test Base.invokelatest(parse_only(path).variables.Z.seq_fn, 3) == [1.01, 1.005, 1.0025]
            end
            # a bare name that is a function: a built-in, a function of the file
            for name in ("ar1_path", "c2_path0", "c2_old")
                variant(ff, arp => "    path: \"$name\"\n") do path
                    @test_throws "HX-PARSE-DIMFN-CALL" parse_only(path)
                    @test_throws "The path of 'Z', the call `$name`: `$name` is a function, and a function is called with its parentheses" parse_only(path)
                end
            end
            # a function of T, called as the new spelling asks: its own error, in a Helix message
            variant(ff, arp => "    path: \"c2_old()\"\n") do path
                @test_throws "HX-PARSE-DIMFN-THREW" parse_only(path)
            end
            # a call that returns the path itself, not a function of T
            variant(ff, arp => "    path: \"c2_vec()\"\n") do path
                @test_throws "HX-PARSE-EXOGPATH" parse_only(path)
                @test_throws "the call `c2_vec()` returned" parse_only(path)
            end
            # a function that the file does not define
            variant(ff, arp => "    path: \"c2_none()\"\n") do path
                @test_throws "HX-PARSE-DIMFN-CALL" parse_only(path)
                @test_throws "`c2_none` is not a function of the function file" parse_only(path)
            end
        finally
            rm(fns; force = true)
        end
        # a name that is no function, and a list
        variant(arp => "    path: \"α\"\n") do path
            @test_throws "HX-PARSE-EXOGPATH" parse_only(path)
            @test_throws "`path: α` is not a function call" parse_only(path)
        end
        # A path written out (Vasudeva, 2026-12-05): a YAML list, or the text of
        # a vector, with one number for each of the T - 1 = 149 periods.
        let n = 149, ok = vcat(1.01, 1.005, fill(1.0, n - 2))
            list = "[" * join(ok, ", ") * "]"
            variant(arp => "    path: $list\n") do path
                @test Base.invokelatest(parse_only(path).variables.Z.seq_fn, n) == ok
            end
            # the text of a vector, an entry an expression in a parameter (δ = 0.08)
            text = "[1 + δ/8, " * join(ok[2:end], ", ") * "]"
            variant(arp => "    path: \"$text\"\n") do path
                @test Base.invokelatest(parse_only(path).variables.Z.seq_fn, n) ≈ ok
            end
            # the end of the path against the steady state, as for every path
            variant(arp => "    path: [" * join(vcat(ok[1:end-1], 1.1), ", ") * "]\n") do path
                @test_throws "HX-TR-EXOG-TERMINAL" parse_only(path)
            end
        end
        # a vector of another length: nothing is filled in
        variant(arp => "    path: [1.01, 1.0]\n") do path
            @test_throws "HX-PARSE-EXOGPATH" parse_only(path)
            @test_throws "the vector has 2 numbers, and the transition has 149 periods" parse_only(path)
        end
        variant(arp => "    path: []\n") do path
            @test_throws "the vector under `path:` is empty" parse_only(path)
        end
        variant(arp => "    path: \"[1.01 1.0]\"\n") do path
            @test_throws "HX-PARSE-EXOGPATH" parse_only(path)
            @test_throws "is not a vector" parse_only(path)
        end
        variant(arp => "    path: true\n") do path
            @test_throws "`path:` takes a number, a vector, or a function call" parse_only(path)
        end
        # the arguments of `ar1_path`: named, its own, all three
        for (bad, what) in (("ar1_path(1.0, 0.9, 0.01)", "are written with their names"),
                            ("ar1_path(z_0 = 1.0, z_1 = 0.9, sigma = 0.01)", "does not take the argument(s) `sigma`"),
                            ("ar1_path(z_0 = 1.0, z_1 = 0.9)", "needs the argument(s) `σ_e`"))
            variant(arp => "    path: \"$bad\"\n") do path
                @test_throws "HX-PARSE-DIM-FIELD" parse_only(path)
                @test_throws what parse_only(path)
            end
        end
        # the keys before 2026-12-03
        variant(arp => "    path: \"ar1_path\"\n    path_params:\n      z_0: 1.0\n      z_1: 0.9\n      σ_e: 0.01\n") do path
            @test_throws "HX-PARSE-SCHEMA-KEY" parse_only(path)
        end
        # a second exogenous variable without a path, beside one that moves
        variant("        Z: 1.0\n" => "        Z: 1.0\n        ε_x: 0.0\n",
                "exogenous_vars:\n" => "exogenous_vars:\n  - variable: \"ε_x\"\n") do path
            spec = parse_only(path)
            @test spec.variables.ε_x.seq_fn(4) == zeros(4)
        end
    end

    @testset "(k) a transition matrix that reads model variables" begin
        ls  = joinpath(@__DIR__, "..", "tutorials", "labor-search-hank", "LaborSearch-Tutorial.yaml")
        lss = read(ls, String)
        function ls_variant(f, pairs::Pair...)
            text = lss
            for (a, b) in pairs
                occursin(a, text) || error("chunk2_refusals: anchor not found: $a")
                text = replace(text, a => b; count = 1)
            end
            path = joinpath(dirname(ls), "_chunk2_tmp_$(rand(UInt32)).yaml")
            write(path, text)
            try f(path) finally rm(path; force = true) end
        end
        mat = "transition: \"[1-f f; s 1-s]\""
        ls_variant() do path
            @test parse_only(path) isa Helix.ModelSpec
        end
        for (change, what) in (
                ("        f: 0.4, (0.0, 1.0)\n" => "        f: 0.0, (0.0, 1.0)\n",
                 "some of its states cannot be reached from the others."),
                ("        f: 0.4, (0.0, 1.0)\n" => "        f: 1.5, (0.0, 2.0)\n",
                 "its entry in row 1, column 1 is -0.5, which is negative."),
                (mat => "transition: \"[1-f f; s 1.2-s]\"",
                 "its row 2 sums to 1.2, and every row of a transition matrix sums to 1."),
                (mat => "transition: \"[0*f 1; 1 0*s]\"",
                 "it moves between its states in a fixed cycle."))
            ls_variant(change) do path
                @test_throws "HX-PARSE-TRANSITION-GUESSES" parse_only(path)
                @test_throws "The transition matrix of state 'Ω' reads model variables." parse_only(path)
                @test_throws what parse_only(path)
            end
        end
        # a row that sums to less than 1 is left to the check of a leaky state
        ls_variant(mat => "transition: \"[1-f f; s 0.8-s]\"") do path
            @test_throws "HX-PARSE-" parse_only(path)
            @test_throws r"^(?!.*HX-PARSE-TRANSITION-GUESSES)"s parse_only(path)
        end
    end

    @testset "(l) one heterogeneous agent reading another's names" begin
        model(spender_policy, spender_agg) = Helix.YAML.load("""
        agents:
          - agent_name: "Household"
            state_spec:
              - state: "a(-1)"
                type: "endogenous"
                grid: "double_exponential(n = 10, grid_min = 0.0, grid_max = 10.0)"
                envelope_var: "Va"
                envelope_condition: "Va = λ * (1 + r)"
              - state: "e"
                type: "exogenous"
                process: "rouwenhorst_discretization(n = 3, ρ = 0.9, σ = 0.1)"
            policies:
              - policy: "c"
                expression: "λ = c^(-γ)"
              - policy: "a"
                expression: "β * Va(+1) + μ = λ"
            constraints:
              - multiplier: "λ"
                expression: "c + a = (1 + r)*a(-1) + w*e"
              - multiplier: "μ"
                expression: "a >= 0"
            aggregates:
              - aggregate_var: "C"
                expression: "C = Σ(c)"
          - agent_name: "Spender"
            state_spec:
              - state: "h"
                type: "exogenous"
                grid: "[1.0, 0.0]"
                transition: "[1.0 0.0; 0.0 1.0]"
                equilibrium_distribution: [0.5, 0.5]
            policies:
              - policy: "x"
                expression: "$spender_policy"
            aggregates:
              - aggregate_var: "X"
                expression: "$spender_agg"
        markets:
          - clearing_var: "w"
            expression: "C + X = 1"
          - clearing_var: "r"
            expression: "C = 1"
        calibration:
          parameters:
            - {param: "β", value: 0.96}
            - {param: "γ", value: 1.0}
        """)
        # the Spender reads the Household's policy, its state, its multiplier
        @test_throws "HX-PARSE-AGENT-SCOPE" Helix.lower_model_yaml(model("x = w*h + 0*c", "X = Σ(x)"))
        @test_throws "Agent 'Spender', `policies:` entry 1 reads `c`, which is a policy of agent 'Household'" Helix.lower_model_yaml(model("x = w*h + 0*c", "X = Σ(x)"))
        @test_throws "reads `a`, which is a state of agent 'Household'" Helix.lower_model_yaml(model("x = w*h + 0*a(-1)", "X = Σ(x)"))
        # … also inside the body of Σ(...)
        @test_throws "Agent 'Spender', `aggregates:` entry 1 reads `μ`, which is a multiplier of agent 'Household'" Helix.lower_model_yaml(model("x = w*h", "X = Σ(x + 0*μ)"))
        # its own names, the aggregate of the other agent, and aggregate-level variables are read as before
        @test Helix.lower_model_yaml(model("x = w*h", "X = Σ(x)")) isa AbstractDict
        @test Helix.lower_model_yaml(model("x = w*h + 0*C + 0*r", "X = Σ(x*h)")) isa AbstractDict
    end

    @testset "(m) a value under fixed: against an equation with no unknown left" begin
        pin(extra) = "        Z: 1.0\n" => "        Z: 1.0\n" * extra
        # the firm's definition `P = 1`, and `P` pinned at another value
        variant(pin("        P: 0.7\n")) do path
            @test_throws "HX-PARSE-FIXED-CONTRADICTS" parse_only(path)
            @test_throws "The equation `P = 1` cannot hold in the initial steady state." parse_only(path)
            @test_throws "(`P` = 0.7), its left side is 0.7 and its right side is 1.0" parse_only(path)
        end
        # the same value as the equation gives: an identity, accepted
        variant(pin("        P: 1.0\n")) do path
            @test parse_only(path) isa Helix.ModelSpec
        end
        # two pinned variables and a parameter: `r = rk - δ` with δ = 0.08
        variant(pin("        r: 0.1\n        rk: 0.085\n")) do path
            @test_throws "The equation `r = rk - δ` cannot hold" parse_only(path)
            @test_throws "`r` = 0.1, `rk` = 0.085" parse_only(path)
        end
        variant(pin("        r: 0.005\n        rk: 0.085\n")) do path
            @test parse_only(path) isa Helix.ModelSpec
        end
        # an equation that still holds an unknown is left to the search
        variant(pin("        r: 0.1\n")) do path
            @test parse_only(path) isa Helix.ModelSpec
        end
        # the ending steady state is checked with its own values
        ending = "    ending:\n      fixed:\n        Z: 1.0\n        P: 0.7\n      guesses:\n        w: 1.3\n        K̃: 7.5\n        rk: 0.085\n"
        variant("exogenous_vars:\n" => ending * "exogenous_vars:\n") do path
            @test_throws "cannot hold in the ending steady state" parse_only(path)
        end
    end

    @testset "(n) a model file has agents:" begin
        # A small growth model in the parser's internal form (no `agents:`).
        # No tracked model file is written in that form since 2026-12-05.
        internal = joinpath(mktempdir(), "internal_form.yaml")
        write(internal, """
        name: "Growth model in the internal form"
        parameters:
          - param: "β"
            value: 0.96
          - param: "α"
            value: 0.33
          - param: "δ"
            value: 0.08
        aggregate_block:
          endogenous_vars:
            - variable: "C"
            - variable: "K"
            - variable: "Y"
          exogenous_vars:
            - variable: "Z"
              path: "ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)"
          equations:
            - expression: "Y = Z * K(-1)^α"
            - expression: "C + K = Y + (1-δ)*K(-1)"
            - expression: "1/C = β * (1/C(+1)) * (α*Y(+1)/K + 1 - δ)"
        steady_states:
          initial:
            fixed:
              Z: 1.0
            guesses:
              K: 3.0, (0.0, Inf)
              C: 1.0, (0.0, Inf)
              Y: 1.4, (0.0, Inf)
        solution:
          method: "perturbation"
          computational_params:
            - param: "T"
              value: 50
            - param: "ε"
              value: 1.0e-8
        """)
        # Without the switch that this suite sets (test/runtests.jl), a file
        # written in the parser's internal form is refused, by both functions.
        withenv("HELIX_INTERNAL_LAYOUT" => nothing) do
            @test_throws "HX-PARSE-NO-AGENTS" parse_only(internal)
            @test_throws "This file has no `agents:` section." parse_only(internal)
            @test_throws "HX-PARSE-NO-AGENTS" build_model(internal)
            # Helix's own use: the keyword
            @test build_model_from_yaml(internal; skip_compilation = true,
                                        internal_layout = true) isa Helix.ModelSpec
            # a file with `agents:` is read as before
            variant() do path
                @test parse_only(path) isa Helix.ModelSpec
            end
        end
        withenv("HELIX_INTERNAL_LAYOUT" => "1") do
            @test parse_only(internal) isa Helix.ModelSpec
        end
        # `agents:` beside a top-level section of the other form: the message
        # names the section and does not speak of a layout
        variant("calibration:\n" => "parameters:\n  - param: \"x\"\n    value: 1.0\ncalibration:\n") do path
            @test_throws "HX-PARSE-SCHEMA-MIXED" parse_only(path)
            @test_throws "also the top-level key(s) `parameters:`, which Helix does not read" parse_only(path)
            err = try parse_only(path); "" catch e; sprint(showerror, e) end
            @test !occursin("legacy", err) && !occursin("layout", err)
        end
    end

    @testset "(o) an entry with a variable and no equation, or the reverse" begin
        # Vasudeva, 2026-12-05: a half-written entry is an error, and the message
        # names the half that is there.
        for (a, b, where, what, section) in (
                ("policy: \"n\"", "policy: \"\"",
                 "Agent 'Household', `policies:` entry 3",
                 "the equation `n = 1` does not have an associated variable. Name the variable under `policy:`.", "agents"),
                ("expression: \"n = 1\"", "expression: \"\"",
                 "Agent 'Household', `policies:` entry 3",
                 "the variable `n` does not have an associated equation.", "agents"),
                ("multiplier: \"μ\"", "multiplier: \"\"",
                 "Agent 'Household', `constraints:` entry 2",
                 "the equation `a >= 0` does not have an associated variable. Name the variable under `multiplier:`.", "agents"),
                ("expression: \"a >= 0\"", "expression: \"\"",
                 "Agent 'Household', `constraints:` entry 2",
                 "the variable `μ` does not have an associated equation.", "agents"),
                ("defined_var: \"r\"", "defined_var: \"\"",
                 "Agent 'Firm', `definitions:` entry 1",
                 "the equation `r = rk - δ` does not have an associated variable. Name the variable under `defined_var:`.", "agents"),
                ("expression: \"r = rk - δ\"", "expression: \"\"",
                 "Agent 'Firm', `definitions:` entry 1",
                 "the variable `r` does not have an associated equation.", "agents"),
                ("aggregate_var: \"K\"", "aggregate_var: \"\"",
                 "Agent 'Household', `aggregates:` entry 1",
                 "the equation `K = Σ(a)` does not have an associated variable. Name the variable under `aggregate_var:`.", "agents"),
                ("expression: \"K = Σ(a)\"", "expression: \"\"",
                 "Agent 'Household', `aggregates:` entry 1",
                 "the variable `K` does not have an associated equation.", "agents"),
                ("clearing_var: \"w\"", "clearing_var: \"\"",
                 "`markets:` entry 1",
                 "the equation `Ld = Ls` does not have an associated variable. Name the variable under `clearing_var:`.", "markets"),
                ("expression: \"Ld = Ls\"", "expression: \"\"",
                 "`markets:` entry 1",
                 "the variable `w` does not have an associated equation.", "markets"))
            variant(a => b) do path
                @test_throws "HX-PARSE-ENTRY-HALF" parse_only(path)
                @test_throws where parse_only(path)
                @test_throws what parse_only(path)
                @test Helix.check_model(path).section == section
            end
        end
        # a field that is not written is the same case as an empty one
        variant("        expression: \"n = 1\"\n" => "") do path
            @test_throws "the variable `n` does not have an associated equation." parse_only(path)
        end
        # an entry with both fields empty
        variant("policy: \"n\"" => "policy: \"\"", "expression: \"n = 1\"" => "expression: \"\"") do path
            @test_throws "HX-PARSE-ENTRY-HALF" parse_only(path)
            @test_throws "the entry has neither a variable nor an equation." parse_only(path)
        end
        # a market without the key `clearing_var:` keeps its own message
        variant("    clearing_var: \"w\"\n" => "") do path
            @test_throws "HX-PARSE-MARKET-NOVAR" parse_only(path)
        end
    end
end
