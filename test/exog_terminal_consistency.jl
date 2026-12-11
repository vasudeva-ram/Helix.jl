# Exogenous-path terminal consistency (general Helix guard, shipped 2026-07-28
# opportunistically off the WS-B close-out; TODO.md spec 2026-07-24). The
# transition stack pads terminal boundary columns with ENDING-SS values, so a
# path whose last entry differs from the ending SS silently solves a hybrid
# experiment (or stalls Newton on the contradiction — hit live 2026-07-28:
# τ_c_P path ≡ 0 vs `fixed: τ_c_P: 0.21`). Always a stop (the opt-out keyword
# was removed on 2026-12-02).

@testset "check_exog_terminal_consistency" begin
    ss_end = (vars = (Z = 1.0, τ = 0.21, K = 3.0),)

    # matched paths pass silently (K is endogenous — not in the paths)
    ok = (Z = [1.02, 1.01, 1.0], τ = fill(0.21, 3))
    @test Helix.check_exog_terminal_consistency(ok, ss_end) === nothing

    # asymptotic decay within tolerance passes
    near = (Z = [1.02, 1.0 + 1e-9], τ = fill(0.21, 2))
    @test Helix.check_exog_terminal_consistency(near, ss_end) === nothing

    # mismatch → hard error naming the variable and both values
    bad = (Z = [1.02, 1.01, 1.0], τ = [0.21, 0.21, 0.0])
    err = try
        Helix.check_exog_terminal_consistency(bad, ss_end); nothing
    catch e
        sprint(showerror, e)
    end
    @test err !== nothing
    @test occursin("τ", err) && occursin("0.0", err) && occursin("0.21", err)
    # The keyword that turned the stop into a warning was removed on 2026-12-02
    # (Vasudeva: "an error always"); neither the function nor the solve takes it.
    @test !occursin("allow_terminal_mismatch", err)
    @test_throws MethodError Helix.check_exog_terminal_consistency(bad, ss_end;
                                                                   allow_terminal_mismatch = true)

    # exog keys absent from ss vars are skipped, not errors
    extra = (W_only_path = [1.0, 2.0],)
    @test Helix.check_exog_terminal_consistency(extra, ss_end) === nothing
end
