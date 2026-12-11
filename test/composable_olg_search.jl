# Composable heterogeneity, stage 3 item 3 — a leaky dimension beside a transition
# that reads model variables (OLG with labour search; v1.0, Vasudeva 2026-11-13).
# Docs/composable_heterogeneity_design.md §4.4.1 ("A matrix that reads model
# variables"), §7 item 7 (option B, DECIDED 2026-11-15).
#
#   (a) unit: the default entry vector along such a kernel is its stationary
#       distribution at the values given (the build point for the checks, each
#       steady state's values in the solve); a named vector is used as it is;
#       `freeze_entry` holds it; the deferred class checks at given values;
#   (b) model level, test/models/olg/OLG_3period.yaml with an employment state whose
#       job-finding rate f = f0·w^ξf is an aggregate variable (T = 60):
#       - entrants left out of `entry:` along employment ⇒ every age holds the
#         stationary shares π(f) = (s/(s+f), f/(s+f)) at the steady-state f;
#       - entrants named (all unemployed) ⇒ age 1 holds (1, 0), age 2 (1−f, f);
#       - the full J̄ against central finite differences of the residual on the
#         f and w columns (the gate of the 2026-09-26 labour-search fix), and the
#         Newton JVP in the f direction;
#   (c) two steady states (Z: 1 → 1.05, so f moves): each steady state draws its
#       entrants from its own π(f), and the model of the path holds the ending
#       one (option B).

using Test, Helix, LinearAlgebra, SparseArrays

include(joinpath(@__DIR__, "composable_olg_search_variant.jl"))   # `_cs_variant`

_cs_π(f, s) = [s / (s + f), f / (s + f)]

@testset "(a) the entry along a kernel that reads variables (unit)" begin
    leslie = [0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]
    a  = Helix.HeterogeneityDimension(:endogenous, 2, [0.0, 1.0], nothing)
    u  = Helix.HeterogeneityDimension(:exogenous, 2, [0.0, 1.0],
             (p, v) -> [1-v.f v.f; p.s 1-p.s])
    j  = Helix.HeterogeneityDimension(:exogenous, 3, [1.0, 2.0, 3.0], (p, v) -> leslie)
    het = (; a = a, u = u, j = j)
    P   = (; s = 0.1)
    sp(by; vars = (; f = 0.3)) = Helix.HetSpace(het, P, vars;
        entry_section = Helix.entry_section(; by_state = by))

    # Left out: the stationary distribution, here at the build point (f = 0.3).
    s0 = sp((j = [1.0, 0.0, 0.0],))
    @test s0.entry.reads_vars && s0.dynamic == [false, true, false]
    @test s0.entry.source_indices == [1, 3]                 # (a=1, u, j=1), a fastest
    @test s0.entry.source_weights ≈ _cs_π(0.3, 0.1)
    # At other values, formed again; without values, an internal error.
    st = Helix.resolve_entry(s0, P, (; f = 0.1))
    @test st.rule.source_weights ≈ _cs_π(0.1, 0.1)
    @test_throws "Internal" Helix.resolve_entry(s0, P)
    # Frozen at given values: a fixed rule that needs none.
    fz = Helix.freeze_entry(s0, P, (; f = 0.2))
    @test !fz.entry.reads_vars && fz.entry.reform === nothing
    @test fz.entry.source_weights ≈ _cs_π(0.2, 0.1)
    @test Helix.resolve_entry(fz, P).rule.source_weights ≈ _cs_π(0.2, 0.1)
    @test Helix.freeze_entry(fz, P, (; f = 0.9)) === fz      # nothing left to freeze

    # Named: used as it is, nothing read at the steady state.
    s1 = sp((j = [1.0, 0.0, 0.0], u = [1.0, 0.0]))
    @test !s1.entry.reads_vars && s1.entry.source_indices == [1]

    # The class checks are deferred from the parse to the steady state ...
    @test Helix._validate_distribution_layer!(s0) === nothing
    @test Helix.validate_entry_at_steady_state!(s0, het, P, (; f = 0.3)) === nothing
    # ... where f = 0 leaves the employed state unreached (entrants drawn from
    # π(0) = (1, 0), and no one finds a job): a warning.
    @test_logs (:warn, r"HX-PARSE-ENTRY-UNREACHED") match_mode = :any Helix.validate_entry_at_steady_state!(
        s0, het, P, (; f = 0.0))
    # A leaky kernel that reads variables is still refused (v2.0).
    jd = Helix.HeterogeneityDimension(:exogenous, 3, [1.0, 2.0, 3.0],
             (p, v) -> [0.0 v.q 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0])
    @test_throws "HX-PARSE-LEAKY-DYNAMIC" Helix.HetSpace((; a = a, j = jd), P, (; q = 0.9);
        entry_section = Helix.entry_section(; by_state = (j = [1.0, 0.0, 0.0],)))
end

