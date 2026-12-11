# ─────────────────────────────────────────────────────────────────────────────
# F-12 chain guard + linear pre-step (Docs/performance_plan.md §F-12)
#
# The SS reduction takes the sequential-step ORDER from MTK (`observed(ssys)`)
# but may swap a step's RHS for Helix's own YAML inversion (proxy-contamination
# fallback). Nothing used to re-check that MTK's order was still valid for the
# stored RHSs, nor that each equation was consumed exactly once — a latent
# WRONG-ANSWER bug reachable by any strengthening of the inversion oracle. The
# linear pre-step in `_try_extract_rhs_sym` IS such a strengthening, so the two
# ship together: these tests pin the guard's demote/reorder semantics and the
# pre-step's algebra.
# ─────────────────────────────────────────────────────────────────────────────

using Test
using Helix
using Helix: SequentialStep
const _H = Helix

@testset "F-12 chain guard: _validate_sequential_chain" begin
    # Valid chain in valid order → preserved BIT-IDENTICALLY (stable Kahn:
    # plans on healthy models must not change bytes).
    steps = [SequentialStep(:a, 1, "p + 1"),
             SequentialStep(:b, 2, "a * 2"),
             SequentialStep(:c, 3, "b + a")]
    ordered, demoted = _H._validate_sequential_chain(steps)
    @test isempty(demoted)
    @test [st.var for st in ordered] == [:a, :b, :c]
    @test [st.rhs_str for st in ordered] == [st.rhs_str for st in steps]

    # Acyclic but MISORDERED (the silent stale-value hazard) → reordered so
    # every step's dependencies evaluate first.
    steps = [SequentialStep(:c, 3, "b + a"),
             SequentialStep(:b, 2, "a * 2"),
             SequentialStep(:a, 1, "p + 1")]
    ordered, demoted = _H._validate_sequential_chain(steps)
    @test isempty(demoted)
    pos = Dict(st.var => i for (i, st) in enumerate(ordered))
    @test pos[:a] < pos[:b] < pos[:c]

    # 2-cycle (the LtaxBase↔Tl shape) → both demoted, bystander
    # survives.
    steps = [SequentialStep(:x, 1, "y + 1"),
             SequentialStep(:y, 2, "x - 1"),
             SequentialStep(:z, 3, "2.0 * p")]
    ordered, demoted = _H._validate_sequential_chain(steps)
    @test Set(st.var for st in demoted) == Set([:x, :y])
    @test [st.var for st in ordered] == [:z]

    # Self-dependency → demoted.
    ordered, demoted = _H._validate_sequential_chain(
        [SequentialStep(:w, 1, "0.5 * w + 1")])
    @test isempty(ordered)
    @test [st.var for st in demoted] == [:w]

    # Lag/lead references count as dependencies (at SS, x(±n) ≡ x): a cycle
    # hidden behind offsets is still a cycle.
    steps = [SequentialStep(:q, 1, "r(-1) + 1"),
             SequentialStep(:r, 2, "q(+1) * 2")]
    ordered, demoted = _H._validate_sequential_chain(steps)
    @test Set(st.var for st in demoted) == Set([:q, :r])
    @test isempty(ordered)

    # Chain hanging off a demoted cycle: the downstream step only references
    # cycle vars (now genuine) → it SURVIVES (genuine values are known at
    # eval time).
    steps = [SequentialStep(:x, 1, "y + 1"),
             SequentialStep(:y, 2, "x - 1"),
             SequentialStep(:d, 3, "x + y")]
    ordered, demoted = _H._validate_sequential_chain(steps)
    @test Set(st.var for st in demoted) == Set([:x, :y])
    @test [st.var for st in ordered] == [:d]

    # Empty input.
    ordered, demoted = _H._validate_sequential_chain(SequentialStep[])
    @test isempty(ordered) && isempty(demoted)
end

