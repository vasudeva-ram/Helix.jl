# test/runtests.jl — Helix test suite
#
# Tags:
#   No guard              → fast tests; run on every CI push (< 2 min total)
#   run_test(:slow) &&    → slow tests; skipped by --exclude-tags=slow
# (Test.jl has no native testset tags — the run_test() short-circuit IS the
#  tagging mechanism. A literal `tags=[...]` option on @testset throws at
#  runtime in DefaultTestSet; do not reintroduce it.)

# Disable automatic prewarms (using-time and prefetch-worker kicks): the
# suite compiles the solver through its own tests, and a background synthetic
# solve would burn CPU beside timing-sensitive tests.
ENV["HELIX_PREWARM"] = "0"

# Many of the suite's model files (`examples/`, some of `test/`) are written in
# the parser's internal form, which is closed to users since 2026-12-02
# (HX-PARSE-NO-AGENTS). This switch lets this process read them.
ENV["HELIX_INTERNAL_LAYOUT"] = "1"

# Per-solve logs (WEB_PLAN W1) go to a throwaway directory, not the repo's
# working directory.
ENV["HELIX_LOG_DIR"] = mktempdir()

using Test
using Helix
using UnPack
using LinearAlgebra
using SparseArrays
using Random

# 2026-08-28: the hand-written-EGM KrusellSmith.yaml was archived with the
# `EGM_function:` path; the compiled YAML is now the fixture everywhere.
const KS_YAML = joinpath(@__DIR__, "models", "krusell_smith", "KrusellSmith_compiled.yaml")

# Parse --exclude-tags=slow (or --exclude-tags=slow,foo) from test_args
const EXCLUDED_TAGS = let
    tags = Symbol[]
    for arg in ARGS
        m = match(r"^--exclude-tags=(.+)$", arg)
        if m !== nothing
            append!(tags, Symbol.(split(m.captures[1], ",")))
        end
    end
    Set(tags)
end

run_test(tags...) = isempty(intersect(EXCLUDED_TAGS, tags))

# ── Fast tests ────────────────────────────────────────────────────────────────

