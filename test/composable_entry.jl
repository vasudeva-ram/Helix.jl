# Composable heterogeneity, stages 2 and 2b — the entry rule end to end
# (Docs/composable_heterogeneity_design.md §4.4–§4.5, §4.4.3, §5 stage 2).
#
# Every model below is a variant of test/models/olg/OLG_3period.yaml (three ages,
# a Leslie age matrix with death at age 3, 100 asset points), written as text
# edits of that file so the base model is visibly the reference. The base file
# carries `entry: distribution: j: [1.0, 0.0, 0.0]` (stage 2b: a leaky state
# must be named there).
#
#   (a) the `entry:` section with defaults written out (`growth: 1`, assets at
#       the bottom of the grid as a vector of 100 shares) ⇒ the steady state of
#       the base model, bit for bit;
#   (b) an explicit entry mass b = 1/3 (the linear-solve steady state) ⇒ total
#       mass 3b ≈ 1 and the steady state of the base model to rounding;
#   (c) a normalisation g = 1 + n_pop ⇒ age shares ∝ (1, 1/g, 1/g²);
#   (d) two leaky dimensions (age × health with health-dependent death) against
#       the same model written by hand as one bundled dimension (design test 3);
#   (e) a permanent type (frozen dimension) next to the leaky age dimension: the
#       type marginal is μ, and at the prices of the two-type steady state each
#       type's part of the distribution is μ_k times the distribution of the
#       single-type model (design test 1);
#   (f) the agents layout passes the section through, and refuses it on a
#       representative agent; a misspelt key stops the parse; the parse of the
#       map form;
#   (g) (first, no model build) the reverse sweep of the household Jacobian's
#       forward part, with entry, against central finite differences of the
#       forward sweep: default b, g ≠ 1, explicit b, both;
#   (h) stage 2b at model level: a vector that reads a parameter (bit for bit at
#       0, analytic age shares at 0.2), the joint array from a function (bit for
#       bit), and the parse-time stops and warning (a moved key, unknown
#       keys, `equilibrium_distribution` on a leaky state, no entry named, entry
#       at the last age only);
#   (i) the ending steady state names no parameter; HX-PARSE-STEADY-UNPINNED
#       asks for the initial steady state only; the initial `fixed:` names no
#       plain parameter (NK-Tutorial-Calibration).
# Design test 2 (a life-cycle model with `growth`) and the slow corpus are gate runs in bench/.

using Test, Helix, YAML, Random, LinearAlgebra, SparseArrays

const _CE_OLG3 = joinpath(@__DIR__, "models", "olg", "OLG_3period.yaml")

# Text edits of a base file: each pair must match exactly once. `files` are
# written next to the variant (a function file, say).
function _ce_edit(base::AbstractString, edits::Pair{String,String}...;
                  files = ())
    s = read(base, String)
    for (a, b) in edits
        n = count(a, s)
        n == 1 || error("composable_entry: edit anchor found $n times: $(repr(a))")
        s = replace(s, a => b)
    end
    dir  = mktempdir()
    path = joinpath(dir, "variant.yaml")
    write(path, s)
    for (name, txt) in files
        write(joinpath(dir, name), txt)
    end
    return path
end
_ce_variant(edits::Pair{String,String}...; kw...) = _ce_edit(_CE_OLG3, edits...; kw...)

# The base file's entry section; `_ce_entry` adds keys above `distribution:`.
const _CE_ENTRY_ANCHOR = "    entry:\n      distribution:\n"
_ce_entry(lines...) = "    entry:\n" * join(("      $l\n" for l in lines)) * "      distribution:\n"
const _CE_J_ENTRY = "        j: [1.0, 0.0, 0.0]          # all newborns enter at age 1\n"
const _CE_J_MATRIX = "        transition: \"[0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]\"\n"
const _CE_PARAM_ANCHOR = "  parameters:\n"            # under `calibration:`
_ce_param(name, value) = _CE_PARAM_ANCHOR *
    "    - param: \"$name\"\n      description: \"test parameter\"\n      value: $value\n"

