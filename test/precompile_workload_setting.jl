# The preference `precompile_tutorials` names the tutorials Helix solves while it
# precompiles (src/PrecompileWorkload.jl). Every setting names files that exist,
# and "all" is every tutorial, so a tutorial added later is not left out.
@testset "precompile workload setting" begin
    root = joinpath(pkgdir(Helix), "tutorials")
    @test Helix._workload_models("none") == String[]
    @test Helix._workload_models("  ") == String[]
    light = Helix._workload_models("light")
    every = Helix._workload_models("all")
    @test light == ["rbc/RBC-Tutorial.yaml", "krusell_smith/KrusellSmith-Tutorial.yaml"]
    @test issubset(light, every) && allunique(every)
    @test all(m -> isfile(joinpath(root, m)), every)
    tutorials = [d * "/" * f for d in readdir(root) if isdir(joinpath(root, d))
                 for f in readdir(joinpath(root, d)) if endswith(f, "-Tutorial.yaml")]
    @test sort(every) == sort(tutorials)
    @test Helix._workload_models(" rbc/RBC-Tutorial.yaml , nk/NK-Tutorial.yaml ") ==
          ["rbc/RBC-Tutorial.yaml", "nk/NK-Tutorial.yaml"]
    # The image holds tutorials under every setting but "none".
    @test Helix._workload_in_image() == !isempty(Helix._workload_models(Helix._WORKLOAD_SETTING))
    # A setting that names nothing known is refused before anything is written.
    # With no setting given, the computer's memory decides (Vasudeva 2026-12-07).
    @test Helix._default_workload_setting(8 * 2^30) == "none"
    @test Helix._default_workload_setting(round(Int, 7.7 * 2^30)) == "none"
    @test Helix._default_workload_setting(12 * 2^30) == "all"
    @test Helix._default_workload_setting(16 * 2^30) == "all"
    @test Helix._WORKLOAD_SETTING == (isempty(Helix._WORKLOAD_PREFERENCE) ?
          Helix._default_workload_setting(Sys.total_memory()) : Helix._WORKLOAD_PREFERENCE)
    @test Helix._WORKLOAD_REDUCED_FOR_MEMORY ==
          (isempty(Helix._WORKLOAD_PREFERENCE) && Helix._WORKLOAD_SETTING == "none")
    notice = Helix._small_memory_notice(round(Int, 7.7 * 2^30))
    @test startswith(notice, "This computer has 8 GB of memory.")
    @test occursin("needs about 12 GB", notice)
    @test occursin("Helix.set_precompile_tutorials", notice)
    @test_throws ErrorException Helix.set_precompile_tutorials("everything")
    @test_throws ErrorException Helix.set_precompile_tutorials("rbc/No-Such-Tutorial.yaml")
end

# The preference `precompile_grids`: "small" solves the workload's tutorials
# with every endogenous grid capped at 20 points and T at 61; the cap applies
# only inside the workload's scope, and changes nothing else in the model.
@testset "precompile workload grids" begin
    @test Helix._workload_sizes("small") == (n = 20, T = 61)
    @test Helix._workload_sizes(" full ") === nothing
    @test_throws ErrorException Helix._workload_sizes("tiny")
    root = joinpath(pkgdir(Helix), "tutorials")
    load(m) = Helix.lower_model_yaml(Helix.YAML.load_file(joinpath(root, m)))
    states(y) = [st for blk in get(y, "heterogeneous_blocks", Any[]) for st in blk["state_spec"]]
    # The `n = <whole number>` of a state's call, `double_exponential(n = 200, …)`
    # under `grid:` or `rouwenhorst_discretization(n = 7, …)` under `process:`.
    n_re = r"^(.*?[(,]\s*n\s*=\s*)(\d+)(\s*[,)].*)$"s
    call_key(st) = haskey(st, "grid") ? "grid" : "process"
    function grid_n(st)
        g = get(st, call_key(st), nothing)
        m = g isa AbstractString ? match(n_re, g) : nothing
        return m === nothing ? nothing : parse(Int, m[2])
    end
    T_entry(y) = only(cp for cp in y["solution"]["computational_params"] if cp["param"] == "T")

    # Outside the workload the model is returned as it came.
    y = load("two-asset-hank/TwoAssetHANK-Tutorial.yaml")
    before = deepcopy(y)
    @test Helix._workload_resize!(y) === y
    @test y == before

    n_capped = 0
    for m in Helix._workload_models("all")
        y = load(m); full = deepcopy(y)
        Base.ScopedValues.with(Helix._WORKLOAD_SIZES => Helix._WORKLOAD_SMALL) do
            Helix._workload_resize!(y)
        end
        for (st, st0) in zip(states(y), states(full))
            n0 = grid_n(st0)
            if st0["type"] == "endogenous" && n0 isa Integer
                @test grid_n(st) == min(n0, 20)
                n_capped += 1
            else
                @test grid_n(st) == n0
            end
        end
        @test T_entry(y)["value"] == min(T_entry(full)["value"], 61)
        # Put the sizes back: nothing else differs.
        for (st, st0) in zip(states(y), states(full))
            grid_n(st0) === nothing ||
                (st[call_key(st)] = replace(st[call_key(st)], n_re => SubstitutionString("\\g<1>$(grid_n(st0))\\g<3>")))
        end
        T_entry(y)["value"] = T_entry(full)["value"]
        @test y == full
    end
    @test n_capped == 7      # KS, LS, OAH, TwoBeta, OLG one each; two-asset two

    # The forward-iteration Jacobian's Dual width at T = 61 is the full-size one
    # (an input of n_track·(T − 1); src/PrecompileWorkload.jl).
    pick = Helix.ForwardDiff.pickchunksize
    @test all(pick(k * 60) == pick(k * 149) == pick(k * 299) == 12 for k in 1:12)
end
