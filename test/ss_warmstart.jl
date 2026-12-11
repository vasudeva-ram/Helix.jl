# ss_warmstart.jl — pre-computed steady states (`use:` / save_steady_state / .helixss).
#
# Feature contract (src/Results.jl `save_steady_state`/`_load_use_ss`,
# src/ModelParser.jl `use:` key + exclusivity, src/SteadyState.jl
# `_find_ss_provided`, src/HelixMain.jl programmatic `use=`):
#   • NOTHING is written by a solve — saving is only the explicit
#     `save_steady_state(result, path)` call, which stores BOTH labels;
#   • a provided steady state is the FULL point: every variable (exogenous
#     levels included) + solved STEADY() params, verified by re-solving the
#     household block once and evaluating ALL equations — no reduction, no
#     probe, no solver;
#   • `use:` is exclusive with `fixed:`/`guesses:` (parse error);
#   • a provided steady state that is missing, incomplete, unreadable, or
#     fails verification STOPS the solve (HX-SS-USE-BADFILE / -REJECT);
#     tampering with ANY variable is caught (stronger than the search's own
#     reduced-rows convergence test);
#   • parameters are model definition (current YAML); a calibration change
#     rejects the point and HX-SS-USE-MISMATCH names the parameters;
#   • `use: <loc>` reads the store's same-label entry; `use: <loc>, ending`
#     selects explicitly; `.helix` results dirs are accepted (scalars only —
#     cold verification);
#   • a value function that does not fit the current grids is ignored with
#     an advisory while the point still decides;
#   • `get_steady_state(spec; use = earlier_result)` is the in-memory route.
#
# "Did it search?" observable: with HELIX_SS_TIMING=1, every residual eval is
# tagged in Helix._SS_TIMING_LOG. A provided steady state shows :use_check
# and never touches the probe/solver tags.

const _WS_SEARCH_TAGS = [:probe_f0, :probe_cols, :newton_f, :newton_f_verify,
                         :newton_J_base, :newton_J_cols, :lm_f, :lm_J_base,
                         :lm_J_cols, :fallback_check, :final_check]

_use_spec(ss, loc, which = nothing) =
    SteadyStateSpec(ss.fixed, ss.guesses, ss.lower_bounds,
                    ss.upper_bounds, ss.fixed_params, (loc, which))

function _ws_find_ss_tagged(f)
    ENV["HELIX_SS_TIMING"] = "1"
    try
        result = f()
        return result, first.(Helix._SS_TIMING_LOG)
    finally
        delete!(ENV, "HELIX_SS_TIMING")
    end
end

_ws_errmsg(f) = try; f(); nothing catch e; e isa ErrorException ? e.msg : sprint(showerror, e) end

# A store is one zip file (since 2026-10-30): its ss.json text, its arrays, and
# writing both back (`doc` as text or as a JSON document).
_store_json(path)   = first(Helix._read_helixss(path; arrays = false))
_store_arrays(path) = last(Helix._read_helixss(path))
_store_write!(path, doc, arrays) =
    Helix._write_helixss(path, doc isa AbstractString ? doc :
                               sprint(io -> Helix.JSON3.pretty(io, doc)), arrays)

