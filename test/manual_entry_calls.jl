# A state written by hand (DECIDED Vasudeva 2026-11-28, TODO §5 "Build form: show
# what Helix needs for each agent"; spelling of decision 13, 2026-12-03):
#
#   • every field of a state — `grid:`, each named vector of `grid:`,
#     `transition:`, `equilibrium_distribution:` — may be a CALL to a function
#     of the function file, with positional and keyword arguments that are numbers
#     or expressions in parameters (`"my_grid(n = 7, ρ = 0.9)"`). A call always
#     has its parentheses: a bare name that is a function is refused
#     (HX-PARSE-DIMFN-CALL, `bare`);
#   • an endogenous state takes `grid:` only (HX-PARSE-DIM-STATESPEC);
#   • `process:` takes `rouwenhorst_discretization(...)` only: a function of the
#     function file there, or `rouwenhorst_discretization` under `grid:`, is
#     refused with HX-PARSE-DIM-GENERATOR.
#
# Method as in fn_valued_dims.jl: build a shipped model and a variant whose fields
# come from functions; the HeterogeneityDimension objects must be EXACTLY equal.
# skip_compilation — dimension building is parse-stage.

const _MEC_FNS = """
mec_vec3(a, b, c) = [a, b, c]
mec_shift(; n) = [j == i + 1 ? 1.0 : 0.0 for i in 1:n, j in 1:n]
mec_ones(n; scale = 1.0) = scale .* ones(n)
mec_grid() = KS_GRID
mec_grid_n(n) = n == length(KS_GRID) ? KS_GRID : error("n")
mec_down() = [2.0, 1.0, 0.0]
mec_num(; x) = x
mec_first(n, m) = (A = zeros(n, m); A[1, 1] = 1.0; A)
mec_proc() = (grid = [0.5, 1.5], transition = [0.9 0.1; 0.1 0.9])
mec_pair() = ([0.5, 1.5], [0.9 0.1; 0.1 0.9])
mec_types() = (grid = (β = [0.9666, 0.9866], is_P = [0.0, 1.0]), transition = [1.0 0.0; 0.0 1.0],
               equilibrium_distribution = [0.5, 0.5])
mec_extra() = (grid = [0.5, 1.5], transition = [0.9 0.1; 0.1 0.9], entry = [1.0, 0.0])
mec_nogrid() = (transition = [0.9 0.1; 0.1 0.9],)
mec_fnfn() = (params, vars) -> [0.9 0.1; 0.1 0.9]
mec_stay(; p) = [p 1-p; 1-p p]
"""

# `replace`, with every pattern checked to occur in the text: the files these
# tests edit change, and an edit that no longer bites would test nothing.
function _mec_replace(txt, pairs...)
    for (old, _) in pairs
        occursin(old, txt) || error("manual_entry_calls.jl: the pattern $(repr(old)) no longer occurs in the model file — update this test")
    end
    return replace(txt, pairs...)
end

# The message of a failed build (empty when it passed).
function _mec_msg(f)
    try
        f(); return ""
    catch e
        return sprint(showerror, e)
    end
end

# The registry id a failed build raised.
function _mec_id(f)
    try
        f(); return :passed
    catch e
        m = match(r"error code: (HX-[A-Z0-9-]+)", sprint(showerror, e))
        return m === nothing ? Symbol(sprint(showerror, e)) : Symbol(m.captures[1])
    end
end

function _mec_dims_equal(sL, sF)
    @test keys(sL.heterogeneity) == keys(sF.heterogeneity)
    for k in keys(sL.heterogeneity)
        dL, dF = sL.heterogeneity[k], sF.heterogeneity[k]
        @test dL.n == dF.n
        @test dL.grid == dF.grid
        pnt = NamedTuple()
        ΠL = dL.trans_fn === nothing ? nothing : dL.trans_fn(pnt, pnt)
        ΠF = dF.trans_fn === nothing ? nothing : dF.trans_fn(pnt, pnt)
        @test isequal(ΠL, ΠF)
        @test keys(dL.attr_grids) == keys(dF.attr_grids)
        for a in keys(dL.attr_grids)
            @test dL.attr_grids[a] == dF.attr_grids[a]
        end
    end
