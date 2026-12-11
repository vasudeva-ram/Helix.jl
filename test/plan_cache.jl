# ─────────────────────────────────────────────────────────────────────────────
# S13 on-disk Expr-plan cache (PlanCache.jl). Fast unit tests — no model build.
# Covers: LineNumberNode stripping, plan serialization round-trip (incl. a NaN
# Jacobian recipe — the two-asset χ-adjustment kink regression), NaN-safe recipe
# equality, key stability + completeness (bitwise floats, timeout, unknowns),
# on-disk store/load, and the fail-closed guards.
# See Docs/performance_plan.md §S13.
# ─────────────────────────────────────────────────────────────────────────────
@testset "PlanCache (S13) — Expr-plan cache" begin
    H = Helix

    # A representative plan whose jac_expr embeds a Float64 NaN VALUE — the
    # χ-adjustment-cost Jacobian's 0·∞ kink cell. `NaN == NaN` is false, so a
    # structural `==` on two identical such recipes is false; the cache must
    # treat them as equal (identical cooked code).
    naneq = :(function (x, θ)
        TF = eltype(x[1])
        return ($(NaN)) .* x[1]
    end)
    evaleq = :(function (x, θ)
        TF = eltype(x[1])
        return [θ.a .* x[1] .+ 2.0]
    end)

    plan = H.EGMStagePlan(
        :stage1, [:c, :n],
        [H.SequentialStep(:c, 2, "(^)(λ, (*)(-1, γ))")],
        Any[(idx = 3, eval_expr = evaleq)],
        [:n], [1], [4],
        [(1, 1), (2, 2)],                        # block_order: Vector{Tuple{Int,Int}}
        :triangular,
        nothing, nothing, nothing, nothing,
        Any[(resid_expr = nothing, jac_expr = naneq, eval_expr = nothing),
            (resid_expr = nothing, jac_expr = nothing, eval_expr = evaleq)])

    @testset "strip_lnn removes LineNumberNodes" begin
        e = :(begin
            x = 1
            y = 2
        end)
        s = H._strip_lnn(e)
        @test !any(a -> a isa LineNumberNode, s.args)
    end

    @testset "recipe equality is by canonical printed code" begin
        # A recipe and its parse round-trip: identical PRINTED code, but structural
        # `==` (isequal) distinguishes them via LineNumberNodes / representation-
        # level normalization. The cache compares printed code (⟺ cooked function),
        # so canon-equal must hold where `==` does not. This mirrors the two-asset
        # stage1 jac_expr that broke a naive `==`-based verify gate.
        a = :(function (x, θ)
            y = (x[1] .* θ.a) .+ 2.0
            return y
        end)
        b = Meta.parse(string(a))
        @test a != b                   # structural: differ (LineNumberNodes etc.)
        @test H._canon_eq(a, b)        # cache: identical printed code ⇒ equal
        @test !H._canon_eq(:(a + b), :(a - b))   # genuine code difference caught
    end

    @testset "plan round-trips through text serialization" begin
        rt = Core.eval(H, Meta.parse(string(H._to_ast(plan))))
        @test rt isa H.EGMStagePlan
        @test H._plans_equal(plan, rt)
        @test H._plans_equal(rt, Core.eval(H, Meta.parse(string(H._to_ast(rt)))))  # idempotent
    end

    @testset "key stability + completeness" begin
        args() = (:stage1, ["c = _egm_a_prev + 1.0"], [:c], Set([:a]),
                  Dict(:c => 1), Dict(:a => :a), [:_egm_a_prev], [:_egm_Va])
        kw(pv) = (; normalizer = H._normalize_egm_ast, param_vals = pv, label = "stage1")
        dg(a, pv) = H._plan_cache_digest(H._plan_cache_keytext(a...; kw(pv)...))
        pv0 = Dict{Symbol,Any}(:a => 0.5)

        @test dg(args(), pv0) == dg(args(), Dict{Symbol,Any}(:a => 0.5))          # stable
        @test dg(args(), pv0) != dg(args(), Dict{Symbol,Any}(:a => nextfloat(0.5)))  # 1-ULP
        @test dg(args(), pv0) != dg(args(), Dict{Symbol,Any}(:a => 0.5, :b => 1.0)) # extra
        a2 = (:stage1, ["c = _egm_a_prev + 1.0"], [:c, :d], Set([:a]),
              Dict(:c => 1, :d => 2), Dict(:a => :a), [:_egm_a_prev], [:_egm_Va])
        @test dg(args(), pv0) != dg(a2, pv0)                                       # unknowns
        old = H._SYMBOLIC_SOLVE_TIMEOUT_S[]
        H._SYMBOLIC_SOLVE_TIMEOUT_S[] = 7.5
        d_to = dg(args(), pv0)
        H._SYMBOLIC_SOLVE_TIMEOUT_S[] = old
        @test dg(args(), pv0) != d_to                                             # timeout
    end

    @testset "on-disk store / load + fail-closed" begin
        tmp = mktempdir()
        key = "SOME_CANONICAL_KEY_TEXT\nline2"
        dig = H._plan_cache_digest(key)
        loglines = ["EGM (stage1  ): triangular  (1 analytic, 1 Newton)"]
        H.set_plan_cache!(true; dir = tmp, verify = true)
        try
            H._plan_cache_store(key, dig, plan, loglines)
            hit = H._plan_cache_load(key, dig)
            @test hit !== nothing
            @test H._plans_equal(plan, hit.plan)
            @test hit.log_lines == loglines
            # fail-closed: same digest path, different requested key (collision)
            @test H._plan_cache_load("A_DIFFERENT_KEY", dig) === nothing
            # absent file
            @test H._plan_cache_load(key, "0"^64) === nothing
            # wrong format tag ⇒ ignored
            p = joinpath(tmp, dig * ".jl")
            write(p, "#HELIX_PLAN_CACHE v0\n(\"x\", 1, String[])")
            @test H._plan_cache_load(key, dig) === nothing
        finally
            H.set_plan_cache!(false; verify = false)
        end
    end

    @testset "determinism guard for writes" begin
        @test H._cache_write_safe()                       # serial default
        H._PARALLEL_BRANCH_COMPILE[] = true
        H._LOCK_SYMBOLIC[] = false
        @test !H._cache_write_safe()                      # parallel w/o locks ⇒ no write
        H._LOCK_SYMBOLIC[] = true
        @test H._cache_write_safe()                       # parallel w/ both locks ⇒ ok
        H._PARALLEL_BRANCH_COMPILE[] = false
    end
end
