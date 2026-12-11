# Precise domain-sensitivity rule for the quotient reduction (NaN-safety force-genuine).
# Fast, no model build — exercises `_qr_domain_sensitive` directly.
#   JULIA_LOAD_PATH="@:@stdlib" julia --project --startup-file=no test/quotient_domain_rule.jl
using Test
using Helix
import Helix: _qr_domain_sensitive

@testset "precise ^ / exp / cbrt domain rule" begin
    # Positive-integer-literal exponents are TOTAL on ℝ → base is domain-SAFE.
    @test !_qr_domain_sensitive("y = x^2", :x)
    @test !_qr_domain_sensitive("y = x^3", :x)
    @test !_qr_domain_sensitive("y = ((x/z) - 1)^2", :x)   # nested base, pos-int exp

    # Non-positive-integer exponents (parameter, fractional, negative) → base UNSAFE.
    @test _qr_domain_sensitive("y = x^alpha", :x)          # symbolic exponent
    @test _qr_domain_sensitive("y = x^(1/3)", :x)          # fractional → throws on neg base
    @test _qr_domain_sensitive("y = x^(-1)", :x)           # negative → Inf at 0
    @test _qr_domain_sensitive("y = (a / x)^(1 - alpha)", :x)  # the two-asset K pattern

    # Genuinely domain-restricted unary functions.
    @test _qr_domain_sensitive("y = log(x)", :x)
    @test _qr_domain_sensitive("y = sqrt(x)", :x)
    @test _qr_domain_sensitive("z = a + log(1 + x)", :x)

    # exp and cbrt are domain-safe everywhere → NOT sensitive.
    @test !_qr_domain_sensitive("y = exp(x)", :x)
    @test !_qr_domain_sensitive("y = cbrt(x)", :x)

    # SHIFT-0 only: a shifted occurrence x(-1) under a domain fn does not flag x.
    @test !_qr_domain_sensitive("y = log(x(-1))", :x)
    @test  _qr_domain_sensitive("y = log(x) + z(+1)", :x)

    # A variable that appears only in safe positions is not sensitive even if the
    # equation contains domain functions elsewhere.
    @test !_qr_domain_sensitive("y = log(z) + x^2", :x)
end

println("\nprecise domain-rule tests passed.")