end

@testset "states written by hand: function calls, endogenous grids, the fields each state takes" begin
    dir = mktempdir()
    ks_yaml = joinpath(@__DIR__, "..", "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml")
    ks_txt  = read(ks_yaml, String)
    sKS = build_model_from_yaml(ks_yaml; skip_compilation = true)
    ks_grid = sKS.heterogeneity[:a].grid
    write(joinpath(dir, "mec_fns.jl"), "const KS_GRID = $(repr(ks_grid))\n" * _MEC_FNS)
    with_fns(t) = "function_file: \"mec_fns.jl\"\n" * t
    function variant(name, t)
        p = joinpath(dir, name); write(p, with_fns(t)); p
    end
    de_block = "grid: \"double_exponential(n = 200, grid_min = 0.0, grid_max = 200.0)\""
    build(name, t) = build_model_from_yaml(variant(name, t); skip_compilation = true)
    @assert occursin(de_block, ks_txt) "KrusellSmith-Tutorial.yaml no longer matches the surgery — update this test"

    @testset "calls with arguments give the same model as the literals" begin
        olg_yaml = joinpath(@__DIR__, "models", "olg", "OLG_3period.yaml")
        txt = read(olg_yaml, String)
        txt2 = _mec_replace(txt,
            "          β: [0.98, 0.99, 0.99]" => "          β: \"mec_vec3(0.98, 0.99, 0.99)\"",
            "          s: [1.0, 1.0, 0.0]"    => "          s: \"mec_vec3(1.0, 1.0, borrow_cons)\"",
            "          e: [1.0, 1.0, 0.0]"    => "          e: \"mec_vec3(1.0, 2.0 - 1.0, 0.0)\"",
            "transition: \"[0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]\"" =>
                "transition: \"mec_shift(n = 3)\"")
        sL = build_model_from_yaml(olg_yaml; skip_compilation = true)
        sF = build_model_from_yaml(variant("olg_calls.yaml", txt2); skip_compilation = true)
        _mec_dims_equal(sL, sF)
    end

    @testset "an endogenous state written by hand: literal, call without and with arguments" begin
        lit   = replace(ks_txt, de_block => "grid: \"$(repr(ks_grid))\"")
        call0 = replace(ks_txt, de_block => "grid: \"mec_grid()\"")
        call  = replace(ks_txt, de_block => "grid: \"mec_grid_n(200)\"")
        for (nm, t) in (("lit", lit), ("call0", call0), ("call", call))
            sF = build("ks_$nm.yaml", t)
            _mec_dims_equal(sKS, sF)
        end
        # A bare name that is a function is not called (until 2026-12-03 it was):
        # a function is written with its parentheses.
        bare = replace(ks_txt, de_block => "grid: \"mec_grid\"")
        msg  = _mec_msg(() -> build("ks_bare.yaml", bare))
        @test occursin("HX-PARSE-DIMFN-CALL", msg)
        @test occursin("`mec_grid` is a function, and a function is called with its parentheses", msg)
        @test occursin("`mec_grid()`", msg)
    end

    @testset "an identity process: its distribution from a call" begin
        tb_yaml = joinpath(@__DIR__, "..", "tutorials", "two-beta", "TwoBeta-Tutorial.yaml")
        txt = read(tb_yaml, String)
        t2 = _mec_replace(txt,
            "equilibrium_distribution: [0.5, 0.5]" => "equilibrium_distribution: \"mec_ones(2; scale = 0.5)\"",
            "transition: \"[1.0 0.0; 0.0 1.0]\"" => "transition: \"mec_shift(n = 2) + mec_shift(n = 2)'\"")
        # `f(…) + f(…)'` is an expression, not a call: the literal path refuses it.
        @test _mec_id(() -> build_model_from_yaml(variant("tb_expr.yaml", t2); skip_compilation = true)) !== :passed
        t3 = _mec_replace(txt, "equilibrium_distribution: [0.5, 0.5]" =>
                               "equilibrium_distribution: \"mec_ones(2; scale = 0.5)\"")
        sL = build_model_from_yaml(tb_yaml; skip_compilation = true)
        sF = build_model_from_yaml(variant("tb_dist.yaml", t3); skip_compilation = true)
        _mec_dims_equal(sL, sF)
        for k in keys(sL.heterogeneity)
            @test sL.heterogeneity[k].dist_eq == sF.heterogeneity[k].dist_eq
        end
        # The whole state from one function under `process:` (Vasudeva,
        # 2026-12-03): the named vectors, the identity matrix, and the
        # distribution that an identity matrix needs.
        t5 = replace(txt, r"grid:\n\s+β:.*\n\s+is_P:.*\n\s+transition:.*\n\s+equilibrium_distribution:.*" => "process: \"mec_types()\"")
        t5 == txt && error("manual_entry_calls.jl: the state h of the two-beta tutorial no longer matches — update this test")
        sP = build_model_from_yaml(variant("tb_proc.yaml", t5); skip_compilation = true)
        _mec_dims_equal(sL, sP)
        @test sP.heterogeneity.h.dist_eq == sL.heterogeneity.h.dist_eq
        # A distribution where Helix computes it (a stochastic matrix) is refused, as before.