@testset "SS use — parser (use: key, selector, exclusivity)" begin
    d  = Dict{Any, Any}("use" => "base_ss")
    sp = Helix._parse_ss_spec(d, NamedTuple(), Set{Symbol}([:r]), Set{Symbol}();
                              yaml_dir = "/tmp/hxws")
    # Relative location → YAML-adjacent absolute; NO suffix appending (that
    # happens at load time); no selector → the block's own label, stored
    # explicitly (same-label rule; see the two-block testset below).
    @test sp.use == ("/tmp/hxws/base_ss", :initial)
    sp = Helix._parse_ss_spec(d, NamedTuple(), Set{Symbol}([:r]), Set{Symbol}();
                              yaml_dir = "/tmp/hxws", label = :ending)
    @test sp.use == ("/tmp/hxws/base_ss", :ending)

    d["use"] = "runA.helix, ending"
    sp = Helix._parse_ss_spec(d, NamedTuple(), Set{Symbol}([:r]), Set{Symbol}();
                              yaml_dir = "/tmp/hxws")
    @test sp.use == ("/tmp/hxws/runA.helix", :ending)

    d["use"] = "/abs/elsewhere/base.helixss"
    sp = Helix._parse_ss_spec(d, NamedTuple(), Set{Symbol}([:r]), Set{Symbol}();
                              yaml_dir = "/tmp/hxws")
    @test sp.use == ("/abs/elsewhere/base.helixss", :initial)

    # Bad selector and empty location are parse errors.
    d["use"] = "runA.helix, final"
    @test_throws ErrorException Helix._parse_ss_spec(d, NamedTuple(),
        Set{Symbol}([:r]), Set{Symbol}(); yaml_dir = "/tmp/hxws")
    d["use"] = "  , ending"
    @test_throws ErrorException Helix._parse_ss_spec(d, NamedTuple(),
        Set{Symbol}([:r]), Set{Symbol}(); yaml_dir = "/tmp/hxws")

    # EXCLUSIVITY: a block either provides a steady state or searches for one.
    for extra in (Dict("guesses" => Dict("r" => "0.03")),
                  Dict("fixed"   => Dict("Z" => 1.0)))
        d2 = merge(Dict{Any, Any}("use" => "base_ss"), extra)
        @test_throws ErrorException Helix._parse_ss_spec(d2, NamedTuple(),
            Set{Symbol}([:r, :Z]), Set{Symbol}(); yaml_dir = "/tmp/hxws")
    end
    # Empty fixed:/guesses: blocks (parse as nothing) do NOT trip exclusivity;
    # an entirely empty block parses as an empty spec (regression: nothing dict).
    sp = Helix._parse_ss_spec(Dict{Any, Any}("use" => "b", "fixed" => nothing),
                              NamedTuple(), Set{Symbol}(), Set{Symbol}())
    @test sp.use !== nothing
    sp = Helix._parse_ss_spec(nothing, NamedTuple(), Set{Symbol}(), Set{Symbol}())
    @test sp.use === nothing

    # Absent key → nothing (feature off).
    sp = Helix._parse_ss_spec(Dict{Any, Any}(), NamedTuple(), Set{Symbol}(), Set{Symbol}())
    @test sp.use === nothing
end

