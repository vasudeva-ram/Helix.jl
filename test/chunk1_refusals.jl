# chunk1_refusals.jl — LAUNCH.md v4, chunk 1 (2026-11-29): a model file that Helix
# used to read wrongly without a word, or that ended in a raw Julia error, now
# stops with a Helix message. Each case is the Krusell–Smith tutorial with one
# change, and each must stop in the parse, before the household compile.
#
#   (a) the default of `method:` is perturbation;
#   (b) an unknown key in a shared section (HX-PARSE-SCHEMA-KEY);
#   (c) a constraint written with `<=` or `≤` (HX-PARSE-CONSTRAINT-UPPER);
#   (d) a variable named as a computational parameter (HX-PARSE-RESERVED-NAME);
#   (e) the fields of a built-in grid or process (HX-PARSE-DIM-FIELD), and a
#       parameter name in one of them;
#   (f) an `entry:` section in a block with no leaky state, whatever its `growth`;
#   (g) an error inside the steady-state residual that no trial point can cause
#       (HX-SS-RESIDUAL-THREW) against one that a trial point can;
#   (h) a singular or non-finite steady-state Jacobian on the perturbation path
#       (HX-TR-PERT-SINGULAR: a singular Jacobian always stops the solve);
#   (i) after a failed search, the unknowns it was solving for
#       (HX-SS-NOCONV-UNKNOWNS);
#   (j) the caches: the Stage 3 cache keeps finite solutions only, each
#       steady-state result holds its own household snapshot, and `use` carries
#       it for a model with one steady state.

error_in_task() = abs([1.0 2.0])   # a MethodError, thrown inside a task

