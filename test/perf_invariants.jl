# ─────────────────────────────────────────────────────────────────────────────
# test/perf_invariants.jl
#
# Structural invariants that the performance work (Docs/performance_plan.md)
# depends on. These are cheap assertions guarding assumptions that, if they
# silently broke, would make a "pure speed" change quietly wrong.
#
# F-6  A non-leaky, single-endogenous-state (N=1) het block must take the
#      `_compile_branch_n1` FAST PATH and never enumerate the 2^M KKT branches.
#      The branching machinery only exists for N>1 or leaky (OLG) blocks.
#
#      Why this matters for the perf plan: step S5 threads the branch RUNTIME
#      loop, and S14 parallelizes the branch COMPILE loop. Both live inside
#      `_compile_het_block_branching`. If a one-asset model ever started routing
#      through the branching path, it would build and thread 2^M redundant
#      branches for a problem whose constraint is already absorbed by the
#      Stage-2 clamp — paying a multiple of the cost for identical answers.
#      The gate that prevents this is `compile_het_block`:
#          force_branching || N_block != 1 || has_leaky
#      which runs BEFORE any branch is compiled.
#
# F-2  The compiled Stage-1/Stage-3 `solve_strategy` per branch is the canary for
#      the symbolic-solve timeout. Recorded here so a downgrade
#      (`:analytic_joint` → `:triangular`) shows up as a test failure rather than
#      as a mysterious 5x slowdown. See Docs/performance_plan.md §F-2.
# ─────────────────────────────────────────────────────────────────────────────

using Test
import Helix
using Helix: build_model_from_yaml, EGMBranch

