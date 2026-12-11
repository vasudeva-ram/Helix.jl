# message_registry.jl — health checks for the message registry (WEB_PLAN W1).
#
# The registry's promise is structural: stable well-formed ids, complete
# runtime fields, templates that render with no stray placeholders, and a
# rendering path that never throws while reporting a failure. Wording is the
# user's domain (Docs/registry_batch1_steady_state.md) and is not asserted.

@testset "MessageRegistry — registry health & rendering" begin
    reg = Helix.MESSAGE_REGISTRY
    @test !isempty(reg)

    for (id, entry) in reg
        @testset "$id" begin
            @test occursin(r"^HX(-[A-Z0-9]+)+$", id)
            for f in ("stage", "severity", "surface", "docs", "title", "message")
                @test haskey(entry, f)
            end
            @test entry["stage"] in
                  ("parse", "build", "steady_state", "jacobian", "transition", "results")
            @test entry["severity"] in
                  ("stops_solve", "result_not_usable", "advisory", "progress")
            @test entry["surface"] in ("print", "log")
            @test entry["docs"] in ("full", "compact")
            # A variants table holds phrases only. A field written below a
            # `[…variants.x]` header belongs to that table (TOML scoping), so
            # a misplaced `means`/`do` would vanish from the entry.
            for (_, table) in get(entry, "variants", Dict{String,Any}())
                @test all(v -> v isa String, values(table))
            end
            haskey(entry, "means") && @test entry["means"] isa String
            haskey(entry, "do") && @test entry["do"] isa Vector
            haskey(entry, "see_also") && @test entry["see_also"] isa Vector
        end
    end

    # Rendering: id prefix, interpolation, float formatting, no stray braces.
    msg = helix_msg(:HX_SS_NOCONV; label = "initial", norm = 1.23456789e-4,
                    n = 12, pl = "s", tol = 1e-9)
    # Log form: id, then the label-carrying headline, then the body.
    @test startswith(msg, "[HX-SS-NOCONV] initial steady state not found — ‖F‖")
    @test occursin("0.000123457", msg)      # 6 significant digits
    @test !occursin(r"\{\w+\}", msg)

    # Variant substitution, including a variant phrase with its own placeholder.
    msg = helix_msg(:HX_SS_LM_FALLBACK; label = "ending", solver = "broyden",
                    reason = :stall, w = 40, start = :best, norm = 0.1)
    @test occursin("stopped making progress", msg) && occursin("40", msg) && occursin("best point", msg)
    @test !occursin(r"\{\w+\}", msg)
    msg = helix_msg(:HX_SS_LM_FALLBACK; label = "ending", solver = "newton",
                    reason = :noconv, w = 40, start = :yaml, norm = 0.25)
    @test occursin("did not converge", msg) && occursin("0.25", msg) &&
          occursin("YAML guesses", msg)

    # A missing kwarg leaves the placeholder visible — never throws.
    msg = helix_msg(:HX_SS_NOCONV; label = "initial")
    @test occursin("{norm}", msg)

    # An unregistered id degrades to a labeled fallback — never throws.
    @test occursin("unregistered", helix_msg(:HX_NOT_A_REAL_ID; x = 1))

    # helix_error throws an ErrorException carrying the rendered message.
    err = try
        helix_error(:HX_SS_BADSOLVER; s = :bogus)
        nothing
    catch e
        e
    end
    @test err isa ErrorException
    # The thrown display block: headline · body · typed code line.
    @test occursin("error code: HX-SS-BADSOLVER", err.msg) && occursin(":bogus", err.msg)

    # The ✓/✗ progress closers (batch-1 §A layout, settled 2026-08-12).
    msg = helix_msg(:HX_RUN_SS_DONE; norm = 1.7e-9, t = 13.0)
    @test occursin("✓ Converged", msg) && occursin("13.0 s", msg)
    msg = helix_msg(:HX_RUN_SS_FAIL; n = 350, pl = "s", t = 126.0)
    @test occursin("✗ Did not converge after 350 iterations", msg)
    # One iteration is singular (2026-11-21): the callers pass `pl = _pl(n)`.
    @test Helix._pl(1) == "" && Helix._pl(0) == "s" && Helix._pl(350) == "s"
    @test occursin("after 1 iteration (", helix_msg(:HX_RUN_SS_FAIL; n = 1, pl = Helix._pl(1), t = 2.0))
    @test !occursin("reached", msg)   # thinned closer: ‖F‖ lives in HX-SS-NOCONV only

    # The display block (settled 2026-08-13): headline first, body in sentence
    # case, typed code line; `full trace:` only for result_not_usable /
    # stops_solve and only when a log is open (none here).
    txt = Helix._display_text(:HX_SS_NOCONV, "warning";
                              label = "initial", norm = "3.2e-4", n = 350, pl = "s", tol = 1e-8)
    lines = split(txt, '\n')
    @test lines[1] == "Initial steady state not found"
    @test startswith(lines[2], "‖F‖ = 3.2e-4 after 350 iterations")
    @test any(l -> l == "warning code: HX-SS-NOCONV", lines)
    # Headline falls back to the title as written (sentence case, 2026-09-20).
    @test Helix._render_headline(Helix.registry_entry(:HX_SS_LM_FALLBACK)) ==
          "Solver handed off to Levenberg–Marquardt"
    @test startswith(Helix._render_headline(Helix.registry_entry(:HX_SS_STEADY_UNKNOWN)),
                     "STEADY")

    # The headline takes a variant's phrase, as the body does.
    e = Helix.registry_entry(:HX_RES_VAR_NOTFOUND)
    @test Helix._render_headline(e; name = :x, where = :sequences) ==
          "Variable :x not found in solved.sequences"
    e = Helix.registry_entry(:HX_RES_POLICY_NOTFOUND)
    @test Helix._render_headline(e; name = :c, where = :transition) ==
          ":c is not a policy in the solved transition's policies"
    @test !occursin(" in sequences",
                    Helix.helix_msg(:HX_RES_VAR_NOTFOUND; name = :x, where = :sequences, available = "y"))

    # Compact norm display (one decimal digit; fixed inside [0.1, 1000)).
    @test Helix._fmt_norm(4.13496e-10) == "4.1e-10"
    @test Helix._fmt_norm(0.000321)    == "3.2e-4"
    @test Helix._fmt_norm(0.0542027)   == "5.4e-2"
    @test Helix._fmt_norm(12.72)       == "12.7"
    @test Helix._fmt_norm(212.04)      == "212.0"
    @test Helix._fmt_norm(1.23e6)      == "1.2e6"
    @test Helix._fmt_norm(0.0)         == "0.0"
    @test Helix._fmt_norm(9.96e-5)     == "1.0e-4"   # mantissa rounds up a decade
