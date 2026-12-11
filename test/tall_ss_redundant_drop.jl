# Regression test for tall steady-state systems — redundant-equation dropping.
# (Docs/tall_ss_system_redundant_equation_drop.md; SSAnalyzer.jl _mtk_structural_analysis
#  Layer A drop + Layer B graceful fallback.)
#
# NK_RANK_tall.yaml is identical to NK_RANK.yaml except it ALSO pins π=0 (its true SS
# value) in `fixed:`, over-specifying the SS: free unknowns {Y,i} but 3 equations
# (IS, NKPC, Taylor) ⇒ a TALL system, one equation redundant. The reducer must:
#   (a) build WITHOUT the historical "0 = 0" / parameter-dependency hard error, and
#   (b) solve to the SAME steady state as the square NK_RANK.yaml.

@testset "Tall SS system — redundant-equation drop (NK_RANK over-pinned)" begin
    nk_dir   = joinpath(@__DIR__, "models", "nk_rank")
    base     = build_model_from_yaml(joinpath(nk_dir, "NK_RANK.yaml"))
    ss_base, _ = find_ss(base, base.ss_initial, "base")

    # Build must not throw on the tall system (the regression we are guarding against).
    tall = build_model_from_yaml(joinpath(nk_dir, "NK_RANK_tall.yaml"))
    ss_tall, _ = find_ss(tall, tall.ss_initial, "tall")

    for v in (:Y, :π, :i)
        @test isapprox(ss_tall.vars[v], ss_base.vars[v]; atol = 1e-7)
    end
    @test isapprox(ss_tall.vars[:i], 1/0.99 - 1; atol = 1e-7)   # i = r_n at SS
end

# A tall system's extra equations are set aside from the REDUCTION only (TODO §1,
# "SILENT WRONG STEADY STATE", 2026-09-25). The NK2 calibration in the
# agents-in-markets layout is tall (it pins the targets, the policy choice π = 0
# and its consequences); the structural drop discarded informative equations
# there and reported convergence at ω ≈ 0.898. The numeric choice keeps a square
# system that determines every unknown, so the search must recover the
# parameterized file's β and ω and its steady state, and the set-aside equations
# must be listed with the residuals.
@testset "Tall SS system — set-aside equations, NK2 calibration (agents-in-markets)" begin
    main = build_model_from_yaml(joinpath(@__DIR__, "..", "tutorials", "nk2",
                                          "NK2-Tutorial.yaml"))
    ss_main, _ = find_ss(main, main.ss_initial, "main")
    check(ss_cal, upv, diag) = begin
        @test diag.converged
        @test isapprox(upv.β, 1 / 1.0125; atol = 1e-8)
        @test isapprox(upv.ω, 0.425 / 0.396; rtol = 1e-7)
        for k in keys(ss_main.vars)
            haskey(ss_cal.vars, k) || continue
            @test isapprox(ss_cal.vars[k], ss_main.vars[k]; atol = 1e-6)
        end
    end
    for pins in ("both", "Ns")
        cal = build_model_from_yaml(joinpath(@__DIR__, "NK2_tall_calibration_$(pins).yaml"))
        st  = Helix.analyze_ss_structure(cal, cal.ss_initial)
        @test !isempty(st.tall_dropped)
        @test issubset(st.tall_dropped, st.lm_eq_indices)
        @test length(st.lm_eq_indices) ==
              length(st.lm_endog_vars) + length(st.steady_param_keys) + length(st.tall_dropped)
        check(find_ss(cal, cal.ss_initial, "cal_$(pins)"; ss_structure = st)...)

        # Recovery: the old structural choice leaves a square system that does not
        # determine every unknown. Its search converges to a wrong point; the
        # set-aside equations fail there, and the second phase (every equation,
        # least squares, from that point) must reach the right steady state.
        st_old = Helix.analyze_ss_structure(cal, cal.ss_initial; tall_choice = :structural)
        local res
        @test_logs (:info, r"HX-SS-TALL-RESOLVE") match_mode = :any begin
            res = find_ss(cal, cal.ss_initial, "cal_$(pins)_structural"; ss_structure = st_old)
        end
        check(res...)
    end
end

# A pin the model does not agree with: π = 0.01 in NK_RANK_tall. The IS curve
# then needs i = r_n + 0.01 and the Taylor rule i = r_n + 0.015 + φ_y·Y, so no
# steady state exists. The square search solves the kept equations, the set-
# aside one fails there, and the search with every equation cannot reach ‖F‖ = 0:
# the result must be not converged (HX-SS-NOCONV), never the point that solves
# the kept equations alone.
@testset "Tall SS system — an inconsistent pin is reported, not solved" begin
    nk_dir = joinpath(@__DIR__, "models", "nk_rank")
    mktempdir() do dir
        cp(joinpath(nk_dir, "NK_RANK.jl"), joinpath(dir, "NK_RANK.jl"))
        y    = read(joinpath(nk_dir, "NK_RANK_tall.yaml"), String)
        ybad = replace(y, "π: 0.0          # EXTRA pin" => "π: 0.01         # EXTRA pin")
        @test ybad != y
        path = joinpath(dir, "NK_RANK_tall_bad.yaml")
        write(path, ybad)
        bad = build_model_from_yaml(path)
        @test !isempty(Helix.analyze_ss_structure(bad, bad.ss_initial).tall_dropped)
        local diag
        @test_logs (:info, r"HX-SS-TALL-RESOLVE") (:warn, r"HX-SS-NOCONV") match_mode = :any begin
            _, _, diag = find_ss(bad, bad.ss_initial, "bad")
        end
        @test !diag.converged
    end
end

# The choice of which equations to set aside: the legacy NK2 calibration file
# (single N pinned) is tall by three. Removing "the first candidates whose
# removal keeps the rank" set aside the household budget constraint there, and
# only the second phase recovered. Keeping the rows that add the most (pivoted
# QR) must solve it in the first phase, with no HX-SS-TALL-RESOLVE.
@testset "Tall SS system — the legacy NK2 calibration solves in the first phase" begin
    # Since 2026-12-05 the file read is the tutorial's calibration file in
    # tutorials/ (the legacy copy is deleted); it is tall by three as well.
    leg = build_model_from_yaml(joinpath(@__DIR__, "..", "tutorials", "nk2",
                                         "NK2-Tutorial-Calibration.yaml"))
    st  = Helix.analyze_ss_structure(leg, leg.ss_initial)
    @test !isempty(st.tall_dropped)
    logs, res = Test.collect_test_logs(min_level = Base.CoreLogging.Info) do
        find_ss(leg, leg.ss_initial, "legacy"; ss_structure = st)
    end
    _, upv, diag = res
    @test diag.converged
    @test !any(l -> occursin("HX-SS-TALL-RESOLVE", string(l.message)), logs)
    @test isapprox(upv.β, 1 / 1.0125; atol = 1e-8)
    @test isapprox(upv.ω, 0.425 / 0.396; rtol = 1e-7)
end
