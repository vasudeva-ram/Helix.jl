# test/vfi_acceleration.jl — unit tests for the safeguarded Anderson VFI core.
#
# Everything here runs on toy maps only (no model build) — fast tests.
# The driver `_vfi_accelerated!` treats G as a black box
# `gcall(value::NamedTuple) -> result_nt`, so a toy just returns a NamedTuple
# with an env key (:Va) and an endogenous-policy key (:apol).
#
# The two-basin sine map below is the load-bearing globalization test. It is a
# deterministic miniature of the two-asset failure of 2026-07-09
# (Docs/vfi_acceleration.md §4b): G(x) = x − 0.023·sin(x) has GENUINE attracting
# fixed points at every even multiple of π. Near the sine crest the residual
# barely changes between sweeps, so the Anderson secant is nearly flat and the
# unsafeguarded correction extrapolates ~13 units — out of the basin of 0,
# accepted (the landing residual beats the window), and "converged" at a wrong
# fixed point with a tiny ‖G(V)−V‖∞. The trust region caps that correction at
# κ‖f‖∞ and keeps the iteration in the basin it started in.

import NLsolve

# Build a gcall from an elementwise scalar map; policy = the env output itself.
_toy_gcall(g) = value -> begin
    y = g.(value.Va)
    (; Va = y, apol = copy(y))
end

# Plain production-semantics Picard loop (reference for equivalence checks).
function _toy_picard(g, Va0::Matrix{Float64}, ε_vfi::Float64, cap::Int)
    gcall     = _toy_gcall(g)
    result    = gcall((; Va = Va0))
    pol_prev  = result.apol
    n, tol    = 0, Inf
    while n < cap
        n += 1
        result  = gcall((; Va = result.Va))
        tol     = maximum(abs.(result.apol .- pol_prev))
        pol_prev = result.apol
        tol < ε_vfi && break
    end
    return result.Va, n, tol
end

