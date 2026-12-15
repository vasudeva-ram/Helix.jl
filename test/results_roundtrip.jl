# results_roundtrip.jl — save_results / load_results on a model with a gridless
# block (2026-09-28).
#
# A gridless block mints one copy of every block variable per state, named
# `v__label` (k__C, c__R). The results format also uses `__` as its NPZ key
# separator, and `_try_slug` used to reject any name containing it
# (HX-RES-SAVE-BADNAME) — so no model with a gridless block (TANK, a
# two-type model) could be saved at all, and the message told the user to
# rename variables they never wrote. A `__` inside a name now slugs to `-`
# (not an identifier character, so no user name can collide); the mapping is
# recorded in schema.name_map, which the loader resolves through.

@testset "Results — slug of minted gridless names" begin
    bad = String[]
    @test Helix._try_slug("k__C", "sequences", bad) == "k-C"
    @test Helix._try_slug("τ_cz__P", "sequences", bad) == "tau_cz-P"
    @test Helix._try_slug("a__b__c", "sequences", bad) == "a-b-c"
    @test Helix._try_slug("Y", "sequences", bad) == "Y"
    @test Helix._try_slug("n_f", "sequences", bad) == "n_f"
    @test isempty(bad)
end

@testset "Results — save / load round trip with a gridless block (TANK)" begin
    yaml   = joinpath(@__DIR__, "..", "tutorials", "tank", "TANK-Tutorial.yaml")
    solved = solve_model(build_model(yaml))
    @test solved isa SolvedModel
    minted = [k for k in keys(solved.sequences) if occursin("__", String(k))]
    @test !isempty(minted)

    out  = joinpath(mktempdir(), "tank_run")
    path = save_results(solved, out)
    @test isdir(path)
    L = load_results(out)
    @test all(haskey(L.sequences, k) for k in minted)
    @test all(L.sequences[k] == solved.sequences[k] for k in minted)
    d = diff_results(solved, L)
    @test d.pass
end

# The method on the solved object (2026-12-07). `save_results` inferred the
# method from the shape of `irfs`, and a perturbation solve whose exogenous
# path jumps at once to its new value then had an empty `irfs`: it was recorded
# as perfect foresight. The same solves read a path written out as a vector
# (Vasudeva, 2026-12-05), from the file to the solved paths.
@testset "Results — the method of a solve, and a path written out" begin
    rbc  = joinpath(@__DIR__, "..", "tutorials", "rbc", "RBC-Tutorial.yaml")
    src  = read(rbc, String)
    ar1  = "    path: \"ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)\"\n"
    ending = "    ending:\n      fixed:\n        Z: 1.01\n      guesses:\n" *
             "        K: 7.5, (0.0, Inf)\n        K̃: 7.5, (0.0, Inf)\n" *
             "        C: 1.3, (0.0, Inf)\n        w: 1.3, (0.0, Inf)\n        rk: 0.085, (0.0, 1.0)\n"
    function solve_variant(path_line)
        text = replace(src, ar1 => path_line; count = 1)
        text = replace(text, "\nexogenous_vars:\n" => "\n" * ending * "\nexogenous_vars:\n"; count = 1)
        f = joinpath(mktempdir(), "rbc_variant.yaml")
        write(f, text)
        solve_model(build_model(f))
    end
    method_saved(solved) = (out = joinpath(mktempdir(), "run");
                            save_results(solved, out);
                            load_results(out).meta["method"])

    # a permanent change at once: `Z` is a shock (it leaves its initial value),
    # and its response is the whole path from the initial steady state
    solved = solve_variant("    path: 1.01\n")
    @test keys(solved.irfs_by_shock) == (:Z,)
    @test solved.diagnostics.shocked_exogs == (:Z,)     # and the Monitor counts it
    @test solved.irfs_by_shock.Z.K == solved.irfs.K
    @test solved.irfs.K == solved.sequences.K .- solved.steady_states.initial.vars.K
    @test solved.method === :perturbation
    @test method_saved(solved) == "perturbation"

    # the same change, phased in by a path written out (T - 1 = 149 numbers)
    zs = vcat(collect(range(1.0025, 1.01; length = 4)), fill(1.01, 145))
    solved = solve_variant("    path: [" * join(zs, ", ") * "]\n")
    @test solved.method === :perturbation
    @test solved.sequences.Z ≈ zs
    @test method_saved(solved) == "perturbation"
end
