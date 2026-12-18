# distribution_data_api.jl — the public data twins of the distribution plots
# (2026-08-18): ss_distribution and distribution_path return the vectors the
# plot functions (and the web workspace's figure routes) draw, so package and
# web users share one data layer.
#
# Vehicle: the embedded synthetic mini-KS (SolveFlow._PREWARM_YAML), full
# solve — perturbation method, so the solve stores a distribution path but no
# path policies.

@testset "ss_distribution / distribution_path public data API" begin
    dir  = mktempdir()
    path = joinpath(dir, "mini_data_api.yaml")
    write(path, Helix._PREWARM_YAML)
    spec   = build_model(path)
    solved = solve_model(spec)
    @test solved isa Helix.SolvedModel

    het  = solved.model.heterogeneity
    dim  = first(keys(het))                       # :a — endogenous wealth
    n_x  = het[dim].n

    # ── ss_distribution: probability mass ────────────────────────────────────
    mass = ss_distribution(solved; dimension = dim)
    @test length(mass.x) == n_x
    @test mass.y isa Vector{Float64} && length(mass.y) == n_x
    @test isapprox(sum(mass.y), 1.0; atol = 1e-8)
    @test mass.split_values === nothing
    @test mass.x == collect(Float64, het[dim].grid)

    # ── ss_distribution: split profile is a matrix, one column per state ─────
    split_dim = nothing
    for k in keys(het)
        k === dim && continue
        split_dim = k
        break
    end
    if !isnothing(split_dim)
        prof = ss_policies(solved; dimension = dim, y_values = :c, split_by = split_dim)
        @test prof.y.c isa Matrix{Float64}
        @test size(prof.y.c) == (n_x, het[split_dim].n)
        @test prof.split_values == collect(Float64, het[split_dim].grid)
    end

    # ── ss_distribution: weighted profile sums to the aggregate ──────────────
    wtd = ss_distribution(solved; dimension = dim, y_value = :c)
    C_ss = Float64(solved.steady_states.initial.vars.C)
    @test isapprox(sum(wtd.y), C_ss; rtol = 1e-6)

    # ── distribution_path: default = every stored period ─────────────────────
    n_dist = length(solved.distributions)
    @test n_dist > 0
    dp = distribution_path(solved; dimension = dim)
    @test dp.periods == collect(1:n_dist)
    @test size(dp.profiles) == (n_x, n_dist)
    @test all(isapprox(sum(view(dp.profiles, :, j)), 1.0; atol = 1e-6)
              for j in 1:n_dist)

    # distributions[1] is the initial steady state's, so the period-1 mass
    # profile equals ss_distribution's exactly (the docstring's promise).
    @test dp.profiles[:, 1] ≈ mass.y atol = 1e-12

    # ── distribution_path: Int and vector periods ─────────────────────────────
    single = distribution_path(solved; dimension = dim, periods = 1)
    @test single.periods == [1] && size(single.profiles) == (n_x, 1)
    stride = distribution_path(solved; dimension = dim, periods = 1:4:n_dist)
    @test stride.periods == collect(1:4:n_dist)

    # ── Guards: HX-RES-PERIOD-RANGE and HX-RES-DIM-NOTFOUND ──────────────────
    @test_throws "must be in 1:$(n_dist)" distribution_path(solved; dimension = dim,
                                                            periods = n_dist + 1)
    @test_throws "is not a heterogeneity dimension" ss_distribution(solved;
                                                        dimension = :nonexistent_dim)

    # ── The plot twins draw the same data (rewired to call these) ────────────
    p1 = plot_ss_distribution(solved; dimension = dim)
    @test !isnothing(p1)
    p2 = plot_dist_irfs(solved; dimension = dim, periods = 1)
    @test !isnothing(p2)

    # ── plot_var_irfs default list = the aggregates, never a policy ──────────
    # (2026-09-25: the Σ-read policy `c` is typed :heterogeneous and has no
    # sequence; the no-argument call used to fail on it.)
    @test !isnothing(plot_var_irfs(solved))
    @test_throws "no declared aggregate" plot_var_irfs(solved; variables = :c)

    # ── plot_var_irfs with a compared model (2026-12-15) ──────────────────────
    # The compared model's path lies behind in gray: two series in a panel,
    # the compared model's first. A model compared with itself has the same
    # path twice.
    v1 = first(k for k in keys(solved.sequences) if !startswith(String(k), "_") &&
               haskey(NamedTuple(solved.steady_states.initial.vars), k))
    pc = plot_var_irfs(solved; variables = [v1], rows = 1, cols = 1, compare = solved,
                       labels = ("One", "Two"))
    @test length(pc.series_list) == 2
    @test pc.series_list[1][:label] == "Two" && pc.series_list[2][:label] == "One"
    @test pc.series_list[1][:y] ≈ pc.series_list[2][:y]
    # Without a compared model there is one series, as before.
    p0 = plot_var_irfs(solved; variables = [v1], rows = 1, cols = 1)
    @test length(p0.series_list) == 1
    # percent = true: the same path as a percentage of the steady-state value.
    ss_v = Float64(NamedTuple(solved.steady_states.initial.vars)[v1])
    if abs(ss_v) > 1e-12
        pp = plot_var_irfs(solved; variables = [v1], rows = 1, cols = 1, percent = true)
        @test pp.series_list[1][:y] ≈ 100 .* p0.series_list[1][:y] ./ abs(ss_v)
    end
    # percent names the variables it applies to: another variable keeps its units.
    pn = plot_var_irfs(solved; variables = [v1], rows = 1, cols = 1, percent = [:not_this_one])
    @test pn.series_list[1][:y] ≈ p0.series_list[1][:y]
    # The default list with a compared model draws every panel.
    @test !isnothing(plot_var_irfs(solved; compare = solved, percent = true))
end