@testset "SS use — full point: save / accept / reject / missing (NK_RANK)" begin
    nk   = joinpath(@__DIR__, "models", "nk_rank", "NK_RANK.yaml")
    spec = build_model_from_yaml(nk)
    tmp  = mktempdir()

    # 1. A plain solve writes NOTHING; saving is explicit and stores both labels.
    res1 = get_steady_state(spec)
    @test res1.diagnostics.initial.converged
    @test isempty(filter(n -> endswith(n, ".helixss"), readdir(tmp)))
    loc  = joinpath(tmp, "nk_ss")
    path = save_steady_state(res1, loc)
    @test path == loc * ".helixss"
    @test isfile(path)                           # one file (a zip archive)
    @test isempty(_store_arrays(path))           # RANK: scalars only
    ss1 = res1.ss_initial

    # Exact round trip, both labels present.
    for sel in (:initial, :ending)
        pl = Helix._load_use_ss(loc, sel, nothing)
        @test pl.value === nothing
        @test all(pl.vars[k] == ss1.vars[k] for k in keys(ss1.vars))
    end

    # 2. Accepted: the FULL point verified with one eval; probe and solver
    #    never run; every variable comes back exactly as provided (RANK: no
    #    het recomputation at all).
    sswp = _use_spec(spec.ss_initial, loc)
    (r2, tags2) = _ws_find_ss_tagged(() -> find_ss(spec, sswp, "initial"))
    ss2, _, diag2 = r2
    @test diag2.converged
    @test :use_check ∈ tags2
    @test isempty(intersect(tags2, _WS_SEARCH_TAGS))
    @test all(ss2.vars[k] == ss1.vars[k] for k in keys(ss1.vars))
    # Full-system diagnostics: one row per equation, unknowns = endog + STEADY.
    @test length(diag2.eq_indices) == length(spec.equations)

    # 3. Tampering with ANY variable is caught — including one the search
    #    never solves for (the full-point check covers every equation).
    orig  = _store_json(path)
    arrs0 = _store_arrays(path)
    searched  = Set(res1.diagnostics.initial.unknowns)
    nonsearch = first(k for k in vars_of_type(spec, :endogenous) if k ∉ searched)
    doc = Helix.JSON3.read(orig, Dict{String, Any})
    doc["steady_states"]["initial"]["vars"][String(nonsearch)] += 0.1
    _store_write!(path, doc, arrs0)
    tampered = _store_json(path)
    msg = _ws_errmsg(() -> find_ss(spec, sswp, "initial"))
    @test msg !== nothing && occursin("HX-SS-USE-REJECT", msg)
    @test _store_json(path) == tampered          # read-only: nothing rewritten
    _store_write!(path, orig, arrs0)

    # 4. Missing location, unreadable store, and an INCOMPLETE store all stop.
    msg = _ws_errmsg(() -> find_ss(spec, _use_spec(spec.ss_initial,
                                                  joinpath(tmp, "nope")), "initial"))
    @test msg !== nothing && occursin("HX-SS-USE-BADFILE", msg)
    _store_write!(path, "this is not json {", arrs0)
    msg = _ws_errmsg(() -> find_ss(spec, sswp, "initial"))
    @test msg !== nothing && occursin("HX-SS-USE-BADFILE", msg)
    # Not a zip archive at all, and a store FOLDER (the format before
    # 2026-10-30, no longer read): both unreadable, both stop.
    write(path, "not a zip archive")
    msg = _ws_errmsg(() -> find_ss(spec, sswp, "initial"))
    @test msg !== nothing && occursin("HX-SS-USE-BADFILE", msg)
    old = joinpath(tmp, "old_ss.helixss"); mkpath(old)
    write(joinpath(old, "ss.json"), orig)
    msg = _ws_errmsg(() -> find_ss(spec, _use_spec(spec.ss_initial, old), "initial"))
    @test msg !== nothing && occursin("HX-SS-USE-BADFILE", msg)
    @test_throws ErrorException save_steady_state(res1, old)   # a folder is not overwritten
    doc = Helix.JSON3.read(orig, Dict{String, Any})
    delete!(doc["steady_states"]["initial"]["vars"], String(first(keys(ss1.vars))))
    _store_write!(path, doc, arrs0)
    msg = _ws_errmsg(() -> find_ss(spec, sswp, "initial"))
    @test msg !== nothing && occursin("HX-SS-USE-INCOMPLETE", msg) &&
          occursin("Missing steady-state variables", msg)
    _store_write!(path, orig, arrs0)

    # 5. Param-mismatch diagnosis: a store whose point fails AND whose saved
    #    params differ from the current model's → MISMATCH advisory names them.
    doc = Helix.JSON3.read(orig, Dict{String, Any})
    for k in res1.diagnostics.initial.unknowns
        ks  = String(k)
        sec = doc["steady_states"]["initial"]
        haskey(sec["vars"], ks) && (sec["vars"][ks] = sec["vars"][ks] * 1.05 + 0.01)
    end
    pk = String(first(k for (k, v) in pairs(spec.known_params) if abs(v) > 1e-8))
    doc["steady_states"]["initial"]["params"][pk] *= 1.5
    _store_write!(path, doc, arrs0)
    logs, _ = Test.collect_test_logs() do
        try find_ss(spec, sswp, "initial")
        catch e
            @test e isa ErrorException && occursin("HX-SS-USE-REJECT", e.msg)
        end
    end
    @test any(l -> occursin("HX-SS-USE-MISMATCH", string(l.message)) &&
                   occursin(pk, string(l.message)), logs)
    _store_write!(path, orig, arrs0)

    # 6. `.helix` results dirs are accepted, and the selector routes labels:
    #    `initial` holds the true point, `ending` a perturbed one.
    rdir = joinpath(tmp, "runA.helix"); mkpath(rdir)
    vars_good = Dict(String(k) => v for (k, v) in pairs(ss1.vars))
    vars_bad  = Dict(k => v * 1.05 + 0.01 for (k, v) in vars_good)
    params_d  = Dict(String(k) => v for (k, v) in pairs(res1.model.params))
    open(joinpath(rdir, "results.json"), "w") do io
        Helix.JSON3.pretty(io, Dict(
            "steady_states" => Dict("initial" => Dict("vars" => vars_good),
                                    "ending"  => Dict("vars" => vars_bad)),
            "params" => params_d))
    end
    pl = Helix._load_use_ss(joinpath(tmp, "runA"), :initial, nothing)  # suffix resolution
    @test pl.value === nothing
    ss6, _, diag6 = find_ss(spec, _use_spec(spec.ss_initial, rdir), "initial")
    @test diag6.converged
    @test all(ss6.vars[k] == ss1.vars[k] for k in keys(ss1.vars))
    msg = _ws_errmsg(() -> find_ss(spec, _use_spec(spec.ss_initial, rdir, :ending),
                                   "initial"))
    @test msg !== nothing && occursin("HX-SS-USE-REJECT", msg)

    # 7. In-memory route: hand the earlier result straight back.
    (r7, tags7) = _ws_find_ss_tagged(() -> get_steady_state(spec; use = res1))
    @test r7.diagnostics.initial.converged
    @test :use_check ∈ tags7
    @test isempty(intersect(tags7, _WS_SEARCH_TAGS))
    @test all(r7.ss_initial.vars[k] == ss1.vars[k] for k in keys(ss1.vars))