@testset "Chunk 1 — refusals and messages" begin
    ks  = joinpath(@__DIR__, "..", "tutorials", "krusell_smith", "KrusellSmith-Tutorial.yaml")
    src = read(ks, String)
    dir = dirname(ks)

    # Build a changed copy; `pairs` are literal replacements that must each apply.
    function variant(f, pairs::Pair...)
        text = src
        for (a, b) in pairs
            occursin(a, text) || error("chunk1_refusals: anchor not found: $a")
            text = replace(text, a => b; count = 1)
        end
        path = joinpath(dir, "_chunk1_tmp_$(rand(UInt32)).yaml")
        write(path, text)
        try
            f(path)
        finally
            rm(path; force = true)
        end
    end
    parse_only(path) = build_model_from_yaml(path; skip_compilation = true)

    @testset "(a) the default method is perturbation" begin
        variant("  method: \"perturbation\"\n" => "") do path
            @test parse_only(path).method === :perturbation
        end
        variant("method: \"perturbation\"" => "method: \"perfect_foresight\"") do path
            @test parse_only(path).method === :perfect_foresight
        end
    end

    @testset "(b) unknown keys" begin
        for change in ("      guesses:\n" => "      guesess:\n",
                       "  solver: \"gmres\"" => "  slover: \"gmres\"",
                       "      value: 0.33" => "      valeu: 0.33",
                       "    initial:\n" => "    intial:\n",
                       "      value: 150" => "      value: 150\n      note: \"x\"",
                       "name: \"Krusell" => "title: \"x\"\nname: \"Krusell")
            variant(change) do path
                @test_throws "HX-PARSE-SCHEMA-KEY" parse_only(path)
            end
        end
        # a computational parameter that does not exist
        variant("    - param: \"ε\"" => "    - param: \"tol\"") do path
            @test_throws "not a computational parameter" parse_only(path)
        end
        # `dx` is no longer one (2026-12-03); it stays a reserved name, (d) below
        variant("    - param: \"ε\"" => "    - param: \"dx\"") do path
            @test_throws "sets `dx`, which is not a computational parameter" parse_only(path)
        end
    end

    @testset "(c) a constraint written with <=" begin
        for bad in ("a <= 0", "a ≤ 0", "0 <= a")
            variant("expression: \"a >= 0\"" => "expression: \"$bad\"") do path
                @test_throws "HX-PARSE-CONSTRAINT-UPPER" build_model_from_yaml(path)
            end
        end
    end

    @testset "(d) a variable named as a computational parameter" begin
        # the wage `w` renamed to `T` in its four places
        renamed = replace(src, r"(?<![A-Za-z0-9_#])w(?![A-Za-z0-9_])" => "T")
        @test renamed != src
        path = joinpath(dir, "_chunk1_tmp_$(rand(UInt32)).yaml")
        write(path, renamed)
        try
            @test_throws "HX-PARSE-RESERVED-NAME" parse_only(path)
        finally
            rm(path; force = true)
        end
        for nm in ("T", "ε", "dx", "n_v")
            @test_throws "HX-PARSE-RESERVED-NAME" Helix._check_reserved_names(Dict{Any,Any}(
                "aggregate_block" => Dict{Any,Any}("endogenous_vars" =>
                    Any[Dict{Any,Any}("variable" => nm)])))
            @test_throws "HX-PARSE-RESERVED-NAME" Helix._check_reserved_names(Dict{Any,Any}(
                "heterogeneous_blocks" => Any[Dict{Any,Any}("state_spec" =>
                    Any[Dict{Any,Any}("state" => "$nm(-1)")])]))
        end
        # a parameter may carry the name
        @test Helix._check_reserved_names(Dict{Any,Any}(
            "parameters" => Any[Dict{Any,Any}("param" => "ε", "value" => 11)])) === nothing
    end

    @testset "(e) the fields of a built-in" begin
        pc = Dict{Symbol,Float64}(:a_lo => 0.5, :s2 => 0.04)
        # The fields of a call, read (`_parse_field_call`) and checked (`_builtin_fields`).
        fields(text, builtin, owner) =
            Helix._builtin_fields(Helix._parse_field_call(text, "State '$owner', `grid:`", pc),
                                  builtin, "State '$owner'")
        f  = fields("double_exponential(n = 5, grid_min = a_lo, grid_max = 400*a_lo)",
                    "double_exponential", "a")
        @test f isa Dict{Symbol,Any}
        @test f[:grid_min] == 0.5 && f[:grid_max] == 200.0 && f[:n] == 5
        f  = fields("rouwenhorst_discretization(n = 3, ρ = 0.9, σ = sqrt(s2))",
                    "rouwenhorst_discretization", "e")
        @test f[:σ] ≈ 0.2 && f[:ρ] == 0.9
        # a name that is not a parameter with a value: refused where the call is read
        @test_throws "HX-PARSE-DIMFN-CALL" fields(
            "double_exponential(n = 5, grid_min = nope, grid_max = 1.0)", "double_exponential", "a")
        @test_throws "the argument uses `nope`" fields(
            "double_exponential(n = 5, grid_min = nope, grid_max = 1.0)", "double_exponential", "a")
        @test_throws "HX-PARSE-DIM-FIELD" fields(
            "double_exponential(n = 5, grid_min = 0.0, grid_maxx = 1.0)", "double_exponential", "a")
        @test_throws "HX-PARSE-DIM-FIELD" fields(
            "double_exponential(n = 5, grid_min = 0.0)", "double_exponential", "a")
        @test_throws "HX-PARSE-DIM-N" fields(
            "double_exponential(grid_min = 0.0, grid_max = 1.0)", "double_exponential", "a")
        # an argument without its name
        @test_throws "HX-PARSE-DIM-FIELD" fields(
            "double_exponential(5, grid_min = 0.0, grid_max = 1.0)", "double_exponential", "a")

        # In a model file: the grid from a parameter equals the grid from the number.
        base = parse_only(ks)
        variant("grid_max = 200.0)" => "grid_max = a_top)",
                "    - param: \"δ\"" =>
                "    - param: \"a_top\"\n      value: 200.0\n    - param: \"δ\"") do path
            @test parse_only(path).heterogeneity.a.grid == base.heterogeneity.a.grid
        end
        variant("grid_max = 200.0)" => "grid_max = rk)") do path   # a variable
            @test_throws "HX-PARSE-DIMFN-CALL" parse_only(path)
        end
        variant("ρ = 0.966" => "rho = 0.966") do path
            @test_throws "HX-PARSE-DIM-FIELD" parse_only(path)
        end
    end

    @testset "(f) an entry section where no agent leaves" begin
        for g in ("1", "1.02")
            variant("    policies:\n" => "    entry:\n      growth: $g\n    policies:\n") do path
                @test_throws "no state has a transition matrix with a row that sums to less than one" parse_only(path)
            end
        end
    end

    @testset "(g) an error inside the steady-state residual" begin
        classify(e) = try throw(e) catch err; Helix._ss_bad_point!(err) end
        # a bad trial point: the penalty applies
        @test classify(DomainError(-1.0, "log")) === nothing
        @test classify(Helix.NaNInValueFunction()) === nothing
        @test classify(LinearAlgebra.SingularException(1)) === nothing
        @test classify(ErrorException("x")) === nothing
        # an error that no trial point can cause
        for e in (MethodError(abs, ([1.0 2.0],)), UndefVarError(:q), KeyError(:q),
                  FieldError(typeof((; a = 1)), :T))
            @test_throws Helix.SSResidualError classify(e)
            @test_throws "HX-SS-RESIDUAL-THREW" classify(e)
        end
        # ... also when a task wraps it, and it passes an outer catch unchanged
        wrapped = try fetch(Threads.@spawn error_in_task()) catch err; err end
        @test wrapped isa TaskFailedException
        @test_throws Helix.SSResidualError classify(wrapped)
        inner = try classify(UndefVarError(:q)) catch err; err end
        @test_throws Helix.SSResidualError classify(inner)
        # a stop is still a stop
        @test_throws Helix.SolveCancelled classify(Helix.SolveCancelled())
    end

    @testset "(i) a failed search names its unknowns" begin
        # The RBC tutorial with bounds that exclude the steady state.
        rbc_dir = joinpath(@__DIR__, "..", "tutorials", "rbc")
        text = read(joinpath(rbc_dir, "RBC-Tutorial.yaml"), String)
        for (a, b) in ("K: 7.5, (0.0, Inf)" => "K: 25.0, (20.0, 30.0)",
                       "K̃: 7.5, (0.0, Inf)" => "K̃: 25.0, (20.0, 30.0)",
                       "C: 1.3, (0.0, Inf)" => "C: 5.0, (4.0, 6.0)",
                       "rk: 0.085, (0.0, 1.0)" => "rk: 0.5, (0.4, 1.0)")
            @assert occursin(a, text)
            text = replace(text, a => b; count = 1)
        end
        path = joinpath(rbc_dir, "_chunk1_tmp_$(rand(UInt32)).yaml")
        write(path, text)
        try
            spec = build_model(path)
            @test_logs (:warn, r"HX-SS-NOCONV\b"s) (:warn,
                r"solving for 1 unknown: `K̃`\. The search ended on a bound of `K̃`.*HX-SS-NOCONV-UNKNOWNS"s) match_mode = :any get_steady_state(spec)
        finally
            rm(path; force = true)
            rm(replace(path, ".yaml" => ".helix.log"); force = true)
        end
        # every combination of the three optional sentences renders
        for ng in (:some, :none), nb in (:some, :none), ab in (:some, :none)
            msg = Helix.helix_msg(:HX_SS_NOCONV_UNKNOWNS; label = "initial", n = 2, pl = "s",
                                  names = "`K`, `w`", noguess = ng, noguess_names = "`w`",
                                  nobounds = nb, nobounds_names = "`K`",
                                  atbound = ab, atbound_names = "`K`")
            @test !occursin(r"\{\w+\}", msg)
            @test occursin("No guess is given for `w`", msg) == (ng === :some)
        end
    end

    @testset "(j) the caches: nothing carries over" begin
        # The Stage 3 cache keeps a solution only when every entry is finite.
        good  = Matrix{Float64}[[1.0 2.0; 3.0 4.0]]
        cache = Ref{Any}(good)
        Helix._store_stage3_cache!(cache, Matrix{Float64}[[1.0 NaN; 3.0 4.0]])
        @test cache[] === good
        Helix._store_stage3_cache!(cache, Matrix{Float64}[[1.0 Inf; 3.0 4.0]])
        @test cache[] === good
        newer = Matrix{Float64}[[5.0 6.0; 7.0 8.0]]
        Helix._store_stage3_cache!(cache, newer)
        @test cache[] == newer

        # Each steady-state result holds its own household snapshot.
        spec = build_model(ks)
        ssA  = get_steady_state(spec)
        slotA = ssA.model.compiled_functions.ss_warmstart
        snapA = slotA[]
        @test snapA !== nothing
        @test slotA !== spec.compiled_functions.ss_warmstart        # a slot of its own
        ssB  = get_steady_state(spec)                                # a second call on the same spec
        @test ssB.model.compiled_functions.ss_warmstart !== slotA
        @test slotA[] === snapA                                      # the first result's is untouched
        @test ssB.model.compiled_functions.ss_warmstart[] == snapA   # same model, same steady state
        # A call starts by clearing the slot of the spec: a search that fails
        # must not leave an earlier call's snapshot behind.
        spec.compiled_functions.ss_warmstart[] = :stale
        ssC = get_steady_state(spec)
        @test ssC.model.compiled_functions.ss_warmstart[] == snapA
        @test Helix._restore_ss_warmstart!(ssA.model)

        # A model with one steady state hands the snapshot to `use` under `initial`.
        pl = Helix._use_payloads(ssA)
        @test pl.initial.egm === snapA && pl.ending.egm === snapA
        store = joinpath(mktempdir(), "ks_ss")
        save_steady_state(ssA, store)
        ssU = get_steady_state(spec; use = ssA)
        @test ssU.diagnostics.initial.converged
        # The verification starts from the snapshot, so the state it leaves is the
        # snapshot up to one more household solve at the same point.
        flat(sn) = reduce(vcat, [vec(m) for st in sn if st !== nothing for m in st])
        snapU = ssU.model.compiled_functions.ss_warmstart[]
        @test maximum(abs.(flat(snapU) .- flat(snapA))) < 1e-8
    end

    @testset "(h) a singular Jacobian on the perturbation path" begin
        sing = sparse([1.0 2.0; 2.0 4.0])
        @test Helix._pert_factorize(sing) === nothing
        @test Helix._pert_factorize(sparse([2.0 1.0; 1.0 3.0])) !== nothing
        @test_throws "HX-TR-PERT-SINGULAR" Helix._pert_factorize(sparse([1.0 NaN; 2.0 4.0]))
        # singular: the solve stops whether or not the system is consistent,
        # with the same message (2026-12-16; before, a consistent system got a
        # QR step and a warning)
        b  = [1.0, 2.0]
        @test_throws "not determined" Helix._checked_backsolve(
            nothing, sing, b, Ref{Any}(nothing), :Z)
        @test_throws "not determined" Helix._checked_backsolve(
            nothing, sing, [1.0, 0.0], Ref{Any}(nothing), :Z)
        # a sound factorization is used as before
        A  = sparse([2.0 1.0; 1.0 3.0])
        dx = Helix._checked_backsolve(Helix._pert_factorize(A), A, b, Ref{Any}(nothing), :Z)
        @test A * dx ≈ -b
        # a failed LU check on a Jacobian that is singular to rounding: the
        # response is not determined, and no QR step is returned (2026-12-16)
        near = sparse([1.0 1.0; 1.0 1.0 + 1e-15])
        wrong_lu = Helix._pert_factorize(sparse([1.0 0.0; 0.0 1.0]))   # fails the check on `near`
        @test Helix._cond_lower_bound(qr(near), near) > Helix._PERT_SINGULAR_COND
        @test_throws "not determined" Helix._checked_backsolve(
            wrong_lu, near, [1.0, 1.0], Ref{Any}(nothing), :Z)
        # a failed LU check on a well-conditioned Jacobian: the QR step, with the advisory
        @test Helix._cond_lower_bound(qr(A), A) < 1e3
        dx = @test_logs (:warn,) match_mode = :any Helix._checked_backsolve(
            wrong_lu, A, b, Ref{Any}(nothing), :Z)
        @test A * dx ≈ -b
    end
end
