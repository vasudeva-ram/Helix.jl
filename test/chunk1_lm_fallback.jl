# chunk1_lm_fallback.jl — LAUNCH.md v4 chunk 1 (2026-11-29, revised 2026-11-30).
#
# When the chosen method cannot finish, the search hands over to
# Levenberg–Marquardt. Nothing of the household's cached state crosses the
# hand-over (cache review, item 2), and LM starts from the best iterate of the
# search so far (Vasudeva, 2026-11-30). Until 2026-11-30 LM started from the
# guesses whenever the method had left the bounds, and this test asserted that
# such a fallback equals the search of `ss_solver: lm` bit for bit; that holds
# now only when the method found nothing better than the guesses. Here: the
# Krusell–Smith tutorial with bounds that exclude the steady state. Neither
# search can converge; both must end with a finite point and say so.
@testset "Chunk 1 — a search that cannot converge ends cleanly, with or without a hand-over (slow)" begin
    dir = joinpath(@__DIR__, "..", "tutorials", "krusell_smith")
    text = read(joinpath(dir, "KrusellSmith-Tutorial.yaml"), String)
    for (a, b) in ("w: 1.3, (0.0, Inf)" => "w: 2.5, (2.0, 3.0)",
                   "K̃: 7.5, (0.0, Inf)" => "K̃: 25.0, (20.0, 30.0)",
                   "rk: 0.085, (0.0, 1.0)" => "rk: 0.5, (0.4, 1.0)")
        @assert occursin(a, text)
        text = replace(text, a => b; count = 1)
    end
    function search(text)
        path = joinpath(dir, "_chunk1_tmp_$(rand(UInt32)).yaml")
        write(path, text)
        try
            return get_steady_state(build_model(path)).diagnostics.initial
        finally
            rm(path; force = true)
            rm(replace(path, ".yaml" => ".helix.log"); force = true)
        end
    end
    lm_key = "  solver: \"gmres\""
    @assert occursin(lm_key, text)
    d_fallback = search(text)
    d_lm       = search(replace(text, lm_key => lm_key * "\n  ss_solver: \"lm\""; count = 1))
    @test !d_fallback.converged && !d_lm.converged
    @test all(isfinite, d_fallback.point) && all(isfinite, d_lm.point)
    @test all(isfinite, d_fallback.resid) && all(isfinite, d_lm.resid)
end

# The chain "the chosen method, then Levenberg–Marquardt, then stop" (Vasudeva,
# 2026-11-30), on two searches that failed before it:
#   - `ss_solver: anderson` on the OLG tutorial ended in NLsolve's exception "the
#     evaluation of the following equation(s) resulted in a non-finite number";
#   - `ss_solver: broyden` on the Krusell–Smith tutorial took 36 minutes, and LM
#     then started from Broyden's last iterate (‖F‖ = 1.1e-2), not its best.
@testset "Chunk 1 — a failing method hands over to LM (slow)" begin
    function search(rel, ss_solver)
        src  = joinpath(@__DIR__, "..", "tutorials", rel)
        text = read(src, String)
        text = occursin(r"(?m)^\s+ss_solver:.*$", text) ?
               replace(text, r"(?m)^(\s+)ss_solver:.*$" => SubstitutionString("\\1ss_solver: \"$(ss_solver)\""); count = 1) :
               replace(text, r"(?m)^solution:\s*$" => "solution:\n  ss_solver: \"$(ss_solver)\""; count = 1)
        path = joinpath(dirname(src), "_chunk1_tmp_$(rand(UInt32)).yaml")
        write(path, text)
        try
            t = @elapsed (d = get_steady_state(build_model(path)).diagnostics.initial)
            return d, t
        finally
            rm(path; force = true)
            rm(replace(path, ".yaml" => ".helix.log"); force = true)
        end
    end
    d, _ = @test_logs (:info, r"HX-SS-LM-FALLBACK"s) match_mode = :any search("olg/OLG-Tutorial.yaml", "anderson")
    @test d.converged
    d, t = @test_logs (:info, r"stopped making progress.*HX-SS-LM-FALLBACK"s) match_mode = :any search("krusell_smith/KrusellSmith-Tutorial.yaml", "broyden")
    @test d.converged
    @test t < 600      # 2172 s before the grind guard; about 50 s with it
end

