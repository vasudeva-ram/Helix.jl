# a2_messages.jl — the messages reworded for the faults that the students'
# final projects found (LAUNCH.md section 3, step A2, part 2; 0.1.1). What is
# asserted is what a message must and must not say; its wording is Vasudeva's.

@testset "A2 messages" begin
    olg_yaml = joinpath(@__DIR__, "..", "tutorials", "olg", "OLG-Tutorial.yaml")
    txt   = read(olg_yaml, String)
    lines = split(txt, '\n')
    dir   = mktempdir()

    @testset "a YAML syntax error is Helix's message, with the line" begin
        # Two keys on one line, as in the student's file.
        i = findfirst(l -> startswith(l, "name:"), lines)
        bad = copy(lines); bad[i] = bad[i] * "  other: \"x\""
        f = joinpath(dir, "two_keys.yaml"); write(f, join(bad, '\n'))
        err = try build_model_from_yaml(f; skip_compilation = true); nothing catch e; e end
        @test err isa ErrorException
        msg = sprint(showerror, err)
        @test occursin("HX-PARSE-YAML-SYNTAX", msg)
        @test occursin("line $i,", msg)
        @test !occursin("ScalarToken", msg) && !occursin("ParserError", msg)
        @test !occursin('{', msg)

        r = check_model(f)
        @test !r.ok && r.id == "HX-PARSE-YAML-SYNTAX"
        @test occursin("line $i,", r.message)
        @test !isempty(r.todo)

        # A tab in the indentation stops YAML.jl's scanner, not its parser.
        j = findfirst(l -> startswith(l, "  "), lines)
        bad = copy(lines); bad[j] = "\t" * lstrip(bad[j])
        g = joinpath(dir, "tab.yaml"); write(g, join(bad, '\n'))
        @test_throws "HX-PARSE-YAML-SYNTAX" build_model_from_yaml(g; skip_compilation = true)

        # The text form, which the server's check of the form reads.
        @test_throws "HX-PARSE-YAML-SYNTAX" Helix._yaml_load("a: 1  b: 2\n")
        @test Helix._yaml_load("a: 1\nb: 2\n") == Dict("a" => 1, "b" => 2)
    end

    @testset "the reduction's fallback gives the counts, not ModelingToolkit's guess" begin
        MTK = Helix.ModelingToolkit
        e = MTK.ExtraVariablesSystemException(
            "The system is unbalanced. There are 21 highest order derivative variables and 20 equations.\n" *
            "More variables than equations, here are the potential extra variable(s):\n C")
        why = Helix._reduce_fallback_reason(e)
        @test occursin("21", why) && occursin("20", why)
        @test !occursin("potential", why) && !occursin("heuristic", why) && !occursin(" C", why)
        e2 = MTK.ExtraEquationsSystemException(
            "The system is unbalanced. There are 3 highest order derivative variables and 4 equations.\n" *
            "More equations than variables, here are the potential extra equation(s):\n 0 ~ x")
        why2 = Helix._reduce_fallback_reason(e2)
        @test occursin("3", why2) && occursin("4", why2) && !occursin("0 ~ x", why2)
        # Any other error is printed as it is.
        @test occursin("boom", Helix._reduce_fallback_reason(ErrorException("boom")))
        @test !occursin('{', helix_msg(:HX_SS_REDUCE_FALLBACK; err = why))
    end

    @testset "HX-SS-TALL-DROP: one equation and several" begin
        one  = helix_msg(:HX_SS_TALL_DROP; eq = :one, be = :one, them = :one, hold = :one,
                         list = Helix._and_list([3]), kept = 16, unk = 16)
        many = helix_msg(:HX_SS_TALL_DROP; eq = :many, be = :many, them = :many, hold = :many,
                         list = Helix._and_list([3, 12, 24]), kept = 16, unk = 16)
        @test occursin("Equation 3 is set aside", one)
        @test occursin("Equations 3, 12, and 24 are set aside", many)
        @test occursin("16 equations for 16 unknowns", one)
        for m in (one, many)
            @test !occursin('{', m) && !occursin("(s)", m) && !occursin('[', replace(m, "[HX-SS-TALL-DROP]" => ""))
        end
        @test Helix._and_list([3, 12]) == "3 and 12"
    end

    @testset "a name that Σ cannot read: the message says what Σ reads" begin
        err = try
            Helix._compile_het_aux_expr("e*λ", Set([:c, :a]), Set([:e]), Set([:β]))
            nothing
        catch e; e end
        msg = sprint(showerror, err)
        @test occursin("HX-BUILD-UNKNOWN-SYMBOL", msg)
        @test occursin("`λ`", msg) && occursin("policies", msg) && occursin("multiplier", msg)
        @test !occursin("Declare it in the YAML", msg)
        @test !occursin('{', msg)
        # The aggregate equations keep their own advice.
        agg = helix_msg(:HX_BUILD_UNKNOWN_SYMBOL; where = :aggregate, advice = :aggregate, sym = :Zz)
        @test occursin("Declare it in the YAML", agg) && !occursin('{', agg)
    end

    @testset "messages that named old keys" begin
        m = helix_msg(:HX_TR_EXOG_NOSEQ; key = :Z)
        @test !occursin("seq_function", m) && occursin("path:", m)
        todo = join(Helix.registry_entry(:HX_TR_NOCONV)["do"], " ")
        @test occursin("solve_transition(spec, solved; max_iter", todo)
        @test !occursin("continues from this path", todo)
    end

    @testset "Ctrl+C ends a call with one line and returns nothing" begin
        @test Helix._is_cancelled(InterruptException())
        out = mktemp() do path, io
            r = redirect_stdout(io) do
                Helix._stop_on_interrupt(() -> throw(InterruptException()))
            end
            @test r === nothing
            flush(io); read(path, String)
        end
        @test occursin("stopped", out) && count(==('\n'), out) <= 2
        @test Helix._stop_on_interrupt(() -> 7) == 7
        # The catches around the symbolic calls let a stop through.
        @test_throws InterruptException (try throw(InterruptException()) catch e; Helix._record_symbolic_failure!("site", "what", e) end)
        @test_throws InterruptException (try throw(InterruptException()) catch e; Helix._pass_stop(e) end)
        @test (try error("boom") catch e; Helix._pass_stop(e) end) === nothing
        # SymbolicUtils replaces an error inside a rule by its own: the stop
        # is found in the chain of exceptions.
        replaced = try
            try
                try throw(InterruptException()) catch; error("a rule failed") end
            catch e
                Helix._pass_stop(e); :swallowed
            end
        catch e2; e2 end
        @test replaced isa InterruptException
        # A stop asked by the server, and any other error, pass through.
        @test_throws Helix.SolveCancelled Helix._stop_on_interrupt(() -> throw(Helix.SolveCancelled()))
        @test_throws ErrorException Helix._stop_on_interrupt(() -> error("boom"))
    end

    @testset "perturbation: the accuracy of the linear solves is in the diagnostics" begin
        rbc = joinpath(@__DIR__, "..", "tutorials", "rbc", "RBC-Tutorial.yaml")
        solved = solve_model(build_model(rbc))
        d = solved.diagnostics
        @test solved.method === :perturbation
        @test 0.0 <= d.linear_solve_residual < 1e-8
        @test d.residual_norm_joint > 1e-6      # the size of the shock, not an accuracy
    end
end