end

@testset "SS use — YAML use: in both blocks, STEADY() params (NK calibration)" begin
    # Two regressions found building the colleague export (2026-09-28):
    # (a) a model whose blocks are all `use:` gives its STEADY() params no
    #     guesses — and `use:` ⊕ `guesses:` is a parse error, so there was no
    #     way to give one: HX-PARSE-STEADY-UNPINNED stopped every such build
    #     (two life-cycle models; no cross-session reuse at all);
    # (b) `use: X` in BOTH blocks, no selector, parsed to two field-identical
    #     SteadyStateSpecs, which are egal — so `ss_ending === ss_initial` took
    #     the transitory path and the ending state silently became a copy of
    #     the initial one. Each block now stores its own label as the selector.
    src  = joinpath(@__DIR__, "..", "tutorials", "nk", "NK-Tutorial-Calibration.yaml")
    res  = get_steady_state(build_model_from_yaml(src))
    @test res.diagnostics.initial.converged
    tmp  = mktempdir()
    save_steady_state(res, joinpath(tmp, "nk_cal_ss"))

    txt   = read(src, String)
    # `steady_states:` is the last section under `calibration:`; the next
    # top-level section is `exogenous_vars:`.
    i     = findfirst("\n  steady_states:", txt)
    j     = findfirst("\nexogenous_vars:", txt)
    reuse = joinpath(tmp, "NK_cal_reuse.yaml")
    write(reuse, txt[1:first(i)] *
                 "  steady_states:\n    initial:\n      use: nk_cal_ss\n    ending:\n      use: nk_cal_ss\n" *
                 txt[first(j):end])

    spec2 = build_model_from_yaml(reuse)                     # (a) builds
    @test spec2.ss_initial !== spec2.ss_ending               # (b) two specs
    @test spec2.ss_initial.use[2] === :initial
    @test spec2.ss_ending.use[2]  === :ending
    (r2, tags) = _ws_find_ss_tagged(() -> get_steady_state(spec2))
    @test r2.diagnostics.initial.converged && r2.diagnostics.ending.converged
    @test :use_check ∈ tags
    @test isempty(intersect(tags, _WS_SEARCH_TAGS))
    @test all(r2.ss_initial.vars[k] == res.ss_initial.vars[k] for k in keys(res.ss_initial.vars))
    for p in keys(res.model.params)
        @test r2.model.params[p] == res.model.params[p]      # STEADY() values from the store
    end
end

@testset "SS use — het full point + value-function seeding (OneAsset_Test)" begin
    yaml = joinpath(@__DIR__, "OneAsset_Test.yaml")
    spec = build_model_from_yaml(yaml)
    loc  = joinpath(mktempdir(), "oa_ss")

    # 1. Solve once (search), save explicitly: scalars + envelope matrices.
    res1 = get_steady_state(spec)
    @test res1.diagnostics.initial.converged
    path = save_steady_state(res1, loc)
    @test isfile(path)
    @test !isempty(_store_arrays(path))          # envelope matrices + warm start
    ss1 = res1.ss_initial
    pl  = Helix._load_use_ss(loc, :initial, nothing)
    @test pl.value !== nothing
    @test Set(keys(pl.value)) == Set(keys(ss1.value))
    @test all(pl.value[k] == ss1.value[k] for k in keys(ss1.value))

    # 2. Accepted without probe or solver; the seeded value function makes
    #    the single verification eval warm. Non-het variables come back
    #    EXACTLY as provided (the full point is taken verbatim); het
    #    aggregates are recomputed through the household solve, so they
    #    agree to VFI tolerance.
    sswp = _use_spec(spec.ss_initial, loc)
    (r2, tags2) = _ws_find_ss_tagged(() -> find_ss(spec, sswp, "initial"))
    ss2, _, diag2 = r2
    @test diag2.converged
    @test :use_check ∈ tags2
    @test isempty(intersect(tags2, _WS_SEARCH_TAGS))
    het_keys = Set(vars_of_type(spec, :heterogeneous))
    @test all(ss2.vars[k] == ss1.vars[k] for k in keys(ss1.vars) if k ∉ het_keys)
    @test all(isapprox(ss2.vars[k], ss1.vars[k]; rtol = 1e-8, atol = 1e-8)
              for k in het_keys)
    @test all(isapprox(ss2.value[k], ss1.value[k]; rtol = 1e-6) for k in keys(ss1.value))
    @test ss2.D ≈ ss1.D

    # 3. Grid guard: wrong-shaped envelope matrices are ignored (advisory
    #    HX-SS-USE-GRID), but the point still verifies — accepted, cold VFI.
    doc = Helix.JSON3.read(_store_json(path), Dict{String, Any})
    bad = Dict{String, Any}()
    for (_, e) in doc["steady_states"]["initial"]["value"]
        bad["value" * Helix.NPZ_KEY_SEP * "initial" * Helix.NPZ_KEY_SEP * String(e["slug"])] = ones(3, 2)
        bad["value" * Helix.NPZ_KEY_SEP * "ending"  * Helix.NPZ_KEY_SEP * String(e["slug"])] = ones(3, 2)
    end
    _store_write!(path, doc, bad)
    (r3, tags3) = _ws_find_ss_tagged(() -> find_ss(spec, sswp, "initial"))
    ss3, _, diag3 = r3
    @test diag3.converged
    @test :use_check ∈ tags3
    @test isempty(intersect(tags3, _WS_SEARCH_TAGS))
    @test all(ss3.vars[k] == ss1.vars[k] for k in keys(ss1.vars) if k ∉ het_keys)