end

@testset "MessageRegistry — surface routing & the per-solve log" begin
    logdir = mktempdir()
    withenv("HELIX_LOG_DIR" => logdir) do
        Helix._log_start!("Registry Test (synthetic)")
        path = solve_log_path()
        @test path !== nothing && isfile(path)
        @test startswith(basename(path), "registry-test")   # slugified label

        # helix_print: surface routes the display. EVAL is surface=log — the
        # log records every call (id-prefixed), the screen NEVER shows it
        # (its screen counterpart is the ephemeral `searching` heartbeat).
        # DONE is surface=print: body only (no id prefix) on screen.
        out = tempname()
        open(out, "w") do io
            redirect_stdout(io) do
                helix_print(:HX_RUN_SS_EVAL; label = "initial",
                            solver = "broyden", n = 7, norm = 0.5)
                helix_print(:HX_RUN_SS_EVAL; display = true, label = "initial",
                            solver = "broyden", n = 25, norm = 0.25)
                helix_print(:HX_RUN_SS_DONE; norm = 1.7e-9, t = 13.0)
            end
        end
        shown = read(out, String)
        @test !occursin("evaluation", shown)                # log-surfaced: never on screen
        @test occursin("✓ Converged  ‖F‖ = 1.7e-9   (total search time: 13.0 s)", shown)
        @test !occursin("[HX-RUN-SS-DONE]", shown)          # no id prefix on screen
        logged = read(path, String)
        @test occursin("[HX-RUN-SS-EVAL] [initial] broyden evaluation 7", logged)
        @test occursin("[HX-RUN-SS-EVAL] [initial] broyden evaluation 25", logged)
        @test occursin("[HX-RUN-SS-DONE] ✓ Converged", logged)

        # helix_warn tees to the log (severity-tagged) and still displays.
        @test_logs (:warn, r"^Initial steady state not found\n.*\nwarning code: HX-SS-NOCONV\nfull trace: "s) helix_warn(
            :HX_SS_NOCONV; label = "initial", norm = 0.1, n = 3, pl = "s", tol = 1.0e-9)
        @test occursin("WARN  [HX-SS-NOCONV]", read(path, String))

        # helix_error tees before throwing.
        @test_throws ErrorException helix_error(:HX_SS_BADSOLVER; s = :bogus)
        @test occursin("ERROR [HX-SS-BADSOLVER]", read(path, String))

        # Quiet background work never touches the user's log.
        size_before = filesize(path)
        Base.ScopedValues.with(Helix.FLOW_QUIET => true) do
            helix_print(:HX_RUN_SS_EVAL; label = "x", solver = "lm", n = 1, norm = 1.0)
            Helix._log_line("should not appear")
        end
        @test filesize(path) == size_before

        # Pipeline continuity: the first solve of a just-built spec continues
        # the build's log; a later run opens its own path (here the
        # HELIX_LOG_DIR override names it after the label).
        Helix._log_start!("pipeline")
        build_path = solve_log_path()
        fake_spec = Ref(:fake)                     # any object; identity is the key
        Helix._log_mark_build!(fake_spec)
        Helix._log_continue_or_start!(fake_spec, "fake")
        @test solve_log_path() == build_path       # continued the build's log
        Helix._log_continue_or_start!(fake_spec, "fake")
        @test solve_log_path() != build_path       # marker consumed → own path
        @test endswith(solve_log_path(), "fake.helix.log")

        # Overwrite-per-run: the same model's next run reuses the SAME file,
        # truncated.
        Helix._log_line("old-run content")
        size_old = filesize(solve_log_path())
        Helix._log_continue_or_start!(fake_spec, "fake")
        @test filesize(solve_log_path()) < size_old

        # Stage headers land in the (current) log too.
        open(out, "w") do io
            redirect_stdout(io) do
                t0 = Helix._stage_begin(:jacobian)
                Helix._stage_end(:jacobian, t0)
            end
        end
        current = read(solve_log_path(), String)
        @test occursin("── Jacobian", current)
        @test occursin("── Jacobian done (", current)
    end
