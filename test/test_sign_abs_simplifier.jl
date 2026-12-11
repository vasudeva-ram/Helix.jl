# test/test_sign_abs_simplifier.jl — Piece A: AST simplifier for
# `sign(u)·abs(u)^n` and `abs(u)^n` with concrete integer `n`.
#
# Run standalone:
#   julia --project=. test/test_sign_abs_simplifier.jl
# (or `using Helix; include("test/test_sign_abs_simplifier.jl")`)

using Test
using Helix

const _simplify = Helix._simplify_sign_abs_int_pow
const _full     = Helix._full_param_simplify

# Substitute a numeric value into a free symbol then `eval` at module scope.
function _eval_with(expr, sym::Symbol, val::Real)
    return eval(Helix._subst_params(expr, Dict{Symbol,Any}(sym => val)))
end

@testset "Piece A — sign/abs integer-pow AST simplifier" begin

    # ── AST-level rewrite rules ─────────────────────────────────────────────
    @testset "rule: sign(u)·abs(u)^n, n odd positive int → u^n" begin
        @test _simplify(:(sign(d) * abs(d)^3)) == :(d^3)
        @test _simplify(:(sign(d) * abs(d)^5)) == :(d^5)
        # n=1 odd: rewrite to u^1 (later constant-fold collapses to u)
        @test _simplify(:(sign(d) * abs(d)^1)) == :(d^1)
    end

    @testset "rule: sign(u)·abs(u)^n, n even positive int → u·abs(u)^(n-1)" begin
        @test _simplify(:(sign(d) * abs(d)^2)) == :(d * abs(d)^1)
        @test _simplify(:(sign(d) * abs(d)^4)) == :(d * abs(d)^3)
    end

    @testset "rule: abs(u)^n bare, n even positive int → u^n" begin
        @test _simplify(:(abs(d)^2)) == :(d^2)
        @test _simplify(:(abs(d)^4)) == :(d^4)
    end

    @testset "rule: abs(u)^n bare, n odd positive int → unchanged" begin
        @test _simplify(:(abs(d)^1)) == :(abs(d)^1)
        @test _simplify(:(abs(d)^3)) == :(abs(d)^3)
        @test _simplify(:(abs(d)^5)) == :(abs(d)^5)
    end

    # ── No-op cases (non-integer / non-positive / symbolic exponent) ────────
    @testset "no-op: symbolic exponent" begin
        e = :(sign(d) * abs(d)^q)
        @test _simplify(e) == e
        e2 = :(abs(d)^χ2)
        @test _simplify(e2) == e2
    end

    @testset "no-op: fractional exponent" begin
        e = :(abs(d)^2.5)
        @test _simplify(e) == e
        e2 = :(sign(d) * abs(d)^1.5)
        @test _simplify(e2) == e2
    end

    @testset "no-op: negative integer exponent" begin
        e = :(abs(d)^-2)
        @test _simplify(e) == e
        e2 = :(sign(d) * abs(d)^-3)
        @test _simplify(e2) == e2
    end

    @testset "no-op: sign-abs mismatch on base symbol" begin
        # sign(d) paired with abs(e)^2 → no rewrite (bases differ); the bare
        # `abs(e)^2` is still rewritten to `e^2` (independent rule).
        result = _simplify(:(sign(d) * abs(e)^2))
        @test result == :(sign(d) * e^2)
    end

    @testset "no-op: bare sign or bare abs (no power partner)" begin
        @test _simplify(:(sign(d))) == :(sign(d))
        @test _simplify(:(abs(d)))  == :(abs(d))
        # Bare sign·abs without `^` — plan rules require explicit `^n`, so leave alone.
        @test _simplify(:(sign(d) * abs(d))) == :(sign(d) * abs(d))
    end

    # ── Composition with other factors ──────────────────────────────────────
    @testset "rewrite preserves surrounding factors" begin
        # n odd: sign·abs^3 collapses to u^3, c factor preserved.
        @test _simplify(:(c * sign(d) * abs(d)^3)) == :(c * d^3)
        # n even: sign·abs^2 → u·abs(u)^1, c factor preserved.
        @test _simplify(:(c * sign(d) * abs(d)^2)) == :(c * d * abs(d)^1)
    end

    @testset "recursive walk: sum of patterned terms" begin
        # Each summand rewritten independently.
        @test _simplify(:(sign(d)*abs(d)^3 + abs(e)^2)) == :(d^3 + e^2)
    end

    # ── Numeric round-trip ──────────────────────────────────────────────────
    @testset "numeric round-trip: sign·abs^n equivalences" begin
        for d in (-1.7, -1e-4, 0.0, 1e-4, 1.7)
            # Odd n
            for n in (1, 3, 5)
                orig = :(sign(d) * abs(d)^$n)
                rw   = _simplify(orig)
                @test isapprox(_eval_with(orig, :d, d),
                               _eval_with(rw,   :d, d); atol=1e-12)
            end
            # Even n
            for n in (2, 4)
                orig = :(sign(d) * abs(d)^$n)
                rw   = _simplify(orig)
                @test isapprox(_eval_with(orig, :d, d),
                               _eval_with(rw,   :d, d); atol=1e-12)
            end
        end
    end

    @testset "numeric round-trip: abs^n equivalences" begin
        for d in (-1.7, -1e-4, 0.0, 1e-4, 1.7)
            for n in (1, 2, 3, 4, 5)
                orig = :(abs(d)^$n)
                rw   = _simplify(orig)
                @test isapprox(_eval_with(orig, :d, d),
                               _eval_with(rw,   :d, d); atol=1e-12)
            end
        end
    end

    # ── Integration: _full_param_simplify ───────────────────────────────────
    @testset "_full_param_simplify: param fold → sign/abs rewrite → constfold" begin
        # χ2 = 2 makes the pattern integer-int → triggers even rule, then
        # _simplify_expr collapses `abs(d)^1` to `abs(d)`.
        e  = :(sign(d) * abs(d)^χ2)
        rw = _full(e, Dict{Symbol,Any}(:χ2 => 2))
        @test rw == :(d * abs(d))

        # χ2 = 3 odd → u^3.
        rw2 = _full(:(sign(d) * abs(d)^χ2), Dict{Symbol,Any}(:χ2 => 3))
        @test rw2 == :(d^3)

        # χ2 = 1 odd → u^1, then constfold → u.
        rw3 = _full(:(sign(d) * abs(d)^χ2), Dict{Symbol,Any}(:χ2 => 1))
        @test rw3 == :d

        # χ2 = 2.5 non-integer → no-op for the sign/abs rule.
        rw4 = _full(:(sign(d) * abs(d)^χ2), Dict{Symbol,Any}(:χ2 => 2.5))
        @test rw4 == :(sign(d) * abs(d)^2.5)

        # bare abs(d)^χ2 with χ2 = 4 even → d^4.
        rw5 = _full(:(abs(d)^χ2), Dict{Symbol,Any}(:χ2 => 4))
        @test rw5 == :(d^4)
    end

    # ── Idempotence ─────────────────────────────────────────────────────────
    @testset "idempotence" begin
        e   = :(sign(d) * abs(d)^4)
        rw  = _simplify(e)
        rw2 = _simplify(rw)
        @test rw == rw2
    end
end