@testset "Helix" begin

    # FIRST: every piece of process-wide state is declared with its kind
    # (Docs/run_isolation_plan.md, Phase 1). Runs before any other test so the
    # probe switches are seen at their load-time defaults.
    include("global_state_inventory.jl")

    # User functions from different models share one namespace (Phase 1,
    # suspect 1, confirmed) — @test_broken until models get their own.
    include("userfn_namespace.jl")
    # Builds without a function file share one module, which must stay empty.
    include("plain_namespace_guard.jl")
    # The tutorials the precompile workload solves, by its preference.
    include("precompile_workload_setting.jl")
    # A user function in an aggregate equation reaches the household Jacobian.
    include("userfn_aggregate_jacobian.jl")
    # `v(n)` of a variable is a shift whatever Base or Main calls `v`.
    include("time_shift_heads.jl")
    # A model without a household block does not wait for the warm-up.
    include("prewarm_join_rank.jl")
    # The automatic warm-up starts only in an interactive session, announced.
    include("prewarm_autostart.jl")

    @testset "ModelParser — build_model_from_yaml" begin
        mod = build_model_from_yaml(KS_YAML)

        # Post `@register_symbolic` proxy upgrade (2026-05-13): MTK can now
        # sequentialize Y via the production function once Σ(ne) is substituted
        # as HH_ne(KS, β, …). Genuine endogenous unknowns are {K, KS, r, w};
        # Y is auxiliary/sequential. (Counts re-pinned 2026-08-28 when the
        # fixture became KrusellSmith_compiled.yaml, which carries capital
        # demand `K` and the clearing equation `K = KS` explicitly.)
        @test mod isa Helix.ModelSpec            # was SequenceModel pre-split refactor
        @test mod.compspec.n_endog == 4          # K, KS, r, w
        @test mod.compspec.n_v    == 6           # + Z (exog), + KD
        @test mod.compspec.max_lag  == 1
        @test mod.compspec.max_lead == 0
        @test length(vars_of_type(mod, :endogenous))    == 4
        @test length(vars_of_type(mod, :exogenous))     == 1
        @test length(vars_of_type(mod, :heterogeneous)) == 1
    end

    @testset "ModelParser — residuals_fn at steady state" begin
        mod = build_model_from_yaml(KS_YAML)

        all_keys   = var_names(mod)
        T_pad      = 1 + mod.compspec.max_lag + mod.compspec.max_lead
        n_v        = mod.compspec.n_v
        xMat_ss    = zeros(n_v, T_pad)
        ss_vals    = mod.ss_initial.guesses   # constant starting-point values

        for col in 1:T_pad
            for (i, k) in enumerate(all_keys)
                xMat_ss[i, col] = get(ss_vals, k, 1.0)
            end
        end

        # Residuals fn must be present and callable; correctness checked in
        # test_steady_state.jl (slow). Post-split, the residuals fn lives on
        # mod.compiled_functions, not as a free-standing binding.
        @test mod.compiled_functions.main_residuals_fn isa Function
    end

    @testset "ModelParser — _parse_hh_aggregate (form validation)" begin
        # Positive: bare symbol RHS (the entry names its aggregate_var)
        a1 = Helix._parse_hh_aggregate(Dict("aggregate_var" => "A","expression" => "A = Σ(a)"))
        @test a1.name    === :A
        @test a1.rhs_str == "a"

        # Positive: expression RHS, canonical Symbolics formatting
        a2 = Helix._parse_hh_aggregate(Dict(
            "aggregate_var" => "U_marg",
            "expression" => "U_marg = Σ(e * c^(-σ))"))
        @test a2.name    === :U_marg
        @test a2.rhs_str == "e * c ^ -σ"

        # Positive: nested parentheses inside Σ — AST parsing handles it
        a3 = Helix._parse_hh_aggregate(Dict(
            "aggregate_var" => "S",
            "expression" => "S = Σ(b + (a - 1) * 2)"))
        @test a3.rhs_str == "b + (a - 1) * 2"

        # Negative: missing `aggregate_var` / missing `expression`
        @test_throws ErrorException Helix._parse_hh_aggregate(Dict{String,Any}())
        @test_throws ErrorException Helix._parse_hh_aggregate(Dict(
            "expression" => "A = Σ(a)"))                      # no aggregate_var
        @test_throws ErrorException Helix._parse_hh_aggregate(Dict(
            "aggregate_var" => "A"))                          # no expression

        # Negative: the expression's LHS is not the aggregate_var
        @test_throws ErrorException Helix._parse_hh_aggregate(Dict(
            "aggregate_var" => "A",
            "expression" => "Kap = Σ(a)"))

        # Negative: RHS isn't a Σ(·) call
        @test_throws ErrorException Helix._parse_hh_aggregate(Dict(
            "aggregate_var" => "A",
            "expression" => "A = a"))
        @test_throws ErrorException Helix._parse_hh_aggregate(Dict(
            "aggregate_var" => "A",
            "expression" => "A = sigma(a)"))   # case-sensitive Σ

        # Negative: no '=' separator
        @test_throws ErrorException Helix._parse_hh_aggregate(Dict(
            "aggregate_var" => "A",
            "expression" => "Σ(a)"))
    end

    @testset "ModelParser — _synthesize_from_hh_aggregates" begin
        # Empty input → empty output
        s_empty = Helix._synthesize_from_hh_aggregates(Helix.HHAggregate[])
        @test isempty(s_empty.aux_entries)
        @test isempty(s_empty.eq_dicts)
        @test isempty(s_empty.sigma_targets)

        # Bare symbol: no aux synthesis; sigma eq + sigma_target emitted. The
        # aggregate variable itself is declared by the file in
        # `aggregate_block.endogenous_vars` (key-name ledger 2026-09-18), so no
        # variable entry is minted here.
        s1 = Helix._synthesize_from_hh_aggregates([Helix.HHAggregate(:A, "a")])
        @test isempty(s1.aux_entries)
        @test length(s1.eq_dicts) == 1
        @test s1.eq_dicts[1]["expression"] == "A = Σ(a)"
        @test s1.sigma_targets == Set([:a])

        # Expression RHS: synthesizes aux_var; sigma eq references the
        # synthesized name, not the original expression.
        s2 = Helix._synthesize_from_hh_aggregates(
            [Helix.HHAggregate(:U_marg, "e * c ^ -σ")])
        @test length(s2.aux_entries) == 1
        @test s2.aux_entries[1]["expression"] == "_hh_agg_U_marg = e * c ^ -σ"
        @test occursin("synthesized", s2.aux_entries[1]["description"])
        @test s2.eq_dicts[1]["expression"] == "U_marg = Σ(_hh_agg_U_marg)"
        @test s2.sigma_targets == Set([:_hh_agg_U_marg])

        # Mixed batch — every aggregate gets its sigma equation (there are no
        # reporters: every Σ-aggregate is in-system).
        s3 = Helix._synthesize_from_hh_aggregates([
                Helix.HHAggregate(:A,      "a"),
                Helix.HHAggregate(:U_marg, "e * c ^ -σ"),
                Helix.HHAggregate(:B,      "b"),
            ])
        @test length(s3.aux_entries) == 1   # only U_marg synthesizes
        @test length(s3.eq_dicts)    == 3   # all three get sigma eqs
        @test s3.aux_entries[1]["expression"] == "_hh_agg_U_marg = e * c ^ -σ"
        @test [d["expression"] for d in s3.eq_dicts] == ["A = Σ(a)", "U_marg = Σ(_hh_agg_U_marg)", "B = Σ(b)"]
        @test s3.sigma_targets == Set([:a, :_hh_agg_U_marg, :b])

        # Σ over a bare EXOGENOUS STATE (2026-07-30 fix): with `direct_targets`
        # supplied (as the parser always does — policies + het aux_vars), a bare
        # symbol OUTSIDE that set must route through aux-var synthesis, because
        # ForwardIteration can only aggregate matrices present in the value_fn
        # result. Before the fix `Ls = Σ(e)` took the direct path and the raw
        # symbol `e` leaked into the system (UndefVarError / MTK unbalance).
        s5 = Helix._synthesize_from_hh_aggregates(
            [Helix.HHAggregate(:K,  "a"),     # bare policy → direct
             Helix.HHAggregate(:Ls, "e")],    # bare exog state → synthesize
            Set([:a, :c]))                    # direct_targets: policies
        @test length(s5.aux_entries) == 1
        @test s5.aux_entries[1]["expression"] == "_hh_agg_Ls = e"
        @test [d["expression"] for d in s5.eq_dicts] ==
              ["K = Σ(a)", "Ls = Σ(_hh_agg_Ls)"]
        @test s5.sigma_targets == Set([:a, :_hh_agg_Ls])

        # A bare het AUX-VAR name in direct_targets still takes the direct path
        # (e.g. labor-search `N = Σ(ne)` with aux var `ne = n * e`).
        s6 = Helix._synthesize_from_hh_aggregates(
            [Helix.HHAggregate(:N, "ne")],
            Set([:n, :c, :ne]))               # ne given as a direct target
        @test isempty(s6.aux_entries)
        @test s6.eq_dicts[1]["expression"] == "N = Σ(ne)"
        @test s6.sigma_targets == Set([:ne])

        # Legacy default (direct_targets === nothing): every bare symbol is
        # trusted — pinned so the historical behavior of direct calls survives.
        s7 = Helix._synthesize_from_hh_aggregates([Helix.HHAggregate(:Ls, "e")])
        @test isempty(s7.aux_entries)
        @test s7.sigma_targets == Set([:e])
    end

    @testset "ModelParser — _inline_het_definitions" begin
        # No definitions → unchanged
        @test Helix._inline_het_definitions("n * e", Dict{Symbol,Any}()) == "n * e"
        # Simple inline: Σ(n*e) with n = 1
        @test Meta.parse(Helix._inline_het_definitions("n * e",
                  Dict{Symbol,Any}(:n => 1))) == Meta.parse("1 * e")
        # Bare definition reference becomes an expression string
        @test Helix._inline_het_definitions("n", Dict{Symbol,Any}(:n => 1)) == "1"
        # Chained definitions resolve to a fixed point (the T_l→Omega pattern)
        defs = Dict{Symbol,Any}(:T_l  => Meta.parse("τ * Omega"),
                                :Omega => Meta.parse("w * e * l"))
        @test Meta.parse(Helix._inline_het_definitions("T_l", defs)) ==
              Meta.parse("τ * ((w * e * l))")
        # Unrelated symbols untouched
        @test Helix._inline_het_definitions("c + a", Dict{Symbol,Any}(:n => 1)) == "c + a"
        # Implicit definition referenced in an aggregate → loud error
        @test_throws ErrorException Helix._inline_het_definitions(
            "n * e", Dict{Symbol,Any}(:n => :__implicit__))
        # Cyclic definitions → loud error, not a hang
        @test_throws ErrorException Helix._inline_het_definitions(
            "x", Dict{Symbol,Any}(:x => Meta.parse("y + 1"),
                                  :y => Meta.parse("x + 1")))
    end

    @testset "ModelParser — synthesized sigma eqs are classifiable as sigma residuals" begin
        # Step 5 verification: confirm that equations synthesized from
        # HHAggregates pass `_parse_sigma_eq`'s recognition test, with the
        # sigma_target being the symbol the existing pipeline expects to
        # aggregate via `dot(policy, D)`. This is the integration point that
        # makes pinning an aggregate name "just work" — the synthesized
        # equation is in `sigma_idxs` ⊂ `genuine_eq_indices`, so when MTK
        # substitutes the pinned LHS, it becomes a calibration residual
        # without any new residual-class machinery.
        aggs = [
            Helix.HHAggregate(:A,      "a"),
            Helix.HHAggregate(:U_marg, "e * c ^ -σ"),
        ]
        synth = Helix._synthesize_from_hh_aggregates(aggs, Set([:a]))

        # `het_set` mirrors what the parser builds at runtime: bare-symbol
        # sigma_targets (HH policies) + synthesized aux_var names.
        het_set = Set{Symbol}([:a, :_hh_agg_U_marg])

        # Every synthesized sigma eq must be classifiable; the returned
        # sigma_target must be in `het_set` (so SSAnalyzer's pure-sigma path
        # accepts it); the returned LHS string must be the aggregate name.
        results = [Helix._parse_sigma_eq(d["expression"], het_set) for d in synth.eq_dicts]
        @test all(r !== nothing for r in results)

        # Bare-symbol case: A = Σ(a) → (sigma_target=:a, lhs="A")
        @test results[1] == (:a, "A")
        # Expression case: U_marg = Σ(_hh_agg_U_marg) → synthesized aux_var
        @test results[2] == (:_hh_agg_U_marg, "U_marg")

        # If the sigma_target is NOT in het_set (i.e. the synthesized aux_var
        # didn't get the :heterogeneous classification it needs), `_parse_sigma_eq`
        # returns nothing and the eq would be misrouted to MTK as a normal
        # equation rather than a sigma residual. Guards against a regression
        # where synthesis stops adding the aux_var name to the typing pipeline.
        empty_het_set = Set{Symbol}()
        @test Helix._parse_sigma_eq(synth.eq_dicts[1]["expression"], empty_het_set) === nothing
    end

    @testset "GeneralStructures — flatten/unflatten round-trip" begin
        mod     = build_model_from_yaml(KS_YAML)
        T_test  = mod.compspec.T
        het_keys = vars_of_type(mod, :heterogeneous)
        n_agg   = length(het_keys)
        Tv      = n_total(mod.heterogeneity)
        policy_size = (Tv,)

        rng(_, _) = randn(policy_size)
        policy_seqs = NamedTuple{het_keys}(
            Tuple([rng(k, t) for t in 1:T_test-1] for k in het_keys))

        flatten(ps) = vcat([vcat([vec(m) for m in seq]...) for seq in values(ps)]...)
        function unflatten(a)
            n_per = Tv * (T_test - 1)
            seqs = ntuple(n_agg) do ki
                off = (ki-1)*n_per
                [reshape(a[off+(i-1)*Tv+1 : off+i*Tv], policy_size) for i in 1:T_test-1]
            end
            NamedTuple{het_keys}(seqs)
        end

        a_flat  = flatten(policy_seqs)
        back    = unflatten(a_flat)

        @test length(a_flat) == n_agg * Tv * (T_test - 1)
        @test all(policy_seqs[k][t] == back[k][t] for k in het_keys, t in 1:T_test-1)
        @test keys(back) == keys(policy_seqs)
    end

    include("test_sign_abs_simplifier.jl")
    include("test_branch_pin_substitution.jl")

    # Quotient-graph transition reduction v2 (fast — no model build):
    #   • classifier: incidence → matching → orientation → SCC → sign-classify →
    #     dissolution, on micro-archetypes + the real KS/RANK/two-asset equation
    #     lists (Graphs-only; includes the pure core directly into Main).
    #   • domain rule: the precise `^`/log/sqrt/exp/cbrt force-genuine NaN-safety rule.
    include("quotient_graph_classifier.jl")
    include("quotient_domain_rule.jl")

    # Tall steady-state systems: redundant-equation dropping (over-pinned `fixed:`).
    include("tall_ss_redundant_drop.jl")
    # `fixed:` chain resolution: unresolved names defer, never shadow `I`/`π`.
    include("fixed_chain_shadow.jl")
    # A model file is data, not code: closed names, closed functions, no eval.
    include("expr_sandbox.jl")
    # Look-alike characters (µ, ɛ, ·, −) are read as Julia reads them.
    include("julia_chars.jl")
    # expand_x_full: self-lead sequential steps evaluated horizon-first (no
    # T-deep recursion) — NK_RANK_leadchain at T = 3000.
    include("expand_lead_chain.jl")

    # F-12 sequential-chain guard (cycle/double-consumption demotion, stable
    # reorder) + the linear_expansion pre-step in _try_extract_rhs.
    include("f12_chain_guard.jl")
    # A residual that the substitutions reduce to a number is judged with the
    # probe's 1e-8, not by `iszero` (TANK at the share 0.05, 2026-12-17).
    include("chain_rounding.jl")

    # Steady-state diagnostics: SSDiagnostics capture (converged + floored) + ss_svd.
    include("steady_state_diagnostics.jl")

    # Pre-computed steady states (`use:` / save_steady_state / .helixss):
    # explicit save, verify-and-accept (search skipped), stop on
    # reject/missing, label selector + results-dir acceptance, het
    # value-function seeding + grid guard, in-memory `use=` route.
    include("ss_warmstart.jl")
    # save_results / load_results round trip with a gridless block (minted
    # `v__label` names vs the `__` NPZ separator, 2026-09-28).
    include("results_roundtrip.jl")
    # Names with an accent, K̃ (2026-12-07): two models solved under accented
    # names, against their own names, through save_results and `use:`.
    include("accented_names.jl")
    # Transition-driver defaults (2026-08-28): recorded household warm start,
    # first-order first step == perturbation path, store round trip.
    include("tr_warmstart_linear_x0.jl")
    include("tr_pivot_guard.jl")
    include("tr_pert_x0.jl")
    # Perturbation responses are linear in the shock and independent of the
    # transition reduction (2026-10-30): RBC + NK fast, one-asset HANK slow.
    include("perturbation_linearity.jl")
    # Jacobian width (2026-09-25): JBI only the columns the household reads,
    # JFI only the rows that read a household aggregate — bitwise ≡ unrestricted.
    include("jacobian_width.jl")
    # J̅_ind from stacked dense products ≡ the block loop it replaced (2026-11-09).
    include("assemble_indirect.jl")

    # W1 message registry: structure + rendering health (fast, no solves).
    include("message_registry.jl")

    # solve_model stops on SS failure (returns the SteadyStateResult, warns
    # HX-SS-SOLVE-STOPPED) and a failed initial SS skips the ending search.
    include("solve_stop.jl")

    # Cooperative cancellation (Stop solve): SOLVE_CANCEL is a no-op without a
    # scope and a stop raised mid-search surfaces through the SS catches.
    include("solve_cancel.jl")

    # Hosted solves (LAUNCH B1): under HOSTED_SOLVE a function file and a
    # `use:` entry stop the build before the parser reads either.
    include("hosted_solve.jl")

    # ss_distribution / distribution_path — the public data twins of the
    # distribution plots (one data layer for package and web users).
    include("distribution_data_api.jl")

    # The steady-state views (Results tab redesign, 2026-11-22): values,
    # distribution, policies, Lorenz curves; `steady_state = :both`; TANK.
    include("steady_state_views.jl")

    # Kernel-null detection + projection (NewtonRaphsonHANK null_dirs machinery).
    include("null_dirs_projection.jl")

    # :lm damped least-squares inner step (augmented sparse QR).
    include("lm_augmented_step.jl")

    # JVP through the leaky (Regime C) household path — the :gmres/:richardson
    # refresh operation — must not throw and must match the FD oracle (blocker #2).
    include("leaky_jvp.jl")

    # Composable heterogeneity, stage 2: the block's `entry:` section (entry mass,
    # normalisation, entry distribution), two leaky dimensions, a frozen type next
    # to a leaky one — end to end on variants of OLG_3period — and the reverse
    # sweep with entry vs FD (Docs/composable_heterogeneity_design.md §5; ~2 min).
    include("composable_entry.jl")
    # Stage 3 item 3: a leaky dimension beside a transition that reads model
    # variables (OLG with labour search), J̄ vs FD, option B for two steady states.
    include("composable_olg_search.jl")

    # Exogenous-transition channel (a transition matrix reading endogenous
    # variables — labor search's Π(f, s)): J̄ and the Newton JVP vs FD on the
    # f/s columns; static-transition models get no Λ term (TODO §1, 2026-09-26).
    include("lambda_channel_jacobian.jl")

    # N-D (2^N-corner) pullbacks of the forward layer: the lottery kernel and
    # the flat-array ForwardIteration reverse sweep vs analytic/FD oracles, incl.
    # the bitwise N=1 kernel cross-check (two-asset transition campaign, step 3).
    include("nd_lottery_pullback.jl")

    # `definitions:` on the branching EGM path: de-inlined OLG_3period must match
    # the inlined baseline's steady state exactly (blocker #5).
    include("definitions_branching.jl")

    # Function-valued fields of a state (the named vectors of `grid:`,
    # `transition:`, an entry vector, each a call to a function) — parse-level dim
    # equality vs the literal form + error paths, a bare name refused (blocker #3).
    include("fn_valued_dims.jl")
    # A state written by hand (2026-11-28; spelling of 2026-12-03): calls with
    # arguments in its fields, endogenous grids, the fields each kind of state
    # takes, and a grid that no exogenous state moves refused.
    include("manual_entry_calls.jl")
    include("dim_shape_guards.jl")
    # `equilibrium_distribution:` written in parameters (2026-12-17): the TANK
    # and two-beta tutorials with the shares in a parameter read as the literal
    # files do; a calibrated parameter or a model variable is refused.
    include("probvec_params.jl")

    # YAML structural validation: clear early errors for missing steady_states,
    # non-positive grid n, unordered grid bounds.
    include("yaml_validation.jl")

    # LAUNCH.md v4 chunk 1 (2026-11-29): the default method, unknown keys, `<=`
    # constraints, reserved names, the fields of a built-in, entry without exit,
    # an error inside the steady-state residual, a singular perturbation Jacobian.
    include("chunk1_refusals.jl")

    # LAUNCH.md v4 chunk 2 (2026-12-02): the refusals that follow the audit of
    # the model file: parameter entries, a parameter named as a variable, agent
    # names, a name from inside another agent's problem, an exogenous variable
    # without a steady-state value, `T` and `ε`, guesses and their bounds, the
    # ranges of the built-ins.
    include("chunk2_refusals.jl")
    include("check_model.jl")
    # Step A2, part 2 (2026-12-12): the messages reworded for the students' faults.
    include("a2_messages.jl")

    # LAUNCH.md v4 chunk 1 (2026-11-30): the one flow of a search (the monitor,
    # the chain "the chosen method, then LM, then stop"), ENGINE's row crossing.
    include("chunk1_search_flow.jl")
    include("chunk1_reciprocal_isolation.jl")
    include("a2_symbolics_functions.jl")
    include("a2_agent_aggregate_shift.jl")
    include("a2_steady_state_checks.jl")

    # Multi-het-block schema (WS-B Phase A): plural-only heterogeneous_blocks
    # list, block classification (gridded/gridless), v1.0 guards,
    # well-posedness. Design: Docs/exog_only_het_block_design.md §6.
    include("multi_het_block_schema.jl")

    # Agents-in-markets lowering front-end (WS-M): the ten tutorials/
    # tutorial files lower to their legacy twins' systems; every
    # HX-PARSE-SCHEMA-* error path fires on a minimal fixture.
    # Design: Docs/agents_in_markets.md, plan §2.1–2.2.
    include("agents_markets_lowering.jl")
    # Σ-target scope: aggregate values and the beginning-of-period state
    # `x(-1)` inside Σ(…) (WS-M, 2026-09-18) — the two-asset goods condition's
    # Σ(Φ). KS identity Σ((1+r)·a(-1)) = (1+r)·K(-1) at the SS, along a
    # perfect-foresight path, and to first order on the perturbation path.
    include("sigma_agg_scope.jl")

    # Name independence: a household definition is resolved for its own
    # declared variable, so ASCII / Greek / sort-shifted names of the same
    # model give a bitwise-identical steady state (2026-09-25; the Ω bug).
    include("name_independence.jl")
    # The stationary distribution when state 1 holds no mass (2026-12-05).
    include("invariant_dist_transient.jl")

    # Gridless-ESV expansion backend: two-type firm toy compiles to per-state
    # aggregate equations; SS matches the analytic per-type solution.
    include("gridless_expansion.jl")

    # Envelope shift+substitute: the gridless terminal-anchor compile step —
    # split FOC/envelope surface compiles to the combined Euler (envelope
    # leads substituted with the +n-shifted envelope RHS at expansion time).
    include("envelope_shift_substitute.jl")

    # Multi-exog-dim gridless: cartesian-product expansion (outer-product
    # weights, per-factor identity, dynamic-Π rejection) + 2D toy analytic SS.
    include("gridless_multidim.jl")

    # Sugar equality (WS-B validation plan §5): hand-expanded aggregate twin
    # of the gridless toy solves to the identical SS — asymmetric types, so
    # minting/substitution/Σ-weighting are pinned with nothing hidden by symmetry.
    include("sugar_equality.jl")

    # Exogenous-path terminal consistency: path[end] must match the ending SS
    # (hybrid-experiment guard; hard error + explicit opt-out).
    include("exog_terminal_consistency.jl")

    # Structural invariants the performance work relies on: N=1 non-leaky blocks
    # must take the single-branch fast path (never enumerate 2^M branches), and
    # the compiled solve strategies must stay readable for the F-2 gate.
    # See Docs/performance_plan.md.
    include("perf_invariants.jl")

    # ESV/envelope names must not be hardwired to a/Va in the N=1 EGM fast
    # path (2026-08-03 regression, surfaced by the WS-H a→b tutorial rename).
    include("esv_name_agnostic.jl")

    # S13 on-disk Expr-plan compile cache: serialization round-trip (incl. the
    # NaN-Jacobian regression), key completeness, on-disk store/load, fail-closed
    # guards. Fast — no model build. See Docs/performance_plan.md §S13.
    include("plan_cache.jl")

    # Every Symbolics entry (EGM solves, isolation oracles, MTK analysis, opaque
    # registration, the transition reducer) waits on `_SYMBOLIC_LOCK`; concurrent
    # reducer requests share one build. The website's `would break
    # bijectiveness` race (2026-09-25).
    include("symbolic_lock.jl")

    # Safeguarded Anderson VFI accelerator: toy-map unit tests (flatten round-
    # trip, linear contraction vs Picard + NLsolve oracle, the two-basin sine
    # map that pins the trust region as the wrong-fixed-point guard, NaN →
    # fallback, cap semantics, warm bypass). Fast — no model build.
    include("vfi_acceleration.jl")

    # The ε_vfi ladder request is per search: a concurrent search (the
    # background prewarm) cannot set another search's inner tolerance
    # (2026-09-25; the concurrent check runs only at nthreads() > 1).
    include("vfi_eps_request_scope.jl")

    # A quiet run (prewarm, prefetch worker) neither spends nor resets a visible
    # run's message quota, nor overwrites its build banner's branch count.
    include("quiet_runs.jl")
    # `Helix.serve()`: the port, the website's folder, and one start of the
    # server in a second process, fetched and interrupted (chunk 5).
    include("serve.jl")
    # The release's two artifacts: made by web/make_artifacts.jl, installed
    # from a file:// address, found by Helix (chunk 5).
    include("release_artifacts.jl")
    include("solved_model_interface.jl")   # initial/ending are SteadyState objects; the displays; two steady states under perturbation
    include("ordered_backward.jl")

    # KKT branches with a pinned endogenous state: E[V'] read at the bound, the
    # cold Stage-1 continuation path, the SS search's cold retry / rollback of
    # the household warm start; slow: the two-asset calibration from its own
    # guesses (2026-09-27).
    include("twoasset_pinned_ev.jl")

    @testset "Marginal forcing — ν_d-authoritative specified distributions" begin
        # Flat layout: endog a (n_a=2, fastest) × exog type (n_t=2).
        # Flat index j = a + (type-1)*n_a  ⇒  type stride = n_a = 2.
        n_a  = 2
        spec = (name = :type, stride = n_a, n = 2, ν = [0.6, 0.4])
        D    = [0.1, 0.2, 0.3, 0.4]            # type marginal = [0.3, 0.7]

        Dout = Helix.force_marginals(D, [spec])
        m1   = Dout[1] + Dout[2]               # forced type-1 mass
        m2   = Dout[3] + Dout[4]               # forced type-2 mass

        # (a) marginal forced exactly to ν; (b) total mass conserved
        @test m1 ≈ 0.6
        @test m2 ≈ 0.4
        @test sum(Dout) ≈ 1.0
        # (c) within-type conditional (a | type) preserved — the §4 guarantee
        @test Dout[1] / m1 ≈ D[1] / (D[1] + D[2])
        @test Dout[3] / m2 ≈ D[3] / (D[3] + D[4])
        # (d) input not mutated; empty spec is a no-op returning the same object
        @test D == [0.1, 0.2, 0.3, 0.4]
        @test Helix.force_marginals(D, NamedTuple[]) === D

        # HetSpace's force specs: stride computation + specified-only selection.
        a_dim = Helix.HeterogeneityDimension(:endogenous, 2, [0.0, 1.0], nothing)
        # `type`: frozen (identity transition) with a user μ ⇒ force_spec entry.
        t_dim = Helix.HeterogeneityDimension(:exogenous, 2, [0.0, 1.0],
                    (p, v) -> [1.0 0.0; 0.0 1.0]; dist_eq = [0.6, 0.4])
        # `z`: ergodic (derived) ⇒ excluded from force_spec.
        z_dim = Helix.HeterogeneityDimension(:exogenous, 3, [0.0, 1.0, 2.0],
                    (p, v) -> fill(1/3, 3, 3))
        sp = Helix.HetSpace((; a = a_dim, type = t_dim, z = z_dim), NamedTuple(), NamedTuple())
        @test sp.regime == [:endogenous, :frozen, :ergodic]
        @test !Helix.has_entry(sp)
        fs = sp.force_spec
        @test length(fs) == 1                  # only frozen `type` (z ergodic/derived, a endog)
        @test fs[1].name   == :type
        @test fs[1].stride == 2                # = n_a (endogenous dim is fastest)
        @test fs[1].n      == 2
        @test fs[1].ν      == [0.6, 0.4]
    end

    @testset "SS distribution — transition classification + block-wise" begin
        cl = Helix._classify_transition
        @test cl([1.0 0.0; 0.0 1.0])                            == :identity
        @test cl([0.5 0.5; 0.5 0.5])                            == :ergodic
        @test cl([0.0 1.0; 1.0 0.0])                            == :periodic
        @test cl([0.9 0.0; 0.0 1.0])                            == :substochastic  # row 1 sums 0.9
        @test cl([0.5 0.5 0.0; 0.5 0.5 0.0; 0.0 0.0 1.0])       == :reducible

        # Block-wise SS distribution: a frozen type dim (identity transition) ×
        # a 2-state endogenous dim. Layout n_total=4, type stride=2.
        Λendog = [0.5 0.5 0.0 0.0;     # type 1 block: ergodic asset dynamics
                  0.5 0.5 0.0 0.0;
                  0.0 0.0 1.0 1.0;     # type 2 block: a'=0 (spender-like, degenerate)
                  0.0 0.0 0.0 0.0]     # column-stochastic, block-diagonal by type
        Λexog = [1.0 0.0 0.0 0.0;      # type frozen (identity)
                 0.0 1.0 0.0 0.0;
                 0.0 0.0 1.0 0.0;
                 0.0 0.0 0.0 1.0]
        fs    = [(name = :type, stride = 2, n = 2, ν = [0.6, 0.4])]

        D = Helix.ss_distribution_blockwise(Λexog, Λendog, fs)
        @test sum(D) ≈ 1.0
        @test D[1] + D[2] ≈ 0.6        # type-1 marginal forced to ν[1]
        @test D[3] + D[4] ≈ 0.4        # type-2 marginal forced to ν[2]
        # within type-1: ergodic stationary [0.5,0.5]·0.6; within type-2: degenerate
        # (all mass at a'=0, index 3)·0.4 — confirms invariant_dist on a reducible block
        @test D ≈ [0.3, 0.3, 0.4, 0.0]
    end

    @testset "build_M — augmented operator M = Q + r·eᵀ" begin
        # Synthetic leaky system (a-fastest: endog a n=2, leaky j n=2 Leslie).
        dim_a = Helix.HeterogeneityDimension(:endogenous, 2, [0.0, 1.0], nothing)
        Πj    = [0.0 1.0; 0.0 0.0]                         # j1→j2, j2→death
        dim_j = Helix.HeterogeneityDimension(:exogenous, 2, [1.0, 2.0], (p, v) -> Πj)
        het   = (a = dim_a, j = dim_j)

        B       = [0.7 0.4; 0.3 0.6]                       # col-stochastic asset block
        Λ_endog = SparseArrays.blockdiag(SparseArrays.sparse(B), SparseArrays.sparse(B))
        Λ_exog  = kron(SparseArrays.sparse(Matrix(Πj')), SparseArrays.sparse(1.0I, 2, 2))

        space  = Helix.HetSpace(het, NamedTuple(), NamedTuple();   # births re-enter at j1
                     entry_section = Helix.entry_section(by_state = (j = [1.0, 0.0],)))
        @test space.regime == [:endogenous, :leaky] && Helix.has_entry(space)
        M_T, r = Helix.build_M(Λ_exog, Λ_endog, Helix.resolve_entry(space, nothing))
        @test M_T isa SparseArrays.SparseMatrixCSC
        @test all(isapprox.(vec(sum(M_T, dims = 1)), 1.0; atol = 1e-12))   # col-stochastic
        # invariant_dist(M) must reproduce the reinjection fixed-point. The reference
        # is a damped iteration D ← entry(Λ_full·D) — the algorithm of the retired
        # ss_distribution_olg, inlined so the oracle lives in the test, not in src.
        D_M  = Helix.invariant_dist(Matrix(M_T'))
        rule = space.entry
        # e = e_a ⊗ e_j: newborns at the first asset point (the default) of age 1
        # ⇒ the single flat cell (a=1, j=1).
        @test rule.source_indices == [1] && rule.source_weights == [1.0]
        D_fp = fill(1.0 / length(D_M), length(D_M))
        for _ in 1:5000
            D_step = Helix.apply_entry(Λ_exog * (Λ_endog * D_fp), rule)
            D_new  = 0.5 .* D_fp .+ 0.5 .* D_step
            maximum(abs.(D_new .- D_fp)) < 1e-13 && (D_fp = D_new; break)
            D_fp = D_new
        end
        @test maximum(abs.(D_M .- D_fp)) < 1e-9

        # Ergodic ⇒ r ≡ 0 and M_T byte-identical to Λ_full (KS bit-identical guarantee).
        Λ_exogE  = kron(SparseArrays.sparse([0.6 0.5; 0.4 0.5]), SparseArrays.sparse(1.0I, 2, 2))
        M_TE, rE = Helix.build_M(Λ_exogE, Λ_endog, Helix.resolve_entry(space, nothing))
        @test SparseArrays.nnz(rE) == 0
        @test M_TE == Λ_exogE * Λ_endog
    end

    @testset "Entry step D′ = (S + b·e)/g and its reverse step" begin
        # The distribution step with entry (Docs/composable_heterogeneity_design.md
        # §4.3) and its pullback (§4.6, as amended 2026-11-12), against (i) the
        # ForwardDiff gradient of apply_entry and (ii) central finite differences —
        # for the default (b = g − 1ᵀS, g = 1), a normalisation g ≠ 1, an explicit
        # entry mass b, and both. (Until 2026-11-01, (i) was Enzyme's reverse-mode
        # VJP of the former rebalance_olg.)
        rule  = Helix.EntryRule([1, 3], [0.7, 0.3])           # e on its support (Σ = 1)
        S     = [0.1, 0.15, 0.05, 0.2, 0.0, 0.1]              # sub-stochastic (1ᵀS = 0.6)
        w     = [0.3, -0.2, 1.1, 0.5, -0.7, 0.4]              # arbitrary output cotangent
        e     = zeros(6); e[rule.source_indices] .= rule.source_weights

        # Default: exactly the former rebalance_olg, D′ = S + (1 − 1ᵀS)·e.
        @test Helix.apply_entry(S, rule) == S .+ (1 - sum(S)) .* e
        @test sum(Helix.apply_entry(S, rule)) ≈ 1.0
        # Mass is reset to 1 under any growth (DECIDED 2026-11-12), not held at 1ᵀD.
        @test sum(Helix.apply_entry(S, rule; growth = 1.02)) ≈ 1.0
        @test Helix.apply_entry(S, rule; growth = 1.02) ≈ (S .+ (1.02 - sum(S)) .* e) ./ 1.02
        @test Helix.apply_entry(S, rule; mass = 0.25) ≈ S .+ 0.25 .* e

        h = 1e-6
        for (mass, growth) in ((nothing, nothing), (nothing, 1.02), (0.25, nothing), (0.25, 1.02))
            f(D) = dot(w, Helix.apply_entry(D, rule; mass, growth))
            dD_ad = Helix.ForwardDiff.gradient(f, S)
            dD_fd = similar(S)
            for j in eachindex(S)
                Sp = copy(S); Sp[j] += h
                Sm = copy(S); Sm[j] -= h
                dD_fd[j] = (f(Sp) - f(Sm)) / (2h)
            end
            dD = Helix.apply_entry_pullback!(copy(w), rule;
                                             mass_given = mass !== nothing, growth)
            @test dD    ≈ dD_ad atol = 1e-12
            @test dD_ad ≈ dD_fd atol = 1e-6
        end
        # The default reverse step is the former formula ΔS = ΔD′ − (eᵀΔD′)·1.
        @test Helix.apply_entry_pullback!(copy(w), rule) == w .- dot(e, w)
    end

    @testset "Distribution layer — well-posedness guards" begin
        leslie = [0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]   # age chain, death at age 3
        Qfn    = (p, v) -> leslie
        a      = Helix.HeterogeneityDimension(:endogenous, 2, [0.0, 1.0], nothing)
        ES     = Helix.entry_section
        age1   = (j = [1.0, 0.0, 0.0],)
        sp(het, by = age1; kw...) = Helix.HetSpace(het, NamedTuple(), NamedTuple();
                                                   entry_section = ES(; by_state = by), kw...)
        unreached = (:warn, r"HX-PARSE-ENTRY-UNREACHED")

        # (1) one leaky dim, births re-enter at age 1 ⇒ irreducible ⇒ no throw.
        j_ok = Helix.HeterogeneityDimension(:exogenous, 3, [1.0, 2.0, 3.0], Qfn)
        @test Helix._validate_distribution_layer!(sp((; a = a, j = j_ok))) === nothing

        # (2) Agents who reach age 3 never leave (row 3 = [0 0 1]; age 2 survives
        #     with 0.5): the only closed class, {3}, holds no entrants, so entry dies
        #     out ⇒ error. (Until stage 2 the check required one strongly connected
        #     class, and also refused states that entrants never reach — test (4).)
        j_bad = Helix.HeterogeneityDimension(:exogenous, 3, [1.0, 2.0, 3.0],
                    (p, v) -> [0.0 1.0 0.0; 0.0 0.0 0.5; 0.0 0.0 1.0])
        @test_throws "HX-PARSE-LEAKY-REDUCIBLE" Helix._validate_distribution_layer!(
            sp((; a = a, j = j_bad)))
        # Entry at the terminal age only: ages 1 and 2 are never reached, and the
        # closed class {3} holds the entrants ⇒ accepted (a unique, if odd, steady
        # state), with a warning that ages 1 and 2 hold no agents (stage 2b).
        s_late = sp((; a = a, j = j_ok), (j = [0.0, 0.0, 1.0],))
        @test_logs unreached match_mode = :any Helix._validate_distribution_layer!(s_late)
        @test_logs Helix._validate_distribution_layer!(sp((; a = a, j = j_ok)))   # silent

        # (3) Two leaky dims (composable-heterogeneity stage 2; until then
        #     HX-PARSE-LEAKY-MULTI): the entry vector is the product of the two
        #     named vectors. Age × a one-state survival risk, k: Q = [0.9].
        k = Helix.HeterogeneityDimension(:exogenous, 1, [1.0], (p, v) -> fill(0.9, 1, 1))
        s3 = sp((; a = a, j = j_ok, k = k), (j = [1.0, 0.0, 0.0], k = [1.0]))
        @test Helix.leaky_dims(s3) == [:j, :k]
        @test s3.entry.source_indices == [1] && s3.entry.source_weights == [1.0]
        @test Helix._validate_distribution_layer!(s3) === nothing
        # Every leaky dimension must be named (stage 2b).
        @test_throws "HX-PARSE-ENTRY" sp((; a = a, j = j_ok, k = k))

        # (4) Frozen + leaky (stage 2; until then HX-PARSE-FROZEN-LEAKY): entrants
        #     arrive with the type shares μ, and nothing is forced. Layout (a, h, j):
        #     entry cells (a=1, h=1, j=1) = 1 and (a=1, h=2, j=1) = 3.
        Ifn = (p, v) -> [1.0 0.0; 0.0 1.0]
        h   = Helix.HeterogeneityDimension(:exogenous, 2, [0.97, 0.99], Ifn;
                  dist_eq = [0.3, 0.7])
        s4  = sp((; a = a, h = h, j = j_ok))
        @test Helix.frozen_dims(s4) == [:h] && Helix.leaky_dims(s4) == [:j]
        @test isempty(s4.force_spec)
        @test s4.entry.source_indices == [1, 3] && s4.entry.source_weights ≈ [0.3, 0.7]
        @test Helix._validate_distribution_layer!(s4) === nothing
        # A type with a zero share is never reached: its states are transient, and
        # the distribution is still unique (zero mass on them); the warning says so.
        h0 = Helix.HeterogeneityDimension(:exogenous, 2, [0.97, 0.99], Ifn;
                 dist_eq = [1.0, 0.0])
        @test_logs unreached match_mode = :any Helix._validate_distribution_layer!(
            sp((; a = a, h = h0, j = j_ok)))
        # (4b) A joint cell no agent reaches is normal, and gives no warning: all born
        #      in health state 1 at age 1, so (age 1, state 2) is empty, but state 2
        #      holds agents at later ages.
        hz = Helix.HeterogeneityDimension(:exogenous, 2, [1.0, 0.7],
                 (p, v) -> [0.8 0.2; 0.4 0.6])
        @test_logs Helix._validate_distribution_layer!(
            sp((; a = a, hz = hz, j = j_ok), (j = [1.0, 0.0, 0.0], hz = [1.0, 0.0])))

        # (5) Stored facts come from the kernel at the build point, never from an
        #     empty-argument probe (composable-heterogeneity stage 1). A kernel that
        #     reads a model variable is `dynamic`; it is never frozen, even when it
        #     is the identity at the build point.
        #     (Since 2026-12-02 a kernel that reads model variables must be a
        #     transition matrix at the build point: the identity there, where no
        #     state reaches the other, is refused.)
        dyn_I = Helix.HeterogeneityDimension(:exogenous, 2, [0.0, 1.0],
                    (p, v) -> [1-v.f v.f; v.f 1-v.f])
        s_dyn = Helix.HetSpace((; a = a, u = dyn_I), NamedTuple(), (; f = 0.3))
        @test s_dyn.dynamic == [false, true]
        @test Helix.dim_regime(s_dyn, :u) === :ergodic
        @test_throws "HX-PARSE-TRANSITION-GUESSES" Helix.HetSpace(
            (; a = a, u = dyn_I), NamedTuple(), (; f = 0.0))
        @test Helix.dim_regime(Helix.HetSpace((; a = a, h = h), NamedTuple(), NamedTuple()),
                               :h) === :frozen
        # A dynamic kernel cannot be evaluated without its variables: named error.
        @test_throws "HX-PARSE-TRANSITION-EVAL" Helix.HetSpace((; a = a, u = dyn_I),
                                                               NamedTuple(), NamedTuple())

        # (6) A dynamic kernel that leaks at the build point (until 2026-11-12 it was
        #     read as ergodic and lost mass silently): a named error at build time.
        #     A leaky dim next to a dynamic one was refused too (until 2026-11-12 a
        #     raw error at the first steady-state evaluation); since stage 3 item 3
        #     (2026-11-15) it is accepted, the entrants along the dynamic dim drawn
        #     from its stationary distribution at the steady-state values
        #     (test/composable_olg_search.jl).
        dyn_leak = Helix.HeterogeneityDimension(:exogenous, 2, [0.0, 1.0],
                       (p, v) -> [1-v.f v.f-v.d; v.f 1-v.f])
        @test_throws "HX-PARSE-LEAKY-DYNAMIC" Helix.HetSpace(
            (; a = a, u = dyn_leak), NamedTuple(), (; f = 0.3, d = 0.05))
        dyn_erg = Helix.HeterogeneityDimension(:exogenous, 2, [0.0, 1.0],
                      (p, v) -> [1-v.f v.f; v.f 1-v.f])
        s_de = Helix.HetSpace((; a = a, u = dyn_erg, j = j_ok), NamedTuple(), (; f = 0.3);
                              entry_section = ES(; by_state = age1))
        @test s_de.entry.reads_vars && Helix.leaky_dims(s_de) == [:j]

        # (7) The layout facts, and the way back to the order of declaration.
        s7 = sp((; a = a, j = j_ok); decl_perm = [2, 1])
        @test s7.names == [:a, :j] && s7.sizes == [2, 3] && s7.decl_perm == [2, 1]
        @test (s7.n_endog, s7.n_exog, s7.n_total) == (2, 3, 6)
        @test Helix.leaky_dims(s7) == [:j] && isempty(Helix.frozen_dims(s7))
    end

    @testset "Entry rule — the entry: section (stages 2 and 2b)" begin
        leslie = [0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]
        a   = Helix.HeterogeneityDimension(:endogenous, 2, [0.0, 1.0], nothing)
        j   = Helix.HeterogeneityDimension(:exogenous, 3, [1.0, 2.0, 3.0], (p, v) -> leslie)
        Pz  = [0.8 0.2; 0.4 0.6]                          # stationary [2/3, 1/3]
        z   = Helix.HeterogeneityDimension(:exogenous, 2, [0.5, 1.5], (p, v) -> Pz)
        ES  = Helix.entry_section
        age1 = (j = [1.0, 0.0, 0.0],)
        sp(het; by = age1, kw...) = Helix.HetSpace(het, NamedTuple(), NamedTuple();
                                                   entry_section = ES(; by_state = by, kw...))
        spx(het; kw...) = Helix.HetSpace(het, NamedTuple(), NamedTuple(); kw...)

        # Layout (a, z, j): flat index = a + 2(z−1) + 4(j−1). States left out take
        # their defaults: assets at the bottom of the grid, z from its stationary
        # distribution.
        s = sp((; a = a, z = z, j = j))
        @test s.entry.source_indices == [1, 3] && s.entry.source_weights ≈ [2/3, 1/3]
        @test s.entry.reform === nothing
        # An ergodic state named: all entrants at z = 1.
        @test sp((; a = a, z = z, j = j); by = (j = [1.0, 0.0, 0.0], z = [1.0, 0.0])).entry.source_indices == [1]
        # The asset state named: shares by grid position (stage 2b; no level form).
        s_a = sp((; a = a, z = z, j = j); by = (j = [1.0, 0.0, 0.0], a = [0.25, 0.75]))
        @test s_a.entry.source_indices == [1, 2, 3, 4]
        @test s_a.entry.source_weights ≈ [0.25 * 2/3, 0.75 * 2/3, 0.25/3, 0.75/3]

        # A leaky state must be named; with no section at all, the same error.
        @test_throws "HX-PARSE-ENTRY" sp((; a = a, z = z, j = j); by = (z = [1.0, 0.0],))
        @test_throws "HX-PARSE-ENTRY" spx((; a = a, z = z, j = j))
        # A name that is not a state of the block.
        @test_throws "HX-PARSE-ENTRY" sp((; a = a, z = z, j = j); by = (j = [1.0, 0.0, 0.0], q = [1.0]))
        # Wrong length, a negative entry, a sum other than one.
        @test_throws "HX-PARSE-PROBVEC" sp((; a = a, z = z, j = j); by = (j = [1.0, 0.0],))
        @test_throws "HX-PARSE-PROBVEC" sp((; a = a, z = z, j = j); by = (j = [1.2, -0.2, 0.0],))
        @test_throws "HX-PARSE-PROBVEC" sp((; a = a, z = z, j = j); by = (j = [0.5, 0.0, 0.0],))

        # A frozen state named: it must agree with its equilibrium_distribution.
        h = Helix.HeterogeneityDimension(:exogenous, 2, [1.0, 2.0],
                (p, v) -> [1.0 0.0; 0.0 1.0]; dist_eq = [0.3, 0.7])
        @test sp((; a = a, h = h, j = j); by = (j = [1.0, 0.0, 0.0], h = [0.3, 0.7])).entry.source_weights ≈ [0.3, 0.7]
        @test_throws "HX-PARSE-ENTRY" sp((; a = a, h = h, j = j); by = (j = [1.0, 0.0, 0.0], h = [0.5, 0.5]))

        # In a block where no agent leaves: refused unless the population grows
        # (entry without exit, Weil 1989): then b = g − 1 and e = a-bottom ⊗ z-stationary.
        @test_throws "HX-PARSE-ENTRY" sp((; a = a, z = z); by = (z = [1.0, 0.0],))
        @test_throws "HX-PARSE-ENTRY" sp((; a = a, z = z); by = (;), growth = 1.0)
        s_w = sp((; a = a, z = z); by = (;), growth = 1.02)
        @test Helix.has_entry(s_w) && isempty(Helix.leaky_dims(s_w))
        @test s_w.entry.source_indices == [1, 3] && s_w.entry.source_weights ≈ [2/3, 1/3]
        @test s_w.entry.growth_at_build == 1.02

        # mass / growth: functions of the parameters, checked at the build point and
        # at every evaluation.
        sec   = Helix.EntrySection(true, (p, v) -> p.b, (p, v) -> 1 + p.n, nothing,
                                   Pair{Symbol, Function}[:j => Helix._EntryConst([1.0, 0.0, 0.0])])
        s_g = spx((; a = a, z = z, j = j); entry_section = sec, entry_params = (; b = 0.3, n = 0.02))
        st  = Helix.resolve_entry(s_g, (; b = 0.4, n = 0.01))
        @test st.mass == 0.4 && st.growth == 1.01 && st.rule === s_g.entry
        @test_throws "HX-SS-ENTRY-VALUE" Helix.resolve_entry(s_g, (; b = -0.1, n = 0.0))
        @test_throws "HX-SS-ENTRY-VALUE" Helix.resolve_entry(s_g, (; b = 0.1, n = -1.0))
        @test_throws "HX-PARSE-ENTRY" spx((; a = a, z = z, j = j); entry_section = sec)  # no b, n
        # Without functions the triple needs no parameters.
        @test Helix.resolve_entry(s, nothing).mass === nothing

        # A vector that reads a parameter (stage 2b): formed again at every evaluation.
        s_p = spx((; a = a, z = z, j = j); entry_params = (; m = 0.25),
                  entry_section = ES(; by_state = (j = (p, v) -> [1 - p.m, p.m, 0.0],)))
        @test s_p.entry.reform !== nothing
        @test s_p.entry.source_weights ≈ [0.75 * 2/3, 0.75/3, 0.25 * 2/3, 0.25/3]
        st_p = Helix.resolve_entry(s_p, (; m = 0.5))
        @test st_p.rule.source_indices == [1, 3, 5, 7]
        @test st_p.rule.source_weights ≈ [1/3, 1/6, 1/3, 1/6]
        @test_throws "HX-PARSE-PROBVEC" Helix.resolve_entry(s_p, (; m = 1.5))

        # A custom joint distribution: an array with one axis per state in the order
        # of DECLARATION. Declared (j, a, z); internal (a, z, j) ⇒ decl_perm = [2, 3, 1].
        X = zeros(3, 2, 2); X[1, 1, 1] = 0.25; X[1, 2, 2] = 0.75     # [j, a, z]
        secd(Y) = ES(; distribution = (p, v) -> Y)
        s_d  = spx((; a = a, z = z, j = j); decl_perm = [2, 3, 1], entry_section = secd(X))
        # (a=1, z=1, j=1) = 1 and (a=2, z=2, j=1) = 2 + 2·1 = 4.
        @test s_d.entry.source_indices == [1, 4] && s_d.entry.source_weights == [0.25, 0.75]
        @test Helix.resolve_entry(s_d, NamedTuple()).rule.source_indices == [1, 4]
        bad(Y) = spx((; a = a, z = z, j = j); decl_perm = [2, 3, 1], entry_section = secd(Y))
        @test_throws "HX-SS-ENTRY-VALUE" bad(zeros(2, 2, 3))                 # internal order
        @test_throws "HX-SS-ENTRY-VALUE" bad(fill(1/24, 3, 2, 2))            # sums to 1/2
        Yn = copy(X); Yn[2, 1, 1] = -0.1; Yn[1, 1, 1] = 0.35
        @test_throws "HX-SS-ENTRY-VALUE" bad(Yn)
        # ... and the type marginal of a frozen state must be its μ.
        Xh = zeros(2, 2, 3); Xh[1, 1, 1] = 0.3; Xh[1, 2, 1] = 0.7          # [a, h, j], μ = [0.3, 0.7]
        @test spx((; a = a, h = h, j = j); entry_section = secd(Xh)).entry.source_weights == [0.3, 0.7]
        Xh2 = zeros(2, 2, 3); Xh2[1, 1, 1] = 0.5; Xh2[1, 2, 1] = 0.5
        @test_throws "HX-PARSE-ENTRY" spx((; a = a, h = h, j = j); entry_section = secd(Xh2))
    end

    @testset "Steady state with entry — M with growth, the explicit-mass solve" begin
        # A small leaky system: endog a (n = 2) × age j (Leslie, death at 3) × a
        # frozen type h. A = Λ_exog·Λ_endog; the steady state of the step
        # D′ = (A·D + b·e)/g against a long forward iteration of `apply_entry`.
        leslie = [0.0 0.9 0.0; 0.0 0.0 0.8; 0.0 0.0 0.0]   # survival 0.9, 0.8
        a  = Helix.HeterogeneityDimension(:endogenous, 2, [0.0, 1.0], nothing)
        h  = Helix.HeterogeneityDimension(:exogenous, 2, [1.0, 2.0],
                 (p, v) -> [1.0 0.0; 0.0 1.0]; dist_eq = [0.4, 0.6])
        j  = Helix.HeterogeneityDimension(:exogenous, 3, [1.0, 2.0, 3.0], (p, v) -> leslie)
        het = (; a = a, h = h, j = j)
        age1 = (j = [1.0, 0.0, 0.0],)
        sp(het; kw...) = Helix.HetSpace(het, NamedTuple(), NamedTuple();
                                        entry_section = Helix.entry_section(; by_state = age1, kw...))
        B   = [0.7 0.2; 0.3 0.8]                            # column-stochastic asset move
        Λ_endog = kron(SparseArrays.sparse(1.0I, 6, 6), SparseArrays.sparse(B))
        Λ_exog  = kron(SparseArrays.sparse(Matrix(leslie')),
                       kron(SparseArrays.sparse(1.0I, 2, 2), SparseArrays.sparse(1.0I, 2, 2)))
        A = Matrix(Λ_exog * Λ_endog)
        iterate_to_ss(st) = begin
            D = fill(1.0 / 12, 12)
            for _ in 1:20_000
                Dn = Helix.distribution_step(A * D, st)
                maximum(abs.(Dn .- D)) < 1e-15 && return Dn
                D = Dn
            end
            D
        end
        for (mass, growth) in ((nothing, nothing), (nothing, 1.03), (0.2, nothing), (0.2, 1.03))
            space = sp(het; mass, growth)
            st    = Helix.resolve_entry(space, NamedTuple())
            D_ss  = Helix.stationary_distribution(Λ_exog, Λ_endog, space, NamedTuple())
            D_it  = iterate_to_ss(st)
            @test maximum(abs.(D_ss .- D_it)) < 1e-12
            # The type marginal is μ, with no forcing (layout a fastest, then h, then j).
            m = vec(sum(reshape(D_ss, 2, 2, 3), dims = (1, 3)))
            @test m ./ sum(m) ≈ [0.4, 0.6] atol = 1e-12
            mass === nothing && @test sum(D_ss) ≈ 1.0 atol = 1e-12
            # With an explicit mass, total mass is b·Σₜ (survival to age t)/gᵗ.
            if mass !== nothing
                g = growth === nothing ? 1.0 : growth
                @test sum(D_ss) ≈ mass / g * (1 + 0.9 / g + 0.9 * 0.8 / g^2) atol = 1e-12
            end
        end
        # A type with a zero share listed FIRST: flat state 1 is transient (D[1] = 0),
        # so the solve is pinned at an entry cell instead of at state 1.
        h0  = Helix.HeterogeneityDimension(:exogenous, 2, [1.0, 2.0],
                  (p, v) -> [1.0 0.0; 0.0 1.0]; dist_eq = [0.0, 1.0])
        sp0z = sp((; a = a, h = h0, j = j))
        @test first(sp0z.entry.source_indices) != 1
        D0z = Helix.stationary_distribution(Λ_exog, Λ_endog, sp0z, NamedTuple())
        @test maximum(abs.(D0z .- iterate_to_ss(Helix.resolve_entry(sp0z, nothing)))) < 1e-12
        @test vec(sum(reshape(D0z, 2, 2, 3), dims = (1, 3))) ≈ [0.0, 1.0] atol = 1e-14
        # With g = 1 the default M is today's operator, entry for entry.
        sp0   = sp(het)
        st0   = Helix.resolve_entry(sp0, nothing)
        M0, _ = Helix.build_M(Λ_exog, Λ_endog, st0)
        e0    = zeros(12); e0[st0.rule.source_indices] .= st0.rule.source_weights
        @test Matrix(M0) ≈ A + e0 * (1 .- vec(sum(A, dims = 1)))' atol = 1e-15
        # Some agents never leave (a state with no exit) and the mass is given:
        # no steady state, named error.
        # Age 2 survives with probability 0.5; age 3 never leaves.
        j_stay = Helix.HeterogeneityDimension(:exogenous, 3, [1.0, 2.0, 3.0],
                     (p, v) -> [0.0 1.0 0.0; 0.0 0.0 0.5; 0.0 0.0 1.0])
        sp_s = sp((; a = a, j = j_stay); mass = 0.1)
        Λx_s = kron(SparseArrays.sparse(Matrix([0.0 1.0 0.0; 0.0 0.0 0.5; 0.0 0.0 1.0]')),
                    SparseArrays.sparse(1.0I, 2, 2))
        Λn_s = kron(SparseArrays.sparse(1.0I, 3, 3), SparseArrays.sparse(B))
        @test_throws "HX-SS-ENTRY-NO-EXIT" Helix.stationary_distribution(Λx_s, Λn_s, sp_s,
                                                                          NamedTuple())

        # The default entry mass b = g − 1ᵀS is never negative (stage 2b). On a step:
        # with g = 0.3 and survivors of mass 0.6 it would be −0.3. g ≥ 1 never trips it.
        rule = Helix.EntryRule([1], [1.0])
        S6   = fill(0.1, 6)
        @test_throws "HX-SS-ENTRY-VALUE" Helix.apply_entry(S6, rule; growth = 0.3)
        @test sum(Helix.apply_entry(S6, rule; growth = 1.0)) ≈ 1.0
        # At the steady state, g < 1 shifts the shares toward the old, so survivors
        # can fall below g: with the Leslie survivals (0.9, 0.8) and g = 0.3 the
        # shares are (1, 3, 8)/12, survivors 0.275, b = 0.025 ≥ 0, no error.
        D3 = Helix.stationary_distribution(Λ_exog, Λ_endog, sp(het; growth = 0.3), NamedTuple())
        @test vec(sum(reshape(D3, 2, 2, 3), dims = (1, 2))) ≈ [1, 3, 8] ./ 12 atol = 1e-12
        # A single age that survives with 0.9 and g = 0.5: b = 0.5 − 0.9 < 0 at any D.
        k9   = Helix.HeterogeneityDimension(:exogenous, 1, [1.0], (p, v) -> fill(0.9, 1, 1))
        s_k9 = Helix.HetSpace((; a = a, k = k9), NamedTuple(), NamedTuple();
                              entry_section = Helix.entry_section(; growth = 0.5,
                                                                  by_state = (k = [1.0],)))
        @test_throws "HX-SS-ENTRY-VALUE" Helix.stationary_distribution(
            0.9 * SparseArrays.sparse(1.0I, 2, 2), SparseArrays.sparse(B), s_k9, NamedTuple())

        # Entry without exit in a growing population (Weil, 1989): no state leaks,
        # b = g − 1 enters each period at the bottom of the grid with z stationary.
        # The steady state against a long forward iteration; total mass 1.
        Pz  = [0.8 0.2; 0.4 0.6]
        z   = Helix.HeterogeneityDimension(:exogenous, 2, [0.5, 1.5], (p, v) -> Pz)
        s_w = Helix.HetSpace((; a = a, z = z), NamedTuple(), NamedTuple();
                             entry_section = Helix.entry_section(; growth = 1.05))
        Λx_w = kron(SparseArrays.sparse(Matrix(Pz')), SparseArrays.sparse(1.0I, 2, 2))
        Λn_w = kron(SparseArrays.sparse(1.0I, 2, 2), SparseArrays.sparse(B))
        A_w  = Matrix(Λx_w * Λn_w)
        st_w = Helix.resolve_entry(s_w, NamedTuple())
        D_w  = Helix.stationary_distribution(Λx_w, Λn_w, s_w, NamedTuple())
        D_i  = fill(0.25, 4)
        for _ in 1:20_000
            Dn = Helix.distribution_step(A_w * D_i, st_w)
            maximum(abs.(Dn .- D_i)) < 1e-15 && (D_i = Dn; break)
            D_i = Dn
        end
        @test maximum(abs.(D_w .- D_i)) < 1e-12
        @test sum(D_w) ≈ 1.0 atol = 1e-12
        # The z marginal is still its stationary distribution: entrants draw it.
        @test vec(sum(reshape(D_w, 2, 2), dims = 1)) ≈ [2/3, 1/3] atol = 1e-12
        # ... and with no exogenous dimension at all: entrants at the bottom of the grid.
        s_w0 = Helix.HetSpace((; a = a), NamedTuple(), NamedTuple();
                              entry_section = Helix.entry_section(; growth = 1.05))
        @test s_w0.entry.source_indices == [1]
        @test Helix._validate_distribution_layer!(s_w0) === nothing
    end

    # ── Slow tests (tagged :slow) ─────────────────────────────────────────────

    # KS end-to-end on the modern API (spec → get_steady_state → SequenceModel).
    # (Modernized 2026-07-08: the previous versions predated the ModelSpec/
    #  SequenceModel split — mod.params / getSteadyStateJacobian(…, ::ModelSpec)
    #  — and had been unrunnable since; one shared build serves all three sets.
    #  Uses the _compiled yaml: the plain KrusellSmith.yaml fixture does not
    #  solve an SS on the modern pipeline — every production harness
    #  (reduction_solution_equivalence) uses _compiled.)
    run_test(:slow) && begin
        spec = build_model_from_yaml(
            joinpath(@__DIR__, "models", "krusell_smith",
                     "KrusellSmith_compiled.yaml"))
        ss   = get_steady_state(spec)
        ks_model   = ss.model
        ss_initial = ss.initial
        ss_ending  = ss.ending

        @testset "SteadyState — KS steady state" begin
            @unpack α, δ = ks_model.params
            Z  = ss_initial.vars.Z
            K  = ss_initial.vars.K
            KS = ss_initial.vars.KS
            r  = ss_initial.vars.r
            w  = ss_initial.vars.w

            @test isapprox(r+δ,  α*Z*K^(α-1);        atol=1e-6)
            @test isapprox(w,    (1-α)*Z*K^α;         atol=1e-6)
            @test isapprox(K,    KS;                   atol=1e-6)
        end

        J = getSteadyStateJacobian(ss_ending, ks_model)

        @testset "SteadyStateJacobian — column accuracy" begin
            @test size(J, 1) == size(J, 2)
            @test size(J, 1) == ks_model.compspec.n_endog * (ks_model.compspec.T - 1)
            @test nnz(J) > 0
        end

        @testset "NewtonRaphson — KS transitory shock converges" begin
            T = ks_model.compspec.T
            exog_paths = generate_exog_paths(ks_model, T - 1)
            x_0 = Helix._flat_x0(ks_model, nothing, ss_ending)

            result = NewtonRaphsonHANK(x_0, J, exog_paths, ks_model,
                                       ss_initial, ss_ending;
                                       solver=:gmres, max_iter=50, ε=1e-9)
            @test result.converged
        end
    end

    # Cache review item 2 (chunk 1): an LM fallback from the guesses is the search
    # that `ss_solver: lm` runs (about 90 s).
    run_test(:slow) && include("chunk1_lm_fallback.jl")

    # Two-asset HANK nonlinear transition converges on the production pipeline
    # (slow, ~15 min; first converged 2026-08-28 — pins the warm-start fix).
    run_test(:slow) && include("twoasset_transition.jl")
    # Two-asset J̄·v == residual JVP at the SS, both reduction modes (slow, ~10 min;
    # promoted from the WS-A JBI column probe).
    run_test(:slow) && include("twoasset_jacobian_jvp.jl")

    # The tests that read models which are not part of the public repository
    # (test/private/, present only in the private checkout).
    let private = joinpath(@__DIR__, "private", "runtests_private.jl")
        isfile(private) && include(private)
    end

end