@testset "(b) OLG with labour search, end to end" begin
    spec = build_model_from_yaml(_cs_variant())
    @test spec.space.entry.reads_vars
    ss   = get_steady_state(spec; ss_reduction = false)
    @test ss.diagnostics.initial.converged
    mod, ssi, sse = ss.model, ss.ss_initial, ss.ss_ending
    f_ss = ssi.vars[:f]
    n_a  = spec.heterogeneity.a.n
    # Every age holds the stationary employment shares at the steady-state f.
    D    = reshape(ssi.D, n_a, 3, 2)                          # (a, j, Ω)
    ages = vec(sum(D, dims = (1, 3)))
    for jj in 1:3
        @test vec(sum(D[:, jj, :], dims = 1)) ./ ages[jj] ≈ _cs_π(f_ss, 0.1) atol = 1e-10
    end
    # The model of the path holds the entry at the steady state.
    @test !mod.space.entry.reads_vars
    @test sum(mod.space.entry.source_weights[i] for i in eachindex(mod.space.entry.source_indices)
              if mod.space.entry.source_indices[i] > n_a * 3) ≈ _cs_π(f_ss, 0.1)[2] atol = 1e-12

    # The full J̄ against central finite differences of the residual.
    T1    = mod.compspec.T - 1
    endog = collect(Helix.vars_of_type(mod, :endogenous))
    exogk = collect(Helix.vars_of_type(mod, :exogenous))
    n     = length(endog)
    xss   = repeat(Float64[sse.vars[k] for k in endog], T1)
    flat  = NamedTuple{Tuple(exogk)}(Tuple(fill(Float64(sse.vars[k]), T1) for k in exogk))
    JΛ = Helix.getLambdaJacobian(sse, xss, mod)
    @test JΛ !== nothing
    lam_cols = unique(sort((findnz(JΛ)[2] .- 1) .% n .+ 1))
    @test Set(endog[lam_cols]) == Set([:f])
    J = Helix.getSteadyStateJacobian(sse, mod)
    F = Helix.build_residual_fn(mod, ssi, sse; tr = nothing)
    fdcol(jx, h) = begin
        xp = copy(xss); xp[jx] += h; xm = copy(xss); xm[jx] -= h
        (Vector{Float64}(F(xp, flat)) .- Vector{Float64}(F(xm, flat))) ./ (2h)
    end
    for k in (:f, :w), t in (3, 25)
        jx = (t - 1) * n + findfirst(==(k), endog)
        fd = fdcol(jx, 1e-6 * max(1.0, abs(xss[jx])))
        gap = maximum(abs.(Vector(J[:, jx]) .- fd))
        @info "composable_olg_search (b): J̄ vs FD" column = k t gap scale = maximum(abs, fd)
        @test gap < 1e-5 * max(1.0, maximum(abs, fd))
    end
    jx = 2 * n + findfirst(==(:f), endog)
    v  = zeros(length(xss)); v[jx] = 1.0
    jv = Vector{Float64}(Helix.JVP(x -> F(x, flat), xss, v))
    fd = fdcol(jx, 1e-6 * max(1.0, abs(xss[jx])))
    @test norm(jv .- fd) / norm(fd) < 1e-5

    # All newborns unemployed: age 1 holds (1, 0), age 2 (1 − f, f).
    spec_n = build_model_from_yaml(_cs_variant(named = true))
    @test !spec_n.space.entry.reads_vars
    ss_n = get_steady_state(spec_n; ss_reduction = false)
    @test ss_n.diagnostics.initial.converged
    Dn = reshape(ss_n.ss_initial.D, n_a, 3, 2)
    fn = ss_n.ss_initial.vars[:f]
    m(jj) = (x = vec(sum(Dn[:, jj, :], dims = 1)); x ./ sum(x))
    @test m(1) ≈ [1.0, 0.0] atol = 1e-12
    @test m(2) ≈ [1 - fn, fn] atol = 1e-10
end

@testset "(c) two steady states: each its own π(f), the path the ending one (option B)" begin
    spec = build_model_from_yaml(_cs_variant(ending = true))
    ss   = get_steady_state(spec; ss_reduction = false)
    @test ss.diagnostics.initial.converged && ss.diagnostics.ending.converged
    f0, f1 = ss.ss_initial.vars[:f], ss.ss_ending.vars[:f]
    @info "composable_olg_search (c): the job-finding rate in the two steady states" f0 f1
    @test abs(f1 - f0) > 1e-4
    n_a = spec.heterogeneity.a.n
    share_emp(D) = (x = vec(sum(reshape(D, n_a, 3, 2), dims = (1, 2))); x[2] / sum(x))
    @test share_emp(ss.ss_initial.D) ≈ _cs_π(f0, 0.1)[2] atol = 1e-10
    @test share_emp(ss.ss_ending.D)  ≈ _cs_π(f1, 0.1)[2] atol = 1e-10
    e = ss.model.space.entry
    @test !e.reads_vars
    @test sum(e.source_weights[i] for i in eachindex(e.source_indices)
              if e.source_indices[i] > n_a * 3) ≈ _cs_π(f1, 0.1)[2] atol = 1e-12
end
