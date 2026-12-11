# test/test_branch_pin_substitution.jl — Piece B: branch-specific pin
# substitution in `_compile_stage3`.
#
# Run standalone:
#   julia --project=. test/test_branch_pin_substitution.jl
# (or `using Helix; include("test/test_branch_pin_substitution.jl")`)
#
# Validates `_apply_pin_substitution` (the helper that backs `_compile_stage3`
# Step 1½) on fabricated `BranchTopology` instances, without invoking the
# full het-block compilation pipeline.

using Test
using Helix

const _apply = Helix._apply_pin_substitution

# Construct a minimal BranchTopology with the listed pinned ESV indices and
# bounds. `N` (total ESV count) defaults to `length(pinned_esvs)` rounded up
# so each entry of `pinned_bound_per_esv` has a slot. `binding_pattern` is a
# placeholder — `_apply_pin_substitution` only reads `pinned_esvs` and
# `pinned_bound_per_esv`.
function _make_topology(pinned_esvs::Vector{Int}, bounds::Vector;
                        N::Int = isempty(pinned_esvs) ? 1 : maximum(pinned_esvs))
    pinned_bound_per_esv = Vector{Any}(undef, N);  fill!(pinned_bound_per_esv, NaN)
    for (idx, b) in zip(pinned_esvs, bounds)
        pinned_bound_per_esv[idx] = b
    end
    free_esvs = [i for i in 1:N if !(i in pinned_esvs)]
    return Helix.BranchTopology(
        falses(0),                # binding_pattern (unused here)
        true,                     # well_posed
        "",                       # error_message
        free_esvs,
        pinned_esvs,
        pinned_bound_per_esv,
        Symbol[],                 # binding_lag_unknowns
        Symbol[],                 # slack_lag_zeros
        zeros(Int, N),            # pinning_comp_of_esv
    )
end

@testset "Piece B — branch-specific pin substitution" begin

    # ── Numeric bound (Float64) ─────────────────────────────────────────────
    @testset "numeric bound: Float64 literal substituted everywhere" begin
        topo = _make_topology([1], [0.0]; N = 2)
        eqs = ["Va_new = λ * (1 + ra) * (1 + chi(a, _egm_a_prev))",
               "c = (1 + ra) * _egm_a_prev + w*ne - a"]
        out = _apply(eqs, topo, Symbol[:a, :b])

        # The bare `a` symbol must NOT survive in the output (would appear as
        # a standalone identifier between operators or at expression boundary).
        for s in out
            @test !occursin(r"(?<![A-Za-z0-9_])a(?![A-Za-z0-9_])", s)
        end
        # The lagged form survives untouched — it's a distinct Symbol.
        @test all(occursin("_egm_a_prev", s) for s in out)
        # The numeric bound `0.0` appears in both equations.
        @test all(occursin("0.0", s) for s in out)
        # Other free symbols preserved.
        @test occursin("ra", out[1]) && occursin("λ", out[1]) && occursin("chi", out[1])
        @test occursin("w", out[2]) && occursin("ne", out[2])
    end

    # ── Symbolic bound (parameter reference) ────────────────────────────────
    @testset "symbolic bound: param Symbol substituted everywhere" begin
        topo = _make_topology([1], [:borrow_cons]; N = 1)
        eqs = ["Va_new = λ * (1 + ra) + a^2",
               "rhs = exp(a) - a"]
        out = _apply(eqs, topo, Symbol[:a])
        # `a` replaced by `borrow_cons` everywhere it appeared bare.
        @test occursin("borrow_cons ^ 2", out[1]) || occursin("borrow_cons^2", out[1])
        @test occursin("exp(borrow_cons)", out[2])
        # Bare `a` no longer present.
        for s in out
            @test !occursin(r"(?<![A-Za-z0-9_])a(?![A-Za-z0-9_])", s)
        end
    end

    # ── Slack branch (no pinned ESVs) ───────────────────────────────────────
    @testset "no-op: empty pinned_esvs returns input unchanged" begin
        topo = _make_topology(Int[], Any[]; N = 2)
        eqs = ["Va_new = λ * (1 + ra) * a",
               "c = w*ne + (1+ra)*_egm_a_prev - a"]
        out = _apply(eqs, topo, Symbol[:a, :b])
        # Returns input verbatim (same elements; identity not required).
        @test out == eqs
    end

    # ── Multi-ESV: only the pinned one substituted ──────────────────────────
    @testset "multi-ESV: only the pinned ESV is substituted" begin
        # ESV 1 (`a`) free, ESV 2 (`b`) pinned to 0.5.
        topo = _make_topology([2], [0.5]; N = 2)
        eqs = ["Va_new = (1 + ra)*a + (1 + rb)*b",
               "c = w*ne - a - b"]
        out = _apply(eqs, topo, Symbol[:a, :b])
        # `b` replaced everywhere (no bare `b` remains).
        for s in out
            @test !occursin(r"(?<![A-Za-z0-9_])b(?![A-Za-z0-9_])", s)
        end
        # `a` (free) survives.
        @test all(occursin(r"(?<![A-Za-z0-9_])a(?![A-Za-z0-9_])", s) for s in out)
        # The bound `0.5` shows up where `b` was.
        @test all(occursin("0.5", s) for s in out)
    end

    # ── Bound = 0.0 collapses to a literal zero in the AST ──────────────────
    @testset "bound = 0.0 produces literal-zero AST" begin
        topo = _make_topology([1], [0.0]; N = 1)
        eqs = ["chi_term = sign(a) * abs(a)^χ2 / χ2"]
        out = _apply(eqs, topo, Symbol[:a])
        # The χ-term becomes `sign(0.0)·abs(0.0)^χ2/χ2`. Subsequent
        # `_full_param_simplify` will fold this further; here we only assert
        # the literal `0.0` substitution happened.
        @test occursin("sign(0.0)", out[1])
        @test occursin("abs(0.0)", out[1])
    end

    # ── Lagged-state symbol survives substitution ───────────────────────────
    @testset "_egm_a_prev is preserved (distinct Symbol from a)" begin
        topo = _make_topology([1], [0.0]; N = 1)
        eqs = ["Va_new = (1+ra)*_egm_a_prev + a"]
        out = _apply(eqs, topo, Symbol[:a])
        @test occursin("_egm_a_prev", out[1])
        # `a` (bare) replaced by `0.0`; check the trailing `+ 0.0`.
        @test occursin("0.0", out[1])
    end

    # ── Equation strings with no `=` are passed through unchanged ───────────
    @testset "malformed eq (no '='): returned unchanged" begin
        topo = _make_topology([1], [0.0]; N = 1)
        eqs = ["this string has no equals sign"]
        out = _apply(eqs, topo, Symbol[:a])
        @test out == eqs
    end

end