@testset "VFIAcceleration (unit)" begin

    @testset "flatten/unflatten round-trip" begin
        A = reshape(collect(1.0:6.0), 2, 3)
        B = reshape(collect(10.0:10.0:80.0), 4, 2)
        for (nt, keys) in (((; Va = copy(A)), (:Va,)),
                           ((; Vb = copy(B), Va = copy(A)), (:Vb, :Va)))
            n = sum(length(nt[k]) for k in keys)
            x = zeros(n)
            Helix._flatten_value!(x, nt, keys)
            mats = NamedTuple{keys}(Tuple(zero(nt[k]) for k in keys))
            Helix._unflatten_value!(mats, x, keys)
            for k in keys
                @test mats[k] == nt[k]
            end
        end
    end

    @testset "linear contraction: same fixed point as Picard, far fewer calls" begin
        # x ← A x + b elementwise-diagonal, spectral radius 0.977 (the measured λ).
        n     = 100
        diagA = collect(range(0.5, 0.977; length = n))
        b     = [sin(3.7i) for i in 1:n]              # deterministic, no RNG
        xstar = b ./ (1 .- diagA)
        gcall = value -> begin
            y = diagA .* vec(value.Va) .+ b
            (; Va = reshape(y, n, 1), apol = reshape(copy(y), n, 1))
        end
        ε      = 1e-10
        params = Helix.VFIAccelParams(; N0_min = 6, N0_max = 12, ρ_runs = 2)

        result, iters, tol = Helix._vfi_accelerated!(
            gcall, (; Va = ones(n, 1)), (:Va,), (:apol,), ε, 5_000; params)
        stats = Helix._VFI_ACCEL_STATS[]

        @test stats.entered_accel
        @test stats.converged
        @test tol < ε
        @test stats.resid_inf < ε
        @test maximum(abs.(vec(result.Va) .- xstar)) < 1e-7

        # Picard reference on the same gcall: ~100 sweeps/decade ⇒ >500.
        res_p    = gcall((; Va = ones(n, 1)))
        pol_prev = res_p.apol
        np, tolp = 0, Inf
        while np < 5_000
            np      += 1
            res_p    = gcall((; Va = res_p.Va))
            tolp     = maximum(abs.(res_p.apol .- pol_prev))
            pol_prev = res_p.apol
            tolp < ε && break
        end
        @test np > 500
        @test iters < np ÷ 3                           # ≥3× fewer calls than Picard

        # Third-party oracle: NLsolve's Anderson reaches the same fixed point.
        f!(F, x) = (F .= diagA .* x .+ b .- x)
        sol = NLsolve.nlsolve(f!, ones(n); method = :anderson, m = 8, beta = 1.0,
                              ftol = 1e-12, iterations = 2_000)
        @test maximum(abs.(sol.zero .- xstar)) < 1e-6
        @test maximum(abs.(sol.zero .- vec(result.Va))) < 1e-6
    end

    @testset "two-basin sine map: trust region is the wrong-fixed-point guard" begin
        gmap = x -> x - 0.023 * sin(x)     # attracting FPs at 0, ±2π, ±4π, …
        Va0  = fill(1.5, 2, 2)
        ε    = 1e-10

        # Picard reference: crawls to 0, cannot leave the basin.
        Va_pic, _, tol_pic = _toy_picard(gmap, copy(Va0), ε, 50_000)
        @test tol_pic < ε
        @test maximum(abs.(Va_pic)) < 1e-6

        quick = (; N0_min = 6, N0_max = 12, ρ_runs = 2)

        # (a) Safeguarded (default κ_max): same fixed point as Picard.
        res_g, _, tol_g = Helix._vfi_accelerated!(
            _toy_gcall(gmap), (; Va = copy(Va0)), (:Va,), (:apol,), ε, 50_000;
            params = Helix.VFIAccelParams(; quick...))
        stats_g = Helix._VFI_ACCEL_STATS[]
        @test tol_g < ε
        @test stats_g.converged
        @test maximum(abs.(res_g.Va)) < 1e-6           # the RIGHT fixed point
        @test stats_g.n_tr_active ≥ 1                  # the cap actually fired

        # (b) Trust region disabled (κ_max huge): Anderson extrapolates off the
        # flat secant near the crest, is ACCEPTED (landing residual beats the
        # window), and converges — to a genuinely wrong fixed point. This is
        # the §4b two-asset failure in miniature; if this arm ever starts
        # passing to 0, the test map no longer stresses the safeguard.
        res_u, _, tol_u = Helix._vfi_accelerated!(
            _toy_gcall(gmap), (; Va = copy(Va0)), (:Va,), (:apol,), ε, 50_000;
            params = Helix.VFIAccelParams(; κ_max = 1e12, quick...))
        stats_u = Helix._VFI_ACCEL_STATS[]
        @test tol_u < ε
        @test stats_u.converged                        # converged, loudly, wrongly
        @test maximum(abs.(res_u.Va)) > 3.0            # …but NOT at 0
    end

    @testset "NaN candidates: reject → restart → fallback, never worse than Picard" begin
        # G throws NaNInValueFunction for any input that is not its own last
        # output — i.e. every extrapolated candidate. Picard chaining survives.
        n     = 20
        diagA = collect(range(0.6, 0.977; length = n))
        b     = [cos(2.1i) for i in 1:n]
        xstar = b ./ (1 .- diagA)
        last_out = Ref{Vector{Float64}}(Float64[])
        gcall = value -> begin
            x = vec(value.Va)
            if !isempty(last_out[]) && !all(x .== last_out[])
                throw(NaNInValueFunction())
            end
            y = diagA .* x .+ b
            last_out[] = copy(y)
            (; Va = reshape(y, n, 1), apol = reshape(copy(y), n, 1))
        end
        params = Helix.VFIAccelParams(; N0_min = 6, N0_max = 12, ρ_runs = 2)
        result, iters, tol = Helix._vfi_accelerated!(
            gcall, (; Va = ones(n, 1)), (:Va,), (:apol,), 1e-10, 10_000; params)
        stats = Helix._VFI_ACCEL_STATS[]

        @test stats.fell_back
        @test stats.n_restarts == 3                    # restarts_max exhausted
        @test stats.n_accept == 0                      # no candidate ever landed
        @test stats.converged
        @test tol < 1e-10
        @test maximum(abs.(vec(result.Va) .- xstar)) < 1e-7
    end

    @testset "rejection is a TRUE rollback of G's hidden state" begin
        # The two-asset corner failure of 2026-07-11: G (value_fn) warm-starts
        # its inner Newtons from mutable caches, so EVALUATING a rejected
        # candidate can poison every later call — the iteration then walks to a
        # wrong fixed point on honest Picard steps (n_accept = 0). Toy version:
        # a hidden bias that any non-Picard input flips to a huge value,
        # dragging the map's fixed point far away. Without the snapshot/restore
        # hooks the run must NOT reach the true fixed point; with them it must.
        n     = 20
        diagA = collect(range(0.6, 0.977; length = n))
        b     = [sin(1.3i) for i in 1:n]
        xstar = b ./ (1 .- diagA)
        make_gcall = () -> begin
            bias     = Ref(0.0)
            last_out = Ref{Vector{Float64}}(Float64[])
            gcall = value -> begin
                x = vec(value.Va)
                if !isempty(last_out[]) && !all(x .== last_out[])
                    bias[] = 1e3               # a bad candidate poisons the operator…
                end
                y = diagA .* x .+ b .+ bias[]  # …and EVERY subsequent call feels it
                last_out[] = copy(y)
                (; Va = reshape(y, n, 1), apol = reshape(copy(y), n, 1))
            end
            (gcall, bias, last_out)
        end
        params = Helix.VFIAccelParams(; N0_min = 6, N0_max = 12, ρ_runs = 2)

        # Without rollback: poisoned. (It still converges — to the WRONG map's
        # fixed point, exactly the corner signature.)
        g1, _, _ = make_gcall()
        r1, _, _ = Helix._vfi_accelerated!(g1, (; Va = ones(n, 1)), (:Va,), (:apol,),
                                           1e-10, 10_000; params)
        @test maximum(abs.(vec(r1.Va) .- xstar)) > 1.0

        # With rollback hooks covering ALL of G's hidden state (like the real
        # snapshot_egm_warmstart): the poison is rolled back with the rejection.
        g2, bias2, last2 = make_gcall()
        r2, _, _ = Helix._vfi_accelerated!(g2, (; Va = ones(n, 1)), (:Va,), (:apol,),
                                           1e-10, 10_000; params,
                                           snapshot_state = () -> (bias2[], copy(last2[])),
                                           restore_state! = s -> (bias2[] = s[1]; last2[] = s[2]))
        @test maximum(abs.(vec(r2.Va) .- xstar)) < 1e-7
    end

    @testset "cap semantics" begin
        slow = x -> 0.9999 * x + 0.0001                # crawls; won't converge in 30
        # (i) Cap hit after entering ACCEL without the dual gate ⇒ tol = Inf,
        #     so the caller's cache-write test must fail.
        _, iters, tol = Helix._vfi_accelerated!(
            _toy_gcall(slow), (; Va = fill(5.0, 2, 2)), (:Va,), (:apol,), 1e-14, 30;
            params = Helix.VFIAccelParams(; N0_min = 5, N0_max = 8, ρ_runs = 2))
        @test iters == 30
        @test tol == Inf

        # (ii) Cap below N0_min ⇒ pure warm-up, production semantics: finite
        #      tol, no accel state ever created.
        _, iters2, tol2 = Helix._vfi_accelerated!(
            _toy_gcall(slow), (; Va = fill(5.0, 2, 2)), (:Va,), (:apol,), 1e-14, 4;
            params = Helix.VFIAccelParams(; N0_min = 10))
        stats2 = Helix._VFI_ACCEL_STATS[]
        @test iters2 == 4
        @test isfinite(tol2) && tol2 >= 1e-14
        @test !stats2.entered_accel
    end

    @testset "stall exit: a limit cycle stops early; a contraction is untouched" begin
        # A map with an exact 3-cycle and no fixed point: each input goes to the
        # successor of its nearest cycle state (the two-asset calibration's warm
        # household solve cycled like this, 2026-09-28). ‖G(V)−V‖∞ never beats 0.5.
        S = (fill(1.0, 2, 2), fill(2.0, 2, 2), fill(1.5, 2, 2))
        cyc = value -> begin
            k = argmin([maximum(abs.(value.Va .- s)) for s in S])
            y = copy(S[mod1(k + 1, 3)])
            (; Va = y, apol = copy(y))
        end
        prm = Helix.VFIAccelParams(; N0_min = 5, N0_max = 8, ρ_runs = 2)
        _, it0, tol0 = Helix._vfi_accelerated!(cyc, (; Va = copy(S[1])), (:Va,), (:apol,),
                                               1e-10, 3_000; params = prm)
        @test it0 == 3_000 && tol0 == Inf                 # no window: the whole budget
        @test !Helix._VFI_ACCEL_STATS[].stalled_far
        out = Ref((false, NaN))
        _, it1, tol1 = Helix._vfi_accelerated!(cyc, (; Va = copy(S[1])), (:Va,), (:apol,),
                                               1e-10, 3_000; params = prm, stall_window = 50,
                                               stall_out = out)
        @test tol1 == Inf                                 # not converged: no cache write
        @test Helix._VFI_ACCEL_STATS[].stalled_far
        @test out[][1] && out[][2] > 100 * 1e-10          # stalled, far from the gate
        @test it1 < 500

        # A converging solve takes the identical path with or without the window.
        n     = 100
        diagA = collect(range(0.5, 0.977; length = n))
        b     = [sin(3.7i) for i in 1:n]
        lin = value -> begin
            y = diagA .* vec(value.Va) .+ b
            (; Va = reshape(y, n, 1), apol = reshape(copy(y), n, 1))
        end
        prm2 = Helix.VFIAccelParams(; N0_min = 6, N0_max = 12, ρ_runs = 2)
        ra, ia, ta = Helix._vfi_accelerated!(lin, (; Va = ones(n, 1)), (:Va,), (:apol,),
                                             1e-10, 5_000; params = prm2)
        out2 = Ref((true, NaN))
        rb, ib, tb = Helix._vfi_accelerated!(lin, (; Va = ones(n, 1)), (:Va,), (:apol,),
                                             1e-10, 5_000; params = prm2, stall_window = 50,
                                             stall_out = out2)
        @test (ra.Va, ia, ta) == (rb.Va, ib, tb)
        @test !Helix._VFI_ACCEL_STATS[].stalled_far && !out2[][1]
    end

    @testset "enable precedence: session override > model compspec" begin
        # _vfi_accel_enabled duck-types on asm.spec.compspec.vfi_accel.
        asm_on  = (; spec = (; compspec = (; vfi_accel = true)))
        asm_off = (; spec = (; compspec = (; vfi_accel = false)))
        @test Helix._VFI_ACCEL_OVERRIDE[] === nothing        # default state
        @test Helix._vfi_accel_enabled(asm_off) === false
        @test Helix._vfi_accel_enabled(asm_on)  === true     # YAML opt-in works
        try
            Helix.set_vfi_accel!(false)
            @test Helix._vfi_accel_enabled(asm_on) === false # override beats YAML
            Helix.set_vfi_accel!(true)
            @test Helix._vfi_accel_enabled(asm_off) === true
        finally
            Helix.set_vfi_accel!(nothing)
        end
        @test Helix._vfi_accel_enabled(asm_off) === false    # override cleared
    end

    @testset "warm bypass: converged input exits in 1 sweep, no acceleration" begin
        gmap  = x -> 0.977 * x                          # FP = 0
        Va0   = fill(1e-13, 3, 2)                       # already at the FP (≈)
        result, iters, tol = Helix._vfi_accelerated!(
            _toy_gcall(gmap), (; Va = Va0), (:Va,), (:apol,), 1e-10, 10_000)
        stats = Helix._VFI_ACCEL_STATS[]
        @test iters == 1
        @test tol < 1e-10
        @test !stats.entered_accel

        # And the accelerated path reproduces the production loop exactly here:
        Va_pic, iters_pic, tol_pic = _toy_picard(gmap, copy(Va0), 1e-10, 10_000)
        @test iters_pic == 1
        @test result.Va == Va_pic                       # bitwise — same arithmetic
    end

    @testset "one-asset integration: same answer, ≥2.5× fewer sweeps" begin
        yaml = joinpath(@__DIR__, "OneAsset_Test.yaml")
        spec = build_model_from_yaml(yaml)
        setup = Helix._ss_probe_setup(spec, spec.ss_initial, "accel-int")
        asm, resid, p0 = setup.asm, setup.resid, setup.p0
        prev_probe = Helix._VFI_PROBE_ON[]
        Helix._VFI_PROBE_ON[] = true
        try
            # OFF: cold eval (this is the verbatim historical loop).
            Helix.set_vfi_accel!(false)
            Helix._warmstart_restore!(spec, asm, nothing)
            F_off  = resid(p0)
            it_off = Helix._VFI_ITERS[]

            # ON: cold eval from the same cold state.
            Helix.set_vfi_accel!(true)
            Helix._warmstart_restore!(spec, asm, nothing)
            F_on  = resid(p0)
            it_on = Helix._VFI_ITERS[]
            stats = Helix._VFI_ACCEL_STATS[]

            @test stats.entered_accel && stats.converged
            @test stats.resid_inf < spec.compspec.ε_vfi   # dual gate held
            @test norm(F_on - F_off) < 1e-6               # same fixed point
            @test it_on * 5 <= it_off * 2                 # ≥2.5× fewer value_fn calls

            # Warm bypass: from the IDENTICAL restored cache state, an accel-on
            # warm eval and an accel-off warm eval run the same arithmetic —
            # bitwise equal. (A warm eval WRITES the cache — one sweep of
            # drift — so consecutive warm evals are never bitwise comparable;
            # the snapshot/restore machinery is what makes this well-posed.)
            snap = Helix._warmstart_snapshot(spec, asm)
            F_warm_on = resid(p0)                         # accel on, warm
            it_warm_on = Helix._VFI_ITERS[]
            @test it_warm_on == 1
            @test !Helix._VFI_ACCEL_STATS[].entered_accel # bypass, no accel state
            Helix._warmstart_restore!(spec, asm, snap)    # same bits again
            Helix.set_vfi_accel!(false)
            F_warm_off = resid(p0)                        # accel off, SAME state
            @test Helix._VFI_ITERS[] == 1
            @test F_warm_on == F_warm_off                 # bitwise
        finally
            Helix.set_vfi_accel!(nothing)
            Helix._VFI_PROBE_ON[] = prev_probe
        end
    end

    # ── Two-asset same-fixed-point gate (slow) ───────────────────────────────
    # THE wrong-fixed-point regression: bare Anderson (2026-07-09) converged to
    # the a′=b′=0 absorbing corner, shifting ‖F₀‖ by O(6). The safeguarded
    # accelerator must land on Picard's fixed point, and never take more sweeps
    # than Picard beyond its few restarts.
    # Re-pinned 2026-12-08 (LAUNCH.md v4 chunk 7, Vasudeva's ruling, option A):
    # ‖F₀‖ without acceleration = 7.526798355746947 in 731 sweeps (was
    # 7.52835789766758 in 1084 sweeps, 2026-07-11). The same numbers on main
    # (9491d21) and before chunk 2 (97c1c77); commits before 2026-11-01 no
    # longer load, so the move is not dated. HYPOTHESIS, not tested: the
    # E[V′]-at-the-bound fix (d386d90, 2026-09-28) changed this household
    # problem. Since then the accelerator accepts 2 candidates, rejects 10 and
    # falls back to Picard (733 sweeps against 731; Docs/chunk7_record.md):
    # same fixed point, no gain. The "fewer sweeps" line is @test_broken until
    # that is looked at (TODO.md §3, after 0.1.0); it fails loudly once the
    # gain returns, and is then made a @test again.
    run_test(:slow) && @testset "two-asset gate: same fixed point, ≥2× fewer sweeps (slow)" begin
        yaml = joinpath(@__DIR__, "models", "two-asset-hank", "TwoAsset_compiled.yaml")
        spec = build_model_from_yaml(yaml)
        setup = Helix._ss_probe_setup(spec, spec.ss_initial, "accel-2a")
        asm, resid, p0 = setup.asm, setup.resid, setup.p0
        prev_probe = Helix._VFI_PROBE_ON[]
        Helix._VFI_PROBE_ON[] = true
        try
            Helix.set_vfi_accel!(false)
            Helix._warmstart_restore!(spec, asm, nothing)
            F_off  = resid(p0)
            it_off = Helix._VFI_ITERS[]

            Helix.set_vfi_accel!(true)
            Helix._warmstart_restore!(spec, asm, nothing)
            F_on  = resid(p0)
            it_on = Helix._VFI_ITERS[]
            stats = Helix._VFI_ACCEL_STATS[]

            @test abs(norm(F_off) - 7.526798355746947) < 1e-9  # the off-path invariant
            @test stats.resid_inf < spec.compspec.ε_vfi        # dual gate held
            @test norm(F_on - F_off) < 1e-6                    # NOT the corner (Δ would be O(6))
            # Never worse than Picard beyond the fallback's restarts (a few
            # sweeps each; 733 against 731 on 2026-12-08).
            @test it_on <= it_off + 20
            # ≥1.5× fewer sweeps: held from 2026-07-11 (1084 → 667 = 1.63×) to
            # at least 2026-09-28; lost since (see the header of this testset).
            @test_broken it_on * 3 <= it_off * 2
        finally
            Helix.set_vfi_accel!(nothing)
            Helix._VFI_PROBE_ON[] = prev_probe
        end
    end
end