_ce_solve(path) = (spec = build_model_from_yaml(path);
                ss = get_steady_state(spec; ss_reduction = false);
                @test ss.diagnostics.initial.converged;
                (spec, ss))
_ce_vars(ss, keys) = Float64[ss.ss_initial.vars[k] for k in keys]
_ce_rel(x, y) = maximum(abs.(x .- y) ./ max.(abs.(y), 1e-12))

@testset "(g) the reverse sweep with entry: VJP == FD (stage 2)" begin
    rng  = Random.MersenneTwister(0xE27)
    grid = collect(range(0.0, 3.0; length = 5)); n_a = 5
    L    = [0.0 0.9 0.0; 0.0 0.0 0.8; 0.0 0.0 0.0]           # survival 0.9, 0.8; death at 3
    a    = Helix.HeterogeneityDimension(:endogenous, n_a, grid, nothing)
    j    = Helix.HeterogeneityDimension(:exogenous, 3, [1.0, 2.0, 3.0], (p, v) -> L)
    het  = (; a = a, j = j)
    Tv   = n_a * 3; T = 5; n_agg = 2
    Λ    = kron(sparse(Matrix(L')), sparse(1.0I, n_a, n_a))
    Λs   = [Λ for _ in 1:T-1]
    compspec = Helix.ComputationalSpec(T, 1e-9, 0, 0, 1, 1,
                                       1e-13, 1e-14, 1e-5, true, true, false,
                                       :auto, :ad, 2.5e-3)
    for (mass, growth) in ((nothing, nothing), (nothing, 1.03), (0.3, nothing), (0.3, 1.03))
        sec   = Helix.entry_section(; mass, growth, by_state = (j = [1.0, 0.0, 0.0],))
        space = Helix.HetSpace(het, NamedTuple(), NamedTuple(); entry_section = sec)
        model = Helix.SequenceModel(NamedTuple(), (), compspec, NamedTuple(), NamedTuple(),
                                    het, space, Λ, Matrix(L), Dict{Symbol, Vector{Float64}}())
        D0 = rand(rng, Tv); D0 ./= sum(D0); ss = (D = D0,)
        pa = Array{Float64,3}(undef, Tv, T - 1, n_agg)
        for t in 1:T-1
            pa[:, t, 1] = 0.1 .+ 2.8 .* rand(rng, Tv)          # driver policy, in the grid
            pa[:, t, 2] = randn(rng, Tv)                       # aggregated only
        end
        seed = randn(rng, n_agg, T - 1)
        f(a_) = dot(seed, Helix.ForwardIteration(reshape(a_, Tv, T - 1, n_agg), 1,
                                                 model, ss, Λs))
        agg_rec, rec = Helix._forward_iteration_record(pa, 1, model, ss, Λs)
        @test agg_rec == Helix.ForwardIteration(pa, 1, model, ss, Λs)
        da    = vec(Helix._forward_iteration_pullback!(zeros(size(pa)), seed, rec))
        a_vec = vec(copy(pa)); h = 1e-6; da_fd = similar(a_vec)
        for i in eachindex(a_vec)
            ap = copy(a_vec); ap[i] += h
            am = copy(a_vec); am[i] -= h
            da_fd[i] = (f(ap) - f(am)) / (2h)
        end
        @test maximum(abs, da .- da_fd) < 1e-7
    end
end

@testset "Composable heterogeneity — the entry rule, end to end (stage 2)" begin
    spec0, ss0 = _ce_solve(_CE_OLG3)
    keys0 = collect(Helix.var_names(spec0))
    v0    = _ce_vars(ss0, keys0)

    @testset "(a) defaults written out: the base model, bit for bit" begin
        a_bottom = "[" * join(vcat(1.0, zeros(99)), ", ") * "]"
        p = _ce_variant(_CE_ENTRY_ANCHOR => _ce_entry("growth: 1"),
                        _CE_J_ENTRY => _CE_J_ENTRY * "        a: $a_bottom\n")
        spec, ss = _ce_solve(p)
        @test spec.space.entry.mass === nothing && spec.space.entry.growth === nothing
        @test _ce_vars(ss, keys0) == v0
        @test ss.ss_initial.D == ss0.ss_initial.D
    end

    @testset "(b) an explicit entry mass: the linear-solve steady state" begin
        p = _ce_variant(_CE_ENTRY_ANCHOR => _ce_entry("mass: \"1/3\""))
        spec, ss = _ce_solve(p)
        @info "composable_entry (b): explicit mass 1/3 vs the base model" total_mass = sum(ss.ss_initial.D) worst_rel_vars = _ce_rel(_ce_vars(ss, keys0), v0) max_abs_D = maximum(abs.(ss.ss_initial.D .- ss0.ss_initial.D))
        @test sum(ss.ss_initial.D) ≈ 1.0 atol = 1e-14
        @test _ce_rel(_ce_vars(ss, keys0), v0) < 1e-8
        @test maximum(abs.(ss.ss_initial.D .- ss0.ss_initial.D)) < 1e-9
    end

    @testset "(c) a normalisation g = 1 + n_pop: age shares ∝ (1, 1/g, 1/g²)" begin
        p = _ce_variant(_CE_PARAM_ANCHOR => _ce_param("n_pop", 0.25),
                          _CE_ENTRY_ANCHOR => _ce_entry("growth: \"1 + n_pop\""))
        spec, ss = _ce_solve(p)
        g = 1.25
        @test Helix.resolve_entry(spec.space, ss.model.params).growth == g
        n_a = spec.heterogeneity.a.n
        ages = vec(sum(reshape(ss.ss_initial.D, n_a, 3), dims = 1))
        @test sum(ages) ≈ 1.0 atol = 1e-12
        @test ages ≈ [1, 1/g, 1/g^2] ./ (1 + 1/g + 1/g^2) atol = 1e-12
    end

    # Health: good/bad, death risk 2% / 10% each period (rows sum to 0.98, 0.9),
    # productivity hp = 1 / 0.7, everyone born healthy. It enters the budget, the
    # labour first-order condition and the labour aggregate.
    hp_eqs = ("(1 - τ_w)*(w*e*n)"            => "(1 - τ_w)*(w*e*hp*n)",
              "λ * (1 - τ_w) * w * e = η"    => "λ * (1 - τ_w) * w * e * hp = η",
              "N = Σ(e * n)"                 => "N = Σ(e * hp * n)")
    Qh = [0.9 0.08; 0.2 0.7]
    L  = [0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]
    @testset "(d) two leaky dimensions against one bundled dimension" begin
        h_dim = _CE_J_MATRIX *
            "      - state: \"hp\"\n        description: \"Health (productivity)\"\n" *
            "        type: \"exogenous\"\n" *
            "        grid: [1.0, 0.7]\n" *
            "        transition: \"[0.9 0.08; 0.2 0.7]\"\n"
        p2 = _ce_variant(_CE_J_MATRIX => h_dim,
                         _CE_J_ENTRY => _CE_J_ENTRY * "        hp: [1.0, 0.0]\n", hp_eqs...)
        # The same model by hand: one dimension of 6 states, age fastest (the
        # layout of the two-dimension model, whose joint kernel is kron(Qh, L)).
        K   = kron(Qh, L)
        Kst = "[" * join((join(string.(K[i, :]), " ") for i in 1:6), "; ") * "]"
        bundled = (
            "          β: [0.98, 0.99, 0.99]" => "          β: [0.98, 0.99, 0.99, 0.98, 0.99, 0.99]",
            "          s: [1.0, 1.0, 0.0]"    => "          s: [1.0, 1.0, 0.0, 1.0, 1.0, 0.0]",
            "          e: [1.0, 1.0, 0.0]"    => "          hp: [1.0, 1.0, 1.0, 0.7, 0.7, 0.7]\n" *
                                                 "          e: [1.0, 1.0, 0.0, 1.0, 1.0, 0.0]",
            "transition: \"[0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]\"" =>
                "transition: \"$Kst\"",
            _CE_J_ENTRY => "        j: [1.0, 0.0, 0.0, 0.0, 0.0, 0.0]\n")
        p1 = _ce_variant(bundled..., hp_eqs...)
        spec2, ss2 = _ce_solve(p2)
        spec1, ss1 = _ce_solve(p1)
        @test Helix.leaky_dims(spec2.space) == [:j, :hp]
        @test Helix.leaky_dims(spec1.space) == [:j]
        @test spec2.space.entry.source_indices == spec1.space.entry.source_indices
        keys = collect(Helix.var_names(spec1))
        @info "composable_entry (d): two leaky dimensions vs one bundled dimension" worst_rel_vars = _ce_rel(_ce_vars(ss2, keys), _ce_vars(ss1, keys)) max_abs_D = maximum(abs.(ss2.ss_initial.D .- ss1.ss_initial.D))
        @test _ce_rel(_ce_vars(ss2, keys), _ce_vars(ss1, keys)) < 1e-8
        @test maximum(abs.(ss2.ss_initial.D .- ss1.ss_initial.D)) < 1e-9
    end

    @testset "(e) a permanent type next to the leaky age dimension" begin
        μ  = [0.4, 0.6]
        θs = [0.8, (1 - 0.4 * 0.8) / 0.6]                    # mean productivity 1
        θ_dim = _CE_J_MATRIX *
            "      - state: \"θp\"\n        description: \"Permanent productivity type\"\n" *
            "        type: \"exogenous\"\n" *
            "        grid: [$(θs[1]), $(θs[2])]\n" *
            "        transition: \"[1.0 0.0; 0.0 1.0]\"\n" *
            "        equilibrium_distribution: [$(μ[1]), $(μ[2])]\n"
        θ_eqs(sym) = ("(1 - τ_w)*(w*e*n)"         => "(1 - τ_w)*(w*e*$(sym)*n)",
                      "λ * (1 - τ_w) * w * e = η" => "λ * (1 - τ_w) * w * e * $(sym) = η",
                      "N = Σ(e * n)"              => "N = Σ(e * $(sym) * n)")
        spec2, ss2 = _ce_solve(_ce_variant(_CE_J_MATRIX => θ_dim, θ_eqs("θp")...))
        # Naming the type under `distribution:` is allowed when it agrees with μ,
        # and stops the parse when it does not (stage 2b; to 1e-10).
        named(v) = _ce_variant(_CE_J_MATRIX => θ_dim, θ_eqs("θp")...,
                               _CE_J_ENTRY => _CE_J_ENTRY * "        θp: $v\n")
        sk = build_model_from_yaml(named("[$(μ[1]), $(μ[2])]"); skip_compilation = true)
        @test sk.space.entry.source_weights == spec2.space.entry.source_weights
        @test_throws "HX-PARSE-ENTRY" build_model_from_yaml(named("[0.5, 0.5]");
                                                             skip_compilation = true)
        @test Helix.frozen_dims(spec2.space) == [:θp] && isempty(spec2.space.force_spec)
        n_a = spec2.heterogeneity.a.n
        D2  = reshape(ss2.ss_initial.D, n_a, 3, 2)          # (a, j, θp)
        @test vec(sum(D2, dims = (1, 2))) ≈ μ atol = 1e-12

        # Each type at the prices of the two-type steady state: the single-type
        # model with θ a parameter, its household solved at that point.
        for k in 1:2
            spec_k = build_model_from_yaml(_ce_variant(_CE_PARAM_ANCHOR => _ce_param("θ", θs[k]),
                                                         θ_eqs("θ")...))
            keys_k = collect(Helix.var_names(spec_k))
            x      = Float64[ss2.ss_initial.vars[v] for v in keys_k]
            fp     = merge(spec_k.known_params, spec_k.ss_initial.fixed_params)
            ev     = Helix._full_point_residuals(spec_k, x, fp, Helix._het_dims(spec_k), nothing)
            @info "composable_entry (e): type $k at the two-type prices" max_abs_D = maximum(abs.(D2[:, :, k] .- μ[k] .* reshape(ev.D, n_a, 3)))
            @test maximum(abs.(D2[:, :, k] .- μ[k] .* reshape(ev.D, n_a, 3))) < 1e-9
        end
    end

    @testset "(f) the agents layout, and the section's own checks" begin
        olg = joinpath(@__DIR__, "..", "tutorials", "olg", "OLG-Tutorial.yaml")
        y   = YAML.load_file(olg; dicttype = Dict{Any,Any})
        hh  = only(a for a in y["agents"] if a["agent_name"] == "Household")
        hh["entry"] = Dict{Any,Any}("growth" => 1,
                                    "distribution" => Dict{Any,Any}("j" => [1.0, 0.0, 0.0]))
        low = Helix.lower_model_yaml(y)
        @test low["heterogeneous_blocks"][1]["entry"] == hh["entry"]
        firm = only(a for a in y["agents"] if a["agent_name"] == "Firm")
        firm["entry"] = Dict{Any,Any}("growth" => 1)
        @test_throws "HX-PARSE-ENTRY" Helix.lower_model_yaml(y)

        ps = Set([:n_pop, :β]); vs = Set([:K, :w])
        @test_throws "HX-PARSE-ENTRY" Helix._parse_entry_section(
            Dict("mas" => 0.1), ps, vs)                                   # misspelt key
        @test_throws "HX-PARSE-ENTRY" Helix._parse_entry_section(
            Dict("growth" => "1 + K"), ps, vs)                            # reads a variable
        @test_throws "HX-PARSE-ENTRY" Helix._parse_entry_section(
            Dict("growth" => "1 + q"), ps, vs)                            # unknown name
        @test_throws "HX-PARSE-ENTRY" Helix._parse_entry_section(
            Dict("distribution" => "nonexistent_fn"), ps, vs)
        # No default words any more (stage 2b): `replacement` is not a parameter.
        @test_throws "HX-PARSE-ENTRY" Helix._parse_entry_section(
            Dict("mass" => "replacement"), ps, vs)
        es = Helix._parse_entry_section(Dict("growth" => "1 + n_pop", "mass" => 0.2), ps, vs)
        @test es.given && es.distribution === nothing && isempty(es.by_state)
        @test es.growth((; n_pop = 0.01), NamedTuple()) ≈ 1.01
        @test es.mass(NamedTuple(), NamedTuple()) == 0.2
        @test Helix._parse_entry_section(Dict("growth" => "2/2"), ps, vs).growth === nothing
        # The map form: a list of numbers, a list of expressions, a vector
        # expression in a string; a model variable or an unknown name stops it.
        mp(v) = only(Helix._parse_entry_section(Dict("distribution" => Dict("j" => v)), ps, vs).by_state)
        @test first(mp([1, 0, 0])) == :j && last(mp([1, 0, 0])).value == [1.0, 0.0, 0.0]
        @test last(mp(["1 - n_pop", "n_pop", 0]))((; n_pop = 0.1), NamedTuple()) ≈ [0.9, 0.1, 0.0]
        @test last(mp("[1 - n_pop, n_pop, 0]"))((; n_pop = 0.1), NamedTuple()) ≈ [0.9, 0.1, 0.0]
        @test last(mp("[1 - n_pop n_pop 0]"))((; n_pop = 0.1), NamedTuple()) ≈ [0.9, 0.1, 0.0]
        @test last(mp("[0.5, 0.5]")) isa Helix._EntryConst
        @test_throws "HX-PARSE-ENTRY" mp("[1 - K, K, 0]")
        @test_throws "HX-PARSE-ENTRY" mp("[1 - q, q, 0]")
        @test_throws "HX-PARSE-ENTRY" mp("no_such_fn")
        @test_throws "HX-PARSE-ENTRY" mp("1 - n_pop")
        @test_throws "HX-PARSE-ENTRY" Helix._parse_entry_section(Dict("distribution" => 3), ps, vs)
    end

    @testset "(h) stage 2b at model level" begin
        # A vector that reads a parameter: at m_late = 0 the base model, bit for bit;
        # at 0.2, entry at ages 1 and 2 with replacement b = 1/(3 − m): age shares
        # (b(1 − m), b, b).
        late(m) = _ce_variant(_CE_PARAM_ANCHOR => _ce_param("m_late", m),
                              _CE_J_ENTRY => "        j: \"[1 - m_late, m_late, 0]\"\n")
        spec_0, ss_0 = _ce_solve(late(0.0))
        @test spec_0.space.entry.reform !== nothing
        @test _ce_vars(ss_0, keys0) == v0
        @test ss_0.ss_initial.D == ss0.ss_initial.D
        spec_2, ss_2 = _ce_solve(late(0.2))
        n_a  = spec_2.heterogeneity.a.n
        ages = vec(sum(reshape(ss_2.ss_initial.D, n_a, 3), dims = 1))
        b    = 1 / (3 - 0.2)
        @test ages ≈ [b * 0.8, b, b] atol = 1e-12

        # The joint array from a function, axes in declaration order (a, j): the
        # default written whole ⇒ the base model, bit for bit.
        fns = "ce_joint() = (X = zeros(100, 3); X[1, 1] = 1.0; X)\n" *
              "ce_joint_T() = zeros(3, 100)\n"
        joint(fn) = _ce_variant("calibration:\n" => "function_file: \"ce_fns.jl\"\ncalibration:\n",
                                _CE_ENTRY_ANCHOR * _CE_J_ENTRY =>
                                    "    entry:\n      distribution: \"$fn\"\n";
                                files = ("ce_fns.jl" => fns,))
        spec_j, ss_j = _ce_solve(joint("ce_joint()"))
        @test spec_j.space.entry.source_indices == spec0.space.entry.source_indices
        @test _ce_vars(ss_j, keys0) == v0
        @test_throws "HX-SS-ENTRY-VALUE" build_model_from_yaml(joint("ce_joint_T()");
                                                                skip_compilation = true)
        # A function is called with its parentheses (2026-12-03): the bare name,
        # which until then called the function, stops the parse.
        @test_throws "HX-PARSE-DIMFN-CALL" build_model_from_yaml(joint("ce_joint");
                                                                  skip_compilation = true)
        @test_throws "`ce_joint` is a function, and a function is called with its parentheses" build_model_from_yaml(
            joint("ce_joint"); skip_compilation = true)

        parse(p) = build_model_from_yaml(p; skip_compilation = true)
        # A state that still gives `entry_exog` or `entry_endog`: pointed to `entry:`.
        @test_throws "HX-PARSE-ENTRY" parse(_ce_variant(_CE_J_MATRIX =>
            _CE_J_MATRIX * "        entry_exog: [1.0, 0.0, 0.0]\n"))
        olg = joinpath(@__DIR__, "..", "tutorials", "olg", "OLG-Tutorial.yaml")
        @test_throws "HX-PARSE-ENTRY" parse(_ce_edit(olg,
            "        transition: \"[0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]\"\n" =>
            "        transition: \"[0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]\"\n" *
            "        entry_endog: 0.5\n"))
        # The keys of an agent and of a state are checked (2026-11-15). The
        # household's `policies:` is the one that opens with the policy `c`.
        @test_throws "HX-PARSE-SCHEMA-KEY" parse(_ce_variant("    policies:\n      - policy: \"c\"\n" =>
            "    polices_typo: []\n    policies:\n      - policy: \"c\"\n"))
        @test_throws "HX-PARSE-SCHEMA-KEY" parse(_ce_variant(_CE_J_MATRIX =>
            _CE_J_MATRIX * "        transitoin: \"typo\"\n"))
        # The keys of a state before 2026-12-03 are unknown keys now.
        for old in ("transition_matrix: \"[1.0]\"", "process_spec: \"manual_entry\"",
                    "grid_spec: \"manual_entry\"", "params: {n: 3}")
            @test_throws "HX-PARSE-SCHEMA-KEY" parse(_ce_variant(_CE_J_MATRIX =>
                _CE_J_MATRIX * "        $old\n"))
        end
        # `equilibrium_distribution` on the leaky state stops the parse (until
        # 2026-11-15 a warning, HX-PARSE-REGIME-IGNORED).
        @test_throws "HX-PARSE-REGIME-CONFLICT" parse(_ce_variant(_CE_J_MATRIX =>
            _CE_J_MATRIX * "        equilibrium_distribution: [0.4, 0.3, 0.3]\n"))
        # No entry along the leaky state: no section, or the state not named.
        @test_throws "HX-PARSE-ENTRY" parse(_ce_variant(_CE_ENTRY_ANCHOR * _CE_J_ENTRY => ""))
        @test_throws "HX-PARSE-ENTRY" parse(_ce_variant(_CE_J_ENTRY => "        a: [1.0]\n"))
        # Entry at the last age only: ages 1 and 2 hold no agents ⇒ a warning.
        @test_logs (:warn, r"HX-PARSE-ENTRY-UNREACHED") match_mode = :any parse(
            _ce_variant(_CE_J_ENTRY => "        j: [0.0, 0.0, 1.0]\n"))
    end
end

@testset "(i) the ending steady state names no parameter (2026-11-15)" begin
    nk = joinpath(@__DIR__, "..", "tutorials", "nk", "NK-Tutorial-Calibration.yaml")
    parse(p) = build_model_from_yaml(p; skip_compilation = true)
    guesses_end = "        i: 0.005, (-0.5, 0.5)\n"
    ending(lines...) = guesses_end * "    ending:\n      fixed:\n        ε_m: 0.0\n" *
                       join(("        $l\n" for l in lines))
    # A STEADY() parameter, or a plain one, in the ending `fixed:`; one in its `guesses:`.
    @test_throws "HX-PARSE-ENDING-PARAM" parse(_ce_edit(nk, guesses_end => ending("β: 0.98")))
    @test_throws "HX-PARSE-ENDING-PARAM" parse(_ce_edit(nk, guesses_end => ending("κ: 0.2")))
    @test_throws "HX-PARSE-ENDING-PARAM" parse(_ce_edit(nk, guesses_end =>
        ending() * "      guesses:\n        ω: 0.8\n"))
    # An ending block that names no parameter parses.
    @test parse(_ce_edit(nk, guesses_end => ending())) isa Helix.ModelSpec
    # HX-PARSE-STEADY-UNPINNED looks at the initial steady state only: a pin there
    # is enough, even with a separate ending block (until 2026-11-15 the pin was
    # needed in every steady state).
    pin_β = ("        β: 0.99, [0.9, 1.0)\n" => "",
             "        Y: 1.0 " => "        β: 0.99\n        Y: 1.0 ")
    @test parse(_ce_edit(nk, pin_β..., guesses_end => ending())) isa Helix.ModelSpec
    @test_throws "HX-PARSE-STEADY-UNPINNED" parse(_ce_edit(nk,
        "        β: 0.99, [0.9, 1.0)\n" => "", guesses_end => ending()))
    # The initial `fixed:` may not name a plain parameter (one name, two values;
    # Vasudeva, 2026-11-15). A helper name that is not a parameter still may.
    @test_throws "HX-PARSE-FIXED-PARAM" parse(_ce_edit(nk,
        "        Y: 1.0 " => "        κ: 0.2\n        Y: 1.0 "))
    @test parse(_ce_edit(nk, "        Y: 1.0 " => "        ratio_h: 2.0\n        Y: 1.0 ")) isa Helix.ModelSpec
end