end

@testset "SS use — `use: saved`: chosen by shape, then verified (NK, NK calibration)" begin
    # Docs/site_modes_and_saved_results.md §2.4. The two NK files have the same
    # variables; the calibration variant makes β and ω STEADY(), so the two
    # differ in shape and each must find its own saved steady state.
    nkdir = joinpath(@__DIR__, "..", "tutorials", "nk")
    base  = joinpath(nkdir, "NK-Tutorial.yaml")
    cal   = joinpath(nkdir, "NK-Tutorial-Calibration.yaml")
    coll  = mktempdir()
    save_steady_state(get_steady_state(build_model_from_yaml(base)), joinpath(coll, "nk_base"))
    save_steady_state(get_steady_state(build_model_from_yaml(cal)),  joinpath(coll, "nk_cal"))

    # The model file with `use: saved` in place of its search; `edit` changes
    # the text first. Written beside the original (relative paths resolve).
    function saved_variant(src, edit = identity)
        txt = edit(read(src, String))
        i, j = findfirst("\n  steady_states:", txt), findfirst("\nexogenous_vars:", txt)
        out  = joinpath(mktempdir(), basename(src))
        write(out, txt[1:first(i)] * "  steady_states:\n    initial:\n      use: saved\n" * txt[first(j):end])
        return out
    end

    # Parser: the keyword is kept as is; a selector after it is refused.
    sp = Helix._parse_ss_spec(Dict{Any, Any}("use" => "saved"), NamedTuple(),
                              Set{Symbol}(), Set{Symbol}(); yaml_dir = "/tmp/hxws")
    @test sp.use == ("saved", :initial)
    @test_throws ErrorException Helix._parse_ss_spec(Dict{Any, Any}("use" => "saved, ending"),
        NamedTuple(), Set{Symbol}(), Set{Symbol}(); yaml_dir = "/tmp/hxws")

    # The hosted site allows `use: saved` and refuses a location.
    ssd(u) = Dict("steady_states" => Dict("initial" => Dict("use" => u)))
    @test Helix.hosted_refusal(ssd("saved")) === nothing
    @test Helix.hosted_refusal(ssd("base_ss"))[1] === :HX_SITE_USE

    withenv("HELIX_SAVED_DIR" => coll) do
        # Each file chooses its own entry, and it verifies without a search.
        for (src, own) in ((base, "nk_base"), (cal, "nk_cal"))
            spec = build_model_from_yaml(saved_variant(src))
            @test Helix._load_saved_ss(spec, :initial).saved == own
            (r, tags) = _ws_find_ss_tagged(() -> get_steady_state(spec))
            @test r.diagnostics.initial.converged
            @test :use_check ∈ tags
            @test isempty(intersect(tags, _WS_SEARCH_TAGS))
        end

        # A change that leaves the steady state alone (the Phillips-curve
        # slope, with zero steady-state inflation) still loads.
        spec = build_model_from_yaml(saved_variant(base,
                   t -> replace(t, "      value: 0.1\n" => "      value: 0.2\n"; count = 1)))
        @test get_steady_state(spec).diagnostics.initial.converged

        # A change that moves it (the markup) is found, then rejected.
        spec = build_model_from_yaml(saved_variant(base,
                   t -> replace(t, "      value: 1.2\n" => "      value: 1.3\n"; count = 1)))
        @test Helix._load_saved_ss(spec, :initial).saved == "nk_base"
        msg = _ws_errmsg(() -> get_steady_state(spec))
        @test msg !== nothing && occursin("HX-SS-USE-REJECT", msg)
    end

    # No entry has this model's shape (only the calibration variant saved).
    only_cal = mktempdir()
    cp(joinpath(coll, "nk_cal.helixss"), joinpath(only_cal, "nk_cal.helixss"))
    withenv("HELIX_SAVED_DIR" => only_cal) do
        msg = _ws_errmsg(() -> get_steady_state(build_model_from_yaml(saved_variant(base))))
        @test msg !== nothing && occursin("HX-SS-SAVED-NONE", msg)
    end
    # No collection at all.
    withenv("HELIX_SAVED_DIR" => joinpath(mktempdir(), "absent")) do
        msg = _ws_errmsg(() -> get_steady_state(build_model_from_yaml(saved_variant(base))))
        @test msg !== nothing && occursin("no saved steady states", msg)
    end