t4 = _mec_replace(t3, "transition: \"[1.0 0.0; 0.0 1.0]\"" => "transition: \"[0.9 0.1; 0.1 0.9]\"")
        @test _mec_id(() -> build_model_from_yaml(variant("tb_erg.yaml", t4); skip_compilation = true)) ===
              Symbol("HX-PARSE-REGIME-CONFLICT")
    end

    @testset "refusals" begin
        e_block = "process: \"rouwenhorst_discretization(n = 7, ρ = 0.966, σ = 0.283)\""
        @assert occursin(e_block, ks_txt) "KrusellSmith-Tutorial.yaml no longer matches the surgery — update this test"
        # One function of the function file for the whole state, under
        # `process:` (Vasudeva, 2026-12-03): it returns the grid and the matrix.
        gen = replace(ks_txt, e_block => "process: \"mec_proc()\"")
        sp  = build("gen.yaml", gen)
        @test sp.heterogeneity.e.grid == [0.5, 1.5]
        @test sp.heterogeneity.e.trans_fn((;), (;)) == [0.9 0.1; 0.1 0.9]
        # ... and what it returns is checked: a named tuple with the names of
        # the file's keys. The bare pair is refused, and so is a name it does
        # not take (entry is the agent's, not the state's).
        for bad in ("mec_grid()", "mec_fnfn()", "mec_first(2, 2)", "mec_pair()", "mec_extra()", "mec_nogrid()")
            msg = _mec_msg(() -> build("gen.yaml", replace(ks_txt, e_block => "process: \"$bad\"")))
            @test occursin("HX-PARSE-DIM-GENERATOR", msg)
            @test occursin("returns a named tuple with the names of the model file's keys", msg)
        end
        @test occursin("the name(s) `entry`", _mec_msg(() -> build("gen.yaml", replace(ks_txt, e_block => "process: \"mec_extra()\""))))
        @test occursin("no `grid`", _mec_msg(() -> build("gen.yaml", replace(ks_txt, e_block => "process: \"mec_nogrid()\""))))
        # Nothing of the state is written beside `process:`.
        msg = _mec_msg(() -> build("gen.yaml", replace(ks_txt, e_block => "process: \"mec_proc()\"\n        equilibrium_distribution: [0.5, 0.5]")))
        @test occursin("so `equilibrium_distribution:` cannot be written beside it", msg)
        msg = _mec_msg(() -> build("gen.yaml", replace(ks_txt, e_block => "process: \"mec_proc\"")))
        @test occursin("HX-PARSE-DIMFN-CALL", msg)                     # a bare name
        msg = _mec_msg(() -> build("gen.yaml", replace(ks_txt, e_block => "process: \"[0.5, 1.5]\"")))
        @test occursin("is not a function call", msg)
        # `rouwenhorst_discretization` under `grid:`, on an endogenous state and
        # on an exogenous one.
        kind = replace(ks_txt, de_block => "grid: \"rouwenhorst_discretization(n = 7, ρ = 0.9, σ = 0.1)\"")
        msg  = _mec_msg(() -> build("kind.yaml", kind))
        @test occursin("HX-PARSE-DIM-GENERATOR", msg)
        @test occursin("so it is written under `process:`", msg)
        kind2 = replace(ks_txt, e_block => "grid: \"rouwenhorst_discretization(n = 7, ρ = 0.9, σ = 0.1)\"\n        transition: \"mec_shift(n = 7)\"")
        msg   = _mec_msg(() -> build("kind2.yaml", kind2))
        @test occursin("HX-PARSE-DIM-GENERATOR", msg)
        @test occursin("so it is written under `process:`", msg)
        # An endogenous state with a transition matrix, or with a process.
        tm  = replace(ks_txt, de_block => "grid: \"mec_grid()\"\n        transition: \"[1.0]\"")
        msg = _mec_msg(() -> build("tm.yaml", tm))
        @test occursin("HX-PARSE-DIM-STATESPEC", msg)
        @test occursin("an endogenous state takes `grid:` only", msg) && occursin("`transition:`", msg)
        pr  = replace(ks_txt, de_block => de_block * "\n        process: \"rouwenhorst_discretization(n = 7, ρ = 0.9, σ = 0.1)\"")
        msg = _mec_msg(() -> build("pr.yaml", pr))
        @test occursin("HX-PARSE-DIM-STATESPEC", msg)
        @test occursin("an endogenous state takes `grid:` only", msg) && occursin("`process:`", msg)
        # An endogenous state without `grid:` in a block that has a grid elsewhere
        # is a gridless state there, so `endog_missing` is tested on the function
        # that builds one state.
        @test _mec_id(() -> Helix._build_dimension_from_yaml(
                  Dict("state" => "a(-1)", "type" => "endogenous"),
                  Set{Symbol}(), Dict{Symbol,Float64}())) === Symbol("HX-PARSE-DIM-STATESPEC")
        # An exogenous state: `process:` beside `grid:`; `grid:` without `transition:`.
        both = replace(ks_txt, e_block => e_block * "\n        grid: \"[0.5, 1.5]\"")
        msg  = _mec_msg(() -> build("both.yaml", both))
        @test occursin("HX-PARSE-DIM-STATESPEC", msg)
        @test occursin("so `grid:` cannot be written beside it", msg)
        half = replace(ks_txt, e_block => "grid: \"[0.5, 1.5]\"")
        msg  = _mec_msg(() -> build("half.yaml", half))
        @test occursin("HX-PARSE-DIM-STATESPEC", msg)
        @test occursin("`transition:` is missing", msg)
        # A grid that is not increasing.
        down = replace(ks_txt, de_block => "grid: \"mec_down()\"")
        @test _mec_id(() -> build("down.yaml", down)) === Symbol("HX-PARSE-SV-INVALID")
        # A call to a function that the function file does not define.
        nf  = replace(ks_txt, de_block => "grid: \"no_such_grid(n = 200)\"")
        msg = _mec_msg(() -> build("nf.yaml", nf))
        @test occursin("HX-PARSE-DIMFN-CALL", msg)
        @test occursin("`no_such_grid` is not a function of the function file", msg)
        # An argument that is not a parameter with a value (a model variable).
        av  = replace(ks_txt, de_block => "grid: \"mec_grid_n(r)\"")
        msg = _mec_msg(() -> build("av.yaml", av))
        @test occursin("HX-PARSE-DIMFN-CALL", msg)
        @test occursin("the argument uses `r`", msg)
        # A transition function returns the matrix as numbers. Until 2026-12-03
        # it could return a function `(params, vars) -> matrix`; it now takes what
        # it needs as an argument, and a matrix that reads model variables is
        # written out in the file.
        fnfn = replace(ks_txt, e_block => "grid: \"[0.5, 1.5]\"\n        transition: \"mec_fnfn()\"")
        msg  = _mec_msg(() -> build("fnfn.yaml", fnfn))
        @test occursin("HX-PARSE-MANUAL-PI", msg)
        @test occursin("the call `mec_fnfn()` returned a function", msg)
        stay = replace(ks_txt, e_block => "grid: \"[0.5, 1.5]\"\n        transition: \"mec_stay(p = 1 - α)\"")
        sS   = build("stay.yaml", stay)
        @test sS.heterogeneity[:e].trans_fn(NamedTuple(), NamedTuple()) == [1-0.33 1-(1-0.33); 1-(1-0.33) 1-0.33]
        @test sS.heterogeneity[:e].grid == [0.5, 1.5]
        # `grid:` with one named vector: accepted under the state's own name,
        # refused under another (until 2026-12-03 it renamed the state, with the
        # warning HX-PARSE-SV-RENAME).
        own = replace(ks_txt, e_block => "grid:\n          e: [0.5, 1.5]\n        transition: \"[0.9 0.1; 0.1 0.9]\"")
        sO  = build("own.yaml", own)
        @test sO.heterogeneity[:e].grid == [0.5, 1.5] && isempty(sO.heterogeneity[:e].attr_grids)
        ren = replace(ks_txt, e_block => "grid:\n          prod: [0.5, 1.5]\n        transition: \"[0.9 0.1; 0.1 0.9]\"")
        msg = _mec_msg(() -> build("ren.yaml", ren))
        @test occursin("HX-PARSE-SV-INVALID", msg)
        @test occursin("`grid:` has one named vector, `prod`, and the state is named `e`", msg)
        # A vector is written with commas: `[0.5 1.5]` is a row, not a vector
        # (until 2026-12-03 it was read as a vector).
        sp  = replace(ks_txt, e_block => "grid: \"[0.5 1.5]\"\n        transition: \"[0.9 0.1; 0.1 0.9]\"")
        msg = _mec_msg(() -> build("sp.yaml", sp))
        @test occursin("HX-PARSE-SV-INVALID", msg)
        @test occursin("is not a vector", msg)
    end

    @testset "a grid needs an exogenous state that moves agents (HX-PARSE-GRID-UNMOVED)" begin
        e_block = "process: \"rouwenhorst_discretization(n = 7, ρ = 0.966, σ = 0.283)\""
        @assert occursin(e_block, ks_txt) "KrusellSmith-Tutorial.yaml no longer matches the surgery — update this test"
        # Productivity as two fixed types: every exogenous state is the identity.
        frozen = replace(ks_txt, e_block => "grid: \"[0.5, 1.5]\"\n        transition: \"[1.0 0.0; 0.0 1.0]\"\n        equilibrium_distribution: [0.5, 0.5]")
        @test _mec_id(() -> build_model_from_yaml(variant("frozen.yaml", frozen); skip_compilation = true)) ===
              Symbol("HX-PARSE-GRID-UNMOVED")
        # A stochastic matrix written out moves agents: accepted.
        moving = replace(ks_txt, e_block => "grid: \"[0.5, 1.5]\"\n        transition: \"[0.9 0.1; 0.1 0.9]\"")
        @test _mec_id(() -> build_model_from_yaml(variant("moving.yaml", moving); skip_compilation = true)) === :passed
        # No exogenous state at all: the productivity state removed.
        i = findfirst("      - description: \"Labor productivity\"", ks_txt)
        j = findfirst("    policies:", ks_txt)
        none = ks_txt[1:prevind(ks_txt, first(i))] * ks_txt[first(j):end]
        @test _mec_id(() -> build_model_from_yaml(variant("none.yaml", none); skip_compilation = true)) ===
              Symbol("HX-PARSE-GRID-UNMOVED")
        # The deterministic life cycle (a leaky age matrix, no income risk) passes,
        # and an agent with no grid (TANK) is not concerned.
        olg = read(joinpath(@__DIR__, "models", "olg", "OLG_3period.yaml"), String)
        @test _mec_id(() -> build_model_from_yaml(variant("olg.yaml", olg); skip_compilation = true)) === :passed
        tank = joinpath(@__DIR__, "..", "tutorials", "tank", "TANK-Tutorial.yaml")
        @test _mec_id(() -> build_model_from_yaml(tank; skip_compilation = true)) === :passed
    end

    @testset "the entry: section reads calls as the state fields do" begin
        olg_yaml = joinpath(@__DIR__, "models", "olg", "OLG_3period.yaml")
        txt = read(olg_yaml, String)
        @assert occursin("j: [1.0, 0.0, 0.0]", txt) "OLG_3period.yaml no longer matches the surgery — update this test"
        base = replace(txt, "j: [1.0, 0.0, 0.0]" => "j: [1.0, 0.0, 0.0]\n      mass: 0.5")
        sL = build_model_from_yaml(variant("olg_entry_lit.yaml", base); skip_compilation = true)
        # A vector from a call with an argument in parameters, mass from a call
        # with a keyword argument.
        calls = replace(base, "j: [1.0, 0.0, 0.0]" => "j: \"mec_vec3(1.0, 0.0, borrow_cons)\"",
                              "mass: 0.5" => "mass: \"mec_num(x = 0.5)\"")
        sF = build_model_from_yaml(variant("olg_entry_calls.yaml", calls); skip_compilation = true)
        @test sL.space.entry.source_indices == sF.space.entry.source_indices
        @test sL.space.entry.source_weights == sF.space.entry.source_weights
        pnt = NamedTuple()
        @test sL.space.entry.mass(pnt, pnt) == sF.space.entry.mass(pnt, pnt) == 0.5
        # The joint array from one call: entry at the bottom of the asset grid, age 1.
        joint = replace(txt, r"distribution:\n\s*j: \[1.0, 0.0, 0.0\]" => "distribution: \"mec_first(100, 3)\"")
        @assert joint != txt
        sJ = build_model_from_yaml(variant("olg_entry_joint.yaml", joint); skip_compilation = true)
        s0 = build_model_from_yaml(olg_yaml; skip_compilation = true)
        @test s0.space.entry.source_indices == sJ.space.entry.source_indices
        @test s0.space.entry.source_weights == sJ.space.entry.source_weights
        # A call to a function the file does not define.
        bad = replace(base, "j: [1.0, 0.0, 0.0]" => "j: \"no_such_entry(3)\"")
        @test _mec_id(() -> build_model_from_yaml(variant("olg_entry_bad.yaml", bad); skip_compilation = true)) in
              (Symbol("HX-PARSE-DIMFN-CALL"), Symbol("HX-PARSE-EXPR-FN"))
        # The wrong type returned: a number where a vector is needed.
        wrong = replace(base, "j: [1.0, 0.0, 0.0]" => "j: \"mec_num(x = 1.0)\"")
        @test _mec_id(() -> build_model_from_yaml(variant("olg_entry_wrong.yaml", wrong); skip_compilation = true)) ===
              Symbol("HX-PARSE-ENTRY")
    end

    @testset "keyword arguments: in the fields of a state only" begin
        scope = Helix._ExprScope(Set([:x, :n]), Set([:x]), Set([:f]), Set{Symbol}())
        ex = Meta.parse("f(n = 3)")
        @test _mec_id(() -> Helix._check_expr(ex, scope, "an equation")) === Symbol("HX-PARSE-EXPR-SYNTAX")
        @test _mec_id(() -> Helix._check_expr(ex, scope, "a grid"; kwcall = true)) === :passed
        @test _mec_id(() -> Helix._check_expr(Meta.parse("f(x; n = 3)"), scope, "a grid"; kwcall = true)) === :passed
        # The value of a keyword is still checked.
        @test _mec_id(() -> Helix._check_expr(Meta.parse("f(n = y)"), scope, "a grid"; kwcall = true)) ===
              Symbol("HX-PARSE-EXPR-UNKNOWN")
    end
end
