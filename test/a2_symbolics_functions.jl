# a2_symbolics_functions.jl — the functions Symbolics writes in an answer
# (students' final projects, 2026-12-09/10; LAUNCH.md section 3, step A2).
#
# Symbolics isolates a variable with functions of its own: `slog` for the
# inverse of `exp`, `square` for the inverse of `sqrt`. The transition stopped
# with "unsupported function :slog" (HX-TR-EXPAND-EXPR), and the compile of an
# agent called `square` on a grid matrix, which throws. Every answer now passes
# through `_plain_symbolics_answer` (src/EquationAnalysis.jl). An aggregate
# equation is not solved for a variable when the answer is a square: that
# answer holds only where its argument is not negative.

using Symbolics

@testset "A2: the functions Symbolics writes in an answer" begin
    Symbolics.@variables x y a

    answer(eq, v) = Symbolics.toexpr(only(Symbolics.symbolic_solve(eq.lhs - eq.rhs, v)))
    heads(ex) = ex isa Expr ?
        vcat(ex.head === :call ? Any[ex.args[1]] : Any[], (heads(a) for a in ex.args)...) : Any[]

    @testset "the rewrite" begin
        # exp(x) = y  →  x = slog(y)
        raw = answer(exp(x) ~ y, x)
        @test Symbolics.slog in heads(raw)                # Symbolics still writes it
        @test Helix._plain_symbolics_answer(raw) == :(log(y))

        # a^x = y  →  x = slog(y) / slog(a)
        @test Helix._plain_symbolics_answer(answer(a^x ~ y, x)) == :(log(y) / log(a))

        # sqrt(x) = y  →  x = square(y)
        raw = answer(sqrt(x) ~ y, x)
        @test Symbolics.square in heads(raw)
        # The answer holds only where y ≥ 0: refused (the equation is then solved
        # numerically, as written), or guarded in an agent's block.
        @test Helix._plain_symbolics_answer(raw) === nothing
        @test Helix._plain_symbolics_answer(raw; square = :checked, label = "eq") ==
              :(_pow_checked(y, 2, __hetstrict__, "eq"))

        # Function objects become names: no head of the result is a function.
        ex = Helix._plain_symbolics_answer(answer(exp(2x + a) ~ y, x))
        @test all(h -> h isa Symbol, heads(ex))

        # Not an answer in the real numbers: refused.
        @test Helix._plain_symbolics_answer(Expr(:call, complex, -1)) === nothing
        @test Helix._plain_symbolics_answer(Expr(:call, +, :y, 2im)) === nothing
        @test Helix._plain_symbolics_answer(Expr(:call, Symbolics.acosbypi, :y)) === nothing

        # Heads that are not function objects are left alone.
        @test Helix._plain_symbolics_answer(:(K(-1) + f(y))) == :(K(-1) + f(y))
    end

    @testset "an aggregate equation: the isolation is plain Julia" begin
        # The student's equation: 1/q = R + ψ*(exp(D - d_bar) - 1), solved for D.
        r = Helix._qr_extract_rhs("1/q = R + ψ*(exp(D - d_bar) - 1)", :D)
        @test r !== nothing
        if r !== nothing
            @test !occursin("slog", r)
            q, R, ψ, d_bar = 0.97, 1.01, 0.3, 0.5
            Dval = Core.eval(Module(), :(let q = $q, R = $R, ψ = $ψ, d_bar = $d_bar; $(Meta.parse(r)) end))
            @test 1 / q ≈ R + ψ * (exp(Dval - d_bar) - 1)
        end
        # sqrt(X) = A - B: X = (A - B)^2 holds only where A ≥ B, so X is not
        # isolated from this equation; A and B are.
        @test Helix._qr_extract_rhs("sqrt(X) = A - B", :X) === nothing
        @test Helix._try_extract_rhs("sqrt(X) = A - B", :X) === nothing
        @test Helix._try_extract_rhs("sqrt(X) = A - B", :X; ss_mode = true) === nothing
        rA = Helix._qr_extract_rhs("sqrt(X) = A - B", :A)
        @test rA !== nothing
        rA === nothing || @test Core.eval(Module(), :(let X = 9.0, B = 1.5; $(Meta.parse(rA)) end)) ≈ 4.5
    end

    @testset "an agent's block: Symbolics' functions are broadcast" begin
        xs = Dict(:y => 1); θf = Dict{Symbol,Symbol}()
        code = Helix._transform_egm_expr(
            Helix._plain_symbolics_answer(answer(sqrt(x) ~ y, x); square = :checked,
                                          label = "`sqrt(x) = y`, solved for `x`"), xs, θf)
        f = Core.eval(Helix, :((x, θ) -> $code))
        M = [1.0 2.0 3.0; -1.0 0.5 4.0]                   # not square: a matrix product throws
        # In every solve the switch is off, and the formula is the plain square.
        @test Base.invokelatest(f, [M], (; __strict__ = nothing)) == M .^ 2
        # In the pass at the accepted steady state it is on: the cell where the
        # inverted square root has a negative argument is not a number, and the
        # equation is recorded.
        log = Helix.StrictInverseLog()
        out = Base.invokelatest(f, [M], (; __strict__ = log))
        @test isnan(out[2, 1]) && count(isnan, out) == 1
        @test out[1, 2] == 4.0
        @test collect(log.eqs) == ["`sqrt(x) = y`, solved for `x`"]

        code = Helix._transform_egm_expr(
            Helix._plain_symbolics_answer(answer(exp(x) ~ y, x)), xs, θf)
        g = Core.eval(Helix, :((x, θ) -> $code))
        @test Base.invokelatest(g, [abs.(M)], (;)) ≈ Base.log.(abs.(M))
    end

    @testset "Helix's own inversion of a power" begin
        # x^(1/2) = y and x^(-1/2) = y hold only where y ≥ 0: checked.
        for p in (0.5, -0.5, 0.25)
            ex = Helix._try_extract_power_form(:(x ^ $p), :x, :y; label = "eq")
            @test ex == Expr(:call, :_pow_checked, :y, 1 / p, :__hetstrict__, "eq")
        end
        ex = Helix._try_extract_power_form(:(a * x ^ 0.5), :x, :y; label = "eq")
        @test ex == Expr(:call, :_pow_checked, :(y / a), 2.0, :__hetstrict__, "eq")
        # A whole-number power, or one whose inverse is not a whole number, is
        # inverted as before: its result is a power that Julia itself refuses
        # for a negative base where it has no real value.
        @test Helix._try_extract_power_form(:(x ^ -2.0), :x, :y) == :(y ^ -0.5)
        @test Helix._try_extract_power_form(:(x ^ 1.5), :x, :y) == :(y ^ $(1 / 1.5))
        @test Helix._pow_checked(-3.0, 2.0, nothing, "eq") == 9.0
        l = Helix.StrictInverseLog()
        @test isnan(Helix._pow_checked(-3.0, 2.0, l, "eq")) && Helix._pow_checked(3.0, 2.0, l, "eq") == 9.0
        @test Helix._checked_inverse_label(["_egm_b_next + c = R * _egm_b_prev + _egm_EVb"], :λ) ==
              "`b + c = R * b(-1) + Vb(+1)`, solved for `λ`"
    end
end