end

@testset "SS use — the build reads the provided point where pins and guesses would be" begin
    # A `use:` block has no `fixed:`/`guesses:`, yet the build needs numbers
    # there: the household grid check's reference point (absent → 1.0, which
    # sent the two-asset household down a failing derivation) and exogenous
    # transition matrices written in model variables (labor search). Both now
    # come from the provided point, as the block's guesses. The full models are
    # checked by `saved/build.jl --check`; this pins the mechanism on NK.
    cal  = joinpath(@__DIR__, "..", "tutorials", "nk", "NK-Tutorial-Calibration.yaml")
    res  = get_steady_state(build_model_from_yaml(cal))
    loc  = joinpath(mktempdir(), "nk_cal")
    save_steady_state(res, loc)
    steady = Set(String.(collect(keys(res.spec.unknown_params))))
    vars   = Set(String.(Helix.var_names(res.spec)))

    # Searched initial steady state: nothing taken.
    @test isempty(Helix._use_build_values(res.spec.ss_initial, vars, steady, res.spec.known_params))

    # Provided by location: every variable, and the STEADY() values; known
    # parameters are not taken from the store.
    sp = _use_spec(res.spec.ss_initial, loc * ".helixss", :initial)
    uv = Helix._use_build_values(sp, vars, steady, res.spec.known_params)
    @test all(uv[k] == res.ss_initial.vars[k] for k in keys(res.ss_initial.vars))
    @test all(haskey(uv, Symbol(p)) for p in steady)
    @test !any(haskey(uv, k) for k in keys(res.spec.known_params))

    # Provided through the collection: the same values.
    withenv("HELIX_SAVED_DIR" => dirname(loc)) do
        sps = _use_spec(res.spec.ss_initial, "saved", :initial)
        @test Helix._use_build_values(sps, vars, steady, res.spec.known_params) == uv
    end

    # The point becomes the block's guesses (variables only, unbounded); the
    # build's reference values read them from there.
    g = Helix._with_provided_guesses(sp, uv, Set(Helix.var_names(res.spec)))
    @test all(g.guesses[k] == res.ss_initial.vars[k] for k in keys(res.ss_initial.vars))
    @test !any(haskey(g.guesses, Symbol(p)) for p in steady)
    @test all(isinf, values(g.lower_bounds)) && keys(g.lower_bounds) == keys(g.guesses)
    @test g.use == sp.use

    # Built from YAML, a provided initial steady state carries those guesses.
    withenv("HELIX_SAVED_DIR" => dirname(loc)) do
        txt = read(cal, String)
        i, j = findfirst("\n  steady_states:", txt), findfirst("\nexogenous_vars:", txt)
        out  = joinpath(mktempdir(), "NK_cal_saved.yaml")
        write(out, txt[1:first(i)] * "  steady_states:\n    initial:\n      use: saved\n" * txt[first(j):end])
        spec = build_model_from_yaml(out)
        @test spec.ss_initial.guesses[:Y] == res.ss_initial.vars[:Y]
        @test all(spec.unknown_params[Symbol(p)].guess == res.model.params[Symbol(p)] for p in steady)
    end
end
