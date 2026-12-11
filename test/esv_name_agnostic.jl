# ESV/envelope naming must be name-agnostic (regression, 2026-08-03).
#
# The N=1 EGM fast path (`_compile_stage1_n1` / `_compile_stage3_n1`)
# hardcoded the canonical internal symbols `:_egm_a_prev` / `:_egm_Va_new`,
# while the AST normalizers mint them from the block's actual state and
# envelope names (`_egm_<state>_prev`, `_egm_<env>_new`). Every single-asset
# model so far named its state `a` and its envelope `Va`, so the two paths
# coincided byte-for-byte — until the WS-H tutorial rename (household bonds
# a → b, Va → Vb) surfaced the mismatch: the household stage-3 system lost
# its envelope unknown, the SS analyzer dropped the affected equations
# ("could not convert eq"), and find_ss floored at the 1e6 penalty.
#
# This test renames OneAsset_Test.yaml's state a → x (Va → Vx, HETERO(a.n)
# → HETERO(x.n)) on the fly and requires the identical steady state.

@testset "ESV name-agnostic EGM compile (a→x rename ≡ canonical)" begin
    src_path = joinpath(@__DIR__, "OneAsset_Test.yaml")
    src      = read(src_path, String)

    renamed = replace(src,
        "value: \"HETERO(a.n)\""                        => "value: \"HETERO(x.n)\"",
        "- state: \"a(-1)\""                             => "- state: \"x(-1)\"",
        "- policy: \"a\""                                => "- policy: \"x\"",
        "expression: \"β * Va(+1) + μx = λ\""            => "expression: \"β * Vx(+1) + μx = λ\"",
        "expression: \"c + a = ((1 + r)*a(-1)) + (w * n * e) + ((Div) * e) - ((Tax) * e) \"" =>
        "expression: \"c + x = ((1 + r)*x(-1)) + (w * n * e) + ((Div) * e) - ((Tax) * e) \"",
        "expression: \"a >= 0\""                         => "expression: \"x >= 0\"",
        "envelope_var: \"Va\""                           => "envelope_var: \"Vx\"",
        "envelope_condition: \"Va = λ * (1 + r)\""       => "envelope_condition: \"Vx = λ * (1 + r)\"",
        "expression: \"A = Σ(a)\""                       => "expression: \"A = Σ(x)\"")
    @assert renamed != src "OneAsset_Test.yaml layout changed — update the rename splices"
    @assert !occursin("Va", renamed) "stale Va reference survived the splice"

    tmp_path = joinpath(@__DIR__, "_esv_rename_tmp.yaml")
    write(tmp_path, renamed)

    try
        base = build_model(src_path)
        ren  = build_model(tmp_path)

        ss_base = get_steady_state(base)
        ss_ren  = get_steady_state(ren)

        # The canonical fixture must itself converge, and the renamed model
        # must reproduce it exactly (same equations, same grids, same
        # calibration — only symbol names differ).
        for v in (:Y, :L, :w, :π, :Div, :Tax, :r, :β, :A, :C, :N)
            @test isapprox(ss_base.ss_initial.vars[v], ss_ren.ss_initial.vars[v];
                           atol = 1e-9)
        end
    finally
        rm(tmp_path; force = true)
    end
end