@testset "perf invariants" begin

    @testset "F-6: one-asset (N=1, non-leaky) takes the single-branch fast path" begin
        yaml = joinpath(@__DIR__, "OneAsset_Test.yaml")
        spec = build_model_from_yaml(yaml)

        dbg = Helix._debug_compiled_het[]
        @test dbg !== nothing

        # The fast path stores a bare EGMBranch; the branching path stores a
        # NamedTuple with a `branches` vector. Distinguishing them IS the test.
        @test dbg isa EGMBranch
        @test !(dbg isa NamedTuple)

        # And the single branch binds nothing — the constraint is handled by the
        # Stage-2 clamp, not by a binding-pattern enumeration.
        @test length(dbg.binding_pattern) <= 1
        @test !any(dbg.binding_pattern)
    end

    @testset "F-2: compiled solve strategies are recorded and non-empty" begin
        # Not a value assertion — strategy choice is model- and Symbolics-dependent.
        # This pins that `Profiling.jl` can always READ the strategy, so the
        # no-downgrade gate in `compare_baselines` cannot silently no-op.
        strat = Helix._branch_strategies()
        @test strat["available"] === true
        @test strat["n_branches"] >= 1
        for b in strat["branches"]
            @test b["stage1"] isa String && !isempty(b["stage1"])
            @test b["stage3"] isa String && !isempty(b["stage3"])
        end
    end

    @testset "VFI probe is off by default (zero hot-path cost)" begin
        @test Helix._VFI_PROBE_ON[] === false
        @test Helix._VFI_EPS_OVERRIDE[] === nothing
    end

    @testset "VFI accelerator toggle semantics (off path = verbatim Picard)" begin
        # No session override by default; the model's compspec decides. Since
        # the corpus-validated flip (2026-07-11) the YAML default is ON;
        # `solution: vfi_acceleration: false` / set_vfi_accel!(false) /
        # HELIX_VFI_ACCEL=0 all recover the historical Picard loop, which is
        # still present character-for-character as the else branch.
        @test Helix._VFI_ACCEL_OVERRIDE[] === nothing
        @test Helix._vfi_accel_enabled((; spec = (; compspec = (; vfi_accel = false)))) === false
        @test Helix._vfi_accel_enabled((; spec = (; compspec = (; vfi_accel = true)))) === true
    end

    @testset "F-4: the FD steady-state Jacobian is order-invariant" begin
        # `find_ss` resets the EGM warm start once, and `asm.value_cache[]` then
        # persists across residual evals — so before S4 the n columns of the FD
        # Jacobian were assembled across DRIFTING warm starts, and `J` depended on
        # the order its columns were computed in:
        #     one-asset ‖J_fwd − J_rev‖∞ = 7.56e-3
        #     two-asset ‖J_fwd − J_rev‖∞ = 9.41e-5
        # Note that re-running the whole Jacobian does NOT expose this: the same
        # cold start replays the same sequence and gives a bit-identical J. Column
        # ORDER is the discriminator, which is what this test permutes.
        yaml = joinpath(@__DIR__, "OneAsset_Test.yaml")
        spec = build_model_from_yaml(yaml)
        spec.compiled_functions.reset_egm_warmstart!()

        setup = Helix._ss_probe_setup(spec, spec.ss_initial, "fd-order")
        asm, resid, p0, δ = setup.asm, setup.resid, setup.p0, setup.δ
        n = length(p0)

        Helix._warmstart_restore!(spec, asm, nothing)     # fully cold
        f0 = resid(p0)

        Jf = zeros(length(f0), n)
        Jr = zeros(length(f0), n)
        Helix._fd_jacobian_columns!(Jf, resid, f0, p0, δ, spec, asm; order = 1:n)
        Helix._fd_jacobian_columns!(Jr, resid, f0, p0, δ, spec, asm; order = n:-1:1)

        # Exactly equal, not merely close: each column starts from the identical
        # restored warm-start state, so the arithmetic is bit-for-bit the same.
        @test Jf == Jr
        @test all(isfinite, Jf)
        @test !iszero(Jf)          # a Jacobian of zeros would pass order-invariance vacuously

        # And the restore must reinstate the EGM caches, not merely clear them —
        # clearing is deterministic but costs ~4x per probe column.
        snap = Helix._warmstart_snapshot(spec, asm)
        @test snap[1] !== nothing              # value_cache populated by the base eval
        @test snap[2] !== nothing              # EGM stage caches captured too
        Helix._warmstart_restore!(spec, asm, snap)
        @test Helix._warmstart_snapshot(spec, asm)[1] !== nothing

        # The S4 gate must survive ACCELERATION too: each FD column restores an
        # identical snapshot, and the accelerated path is deterministic given
        # its inputs, so column order still cannot matter.
        Helix.set_vfi_accel!(true)
        try
            Helix._warmstart_restore!(spec, asm, nothing)
            f0a = resid(p0)
            Jfa = zeros(length(f0a), n)
            Jra = zeros(length(f0a), n)
            Helix._fd_jacobian_columns!(Jfa, resid, f0a, p0, δ, spec, asm; order = 1:n)
            Helix._fd_jacobian_columns!(Jra, resid, f0a, p0, δ, spec, asm; order = n:-1:1)
            @test Jfa == Jra                   # order-invariant under acceleration
            @test all(isfinite, Jfa)
            # And the accelerated Jacobian is the SAME Jacobian: both linearize
            # the identical map at points inside the same ε_vfi-ball, so the
            # difference is FD noise, not O(1) wrong-fixed-point structure.
            @test maximum(abs, Jfa .- Jf) < 1e-2 * max(1.0, maximum(abs, Jf))
        finally
            Helix.set_vfi_accel!(nothing)
        end
    end

    @testset "F-2: symbolic-solve timeout is unbounded by default" begin
        # A FINITE bound makes the compiled model depend on Threads.nthreads():
        # `timedwait` only polls, so at nthreads=1 the spawned Symbolics task never
        # yields the thread and the bound cannot fire; at nthreads>1 it can, and a
        # closed-form EGM step silently becomes a Newton step.
        #
        # Demonstrated on OneAsset with a 1 ms bound:
        #   nthreads=1 → 0 abandoned, "3 analytic, 0 Newton"
        #   nthreads=8 → 4 abandoned, "2 analytic, 1 Newton"   ← different model
        # and the per-stage `solve_strategy` symbol read `triangular` in BOTH.
        #
        # So the default must stay Inf, or enabling threads is not
        # semantics-preserving. See Docs/performance_plan.md §F-2.
        @test Helix._SYMBOLIC_SOLVE_TIMEOUT_S[] == Inf

        prev = Helix._SYMBOLIC_SOLVE_TIMEOUT_S[]
        try
            @test set_symbolic_solve_timeout!(5.0) == 5.0
            @test Helix._SYMBOLIC_SOLVE_TIMEOUT_S[] == 5.0
            @test_throws "must be positive" set_symbolic_solve_timeout!(0)
            @test_throws "must be positive" set_symbolic_solve_timeout!(-1.0)
        finally
            Helix._SYMBOLIC_SOLVE_TIMEOUT_S[] = prev
        end
        @test Helix._SYMBOLIC_SOLVE_TIMEOUT_S[] == Inf
    end

    @testset "S14: parallel branch compile is off by default, and drags its locks along" begin
        @test Helix._PARALLEL_BRANCH_COMPILE[] === false
        @test Helix._LOCK_MTK[]      === true
        @test Helix._LOCK_SYMBOLIC[] === true

        # Enabling parallelism must force BOTH library locks back on. Concurrent
        # branch compiles are only model-preserving with both held.
        prev = Helix._PARALLEL_BRANCH_COMPILE[]
        try
            Helix._LOCK_MTK[]      = false
            Helix._LOCK_SYMBOLIC[] = false
            @test set_parallel_branch_compile!(true) === true
            @test Helix._LOCK_MTK[]      === true
            @test Helix._LOCK_SYMBOLIC[] === true
        finally
            Helix._PARALLEL_BRANCH_COMPILE[] = prev
            Helix._LOCK_MTK[]      = true
            Helix._LOCK_SYMBOLIC[] = true
        end
    end

    @testset "S14: the parallel branch compile produces the SAME model as serial" begin
        # THE gate, and it cannot be a residual check. A concurrent branch compile
        # that loses a closed form is invisible to ‖F₀‖: Newton converges to the
        # same root, so the residual is bit-identical while every later solve runs
        # slower. Measured on two-asset with MTK locked and Symbolics free, branch
        # [0,1] went from "1 analytic, 1 Newton" to "0 analytic, 2 Newton" with
        # ‖F₀‖ = 8.959031 to full precision. `_egm_strategy_log` is the only
        # witness. See Docs/performance_plan.md §S14.
        #
        # `nthreads` is fixed at process start, so we compare parallel-vs-serial
        # inside one process. Uses the cheap one-asset model forced down the 2^M
        # path — two-asset costs ~5 minutes a build.
        if Threads.nthreads() < 2
            @test_skip "parallel branch compile needs julia -t 2 or more"
        else
            yaml = joinpath(@__DIR__, "OneAsset_Test.yaml")

            function _build_probe(parallel::Bool)
                Helix._force_branching[]          = true
                Helix._PARALLEL_BRANCH_COMPILE[]  = parallel
                # The strategy lines are caught in a sink of this probe's own. Since
                # 2026-08-16 `build_model_from_yaml` moves the global log's lines to
                # the solve log and empties it, so reading the global log afterwards
                # compared two empty logs (found 2026-11-09; fixed 2026-11-29).
                lines = String[]
                Base.ScopedValues.with(Helix._EGM_LOG_SINK => lines) do
                    build_model_from_yaml(yaml)
                end
                dbg = Helix._debug_compiled_het[]
                brs = dbg isa NamedTuple && haskey(dbg, :branches) ?
                      [(copy(b.binding_pattern), b.stage1.solve_strategy,
                        b.stage3.solve_strategy) for b in dbg.branches] :
                      Tuple{BitVector,Symbol,Symbol}[]
                return (log = lines, branches = brs)
            end

            serial, parallel = try
                (_build_probe(false), _build_probe(true))
            finally
                Helix._force_branching[]         = false
                Helix._PARALLEL_BRANCH_COMPILE[] = false
                Helix._egm_strategy_log[]        = String[]
            end

            # Guard the guard: on the N=1 fast path there is nothing to parallelize
            # and every assertion below would pass vacuously.
            @test length(serial.branches) > 1
            @test !isempty(serial.log)

            @test parallel.log      == serial.log        # ← the F-2 gate
            @test parallel.branches == serial.branches
        end
    end
end
