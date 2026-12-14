# a2_steady_state_checks.jl — what Helix says about a converged steady state
# that is not a solution of the model as written (students' final projects,
# 2026-12-09/10; LAUNCH.md section 3, step A2; Vasudeva, 2026-12-12).
#
# 1. An inverse that holds on one side only (`sqrt(x) = y` solved as `x = y^2`):
#    checked once, at the accepted steady state, on the cells that hold
#    households (HX-SS-INVERSE-INVALID). Not at every trial point: that stopped
#    a valid solve. On a variant of a student's file with the borrowing limit
#    at -0.6 the check stops the solve with 0.537% of the households at one
#    grid point; with the limit at 0 and at -0.2 the model solves
#    (bench/scratch_jbi/a2_2026-12-12/run_check.log; the file is not ours to
#    put in the repository, so the check is tested here on a stand-in for the
#    agent's block).
# 2. Households at the last point of a grid (HX-SS-GRID-TOP).
# 3. An equation left to Newton with two real roots: households on the root
#    where the term under the even power is negative (HX-SS-AGENT-ROOTS). Not a
#    warning at the build: it was printed on 12 of the 17 tutorial files.

@testset "A2: checks at the accepted steady state" begin

    @testset "the one-sided inverse, checked at the accepted point" begin
        n_a, n_e = 5, 2
        base = (c = fill(1.0, n_a, n_e), Va = fill(2.0, n_a, n_e))
        # A stand-in for the agent's block: with the switch on, the cells in
        # `neg` have a negative argument under the inverted root.
        function block(neg; throws = false)
            return function (value, x, model)
                log = Helix._HET_STRICT[]
                log === nothing && return base
                isempty(neg) || Helix._pow_checked(-1.0, 2, log, "`sqrt(λ) = c - a`, solved for `λ`")
                throws && throw(Helix.NaNInValueFunction())
                Va = copy(base.Va); for c in neg; Va[c] = NaN; end
                return (c = base.c, Va = Va)
            end
        end
        restored = Ref(0)
        spec(vf) = (; compiled_functions = (; value_fn = vf,
                        snapshot_egm_warmstart = () -> :snap,
                        restore_egm_warmstart! = s -> (s === :snap && (restored[] += 1))))
        check(vf, D) = Helix._ss_strict_inverse_check(spec(vf), spec(vf), base, Float64[],
                                                      base, D, "initial")
        D = fill(1 / (n_a * n_e), n_a * n_e)

        # No formula of this kind met a negative argument: nothing to report.
        @test check(block(Int[]), D) === nothing
        @test restored[] == 1                              # the warm start is put back

        # One cell of ten, with a tenth of the households: the solve stops.
        err = try check(block([3]), D); nothing catch e; e end
        @test err isa ErrorException
        @test occursin("HX-SS-INVERSE-INVALID", sprint(showerror, err))
        @test occursin("10.0% of households", sprint(showerror, err))
        @test occursin("at 1 grid point(s)", sprint(showerror, err))
        @test occursin("`sqrt(λ) = c - a`, solved for `λ`", sprint(showerror, err))
        @test restored[] == 2

        # The same cell with no household in it: not an error.
        D0 = copy(D); D0[3] = 0.0
        @test check(block([3]), D0) === nothing

        # The block cannot be solved at all with the condition enforced.
        @test_throws "on the whole grid" check(block([3]; throws = true), D)

        # Outside the check the switch is off.
        @test Helix._HET_STRICT[] === nothing
    end

    @testset "households at the last point of a grid" begin
        dims = ((; grid = collect(range(0.0, 100.0; length = 4))),)
        D = [0.5 0.2; 0.2 0.1; 0.0 0.0; 0.0 0.0]           # nobody at the last point
        @test_logs Helix._ss_top_of_grid_notice(vec(D), (:b,), dims, 2, "initial")
        D[4, 1] = 0.19 / 0.81                               # 19% of the households
        @test_logs (:warn, r"19\.0% of households are at the last point of the grid of `b`.*HX-SS-GRID-TOP"s) Helix._ss_top_of_grid_notice(
            vec(D), (:b,), dims, 2, "initial")
        # Two endogenous states: each grid is looked at on its own.
        dims2 = ((; grid = [0.0, 1.0]), (; grid = [0.0, 1.0, 2.0]))
        D2 = zeros(2, 3, 2); D2[1, 1, 1] = 0.9; D2[1, 3, 2] = 0.1
        @test_logs (:warn, r"of the grid of `a`.*HX-SS-GRID-TOP"s) Helix._ss_top_of_grid_notice(
            vec(D2), (:b, :a), dims2, 2, "initial")
    end

    @testset "an equation with two real roots, left to Newton" begin
        @test Helix._in_even_power(:(λ - (c - a) ^ -2), :c)
        @test Helix._in_even_power(:(λ - (c - a) ^ 2.0), :c)
        @test !Helix._in_even_power(:(λ - (c - a) ^ -2), :λ)
        @test !Helix._in_even_power(:(λ - (c - a) ^ -3), :c)
        @test !Helix._in_even_power(:(λ - (c - a) ^ -1.5), :c)
        @test !Helix._in_even_power(:(λ - c ^ γ), :c)       # an exponent that is not a number
        # The note is written to the compile's log, which the plan cache keeps.
        sink = String[]
        Base.ScopedValues.with(Helix._EGM_LOG_SINK => sink) do
            Helix._note_two_roots!(["λ = (c - cbar)^(-γ)"], [:c], Dict{Symbol,Any}(:γ => 2.0, :cbar => 0.05),
                                   Helix._normalize_egm_ast, [:a], [:Va])
            Helix._note_two_roots!(["λ = (c - cbar)^(-γ)"], [:c], Dict{Symbol,Any}(:γ => 1.5, :cbar => 0.05),
                                   Helix._normalize_egm_ast, [:a], [:Va])
            # The unknown also outside the even power (the two-asset adjustment
            # cost: a square beside `sign` and a denominator): the point with the
            # term's sign reversed is not a second root, and nothing is noted.
            Helix._note_two_roots!(["λ = (d - k)^2 / (k + 0.25) + sign(d - k)"], [:k], Dict{Symbol,Any}(),
                                   Helix._normalize_egm_ast, [:a], [:Va])
        end
        @test Helix._sym_only_inside(:(λ - (c - a) ^ -2), :c, :(c - a))
        @test !Helix._sym_only_inside(:(λ - (c - a) ^ -2 + c), :c, :(c - a))
        @test length(sink) == 1 && startswith(sink[1], Helix._TWO_ROOTS_TAG)
        @test occursin("solved for `c`", sink[1])
        term, eq = split(last(split(sink[1], Helix._TWO_ROOTS_TAG)), Helix._TWO_ROOTS_SEP)
        @test Meta.parse(term) == :(c - 0.05)

        # At the accepted steady state: the households where the term is negative.
        dims = ((; grid = [0.0, 1.0, 2.0]),)
        asm  = (; endog_dims = dims, endog_dim_keys = (:a,), n_exog = 2)
        spec(terms) = (; compiled_functions = (; even_power_terms = terms),
                         exog_grids = (; e = [0.5, 1.5]))
        res  = (c = [0.04 0.2; 0.3 0.4; 0.5 0.6], a = zeros(3, 2))
        D    = fill(1 / 6, 6)
        note(terms) = Helix._ss_even_power_notice(spec(terms), res, (; w = 1.0), (; cbar = 0.05),
                                                  vec(D), asm, "initial")
        @test_logs (:warn, r"16\.7% of households.*`c - 0.05` is negative at 1 grid point.*HX-SS-AGENT-ROOTS"s) note(
            [(String(term), String(eq))])
        # The state at the beginning of the period, an exogenous state, an
        # aggregate and a parameter are read at each grid point.
        # (a(-1), e) ∈ {0, 1, 2} × {0.5, 1.5}: negative at (0, 0.5), (1, 0.5), (0, 1.5).
        @test_logs (:warn, r"50\.0% of households.*negative at 3 grid.*HX-SS-AGENT-ROOTS"s) note(
            [("(_egm_a_prev + e * w) - (cbar + 1.6)", "`eq`, solved for `c`")])
        # Positive everywhere (every model with CRRA utility and an even γ): silent.
        @test_logs note([("c", "`eq`, solved for `n`")])
        # A term that holds a multiplier cannot be evaluated: not looked at.
        @test_logs note([("c - λ", "`eq`, solved for `c`")])
        @test_logs note(Tuple{String,String}[])
    end
end
