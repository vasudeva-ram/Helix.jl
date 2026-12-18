# Several heterogeneous agents in one file (WS-B Phase A, 2026-07-25; key-name
# ledger 2026-09-18; rewritten against `agents:` on 2026-12-05, when the model
# files it edits moved to that layout). `agents:` is a list; at most one agent
# with a grid (v1.0); an agent without a grid beside it; no agent whose
# endogenous states are partly with and partly without a grid; the identity
# matrix for an agent without a grid; the envelope pair on every endogenous
# state; a name determined twice, and a per-state name Helix makes itself.
# Design: Docs/exog_only_het_block_design.md §1/§6.
#
# Dropped on 2026-12-05, because only the parser's internal form can reach it:
# "every Σ-aggregate is declared in endogenous_vars" (an internal check since 2026-12-17).
# Under `agents:` the `aggregates:` entry is itself the declaration.

@testset "ModelParser — several heterogeneous agents" begin
    ks_yaml = joinpath(@__DIR__, "models", "krusell_smith",
                       "KrusellSmith_compiled.yaml")
    src = read(ks_yaml, String)
    # function_file resolves relative to the yaml's directory, so mutated
    # copies live next to the original (same pattern as yaml_validation.jl).
    dir = dirname(ks_yaml)

    function with_mutated_yaml(f, mutated::AbstractString)
        path = joinpath(dir, "_mhb_tmp_$(rand(UInt32)).yaml")
        write(path, mutated)
        try
            f(path)
        finally
            rm(path; force = true)
        end
    end

    # Every edit below puts an agent ahead of the household, at the head of the
    # `agents:` list.
    @assert count("agents:\n  - agent_name: \"Household\"\n", src) == 1 "KrusellSmith_compiled.yaml: the head of `agents:` changed — update this test"
    # These tests read the files as a user's files are read.
    parse_user(path; kw...) = withenv("HELIX_INTERNAL_LAYOUT" => nothing) do
        build_model_from_yaml(path; kw...)
    end

    # A minimal agent without a grid (endogenous state `k` without `grid:`).
    # Julia triple-quote auto-dedent (to the closing-delimiter indent) yields
    # flush-left YAML.
    gridless_firms = """
    agents:
      - agent_name: "Firms"
        state_spec:
          - state: "k(-1)"
            type: "endogenous"
            envelope_var: "Vk"
            envelope_condition: "Vk = 1.0"
          - state: "z"
            type: "exogenous"
            grid: [1.0, 0.0]
            transition: "[1.0 0.0; 0.0 1.0]"
            equilibrium_distribution: [0.6, 0.4]
        policies:
          - policy: "k"
            # k live on the LHS: a `1.0 = Vk(+1)` toy FOC would be identically
            # 1.0 = 1.0 after envelope substitution — an undetermined k, which
            # the expansion now rejects (vacuous-FOC check, 2026-08-04).
            expression: "k = Vk(+1)"
    """

    @testset "`agents:` must be a list" begin
        mutated = replace(src,
            "agents:\n  - agent_name:" =>
            "agents:\n  blocks:\n  - agent_name:")   # a map holding the list
        @assert mutated != src
        with_mutated_yaml(mutated) do path
            @test_throws "HX-PARSE-SCHEMA-KEY" parse_user(path)
            @test_throws "`agents:` must be a YAML list of entries" parse_user(path)
        end
    end

    @testset "at most one gridded block (v1.0)" begin
        second_gridded = """
        agents:
          - agent_name: "Household2"
            state_spec:
              - state: "q(-1)"
                type: "endogenous"
                grid: "double_exponential(n = 5, grid_min = 0.0, grid_max = 1.0)"
                envelope_var: "Vq"
                envelope_condition: "Vq = 1.0"
        """
        mutated = replace(src, "agents:\n" => second_gridded)
        with_mutated_yaml(mutated) do path
            @test_throws "at most ONE gridded" parse_user(path)
        end
    end

    @testset "gridded + gridless blocks coexist (parse level)" begin
        # KS household (gridded) + a minimal gridless Firms block in one model:
        # the firm block expands into per-state aggregate equations and the
        # household path runs unchanged. Full-solve coverage lives in
        # gridless_expansion.jl; this pins the multi-block parse.
        mutated = replace(src, "agents:\n" => gridless_firms * "\n")
        with_mutated_yaml(mutated) do path
            @test parse_user(path; skip_compilation = true) isa Helix.ModelSpec
        end
    end

    @testset "no gridded/gridless ESV mixing" begin
        mixed_states = replace(gridless_firms,
            "  - state: \"z\"" =>
            "  - state: \"b(-1)\"\n        type: \"endogenous\"\n        grid: \"double_exponential(n = 5, grid_min = 0.0, grid_max = 1.0)\"\n        envelope_var: \"Vb\"\n        envelope_condition: \"Vb = 1.0\"\n      - state: \"z\"")
        @assert mixed_states != gridless_firms
        mutated = replace(src, "agents:\n" => mixed_states * "\n")
        with_mutated_yaml(mutated) do path
            @test_throws "mix gridded and gridless" parse_user(path)
        end
    end

    @testset "gridless requires exactly-identity transition" begin
        # The theory (design doc §2): a non-identity Π mixes agents across
        # states, within-state histories diverge, and the ESV carries a real
        # distribution — the gridded problem. The check is EXACT: near-identity
        # is a different (slow-mixing) model, not a numerical variant.
        for bad_Π in ("[0.9 0.1; 0.1 0.9]",                  # stochastic
                      "[0.999999999 1.0e-9; 1.0e-9 0.999999999]")  # near-identity
            mutated_block = replace(gridless_firms,
                "transition: \"[1.0 0.0; 0.0 1.0]\"" =>
                "transition: \"$bad_Π\"")
            @assert mutated_block != gridless_firms
            mutated = replace(src, "agents:\n" => mutated_block * "\n")
            with_mutated_yaml(mutated) do path
                @test_throws "exactly the identity matrix, and it is not" parse_user(path)
            end
        end
    end

    @testset "well-posedness: the envelope pair on every endogenous state" begin
        no_env = replace(gridless_firms,
            "        envelope_var: \"Vk\"\n        envelope_condition: \"Vk = 1.0\"\n" => "")
        @assert no_env != gridless_firms
        mutated = replace(src, "agents:\n" => no_env * "\n")
        with_mutated_yaml(mutated) do path
            @test_throws "not well-posed" parse_user(path)
        end
        half = replace(gridless_firms, "        envelope_condition: \"Vk = 1.0\"\n" => "")
        mutated = replace(src, "agents:\n" => half * "\n")
        with_mutated_yaml(mutated) do path
            @test_throws "not the other" parse_user(path)
        end
        on_exog = replace(gridless_firms,
            r"(\n( *))equilibrium_distribution: \[0.6, 0.4\]" =>
            s"\1equilibrium_distribution: [0.6, 0.4]\1envelope_var: \"Vz\"\1envelope_condition: \"Vz = 1.0\"")
        @assert on_exog != gridless_firms
        mutated = replace(src, "agents:\n" => on_exog * "\n")
        with_mutated_yaml(mutated) do path
            @test_throws "only endogenous states" parse_user(path)
        end
    end

    toy_path = joinpath(@__DIR__, "GridlessFirmToy.yaml")
    toy = read(toy_path, String)
    # The one definition of the representative agent "Accounts".
    accounts = "      - description: \"Capital-output ratio\"\n        defined_var: \"KY\"\n"
    @assert count(accounts, toy) == 1 "GridlessFirmToy.yaml: the definition of KY changed — update this test"
    function with_toy(f, edited::AbstractString, tag)
        @assert edited != toy
        path = joinpath(@__DIR__, "_mhb_$(tag)_tmp.yaml")
        write(path, edited)
        try
            f(path)
        finally
            rm(path; force = true)
        end
    end

    @testset "a name determined twice is an error" begin
        # `K` is an aggregate of the firms; a second entry for it, in another
        # agent or in the same section, must stop the parse.
        with_toy(replace(toy, accounts => "      - description: \"dup\"\n        defined_var: \"K\"\n" *
                                           "        expression: \"K = 1\"\n" * accounts), "clash") do path
            @test_throws "HX-PARSE-DECLARED-TWICE" parse_user(path)
            @test_throws "`K` is determined by two entries: agent 'Firms', `aggregates:` entry 1 and agent 'Accounts', `definitions:` entry 1" parse_user(path)
        end
        agg = "      - aggregate_var: \"D_agg\"\n"
        @assert count(agg, toy) == 1
        with_toy(replace(toy, agg => "      - aggregate_var: \"K\"\n        expression: \"K = Σ(d)\"\n" * agg),
                 "clash2") do path
            @test_throws "agent 'Firms', `aggregates:` entry 1 and agent 'Firms', `aggregates:` entry 3" parse_user(path)
        end
    end

    @testset "a per-state name that Helix makes collides loudly" begin
        # The per-state copies (`k__lo`, …) are made by Helix; an entry that
        # determines one by hand must stop the parse.
        with_toy(replace(toy, accounts => "      - description: \"minted\"\n        defined_var: \"k__lo\"\n" *
                                           "        expression: \"k__lo = 1\"\n" * accounts), "mint") do path
            @test_throws "HX-PARSE-HET-MINT-CLASH" parse_user(path)
            @test_throws "already declared" parse_user(path)
        end
    end

end
