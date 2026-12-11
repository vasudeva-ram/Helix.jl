# symbolic_lock.jl — every Helix entry into Symbolics runs under `_SYMBOLIC_LOCK`
# (2026-09-25). SymbolicUtils keeps process-wide PolyForm tables; the prefetch
# worker's transition reducer used to run unlocked beside the main thread and
# the ending-steady-state structural pass, and two tasks inserting the same new
# symbol threw `inserting λ => λ would break bijectiveness` (the website's
# Jacobian-stage failure). A race is not a deterministic test, so these tests
# HOLD the lock and check that each entry point waits for it — at any thread
# count. The concurrent stress run at the end only means something at
# `nthreads() > 1`.
using Test
import Helix
import Helix: build_model_from_yaml, build_transition_reduction

const _SYMLOCK_RBC = joinpath(@__DIR__, "..", "tutorials", "rbc", "RBC-Tutorial.yaml")

# A task is queued on `lk` (Base internals, stable on the pinned Julia 1.12):
# waiting is detected directly, not inferred from elapsed time, so a slow
# unlocked call cannot pass for a blocked one.
_symlock_waiters(lk::ReentrantLock) = !isempty(lk.cond_wait.waitq)

# Run `f` on another task while this task holds `_SYMBOLIC_LOCK`. Returns
# `(waited, result)`: `waited` is true iff `f` queued on the lock before
# finishing.
function _run_under_held_symbolic_lock(f)
    lk = Helix._SYMBOLIC_LOCK
    lock(lk)
    local task, waited
    try
        task = Threads.@spawn f()
        timedwait(() -> istaskdone(task) || _symlock_waiters(lk), 120.0; pollint = 0.02)
        waited = !istaskdone(task) && _symlock_waiters(lk)
    finally
        unlock(lk)
    end
    return waited, fetch(task)
end

@testset "Symbolics entry is serialized by _SYMBOLIC_LOCK" begin
    @test Helix._LOCK_SYMBOLIC[] === true

    @testset "isolation oracles wait for the lock" begin
        ref = Helix._qr_linear_isolate("Y", "Z*L", :L)
        @test ref !== nothing
        waited, r = _run_under_held_symbolic_lock(() -> Helix._qr_linear_isolate("Y", "Z*L", :L))
        @test waited
        @test r == ref

        ref = Helix._try_extract_rhs_sym("1 + r", "x*y", :r)
        @test ref !== nothing
        waited, r = _run_under_held_symbolic_lock(() -> Helix._try_extract_rhs_sym("1 + r", "x*y", :r))
        @test waited
        @test r == ref
    end

    @testset "opaque-proxy registration waits for the lock" begin
        waited, fn = _run_under_held_symbolic_lock(
            () -> Helix._register_opaque(:_hx_symlock_test_proxy, 1; symbolic_wrappers = false))
        @test waited
        @test fn isa Function
    end

    spec = build_model_from_yaml(_SYMLOCK_RBC)

    @testset "steady-state structural analysis waits for the lock" begin
        ref = Helix.analyze_ss_structure(spec, spec.ss_initial)
        waited, s = _run_under_held_symbolic_lock(() -> Helix.analyze_ss_structure(spec, spec.ss_initial))
        @test waited
        @test s.lm_endog_vars == ref.lm_endog_vars
    end

    @testset "concurrent reducer requests share ONE build" begin
        # The prefetch worker and the Jacobian stage both ask for the same spec's
        # reduction. The first must wait for the lock (it reaches Symbolics); the
        # second must wait for the first and return its memoised object rather
        # than building (and racing) a second one.
        spec2 = build_model_from_yaml(_SYMLOCK_RBC)    # fresh object: not memoised
        lk = Helix._SYMBOLIC_LOCK
        lock(lk)
        local t1, t2, waited
        try
            t1 = Threads.@spawn build_transition_reduction(spec2)
            timedwait(() -> istaskdone(t1) || _symlock_waiters(lk), 120.0; pollint = 0.02)
            waited = !istaskdone(t1) && _symlock_waiters(lk)   # t1 reached Symbolics
            t2 = Threads.@spawn build_transition_reduction(spec2)
            timedwait(() -> istaskdone(t2), 1.0; pollint = 0.02)
        finally
            unlock(lk)
        end
        tr1, tr2 = fetch(t1), fetch(t2)
        @test waited
        @test tr1 === tr2
        @test !isempty(tr1.sequential_steps)
    end

    @testset "a caller holding the lock cannot spawn an EGM solve (would hang)" begin
        @test Helix._assert_symbolic_lock_free("test") === nothing
        lock(Helix._SYMBOLIC_LOCK)
        try
            @test_throws "holding _SYMBOLIC_LOCK" Helix._assert_symbolic_lock_free("test")
        finally
            unlock(Helix._SYMBOLIC_LOCK)
        end
    end

    if Threads.nthreads() > 1
        @testset "concurrent isolations match serial ones (nthreads = $(Threads.nthreads()))" begin
            # Fresh shared tables each round, so the tasks insert the same new
            # symbols at the same time — the race that threw before the lock.
            SU = Helix.Symbolics.SymbolicUtils
            eqs  = String[String(eq.text) for eq in spec.equations]
            vars = collect(Symbol, Helix.vars_of_type(spec, :endogenous))
            pairs = [(e, v) for e in eqs for v in vars if occursin(string(v), e)]
            norm(x) = replace(string(x), r"##\d+" => "##G")   # gensym numbering
            ref = [norm(Helix._qr_extract_rhs(e, v)) for (e, v) in pairs]
            bad = Threads.Atomic{Int}(0)
            for _ in 1:10
                SU.clear_dicts()
                held = (SU.get_pvar2sym(), SU.get_sym2term())
                @sync for k in eachindex(pairs)
                    Threads.@spawn begin
                        r = try norm(Helix._qr_extract_rhs(pairs[k]...)) catch; "THREW" end
                        r == ref[k] || Threads.atomic_add!(bad, 1)
                    end
                end
            end
            @test bad[] == 0
        end
    end
end
