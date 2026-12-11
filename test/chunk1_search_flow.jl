# chunk1_search_flow.jl — LAUNCH.md v4 chunk 1, the one flow of a search
# (Vasudeva, 2026-11-30): the search monitor (convergence at ‖F‖ < ε only, the
# best iterate, the grind guard), the chain "the chosen method, then
# Levenberg–Marquardt, then stop", and ENGINE's row-crossing condition.
@testset "Chunk 1 — the search flow" begin

    @testset "(a) the monitor: the best iterate and the grind guard" begin
        m = Helix.SearchMonitor(; window = 5, factor = 0.5)
        Helix._search_note!(m, [1.0], 8.0)
        Helix._search_note!(m, [2.0], 9.0)          # worse: the best stays
        @test m.best_x == [1.0] && m.best_norm == 8.0
        Helix._search_note!(m, nothing, Inf)        # outside the bounds: no progress
        Helix._search_note!(m, [3.0], NaN)          # non-finite: never the best
        @test m.best_x == [1.0]
        @test !Helix._search_grinding(m)            # fewer evaluations than the window
        Helix._search_note!(m, [4.0], 7.0)
        Helix._search_note!(m, [5.0], 5.0)          # 8 → 5 over 5 evaluations: less than half
        @test Helix._search_grinding(m)
        Helix._search_note!(m, [6.0], 3.9)          # 8 → 3.9: more than half
        @test !Helix._search_grinding(m)
        @test m.best_x == [6.0]
        # A new stage keeps the best iterate and starts its record again.
        Helix._search_stage!(m; window = 5, factor = 0.99)
        @test isempty(m.trail) && m.best_x == [6.0] && m.factor == 0.99
        # Progress is the stage's own: this stage starts far above the best
        # iterate and halves at every evaluation, so it does not grind.
        for k in 1:8; Helix._search_note!(m, [7.0], 100.0 / 2^k); end
        @test !Helix._search_grinding(m)
        @test m.best_x == [7.0] && m.best_norm == 100.0 / 2^8
        for _ in 1:6; Helix._search_note!(m, [8.0], 0.39); end    # less than 1% in 5 evaluations
        @test Helix._search_grinding(m)
        # A search that has found no finite point grinds too.
        m2 = Helix.SearchMonitor(; window = 3)
        for _ in 1:4; Helix._search_note!(m2, nothing, Inf); end
        @test Helix._search_grinding(m2)
    end

    @testset "(b) `ss_solver: lm` stops at ‖F‖ < ε, not on a small step" begin
        # Until 2026-11-30 LM stopped on the RBC tutorial after 3 iterations at
        # ‖F‖ = 1.45e-8 against ε = 1e-8, because its step was smaller than ε.
        rbc_dir = joinpath(@__DIR__, "..", "tutorials", "rbc")
        text = read(joinpath(rbc_dir, "RBC-Tutorial.yaml"), String)
        key  = "ss_solver: \"newton\""
        @assert occursin(key, text)
        path = joinpath(rbc_dir, "_chunk1_tmp_$(rand(UInt32)).yaml")
        write(path, replace(text, key => "ss_solver: \"lm\""; count = 1))
        try
            d = get_steady_state(build_model(path)).diagnostics.initial
            @test d.converged
            @test d.resid_norm < 1e-8
        finally
            rm(path; force = true)
            rm(replace(path, ".yaml" => ".helix.log"); force = true)
        end
    end

    @testset "(c) the hand-over message names every reason" begin
        for reason in (:stall, :singular, :nonfinite, :out_of_bounds, :noconv), start in (:yaml, :best)
            msg = Helix.helix_msg(:HX_SS_LM_FALLBACK; label = "initial", solver = "Broyden",
                                  reason, start, w = 50, norm = 0.1)
            @test !occursin(r"\{\w+\}", msg)
        end
        msg = Helix.helix_msg(:HX_TR_GRIND; i = 30, w = 20, from = "1.0e-3", to = "8.0e-4")
        @test !occursin(r"\{\w+\}", msg) && occursin("20 iterations", msg)
        @test !occursin(r"\{\w+\}", Helix.helix_msg(:HX_HH_ROW_CROSSING))
    end

    @testset "(d) ENGINE: the rows of the curved grid must not cross" begin
        x = [1.0 1.0 1.0; 2.0 2.0 2.0; 3.0 3.0 3.0]       # x along the first index
        y = [1.0 2.0 3.0; 1.0 2.0 3.0; 1.0 2.0 3.0]       # y along the second: rows in order
        @test Helix._engine_2d_rows_ordered(x, y, [1.5, 2.5])
        y_cross = [1.0 2.0 3.0; 1.0 2.0 3.0; 1.0 3.0 2.0]  # rows 2 and 3 cross between x = 2 and 3
        @test !Helix._engine_2d_rows_ordered(x, y_cross, [2.9])
        @test Helix._engine_2d_rows_ordered(x, y_cross, [1.5])   # no crossing at this query
    end
end