end

@testset "MessageRegistry — batch 2a (Jacobian stage)" begin
    # List truncation (cross-batch display rule minted at batch 2a).
    @test Helix._fmt_var_list([:r, :w, :Y]) == "r, w, Y"
    @test Helix._fmt_var_list([:a, :b, :c, :d, :e, :f]) == "a, b, c, d, e, f"
    @test Helix._fmt_var_list([:a, :b, :c, :d, :e, :f, :g, :h]) ==
          "a, b, c, d, e, f … (+2 more, see log)"

    # HX-JAC-NONSQUARE throws the display block (headline · body · code line).
    err = try
        Helix.helix_error(:HX_JAC_NONSQUARE; n_eq = 9, n_endog = 8)
        nothing
    catch e
        e
    end
    @test err isa ErrorException
    @test startswith(err.msg, "System is not square")
    @test occursin("9 equations but 8 endogenous", err.msg)
    @test occursin("error code: HX-JAC-NONSQUARE", err.msg)

    # HX-JAC-ENZCOMP (Enzyme's first-call compile) was retired on 2026-11-01,
    # when Helix stopped using Enzyme.
    @test Helix.registry_entry(:HX_JAC_ENZCOMP) === nothing

    # Batch 2 (transition) — outer iter line and the ✓/✗ closers.
    msg = helix_msg(:HX_RUN_TR_ITER; i = 2, norm = "1.2e-3", t = 13.9, tail = "")
    @test occursin("iter 2   ‖f‖ = 1.2e-3   (13.9 s)", msg) && !occursin(r"\{\w+\}", msg)
    # The row's tail (2026-11-21): the inner solve's iterations and a halved step.
    @test Helix._tr_iter_tail(0.5, ("GMRES", 14, true)) == "   GMRES: 14 iterations · step α = 0.5"
    @test Helix._tr_iter_tail(1.0, ("Adaptive Richardson", 300, false)) ==
          "   Adaptive Richardson: 300 iterations (limit reached)"
    @test Helix._tr_iter_tail(1.0, ("GMRES", 1, true)) == "   GMRES: 1 iteration"
    @test Helix._tr_iter_tail(1.0, nothing) == ""
    @test helix_msg(:HX_RUN_TR_ITER0; norm = "6.9e-3") == "[HX-RUN-TR-ITER0] iter 0   ‖f‖ = 6.9e-3"
    # The solve summary (2026-11-21): two lines.
    @test helix_msg(:HX_RUN_SUMMARY; total = "47 s") == "[HX-RUN-SUMMARY] Total time: 47 s"
    @test helix_msg(:HX_RUN_SUMMARY_COMPILE; compile = "22 s") ==
          "[HX-RUN-SUMMARY-COMPILE] Compile time: 22 s"
    # ‖ΔF₀‖ is off the screen (logged instead).
    @test !occursin("ΔF₀", helix_msg(:HX_RUN_TR_PERT_DONE; n = 1, pl = "", t = 1.8))
    @test !occursin("ΔF₀", helix_msg(:HX_RUN_TR_X0_PERT; n = 1, pl = "", t = 1.7))
    msg = helix_msg(:HX_RUN_TR_DONE; norm = "4.3e-10", n = 4, pl = "s", t = 61.2)
    @test occursin("✓ Converged  ‖f‖ = 4.3e-10   (4 iterations, total search time: 61.2 s)", msg)
    msg = helix_msg(:HX_RUN_TR_DONE; norm = "5.7e-9", n = 1, pl = Helix._pl(1), t = 0.1)
    @test occursin("(1 iteration, total search time: 0.1 s)", msg)
    msg = helix_msg(:HX_RUN_TR_FAIL; n = 4, pl = "s", t = 126.0)
    @test occursin("✗ Did not converge after 4 iterations", msg)
    @test !occursin("‖f‖ =", helix_msg(:HX_RUN_TR_FAIL; n = 4, pl = "s", t = 1.0))  # thinned ✗

    # Unified inner-solve closer (settled 2026-08-14): one entry, both solvers.
    msg = helix_msg(:HX_RUN_TR_INNER_DONE; solver = "richardson",
                    outcome = :converged, n = 41, pl = "s")
    @test occursin("Inner solve (richardson): converged in 41 iterations", msg)
    msg = helix_msg(:HX_RUN_TR_INNER_DONE; solver = "gmres", outcome = :maxiter,
                    n = 600, pl = "s", detail = "residual = 0.001")
    @test occursin("did not converge after 600 iterations (residual = 0.001)", msg)
    @test occursin("line search will vet", msg)

    # Backtrack log record, with and without the non-finite tail.
    msg = helix_msg(:HX_RUN_TR_BACKTRACK; i = 3, alpha = 0.5, norm = "15.2",
                    nonfinite = "")
    @test occursin("iter 3: α → 0.5 — trial rejected (‖f_trial‖ = 15.2)", msg)
    @test !occursin(r"\{\w+\}", msg)

    # LM-SWITCH reason variants; NOCONV; solver display names.
    msg = helix_msg(:HX_TR_LM_SWITCH; reason = :kernel, solver = :gmres)
    @test occursin("machine-zero mixed kernel", msg) &&
          occursin("from gmres to lm", msg)
    msg = helix_msg(:HX_TR_NOCONV; norm = "3.2e-4", n = 100, pl = "s", tol = 1.0e-8)
    @test occursin("for diagnosis only", msg) && !occursin(r"\{\w+\}", msg)
    @test Helix._tr_solver_display(:richardson) == "Adaptive Richardson"
    @test Helix._tr_solver_display(:adaptive_richardson) == "Adaptive Richardson"   # the YAML value
    @test Helix._tr_solver_display(:lm) == "LM (damped least-squares)"
    @test Helix._tr_solver_display(:gmres) == "GMRES"

