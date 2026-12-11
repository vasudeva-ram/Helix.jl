# Envelope shift+substitute — the gridless terminal-anchor compile step
# (WS-B, 2026-07-27; σ_min diagnosis 2026-07-25). The expansion backend
# replaces envelope LEADS in block equations with the +n-shifted envelope RHS
# at expansion time, so the natural split surface `price = V(+1)/(1+r(+1))`
# compiles to the combined Euler: the envelope's flow-term lag turns
# contemporaneous under the shift, keeping the terminal state live at
# t = T−1 (where every lead is a padded ending-SS constant). Without it, the
# split form has one machine-zero Jacobian kernel per exog state.
# Design: Docs/exog_only_het_block_design.md §3.

@testset "Gridless envelope shift+substitute" begin
    frozen = Set{Symbol}([:α, :δ, :A_z])

    @testset "_shift_time walker" begin
        sh(s, k = 1) = Helix._shift_time(Meta.parse(s), k, frozen)
        @test sh("k(-1)") == :k                          # lag → contemporaneous
        @test sh("y") == :(y(1))                         # bare → lead
        @test sh("re(1)") == :(re(2))                    # lead deepens
        @test sh("α") == :α                              # param frozen
        @test sh("A_z") == :A_z                          # attribute frozen
        @test sh("k(-1)", 2) == :(k(1))                  # general k-shift
        @test sh("a + 1") == :(a(1) + 1)                 # literals untouched
        @test sh("log(2)") == :(log(2))                  # fn call, not a shift
        @test sh("phi(a)") == :(phi(a(1)))               # fn head kept, arg shifts
        @test sh("α*A_z*k(-1)^(α-1) + 1 - δ") ==
              :(α * A_z * k ^ (α - 1) + 1 - δ)
    end

    @testset "_substitute_env_leads reproduces the combined Euler" begin
        env_rhs = Dict{Symbol,Any}(
            :Vk => Meta.parse("(1 - τ)*α*mcz*y/k(-1) + (1 - δ)*(1 - τ)"))
        foc = Meta.parse("1 - τ = Vk(+1)/(1 + re(+1))")
        fro = Set{Symbol}([:α, :δ])
        sub, hit = Helix._substitute_env_leads(foc, env_rhs, fro)
        @test hit
        @test !Helix._has_env_lead(sub, Set([:Vk]), fro)
        # the anchor: k is live in the substituted FOC, absent in the split one
        @test Helix._has_live_occurrence(sub, :k, fro)
        @test !Helix._has_live_occurrence(foc, :k, fro)
        # deeper lead V(+2) shifts the RHS by 2: k(-1) → k(1)
        foc2 = Meta.parse("1 - τ = Vk(+2)")
        sub2, _ = Helix._substitute_env_leads(foc2, env_rhs, fro)
        @test !Helix._has_live_occurrence(sub2, :k, fro)      # k(1) is a lead
        @test occursin("k(1)", string(sub2))
        # contemporaneous / lagged envelope references are left alone
        con = Meta.parse("x = Vk + Vk(-1)")
        subc, hitc = Helix._substitute_env_leads(con, env_rhs, fro)
        @test !hitc && subc == con
    end

    # Minimal gridless block for end-to-end expansion checks.
    mkblock(; foc, env) = Dict(
        "agent_name" => "T",
        "state_spec" => [
            Dict("state" => "k(-1)", "type" => "endogenous",
                 "envelope_var" => "Vk", "envelope_condition" => env),
            # One vector: the state's own name stands for its values (a `grid:`
            # with one named vector of another name is refused since 2026-12-03).
            Dict("state" => "A_z", "type" => "exogenous",
                 "grid"       => [1.0, 2.0],
                 "transition" => "[1.0 0.0; 0.0 1.0]",
                 "equilibrium_distribution" => [0.5, 0.5],
                 "labels" => ["a", "b"])],
        "policies"  => [Dict("policy" => "k", "expression" => foc)])
    params = Set{Symbol}([:α, :δ, :R])
    pctx   = Dict{Symbol,Float64}()

    @testset "expansion substitutes the split FOC per state" begin
        gl = Helix._expand_gridless_block(
            mkblock(foc = "R = Vk(+1)",
                    env = "Vk = α*A_z*k(-1)^(α-1) + 1 - δ"),
            params, pctx)
        pol = [e["expression"] for e in gl.eq_dicts
               if endswith(e["description"], "policy")]
        @test length(pol) == 2
        @test all(p -> !occursin("Vk", p), pol)          # lead substituted away
        @test any(p -> occursin("k__a", p), pol)         # live per-state k
        # envelope conditions stay live in-system equations (Vk vars still minted);
        # their description is minted from the state they belong to
        env = [e["expression"] for e in gl.eq_dicts
               if occursin("Envelope variable w.r.t.", e["description"])]
        @test length(env) == 2
        @test any(v -> v["variable"] == "Vk__a", gl.endog_var_dicts)
    end

    @testset "recursive envelope is a parse error" begin
        @test_throws "recursive" Helix._expand_gridless_block(
            mkblock(foc = "R = Vk(+1)",
                    env = "Vk = α*A_z*k(-1)^(α-1) + δ*Vk(+1)"),
            params, pctx)
    end

    @testset "unanchored substituted FOC warns" begin
        # Envelope RHS with no live state: substitution cannot anchor
        # terminal k — the machinery must say so loudly.
        # match_mode=:any — other warnings are unrelated noise here.
        @test_logs (:warn, r"no live \(non-lead\) occurrence") match_mode=:any Helix._expand_gridless_block(
            mkblock(foc = "R = Vk(+1)", env = "Vk = 1.0 + δ"),
            params, pctx)
    end

    @testset "envelope must have `env = rhs` form" begin
        @test_throws "must have the form" Helix._expand_gridless_block(
            mkblock(foc = "R = Vk(+1)",
                    env = "α*A_z*k(-1)^(α-1) + 1 - δ = Vk"),
            params, pctx)
    end

    # Anchoring is a property of the block's SYSTEM, not of any single FOC
    # (2026-08-04, surfaced by the TANK μ-formulation): a bond-style envelope
    # (Vb = λ·R, no b(-1)) leaves the substituted FOC with no live b, but the
    # budget constraint carries one — the block must NOT warn. Same for a
    # Σ-aggregate (an in-system weighted sum).
    bondblock(; aggregates = nothing) = begin
        d = Dict(
            "agent_name" => "T",
            "state_spec" => [
                Dict("state" => "b(-1)", "type" => "endogenous",
                     "envelope_var" => "Vb", "envelope_condition" => "Vb = λ*R"),
                Dict{String,Any}("state" => "A_z", "type" => "exogenous",
                     "grid"       => [1.0, 2.0],
                     "transition" => "[1.0 0.0; 0.0 1.0]",
                     "equilibrium_distribution" => [0.5, 0.5],
                     "labels" => ["a", "b"])],
            "policies"  => [Dict("policy" => "b", "expression" => "R*λ = Vb(+1)")])
        aggregates === nothing || (d["aggregates"] = aggregates)
        d
    end
    nolive_warned(logs) =
        any(l -> occursin("no live (non-lead) occurrence", string(l.message)), logs)

    @testset "anchor via constraint (bond-style FOC) does not warn" begin
        blk = bondblock()
        blk["constraints"] = [Dict("multiplier" => "λ",
                                   "expression" => "c + b = R*b(-1) + A_z")]
        blk["policies"] = vcat(blk["policies"],
                               [Dict("policy" => "c", "expression" => "λ = 1/c")])
        logs, _ = Test.collect_test_logs() do
            Helix._expand_gridless_block(blk, params, pctx)
        end
        @test !nolive_warned(logs)
    end

    # Active-set normalization (2026-08-04): a constraint copy that is
    # identically 0 = 0 after the state's numeric attributes were substituted
    # is a constraint that state does not face — the machinery pins its
    # multiplier to zero instead of minting the vacuous row. A vacuous FOC
    # copy has no such resolution and must error (the choice is irrelevant,
    # not zero — the model is underdetermined).
    @testset "_vacuous_eq identity test" begin
        vac(s) = Helix._vacuous_eq(Meta.parse(s))
        @test vac("0.0 * b = 0")
        @test vac("(1 - 1.0) * (β * Vb(1) - λ) = 0")
        @test vac("b - b = 0")
        @test !vac("(1 - 0.0) * b = 0")
        @test !vac("1.0e-17 * b = 0")            # tiny ≠ identically zero
        @test !vac("phi(a) - phi(a) = 0")        # unknown fn head → bail
    end

    @testset "vacuous constraint copy → multiplier normalized to 0" begin
        blk = bondblock()
        blk["policies"] = [Dict("policy" => "b",
                                "expression" => "R*λ - Vb(+1) - (1 - is_R)*μ = 0"),
                           Dict("policy" => "c", "expression" => "λ = 1/c")]
        blk["constraints"] = [
            Dict("multiplier" => "λ",
                 "expression" => "c + b = R*b(-1) + A_z"),
            Dict("multiplier" => "μ", "description" => "market access",
                 "expression" => "(1 - is_R)*b = 0")]
        blk["state_spec"][2]["state"] = "z"       # two named vectors under one index
        blk["state_spec"][2]["grid"]  =
            Dict("A_z" => [1.0, 2.0], "is_R" => [1.0, 0.0])
        gl = Helix._expand_gridless_block(blk, params, pctx)
        exprs = [e["expression"] for e in gl.eq_dicts]
        @test any(x -> occursin("μ__a = 0", x), exprs)          # is_R = 1: vacuous → μ = 0
        @test any(x -> occursin("b__b", x) &&
                       occursin("1 - 0.0", x), exprs)           # is_R = 0: raw constraint kept
        descs = [e["description"] for e in gl.eq_dicts]
        @test any(d -> occursin("not faced", d) && occursin("market access", d), descs)
    end

    @testset "vacuous FOC copy is a pointed error" begin
        blk = bondblock()
        blk["policies"] = [Dict("policy" => "b",
                                "expression" => "is_R*(R*λ - Vb(+1)) = 0")]
        blk["state_spec"][2]["state"] = "z"       # two named vectors under one index
        blk["state_spec"][2]["grid"]  =
            Dict("A_z" => [1.0, 2.0], "is_R" => [1.0, 0.0])
        blk["constraints"] = [Dict("multiplier" => "λ",
                                   "expression" => "c + b = R*b(-1) + A_z")]
        blk["definitions"] = [Dict("expression" => "c = A_z")]
        @test_throws "irrelevant, not zero" Helix._expand_gridless_block(
            blk, params, pctx)
    end

    @testset "constraint vacuous in every state warns" begin
        blk = bondblock()
        blk["constraints"] = [Dict("multiplier" => "λ",
                                   "expression" => "c + b = R*b(-1) + A_z"),
                              Dict("multiplier" => "μ",
                                   "expression" => "0.0*b = 0")]
        blk["policies"] = vcat(blk["policies"],
                               [Dict("policy" => "c", "expression" => "λ = 1/c")])
        @test_logs (:warn, r"vacuous\s+in EVERY state") match_mode=:any Helix._expand_gridless_block(
            blk, params, pctx)
    end

    @testset "a Σ-aggregate anchors the choice it consumes" begin
        # Every Σ-aggregate is an in-system weighted sum (key-name ledger
        # 2026-09-18: no reporters), so it anchors the choice it consumes; a
        # block whose choice appears nowhere live still warns.
        aggs = [Dict("aggregate_var" => "B", "expression" => "B = Σ(b)")]
        # λ is otherwise undefined in this stripped block; a definition stands in.
        mkb(; with_agg) = let d = bondblock(aggregates = with_agg ? aggs : nothing)
            d["definitions"] = [Dict("expression" => "λ = A_z")]
            d
        end
        logs_agg, _ = Test.collect_test_logs() do
            Helix._expand_gridless_block(mkb(with_agg = true), params, pctx)
        end
        @test !nolive_warned(logs_agg)
        logs_none, _ = Test.collect_test_logs() do
            Helix._expand_gridless_block(mkb(with_agg = false), params, pctx)
        end
        @test nolive_warned(logs_none)
    end
end
