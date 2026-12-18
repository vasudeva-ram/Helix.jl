# The redundancy test of the steady-state reduction and a rounding remainder
# (TODO §1, the TANK entry of 2026-12-16, item 3; Vasudeva 2026-12-17).
#
# Before the search, Helix solves some equations one at a time, each for one
# variable, and checks which equations those steps used: it substitutes the
# steps into each equation and asks whether the result is zero
# (`_is_residual_trivial`). When every name has been substituted away, the
# result is a number. Until 2026-12-17 that number had to be exactly zero. In the
# TANK tutorial with the shares [0.95, 0.05], the step for s__S comes from
# S = 0.95·s__S + 0.05·s__H with S = 1 and s__H = 0, and leaves
# 1 − 0.95·fl(1/0.95) = 1.1e-16. The equation was then counted as unused and kept
# as a fifth residual of a search in four unknowns (HX-SS-CHAIN-MISMATCH, LM on a
# tall system). The answer was right; the warning and the switch to LM were not
# needed. Arithmetic predicts a remainder at 13 of the shares 0.01, 0.02, …, 0.99,
# among them 0.05, 0.06, 0.27, and 0.28; at 0.3 the product rounds back to 1.
# A number is now judged with the probe's tolerance, 1e-8.

# Counts the warnings HX-SS-CHAIN-MISMATCH (a logger, so the analysis runs as in a solve).
const _CHAIN_MISMATCHES = Ref(0)
struct _ChainMismatchCount <: Base.CoreLogging.AbstractLogger end
Base.CoreLogging.min_enabled_level(::_ChainMismatchCount) = Base.CoreLogging.Warn
Base.CoreLogging.shouldlog(::_ChainMismatchCount, args...) = true
Base.CoreLogging.catch_exceptions(::_ChainMismatchCount) = false
Base.CoreLogging.handle_message(::_ChainMismatchCount, lvl, msg, args...; kw...) =
    (occursin("accounting mismatch", lowercase(string(msg))) && (_CHAIN_MISMATCHES[] += 1); nothing)

@testset "steady-state reduction: a rounding remainder is zero" begin
    @testset "_is_residual_trivial on a number" begin
        f = Helix._is_residual_trivial
        @test f(0) && f(0.0)
        @test f(1 - 0.95 * (1 / 0.95))                       # 1.1102230246251565e-16
        @test f(-1e-9)
        @test !f(1e-6) && !f(-1e-6) && !f(1) && !f(0.5)
    end

    @testset "TANK: the search is square at every share" begin
        tank_txt = read(joinpath(@__DIR__, "..", "tutorials", "tank", "TANK-Tutorial.yaml"), String)
        lit = "equilibrium_distribution: \"[1 - sH, sH]\""
        @assert occursin(lit, tank_txt) "TANK-Tutorial.yaml no longer matches this test's surgery"
        mismatch = _CHAIN_MISMATCHES
        for share in (0.05, 0.06, 0.27, 0.28, 0.3)
            f = joinpath(mktempdir(), "TANK-share.yaml")
            write(f, replace(tank_txt, lit => "equilibrium_distribution: [$(round(1 - share, digits = 6)), $share]"))
            sp = redirect_stdout(() -> build_model_from_yaml(f; skip_compilation = true), devnull)
            mismatch[] = 0
            st = Base.CoreLogging.with_logger(_ChainMismatchCount()) do
                Helix.analyze_ss_structure(sp, sp.ss_initial)
            end
            @test mismatch[] == 0
            # Four unknowns (i, p_e, n__S, n__H), four equations, as at 0.3.
            @test length(st.lm_endog_vars) + length(st.steady_param_keys) == length(st.lm_eq_indices) == 4
        end
    end
end