@testset "SS-mode extraction aliases lags/leads to the bare variable (2026-08-28)" begin
    _H = Helix
    # Transition mode: offsets are distinct unknowns and survive in the RHS.
    rhs_tr = _H._try_extract_rhs("y = z(+1) + 2*x", :x)
    @test rhs_tr !== nothing && occursin("z(+1)", rhs_tr)
    # Steady-state mode: x(+1) ≡ x — the offset is gone from the RHS.
    rhs_ss = _H._try_extract_rhs("y = z(+1) + 2*x", :x; ss_mode = true)
    @test rhs_ss !== nothing && !occursin("(+1)", rhs_ss) && occursin("z", rhs_ss)
    # The steady-state form of a lead ratio collapses: K(+1)/K ≡ 1, so K occurs
    # once and the isolation is a cheap peel (the two-asset capital-FOC case
    # ground for 463 s and failed in transition form). Bounded here so a
    # regression to the grind fails loudly instead of hanging the suite.
    eq = "α * Z(+1) * (N(+1)/K)^(1 - α) * mc(+1) - (K(+1)/K - (1 - δ)) = (1 + r(+1)) * Q"
    t  = @elapsed rhs_K = _H._try_extract_rhs(eq, :K; ss_mode = true)
    # Until 2026-12-01 this asserted only `rhs_K !== nothing`, and what came back
    # was `(…)^(1/var"##301")`: Symbolics leaves a temporary symbol of its own
    # where the exponent 1 − α belongs, so the string could not be evaluated.
    # Such an answer is now refused. The isolation must still be quick, and
    # whatever it returns must be a closed form in the equation's own symbols.
    @test rhs_K === nothing || (!occursin("var\"#", rhs_K) && !occursin("roots_of", rhs_K))
    @test t < 60
    # The two memo entries are distinct.
    @test _H._try_extract_rhs("y = z(+1) + 2*x", :x) == rhs_tr
end

@testset "F-12: linear pre-step in _try_extract_rhs" begin
    _H._clear_extract_rhs_memo!()

    # Plain linear — solvable before the pre-step too; answer must be right.
    rhs = _H._try_extract_rhs("y = 2*x + z", :x)
    @test rhs !== nothing
    @test _H._eval_ss_str(rhs, Dict{Symbol,Float64}(:y => 7.0, :z => 1.0)) ≈ 3.0

    # Linear in x with an abs() coefficient — `ia_solve` has no isolation rule
    # through abs (G3 territory) and previously failed here; the affine
    # decomposition isolates it instantly. THE stronger-oracle capability.
    rhs = _H._try_extract_rhs("y = x*abs(w) + z", :x)
    @test rhs !== nothing
    @test _H._eval_ss_str(rhs,
        Dict{Symbol,Float64}(:y => 7.0, :z => 1.0, :w => -2.0)) ≈ 3.0   # (y-z)/abs(w)

    # Coefficient on BOTH sides: (1+r)*x = y - x  →  x = y/(2+r).
    rhs = _H._try_extract_rhs("(1+r)*x = y - x", :x)
    @test rhs !== nothing
    @test _H._eval_ss_str(rhs,
        Dict{Symbol,Float64}(:y => 6.0, :r => 1.0)) ≈ 2.0

    # x cancels (a ≡ 0, islinear = true) — must NOT emit a division by zero;
    # falls through to symbolic_solve, which finds nothing.
    @test _H._try_extract_rhs("x + y = x + 1", :x) === nothing

    # Nonlinear in x — the pre-step must decline (islinear = false); whatever
    # the fallback returns must be algebraically valid or nothing.
    rhs = _H._try_extract_rhs("y = x^2 + z", :x)
    if rhs !== nothing
        v = _H._eval_ss_str(rhs, Dict{Symbol,Float64}(:y => 5.0, :z => 1.0))
        @test v^2 ≈ 4.0
    end

    # Lag/lead round-trip: RHS notation must survive the flat-symbol mapping.
    rhs = _H._try_extract_rhs("q = 3*x + k(-1)", :x)
    @test rhs !== nothing
    @test occursin("k(-1)", rhs)
    @test _H._eval_ss_str(rhs, Dict{Symbol,Float64}(:q => 10.0, :k => 1.0)) ≈ 3.0
end