end


@testset "MessageRegistry — KKT-fallback routing (TODO §5, 2026-08-18)" begin
    # The per-eval trace is log-only; the accepted-point notice displays.
    @test Helix._surface(:HX_SS_KKT_FALLBACK) == "log"
    @test Helix._surface(:HX_SS_KKT_AT_SS)    == "print"
    logdir = mktempdir()
    withenv("HELIX_LOG_DIR" => logdir) do
        Helix._log_start!("KKT Routing Test (synthetic)")
        path = solve_log_path()
        @test_logs helix_warn(:HX_SS_KKT_FALLBACK; maxlog = 8, n = 3, n_benign = 1)   # silent on screen
        @test occursin("WARN  [HX-SS-KKT-FALLBACK]", read(path, String))
        @test_logs (:warn, r"3 cell\(s\) had no KKT-feasible branch at the accepted steady state"s) helix_warn(
            :HX_SS_KKT_AT_SS; n = 3, n_benign = 1)
        Helix._log_close!()
    end
    # The accept-point helper reads the search's stash: silent when clean, one
    # notice otherwise, and silent outside a search (no accepted point there).
    Helix.with(Helix._SEARCH_STATE => Helix.SearchState()) do
        @test_logs Helix._kkt_at_ss_notice!()
        Helix._kkt_stash!([(1, 1, 1e-3), (2, 1, 0.0)], 1)
        @test_logs (:warn, r"1 cell\(s\) had no KKT-feasible branch at the accepted"s) Helix._kkt_at_ss_notice!()
    end
    @test_logs Helix._kkt_at_ss_notice!()
