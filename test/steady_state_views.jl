# steady_state_views.jl — the steady-state views of the Results tab
# (2026-11-22, Docs/results_redesign_spec.md): steady_state_values,
# ss_distribution / ss_policies / ss_lorenz and their plots, the keyword
# `steady_state` (:initial, :ending, :both), the model record, and an agent
# without a grid (TANK), whose types are point masses.

@testset "Steady-state views — an agent on a grid" begin
    dir  = mktempdir()
    path = joinpath(dir, "mini_ss_views.yaml")
    write(path, Helix._PREWARM_YAML)
    ss  = get_steady_state(build_model(path))
    het = ss.model.heterogeneity
    dim = first(k for k in keys(het) if het[k].dim_type === :endogenous)
    sp  = first(k for k in keys(het) if het[k].dim_type === :exogenous)
    st  = Helix._explorer_ss(ss, :initial)

    # steady_state = :both returns both, and checks its argument.
    both = ss_distribution(ss; dimension = dim, steady_state = :both)
    @test both.initial.steady_state === :initial && both.ending.steady_state === :ending
    @test isapprox(sum(both.initial.y), 1.0; atol = 1e-8)
    @test_throws "steady_state must be" ss_distribution(ss; dimension = dim, steady_state = :middle)

    # ss_policies: the average weighted by the distribution, NaN where no agent is.
    pol = ss_policies(ss; dimension = dim)
    names = Helix._ss_policy_names(ss, :initial)
    @test collect(keys(pol.y)) == names
    M = Helix._ss_profiles(st.D, st.policies, het; dimension = dim, y_value = names[1],
                           split_by = nothing, weighted = false)
    @test isequal(pol.y[names[1]], M)
    @test pol.split_labels === nothing
    s2 = ss_policies(ss; dimension = dim, split_by = sp)
    @test length(s2.split_labels) == het[sp].n && startswith(s2.split_labels[1], "$(sp) = ")

    # ss_lorenz: the Gini is _weighted_gini's; shares are shares.
    lz = ss_lorenz(ss)
    for y in names
        c = lz[y]
        @test c.gini ≈ Helix._weighted_gini(vec(st.policies[y]), st.D) atol = 1e-12
        @test c.p[1] == 0 && c.p[end] ≈ 1 && c.L[end] ≈ 1
        @test 0 <= c.bottom50 <= 0.5 + 1e-12 && 0.1 - 1e-12 <= c.top10 <= 1
    end
    @test keys(ss_lorenz(ss; steady_state = :both)) == (:initial, :ending)

    # steady_state_values: one row per variable (agent's grid variables left
    # out), then the parameters the file gives without a number.
    df = steady_state_values(ss)
    @test all(in(propertynames(df)), (:name, :description, :group, :kind, :type, :written, :fixed, :value))
    @test !any(n -> n in names, df.name)
    @test all(r -> r.kind === :parameter || haskey(Helix._ss_values(ss, :initial), r.name), eachrow(df))
    db = steady_state_values(ss; steady_state = :both)
    @test all(in(propertynames(db)), (:initial, :ending, :change, :unit))
    @test all(x -> ismissing(x) || abs(x) < 1e-9, db.change)   # one steady state: no change

    # The plots, and their argument checks.
    @test !isnothing(plot_ss_distribution(ss; dimension = dim, bins = 20, xrange = :support))
    @test !isnothing(plot_ss_distribution(ss; dimension = dim, y_value = names[1], split_by = sp,
                                          cumulative = true, steady_state = :both))
    @test !isnothing(plot_ss_policies(ss; dimension = dim, split_by = sp))
    @test !isnothing(plot_ss_lorenz(ss))
    @test_throws "cumulative must be false" plot_ss_distribution(ss; dimension = dim, bins = 10, cumulative = true)
    @test_throws "xrange must be" plot_ss_distribution(ss; dimension = dim, xrange = :all)
end

@testset "Steady-state views — TANK (an agent without a grid)" begin
    yaml = joinpath(@__DIR__, "..", "tutorials", "tank", "TANK-Tutorial.yaml")
    spec = build_model(yaml)
    rec  = spec.record

    # The record of the file as written.
    @test rec.owner[:Y] == "Markets" && rec.owner[:r] == "Central bank" && rec.owner[:C] == "Household"
    @test rec.owner[:ε_m] == "Exogenous variables" && rec.role[:c] === :agent
    @test Set(rec.one_plus) ⊇ Set([:r, :π])
    @test [p.name for p in rec.params] == [:β, :ω, :μp, :F] && rec.params[1].written == "1 / 1.0125"
    @test rec.fixed_initial == [:ε_m]
    ag = only(rec.gridless)
    @test ag.labels == ["S", "H"] && ag.weights == [0.7, 0.3] && ag.policies == [:c, :b, :s, :n]
    @test ag.states == [:b, :s] && ag.attrs[:is_S] == [1.0, 0.0]

    ss = get_steady_state(spec)
    @test ss.model.record === spec.record || ss.model.record.gridless == rec.gridless

    # The distribution of equity: two point masses, savers at s = 1/0.7 (they
    # hold all the shares, S = 1) and hand-to-mouth households at 0.
    d = ss_distribution(ss; dimension = :s)
    @test d.gridless && d.x ≈ [0.0, 1 / 0.7] && d.y ≈ [0.3, 0.7]
    # Bonds are in zero net supply: both types at b = 0, one point that holds
    # every household (the saver's b is −0.0, the same point as 0.0).
    db = ss_distribution(ss; dimension = :b)
    @test db.x == [0.0] && db.y ≈ [1.0]
    dc = ss_distribution(ss; dimension = :s, y_value = :c, split_by = :is_S)
    @test size(dc.y) == (2, 2) && sum(dc.y) ≈ Helix._ss_values(ss, :initial)[:C]
    @test dc.split_labels == ["is_S = 1 (S)", "is_S = 0 (H)"]
    p = ss_policies(ss; dimension = :s, split_by = :is_S)
    @test isnan(p.y.c[1, 1]) && !isnan(p.y.c[2, 1])     # the saver is at s = 1/0.7, not at 0

    # Lorenz: Gini of s = Σᵢⱼ wᵢwⱼ|sᵢ − sⱼ| / (2 S) = 2·0.3·0.7·(1/0.7) / (2·1) = 0.3.
    # Zero steady-state profits make consumption equal across types (Bilbiie 2008),
    # and every household holds b = 0, so both are constant.
    lz = ss_lorenz(ss)
    @test lz.s.gini ≈ 0.3 atol = 1e-12
    @test lz.c.constant && abs(lz.c.gini) < 1e-12
    @test lz.b.constant && lz.b.share_zero == 1.0

    # The values table: one copy of each variable per type.
    df = steady_state_values(ss)
    @test Set(df.type) ⊇ Set(["S", "H"])
    @test df[findfirst(==(:s__S), df.name), :value] ≈ 1 / 0.7
    @test df[findfirst(==(:β), df.name), :written] == "1 / 1.0125"
    @test df[findfirst(==(:Y), df.name), :group] == "Markets"

    @test_throws "bins must be nothing" plot_ss_distribution(ss; dimension = :s, bins = 10)
    @test !isnothing(plot_ss_distribution(ss; dimension = :s))
    @test !isnothing(plot_ss_policies(ss; dimension = :s, split_by = :is_S))
    @test !isnothing(plot_ss_lorenz(ss))
end
