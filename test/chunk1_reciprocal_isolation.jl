# chunk1_reciprocal_isolation.jl — isolating a variable that appears only as a
# denominator (2026-12-01).
#
# A student's small-open-economy model (Lubik–Schorfheide 2007, Rotemberg
# pricing) hung in the transition reduction: its Phillips curve carries the
# growth factors λ(+1)/λ and Y(+1)/Y, and isolating the shift-0 λ or Y from it
# went to Symbolics' general solver, which did not return. The residual is
# linear in 1/λ and in 1/Y, and `_try_extract_rhs_sym` now solves that case
# itself. The same run showed two "solutions" of the general solver that are
# not closed forms; they are refused.

@testset "chunk 1: isolation of a variable that is a denominator" begin
    nkpc = "ξ*(PiH-1)*PiH = (1-θ) + θ*mc + ξ*β*(λ(+1)/λ)*dq(+1)^α*g(+1)^(zs*σa)*(Y(+1)/Y)*(PiH(+1)-1)*PiH(+1)"

    # The numbers every symbol takes in the check (leads are symbols of their own).
    vals = Dict("ξ" => 12.8, "PiH" => 1.013, "θ" => 6.0, "mc" => 0.81, "β" => 0.994,
                "λ(+1)" => 1.07, "λ" => 0.93, "dq(+1)" => 1.02, "α" => 0.0658,
                "g(+1)" => 1.01, "zs" => 1.0, "σa" => 2.1, "Y(+1)" => 1.04, "Y" => 0.97,
                "PiH(+1)" => 1.009)
    # Evaluate a Helix expression string at `vals`.
    function at(str, vals)
        s = str
        for k in sort(collect(keys(vals)); by = length, rev = true)
            occursin("(+1)", k) && (s = replace(s, k => "(" * string(vals[k]) * ")"))
        end
        ex = Meta.parse(s)
        binds = [:($(Symbol(k)) = $(v)) for (k, v) in vals if !occursin("(", k)]
        return Core.eval(Module(), Expr(:let, Expr(:block, binds...), ex))
    end
    lhs, rhs = strip.(split(nkpc, "="; limit = 2))
    @test abs(at(lhs, vals) - at(rhs, vals)) > 1e-3      # `vals` is not a solution yet

    for v in ("λ", "Y")
        t = @elapsed r = Helix._qr_extract_rhs(nkpc, Symbol(v))
        @test r !== nothing
        @test t < 30                                      # it did not return in 150 s before
        r === nothing && continue
        # The isolated value solves the equation, the other symbols held fixed.
        others = copy(vals); delete!(others, v)
        x = at(r, others)
        @test isfinite(x)
        solved = merge(others, Dict(v => x))
        @test at(lhs, solved) ≈ at(rhs, solved) rtol = 1e-10
    end

    # A variable that appears both as itself and as a denominator is not linear
    # in its reciprocal: the fast path must leave it alone.
    r = Helix._qr_extract_rhs("a = x + b/x", :x)
    @test r === nothing || !occursin("_helix_reciprocal_u", r)

    # What the general solver returns must be a closed form in the model's symbols.
    r = Helix._qr_extract_rhs("λ = C^(-σa)", :C)
    @test r === nothing || (!occursin("var\"#", r) && !occursin("roots_of", r))
end