end

@testset "SolveFlow — search rows and the live line (2026-11-21)" begin
    # Off a TTY the live line never prints; the rows are durable lines,
    # indented as sub-lines (`_SUB`).
    # :check mode (broyden, anderson): a row with the best ‖F‖ so far once one
    # is due; a poke from the working thread can print it (no ticker needed);
    # after close the poke is a no-op.
    hb  = Helix.SearchHeartbeat()
    out = tempname()
    open(out, "w") do io
        redirect_stdout(io) do
            Helix._heartbeat!(hb, 12.5)          # first eval: starts the phase, no row
            Helix._heartbeat!(hb, 30.0)          # a worse eval: the best stays 12.5
            Helix._ss_hb_poke!()                 # no check due yet: nothing
            hb.lastcheck = time() - 2 * Helix._CHECK_SECONDS
            Helix._ss_hb_poke!()                 # due: one check row
            Helix._heartbeat_close!(hb)
            hb.lastcheck = time() - 2 * Helix._CHECK_SECONDS
            Helix._ss_hb_poke!()                 # closed: nothing
        end
    end
    lines = filter(!isempty, split(read(out, String), '\n'))
    @test count(l -> occursin("‖F‖ = 12.5", l), lines) == 1
    @test all(l -> startswith(l, Helix._SUB), lines)
    @test !any(l -> occursin("searching", l), lines)
    @test Helix._SS_HB_ACTIVE[] === nothing

    # :iter mode (newton, lm): a row per iteration from iter 0, the last one
    # at the end if the search moved after its last Jacobian call.
    hb = Helix.SearchHeartbeat(); hb.mode = :iter
    out = tempname()
    open(out, "w") do io
        redirect_stdout(io) do
            Helix._heartbeat!(hb, 4.0);  Helix._ss_iter!(hb, 4.0)    # iter 1 starts at 4.0
            Helix._heartbeat!(hb, 0.5);  Helix._ss_iter!(hb, 0.5)    # iter 1 ends, iter 2 starts
            Helix._heartbeat!(hb, 1e-9)                               # a trial of iter 2
            Helix._ss_search_end!(hb, 1e-9)                           # iter 2 ends
            Helix._heartbeat_close!(hb)
        end
    end
    lines = filter(!isempty, split(read(out, String), '\n'))
    @test any(l -> occursin(r"iter 0\s+‖F‖ = 4\.0$", l), lines)
    @test any(l -> occursin(r"iter 1\s+‖F‖ = 0\.5\s+\(", l), lines)
    @test any(l -> occursin(r"iter 2\s+‖F‖ = 1\.0e-9\s+\(", l), lines)
    @test length(lines) == 3
    # NLsolve's order (2026-11-21 run): the first Jacobian BEFORE the first
    # residual; a search that converged at its start stopped where it last
    # asked for a Jacobian (moved = false): iter 0 only, and once only.
    hb = Helix.SearchHeartbeat(); hb.mode = :iter
    out = tempname()
    open(out, "w") do io
        redirect_stdout(io) do
            Helix._heartbeat!(hb, 4.0);  Helix._ss_iter!(hb, 4.0)    # g! at x0: starts, iter 0
            Helix._heartbeat!(hb, 4.0)                                # f! at x0: converged
            Helix._ss_search_end!(hb, 4.0; moved = false)
            Helix._ss_search_end!(hb, 4.0; moved = false)            # a second call: nothing
            Helix._heartbeat_close!(hb)
        end
    end
    lines = filter(!isempty, split(read(out, String), '\n'))
    @test length(lines) == 1 && occursin(r"iter 0\s+‖F‖ = 4\.0$", lines[1])
    # A search that never asked for a Jacobian prints its iter 0 row at the end.
    hb = Helix.SearchHeartbeat(); hb.mode = :iter
    out = tempname()
    open(out, "w") do io
        redirect_stdout(io) do
            Helix._heartbeat!(hb, 7.8e-16)
            Helix._ss_search_end!(hb, 7.8e-16)
            Helix._heartbeat_close!(hb)
        end
    end
    lines = filter(!isempty, split(read(out, String), '\n'))
    @test length(lines) == 1 && occursin(r"iter 0\s+‖F‖ = 7\.8e-16$", lines[1])
    # LM thins its rows (2026-11-21): a row for each of iterations 0–20, then
    # one per _CHECK_SECONDS; the last iteration's row always prints.
    hb = Helix.SearchHeartbeat(); hb.mode = :iter; hb.thin = true
    out = tempname()
    open(out, "w") do io
        redirect_stdout(io) do
            for k in 0:29                                    # 30 Jacobians, fast
                Helix._heartbeat!(hb, 1.0 / (k + 1)); Helix._ss_iter!(hb, 1.0 / (k + 1))
            end
            Helix._ss_search_end!(hb, 1.0 / 30; moved = false)   # stopped at the last Jacobian
            Helix._heartbeat_close!(hb)
        end
    end
    lines = filter(!isempty, split(read(out, String), '\n'))
    @test length(lines) == 22                                    # iter 0–20, then iter 29
    @test occursin(r"iter 20\s", lines[21]) && occursin(r"iter 29\s+‖F‖ = 3\.3e-2", lines[22])
    hb = Helix.SearchHeartbeat(); hb.mode = :iter; hb.thin = true
    out = tempname()
    open(out, "w") do io
        redirect_stdout(io) do
            for k in 0:22
                Helix._heartbeat!(hb, 1.0); Helix._ss_iter!(hb, 1.0)
            end                                                  # rows 0–20; iter 21 held
            hb.lastrow = time() - 2 * Helix._CHECK_SECONDS       # 5 s pass
            Helix._heartbeat!(hb, 0.5); Helix._ss_iter!(hb, 0.5)  # iter 23 is due: a row
            Helix._ss_search_end!(hb, 0.5; moved = false)
            Helix._heartbeat_close!(hb)
        end
    end
    lines = filter(!isempty, split(read(out, String), '\n'))
    @test length(lines) == 22 && occursin(r"iter 23\s+‖F‖ = 0\.5", lines[22])
