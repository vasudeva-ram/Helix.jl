# Agents-in-markets lowering front-end (WS-M, 2026-09-10).
# `lower_model_yaml` turns a file in the agents-in-markets layout into the
# legacy dict the parser consumes. These tests are string-level (no solve):
# (1) every error path fires on a minimal fixture; (2) a legacy dict is
# returned unchanged. Until 2026-12-05 the file also compared the ten tutorial
# files with twins written in the internal form; the twins were deleted then
# (Vasudeva), and with them that comparison.
# Design: Docs/agents_in_markets.md, plan §2.1–2.2.

using YAML
using Logging

@testset "AgentsSchema — lowering front-end" begin
    vnames(l) = [String(d["variable"]) for d in l]
    exprs(l)  = [String(d["expression"]) for d in l]
    vfield(d) = only([k for k in keys(d) if k ∉ ("expression", "description")])
    entries(l) = [(vfield(d), String(d[vfield(d)]), String(d["expression"])) for d in l]

    @testset "legacy dict passes through untouched" begin
        L = Dict{Any, Any}("name" => "toy", "aggregate_block" => Dict{Any, Any}(
                "endogenous_vars" => Any[], "equations" => Any[]))
        @test Helix.lower_model_yaml(L) === L
    end

    # ── Error paths on a minimal fixture ────────────────────────────────────
    base = """
    name: "toy"
    agents:
      - agent_name: "Household"
        policies:
          - description: "FOC"
            policy: "C"
            expression: "C = w"
      - agent_name: "Firm"
        policies:
          - description: "demand"
            policy: "Ld"
            expression: "w = Z"
    markets:
      - description: "labor"
        clearing_var: "w"
        expression: "Ld = 1"
    calibration:
      parameters:
        - param: "Z"
          value: 1.0
      steady_states:
        initial:
          guesses:
            C: 1.0, (0.0, Inf)
    solution:
      method: "perturbation"
    """
    lower(s) = Helix.lower_model_yaml(YAML.load(s))

    @testset "well-formed fixture lowers" begin
        N = lower(base)
        @test vnames(N["aggregate_block"]["endogenous_vars"]) == ["C", "Ld", "w"]
        @test exprs(N["aggregate_block"]["equations"]) == ["C = w", "w = Z", "Ld = 1"]
        @test N["parameters"] == [Dict("param" => "Z", "value" => 1.0)]
        @test haskey(N, "steady_states") && !haskey(N, "heterogeneous_blocks")
    end

    @testset "HX-PARSE-SCHEMA-MIXED" begin
        @test_throws "HX-PARSE-SCHEMA-MIXED" lower(base * "\nparameters: []\n")
        @test_throws "HX-PARSE-SCHEMA-MIXED" lower(base * "\naggregate_block: {}\n")
    end

    @testset "HX-PARSE-SCHEMA-KEY" begin
        @test_throws "HX-PARSE-SCHEMA-KEY" lower(base * "\nmodel_situator: {}\n")            # unknown top-level
        @test_throws "HX-PARSE-SCHEMA-KEY" lower(replace(base, "policies:" => "decision_rules:"; count = 1))  # unknown agent key
        @test_throws "HX-PARSE-SCHEMA-KEY" lower(replace(base, "policy: \"C\"" => "policy_var: \"C\""))  # unknown entry key
        @test_throws "HX-PARSE-ENTRY-HALF" lower(replace(base, "expression: \"C = w\"" => ""))  # a variable without its expression (HX-PARSE-SCHEMA-KEY until 2026-12-05)
        @test_throws "HX-PARSE-SCHEMA-KEY" lower(replace(base, "    policies:\n      - description: \"demand\"" => "    aggregates:\n      - description: \"demand\""; count = 1) |> s -> replace(s, "policy: \"Ld\"" => "aggregate_var: \"Ld\""))  # aggregates on a representative agent
        @test_throws "HX-PARSE-SCHEMA-KEY" lower(replace(base, r"calibration:\n(\s*)parameters:" => s"calibration:\n\1exogenous_vars: []\n\1parameters:"))  # unknown calibration key
    end

    @testset "HX-PARSE-INEQ-REP" begin
        s = replace(base, "policies:" => "constraints:"; count = 1)
        s = replace(s, "policy: \"C\"" => "multiplier: \"C\"", "expression: \"C = w\"" => "expression: \"C >= 0\"")
        @test_throws "HX-PARSE-INEQ-REP" lower(s)
    end

    @testset "HX-PARSE-MARKET-NOVAR" begin
        @test_throws "HX-PARSE-MARKET-NOVAR" lower(replace(base, "clearing_var: \"w\"" => ""))
    end

    @testset "HX-PARSE-DECLARED-TWICE" begin
        @test_throws "HX-PARSE-DECLARED-TWICE" lower(replace(base, "clearing_var: \"w\"" => "clearing_var: \"C\""))
        # a shock naming a determined variable is a double declaration too
        @test_throws "HX-PARSE-DECLARED-TWICE" lower(base * "\nexogenous_vars:\n  - variable: \"C\"\n    path: 0.0\n")
    end

    @testset "HX-PARSE-UNDETERMINED advisory" begin
        s = replace(base, "expression: \"C = w\"" => "expression: \"C = w + Gz(-1)\"")
        @test_logs (:warn, r"HX-PARSE-UNDETERMINED") match_mode = :any lower(s)
        # lag/lead calls are variable references, function calls are not
        s2 = replace(base, "expression: \"C = w\"" => "expression: \"C = exp(w) + Ld(+1)\"")
        @test_logs min_level = Logging.Warn lower(s2)   # nothing undetermined → no warning
    end

    @testset "heterogeneous agent: the block passes through verbatim" begin
        het = """
        name: "toy-het"
        agents:
          - agent_name: "Household"
            state_spec:
              - state: "a(-1)"
                type: "endogenous"
                grid: "double_exponential(n = 10, grid_min = 0.0, grid_max = 1.0)"
                envelope_var: "Va"
                envelope_condition: "Va = λ*(1 + r)"
              - state: "h"
                type: "exogenous"
                grid: "[1.0, 2.0]"
                transition: "[1.0 0.0; 0.0 1.0]"
                labels: ["x", "y"]
                equilibrium_distribution: [0.5, 0.5]
            policies:
              - policy: "c"
                expression: "λ = c^(-1)"
            constraints:
              - multiplier: "λ"
                expression: "c + a = (1 + r)*a(-1)"
              - multiplier: "μ"
                expression: "a >= 0"
            definitions:
              - defined_var: "n"
                expression: "n = 1"
            aggregates:
              - description: "capital"
                aggregate_var: "K"
                expression: "K = Σ(a)"
          - agent_name: "Firm"
            definitions:
              - defined_var: "r"
                expression: "r = 0.01"
        calibration:
          steady_states:
            initial:
              guesses:
                r: 0.01, (0.0, 1.0)
        """
        N = lower(het)
        b = N["heterogeneous_blocks"][1]
        @test b["agent_name"] == "Household"
        @test b["state_spec"][1]["state"] == "a(-1)" && b["state_spec"][1]["grid"] == "double_exponential(n = 10, grid_min = 0.0, grid_max = 1.0)"
        @test b["state_spec"][1]["envelope_var"] == "Va"
        @test b["state_spec"][2]["transition"] == "[1.0 0.0; 0.0 1.0]"
        @test b["state_spec"][2]["grid"] == "[1.0, 2.0]"
        @test b["state_spec"][2]["labels"] == ["x", "y"]
        @test b["policies"]    == [Dict("policy" => "c", "expression" => "λ = c^(-1)")]
        @test b["constraints"][2] == Dict("multiplier" => "μ", "expression" => "a >= 0")
        @test b["definitions"] == [Dict("defined_var" => "n", "expression" => "n = 1")]
        @test b["aggregates"]  == [Dict("aggregate_var" => "K", "expression" => "K = Σ(a)", "description" => "capital")]
        # the aggregate variable is declared in endogenous_vars, after the
        # representative entries, with the aggregate's description
        @test N["aggregate_block"]["endogenous_vars"] ==
              [Dict("variable" => "r", "description" => ""), Dict("variable" => "K", "description" => "capital")]
        @test !haskey(N["aggregate_block"], "distributional_aggregates")
        @test N["parameters"] == Any[]
        # the keys of a state before 2026-12-03 (decision 13) are unknown keys.
        # Which of `grid:`, `transition:` and `process:` a state takes is checked
        # where the state is built (HX-PARSE-DIM-STATESPEC, manual_entry_calls.jl),
        # so a state with both `process:` and `grid:` passes the lowering.
        for (old, new) in ("grid: \"[1.0, 2.0]\"" => "grid_spec: \"manual_entry\"",
                           "grid: \"[1.0, 2.0]\"" => "process_spec: \"manual_entry\"",
                           "transition: \"[1.0 0.0; 0.0 1.0]\"" => "transition_matrix: \"[1.0 0.0; 0.0 1.0]\"",
                           "grid: \"[1.0, 2.0]\"" => "params: {grid: \"[1.0, 2.0]\"}",
                           "grid: \"double_exponential(n = 10, grid_min = 0.0, grid_max = 1.0)\"" =>
                               "grid_spec: \"double_exponential\"")
            @assert occursin(old, het)
            @test_throws "HX-PARSE-SCHEMA-KEY" lower(replace(het, old => new))
            @test_throws "unknown key(s)" lower(replace(het, old => new))
        end
        @test haskey(lower(replace(het, r"(\n(\s*))transition: \"\[1.0 0.0; 0.0 1.0\]\"" =>
                                        s"\0\1process: \"rouwenhorst_discretization(n = 2, ρ = 0.9, σ = 0.1)\"")),
                     "heterogeneous_blocks")
        # lhs mismatch
        @test_throws "HX-PARSE-SCHEMA-KEY" lower(replace(het, "aggregate_var: \"K\"" => "aggregate_var: \"Kap\""))
        @test_throws "HX-PARSE-SCHEMA-KEY" lower(replace(het, "defined_var: \"n\"" => "defined_var: \"m\""))
        # an unknown key in a state entry
        @test_throws "HX-PARSE-SCHEMA-KEY" lower(replace(het, "labels: [\"x\", \"y\"]" => "label: [\"x\", \"y\"]"))
        # an aggregate name clashing with a representative entry
        @test_throws "HX-PARSE-DECLARED-TWICE" lower(replace(het, "defined_var: \"r\"" => "defined_var: \"K\"", "expression: \"r = 0.01\"" => "expression: \"K = 0.01\""))
        # the envelope pair: required on every endogenous state, forbidden on
        # an exogenous one, and the condition names its envelope variable
        @test_throws "HX-PARSE-WELLPOSED" lower(replace(het, r"\n *envelope_var: \"Va\"\n *envelope_condition: \"Va = λ\*\(1 \+ r\)\"" => ""))
        @test_throws "HX-PARSE-WELLPOSED" lower(replace(het, r"\n *envelope_condition: \"Va = λ\*\(1 \+ r\)\"" => ""))
        @test_throws "HX-PARSE-WELLPOSED" lower(replace(het, "envelope_condition: \"Va = λ*(1 + r)\"" => "envelope_condition: \"Vb = λ*(1 + r)\""))
        @test_throws "HX-PARSE-WELLPOSED" lower(replace(het, r"(\n( *))equilibrium_distribution: \[0.5, 0.5\]" => s"\1equilibrium_distribution: [0.5, 0.5]\1envelope_var: \"Vh\"\1envelope_condition: \"Vh = 1\""))
    end

    @testset "representative agent: states carry only the envelope pair" begin
        rep = """
        name: "toy-rep"
        agents:
          - agent_name: "Household"
            state_spec:
              - description: "Capital stock, beginning of period"
                state: "K(-1)"
                type: "endogenous"
                envelope_var: "Vk"
                envelope_condition: "Vk = λ * (1 + r)"
            policies:
              - policy: "C"
                expression: "λ = 1/C"
              - policy: "K"
                expression: "Vk(+1) = λ"
            constraints:
              - multiplier: "λ"
                expression: "C + K = (1 + r)*K(-1)"
            definitions:
              - defined_var: "r"
                expression: "r = 0.01"
        calibration:
          steady_states:
            initial:
              guesses:
                K: 1.0, (0.0, Inf)
        """
        N = lower(rep)
        @test !haskey(N, "heterogeneous_blocks")
        # policies, constraints, envelope, definitions — the parser's declaration order
        @test vnames(N["aggregate_block"]["endogenous_vars"]) == ["C", "K", "λ", "Vk", "r"]
        @test exprs(N["aggregate_block"]["equations"]) ==
              ["λ = 1/C", "Vk(+1) = λ", "C + K = (1 + r)*K(-1)", "Vk = λ * (1 + r)", "r = 0.01"]
        vk = N["aggregate_block"]["endogenous_vars"][4]
        @test vk["description"] == Helix.envelope_description("K(-1)")
        # a representative state carries nothing to discretize
        @test_throws "HX-PARSE-SCHEMA-KEY" lower(replace(rep, r"(\n( *))envelope_var: \"Vk\"" => s"\1labels: [\"x\"]\1envelope_var: \"Vk\""))
        # a grid makes it heterogeneous — and then the block machinery applies
        @test haskey(lower(replace(rep, r"(\n( *))envelope_var: \"Vk\"" => s"\1grid: \"double_exponential(n = 5, grid_min = 0.0, grid_max = 1.0)\"\1envelope_var: \"Vk\"")), "heterogeneous_blocks")
        # the pair is required here too
        @test_throws "HX-PARSE-WELLPOSED" lower(replace(rep, r"\n *envelope_var: \"Vk\"\n *envelope_condition: \"Vk = λ \* \(1 \+ r\)\"" => ""))
    end
end