end


@testset "MessageRegistry — branch-discard routing + feed maxlog (live pass 2026-08-28)" begin
    @test Helix._surface(:HX_SS_BRANCH_NOCOL) == "log"
    @test Helix._surface(:HX_SS_NOCOL_AT_SS)  == "print"
    # The accept-point helper reports discarded branches from the search's stash.
    Helix.with(Helix._SEARCH_STATE => Helix.SearchState()) do
        Helix._nocol_stash!(["Bool[0, 1]"])
        @test_logs (:warn, r"1 KKT branch\(es\) had no valid column at the accepted steady state"s) Helix._kkt_at_ss_notice!()
        Helix._nocol_stash!(String[])
        @test_logs Helix._kkt_at_ss_notice!()
    end
    # One display quota per id and per solve, for the terminal and the Monitor feed
    # alike (2026-11-29; until then the terminal used Julia's per-process counter).
    # The display that uses up the quota is followed by HX-RUN-REPEATS, once.
    evs = Any[]
    kkt() = helix_warn(:HX_SS_KKT_AT_SS; maxlog = 2, n = 1, n_benign = 0)
    Helix._stage_reset!()
    Base.ScopedValues.with(Helix.FLOW_EVENT_SINK => ev -> push!(evs, ev)) do
        @test_logs (:warn, r"KKT-feasible"s) kkt()
        @test_logs (:warn, r"KKT-feasible"s) (:warn, r"appeared 2 times in this solve"s) kkt()
        for _ in 1:3
            @test_logs kkt()                       # nothing on the terminal
        end
    end
    @test count(ev -> ev.kind === :message && ev.id == "HX-SS-KKT-AT-SS", evs) == 2
    @test count(ev -> ev.kind === :message && ev.id == "HX-RUN-REPEATS", evs) == 1
    # An error that a caller swallows reaches the feed at most three times a solve.
    Helix._stage_reset!(); empty!(evs)
    Base.ScopedValues.with(Helix.FLOW_EVENT_SINK => ev -> push!(evs, ev)) do
        for _ in 1:6
            try Helix.helix_error(:HX_PARSE_RESERVED_NAME; name = "T", where = "x") catch end
        end
    end
    @test count(ev -> ev.kind === :message && ev.id == "HX-PARSE-RESERVED-NAME", evs) == 3
    Helix._stage_reset!()          # a new solve gets a fresh quota
    empty!(evs)
    Base.ScopedValues.with(Helix.FLOW_EVENT_SINK => ev -> push!(evs, ev)) do
        @test_logs (:warn, r"KKT-feasible"s) match_mode = :any helix_warn(:HX_SS_KKT_AT_SS; maxlog = 2, n = 1, n_benign = 0)
    end
    @test count(ev -> ev.kind === :message, evs) == 1
end


@testset "MessageRegistry — display wrapping keeps the warning box intact (live pass 2026-08-28)" begin
    w = Helix._wrap_display_line
    @test w("short line", 40) == "short line"
    long = join(fill("word", 30), " ")          # 149 chars
    wrapped = w(long, 40)
    @test all(length(l) <= 40 for l in split(wrapped, '\n'))
    @test replace(wrapped, '\n' => ' ') == long   # nothing lost, nothing reordered
    @test w("full trace: /a/very/long/path/that/must/never/be/broken/into/pieces/because/it/is/a/path.log", 40) ==
          "full trace: /a/very/long/path/that/must/never/be/broken/into/pieces/because/it/is/a/path.log"
    # Non-TTY width is fixed (the web raw-log pane shows the same intact box).
    @test Helix._DISPLAY_WIDTH_NONTTY == 96
end
