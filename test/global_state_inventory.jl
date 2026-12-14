# global_state_inventory.jl — every piece of process-wide state in Helix is
# declared here with its kind (Docs/run_isolation_plan.md, Phase 1).
#
# A model run must give the same answer, bit for bit, whatever else runs in the
# same Julia process. The prewarm, the prefetch worker and threaded loops run
# INSIDE a run, so a value that belongs to one run must not live where another
# can write it. This test lists every binding in the Helix module that holds
# state — found by asking the loaded module, not by reading source text — and
# checks it against the table below.
#
# Adding a global? Add it to the table with its kind and a one-line reason:
#
#   :constant   never changes after load
#   :setting    a switch set before runs and only read during them
#   :shared     a cache or registry every run may use; the stored answer depends
#               only on the key, and writes hold `lock`
#   :session    happens once per process
#   :lock       a lock
#   :scoped     a ScopedValue — already per run (or per search)
#   :probe      developer data, written only while `switch` is on (off by default)
#   :telemetry  "last call" data written on every call but read ONLY by tests and
#               developer tools, never by production code
#   :per_run    read by production code and belongs to one run. NOT ALLOWED as a
#               global: it belongs in the run's context. Existing ones are listed
#               in _PENDING_MIGRATION until Phase 3 moves them.
#
# A new per-run value goes in the run context, never in this table.
using Test
import Helix

# Does `v` hold state someone can change? Strings, Symbols and Regexes are
# immutable in practice; an immutable wrapper (Set, NamedTuple, …) holds state
# if any of its fields does.
function _gsi_holds_state(v, depth = 0)
    (v isa AbstractString || v isa Symbol || v isa Regex || v isa Number) && return false
    v isa Base.ScopedValues.ScopedValue && return true
    ismutable(v) && return true
    depth > 3 && return false
    T = typeof(v)
    isstructtype(T) || return false
    for f in fieldnames(T)
        isdefined(v, f) || continue
        _gsi_holds_state(getfield(v, f), depth + 1) && return true
    end
    return false
end

# Every state-holding binding of `mod` and its own submodules (functions, types,
# compiler-generated names and plain immutable constants are not state).
function _gsi_state_bindings(mod::Module, seen = Set{Module}())
    out = Symbol[]
    mod in seen && return out
    push!(seen, mod)
    for nm in names(mod; all = true, imported = false)
        isdefined(mod, nm) || continue
        v = getfield(mod, nm)
        if v isa Module
            (v !== mod && parentmodule(v) === mod) && append!(out, _gsi_state_bindings(v, seen))
            continue
        end
        (v isa Function || v isa Type || v isa Core.TypeName) && continue
        startswith(string(nm), "#") && continue
        (isconst(mod, nm) && !_gsi_holds_state(v)) && continue
        push!(out, nm)
    end
    return out
end

_gs(kind, why; lock = nothing, switch = nothing) = (; kind, why, lock, switch)

const _GLOBAL_STATE = Dict{Symbol,NamedTuple}(
    # ── constant ──────────────────────────────────────────────────────────────
    :BROADCAST_OPS        => _gs(:constant, "operators broadcast in generated code"),
    :MESSAGE_REGISTRY     => _gs(:constant, "message_registry.toml, read once when Helix starts"),
    :NATIVE_MATH_FNS      => _gs(:constant, "math-name translation table"),
    :_JULIA_CHARS         => _gs(:constant, "look-alike characters read as Julia reads them (µ → μ, …)"),
    :_WORKLOAD_KEEP       => _gs(:constant, "globals the precompile workload leaves as it found them (compiled code, not solve state)"),
    :_EXPR_ARITH          => _gs(:constant, "operators a model expression may use"),
    :_EXPR_MATH           => _gs(:constant, "functions a model expression may use"),
    :_EXPR_COMPARE        => _gs(:constant, "comparisons allowed at the top of a constraint"),
    :_EXPR_MARKERS        => _gs(:constant, "Helix markers (Σ, STEADY, HETERO)"),
    :_EXPR_REDUCERS       => _gs(:constant, "grid reductions allowed inside HETERO"),
    :_EXPR_CONSTANTS      => _gs(:constant, "Inf and NaN"),
    :_EXPR_TEXT_KEYS      => _gs(:constant, "model-file keys that hold text, not expressions"),
    :_EXPR_DECL_KEYS      => _gs(:constant, "model-file keys that declare a name"),
    :_EXPR_SKIP_KEYS      => _gs(:constant, "model-file subtrees never evaluated"),
    :_BUILD_PHASE_LABEL   => _gs(:constant, "ReductionExperiments phase labels"),
    :_BUILTIN_SYMS        => _gs(:constant, "symbols never treated as model names"),
    :_SYMBOLICS_PLAIN_NAME => _gs(:constant, "the plain names of the functions Symbolics writes in an answer"),
    :_SYMBOLICS_KEPT_FNS   => _gs(:constant, "functions of Symbolics an answer may keep"),
    :_QR_DOMAIN_FNS       => _gs(:constant, "domain-sensitive functions (reducer)"),
    :_QR_TRANSC_FNS       => _gs(:constant, "transcendental functions (reducer)"),
    :_SHIFT_OP_HEADS      => _gs(:constant, "lag/lead operator heads (parser)"),
    :_SYM_OPS             => _gs(:constant, "AST → Symbolics operator table"),
    :_UNICODE_TO_ASCII    => _gs(:constant, "export name transliteration"),
    :_USERFN_EXCLUSIONS   => _gs(:constant, "names never treated as user functions"),

    # ── setting ───────────────────────────────────────────────────────────────
    :_BUILD_TIMING_ON             => _gs(:setting, "build-timing probe switch"),
    :_G1_SKIP_GROEBNERLESS_SYSTEM => _gs(:setting, "P1 guard toggle (A/B)"),
    :_G3_SKIP_ABS_SIGN_UNKNOWN    => _gs(:setting, "P1 guard toggle (A/B)"),
    :_JAC_WIDTH_RESTRICT          => _gs(:setting, "Jacobian-width lever toggle"),
    :_LINEAR_EXTRACT_PRE          => _gs(:setting, "linear isolation pre-step toggle (A/B)"),
    :_LOCK_MTK                    => _gs(:setting, "MTK lock switch (attribution experiments)"),
    :_LOCK_SYMBOLIC               => _gs(:setting, "symbolic lock switch (attribution experiments)"),
    :_ORDERED_DEBUG_ON            => _gs(:setting, "ordered-pass debug capture switch"),
    :_ORDERED_OVERRIDE            => _gs(:setting, "force/forbid the ordered backward pass"),
    :_PARALLEL_BRANCH_COMPILE     => _gs(:setting, "S14 parallel branch compile (off)"),
    :_PLAN_CACHE_DIR              => _gs(:setting, "S13 plan cache directory (ENV)"),
    :_PLAN_CACHE_ENABLED          => _gs(:setting, "S13 plan cache switch (ENV)"),
    :_PLAN_CACHE_VERIFY           => _gs(:setting, "S13 plan cache verify switch (ENV)"),
    :_SEARCH_LOG_ON               => _gs(:setting, "P0 search-trace switch"),
    :_SWEEP_PROBE_ON              => _gs(:setting, "per-sweep timing probe switch"),
    :_SYMBOLIC_DEBUG              => _gs(:setting, "record swallowed symbolic failures"),
    :_SYMBOLIC_SOLVE_TIMEOUT_S    => _gs(:setting, "symbolic-solve wall-clock bound (Inf)"),
    :_VFI_ACCEL_OVERRIDE          => _gs(:setting, "force Anderson VFI acceleration on/off"),
    :_VFI_ACCEL_PARAMS            => _gs(:setting, "Anderson VFI accelerator parameters"),
    :_VFI_EPS_OVERRIDE            => _gs(:setting, "diagnostic ε_vfi override (Profiling sweep)"),
    :_VFI_PROBE_ON                => _gs(:setting, "VFI iteration-count probe switch"),
    :_force_branching             => _gs(:setting, "force the branching EGM path (tests)"),

    # ── shared ────────────────────────────────────────────────────────────────
    :_EXTRACT_RHS_MEMO => _gs(:shared, "isolation-oracle memo, keyed by (equation, var, mode)";
                              lock = :_EXTRACT_RHS_MEMO_LK),
    :_EXTRACT_RHS_THREW => _gs(:shared, "isolation failures that came from a caught exception, keyed by (build, equation, var, mode)";
                               lock = :_EXTRACT_RHS_MEMO_LK),
    :_OPAQUE_REGISTRY  => _gs(:shared, "opaque proxy functions, keyed by (name, arity)";
                              lock = :_SYMBOLIC_LOCK),
    :_OPAQUE_SYMTYPE_DEFINED => _gs(:shared, "opaque names whose promote_symtype method is defined (once per name)";
                              lock = :_SYMBOLIC_LOCK),
    :_TR_CACHE         => _gs(:shared, "transition reduction per spec object (grows: Phase 1 suspect 2)";
                              lock = :_TR_CACHE_LOCK),
    :_USER_FN_NAME_OF  => _gs(:shared, "user-function proxy → name (names only; bodies live on each model)";
                              lock = :_SYMBOLIC_LOCK),
    :_USER_FN_PROXY_OF => _gs(:shared, "user-function name → proxy (names only; bodies live on each model)";
                              lock = :_SYMBOLIC_LOCK),
    :_SPEC_LOG_PATHS   => _gs(:shared, "log path per spec object (grows); unlocked, user runs only"),

    # ── session ───────────────────────────────────────────────────────────────
    :_PLAN_CACHE_STATIC_SALT => _gs(:session, "plan-cache salt, computed once"),
    :_PREWARM_ERR            => _gs(:session, "the prewarm's error, if any"),
    :_PREWARM_TASK           => _gs(:session, "the one prewarm task"),

    # ── lock ──────────────────────────────────────────────────────────────────
    :_EXTRACT_RHS_MEMO_LK => _gs(:lock, "guards _EXTRACT_RHS_MEMO"),
    :_FEED_MAXLOG_LOCK    => _gs(:lock, "guards _FEED_MAXLOG_COUNTS"),
    :_FLOW_LOG_LOCK       => _gs(:lock, "guards the per-solve log file"),
    :_MTK_LOCK            => _gs(:lock, "serializes the MTK structural analysis"),
    :_PLAN_DUMP_LOCK      => _gs(:lock, "guards the EGM plan dump file"),
    :_PREWARM_LOCK        => _gs(:lock, "guards _PREWARM_TASK"),
    :_SEARCH_LOG_LK       => _gs(:lock, "guards _SEARCH_LOG"),
    :_STAGE_LOCK          => _gs(:lock, "guards _STAGE_EVENTS"),
    :_SWEEP_LOCK          => _gs(:lock, "guards the sweep probe tables"),
    :_SYMBOLIC_FAIL_LK    => _gs(:lock, "guards _SYMBOLIC_FAILURES"),
    :_SYMBOLIC_LOCK       => _gs(:lock, "serializes every entry into Symbolics"),
    :_TR_CACHE_LOCK       => _gs(:lock, "guards _TR_CACHE across a build"),

    # ── scoped ────────────────────────────────────────────────────────────────
    :_EXTRACT_THREW   => _gs(:scoped, "one call of the isolation oracle: did it catch an exception"),
    :FLOW_EVENT_SINK  => _gs(:scoped, "where a run's flow events go (web jobs)"),
    :FLOW_QUIET       => _gs(:scoped, "a quiet (background) run"),
    :HOSTED_SOLVE     => _gs(:scoped, "a hosted run: the model file must stand alone"),
    :_CHECK_SINK      => _gs(:scoped, "a check of the model file is listening for the message"),
    :SOLVE_CANCEL     => _gs(:scoped, "a run's stop flag"),
    :_EGM_LOG_SINK    => _gs(:scoped, "per-branch EGM strategy-log buffer"),
    :_HET_STRICT      => _gs(:scoped, "the log of the one-sided inverses, set for the one pass at the accepted steady state"),
    :_SEARCH_CTX      => _gs(:scoped, "P0 trace labels (branch, stage)"),
    :_STAGE_REF_ENV   => _gs(:scoped, "stage reference environment (EGM compile)"),
    :_SEARCH_STATE    => _gs(:scoped, "a steady-state search's ε_vfi request and KKT notices"),
    :_BUILD_NS        => _gs(:scoped, "the build in progress's own module and user-function table"),
    :_WORKLOAD_SIZES  => _gs(:scoped, "the precompile workload's grid and horizon caps, set only around its builds"),

    # ── probe (written only while `switch` is on) ─────────────────────────────
    :_BUILD_BRANCH_TIMES  => _gs(:probe, "per-branch compile times"; switch = :_BUILD_TIMING_ON),
    :_BUILD_TIMINGS       => _gs(:probe, "build phase timings"; switch = :_BUILD_TIMING_ON),
    :_ORDERED_DEBUG       => _gs(:probe, "ordered-pass capture"; switch = :_ORDERED_DEBUG_ON),
    :_SEARCH_LOG          => _gs(:probe, "P0 search trace"; switch = :_SEARCH_LOG_ON),
    :_SS_TIMING_LOG       => _gs(:probe, "SS eval timing"; switch = :HELIX_SS_TIMING),
    :_SWEEP_COUNTS        => _gs(:probe, "per-sweep counts"; switch = :_SWEEP_PROBE_ON),
    :_SWEEP_TIMINGS       => _gs(:probe, "per-sweep timings"; switch = :_SWEEP_PROBE_ON),
    :_SYMBOLIC_FAILURES   => _gs(:probe, "swallowed symbolic failures"; switch = :_SYMBOLIC_DEBUG),
    :_VFI_HIT_CAP         => _gs(:probe, "last VFI hit its cap"; switch = :_VFI_PROBE_ON),
    :_VFI_ITERS           => _gs(:probe, "last VFI sweep count"; switch = :_VFI_PROBE_ON),
    :_VFI_TOL             => _gs(:probe, "last VFI tolerance reached"; switch = :_VFI_PROBE_ON),
    :_debug_branch_select => _gs(:probe, "branch-select capture, armed by assigning a Vector"; switch = :self),
    :_debug_stage_eqs     => _gs(:probe, "stage-equation capture, armed by assigning a Vector"; switch = :self),
    :_debug_stage_solves  => _gs(:probe, "stage-solve capture, armed by assigning a Vector"; switch = :self),

    # ── telemetry (written every call; only tests and developer tools read it) ─
    :_JAC_WIDTH_LAST     => _gs(:telemetry, "last Jacobian's width restriction (test/jacobian_width.jl)"),
    :_LAST_ORDERED       => _gs(:telemetry, "last ordered pass residual (test/ordered_backward.jl)"),
    :_SS_TIMING_TAG      => _gs(:telemetry, "current SS eval phase tag, read only while HELIX_SS_TIMING=1"),
    :_VFI_ACCEL_STATS    => _gs(:telemetry, "last accelerated VFI stats (test/vfi_acceleration.jl)"),
    :_debug_compiled_het => _gs(:telemetry, "last compiled het block (Profiling.jl, tests)"),

    # ── per_run (pending migration to the run context — Phase 3) ──────────────
    :_FEED_MAXLOG_COUNTS => _gs(:per_run, "message maxlog counts; a quiet run's _stage_reset! clears them (3b)"),
    :_FLOW_LOG_PATH      => _gs(:per_run, "current per-solve log file (3b)"),
    :_FLOW_LOG_LAST      => _gs(:per_run, "last per-solve log file (3b)"),
    :_LOG_PENDING_BUILD  => _gs(:per_run, "just-built spec whose log continues (3b)"),
    :_LOG_SUSPENDED      => _gs(:per_run, "suspended log slot, 'one active run' (3b)"),
    :_SS_HB_ACTIVE       => _gs(:per_run, "active SS heartbeat (3b)"),
    :_TR_HB_ACTIVE       => _gs(:per_run, "active transition heartbeat (3b)"),
    :_STAGE_EVENTS       => _gs(:per_run, "stage times of the current run (3b)"),
    :_JAC_COMPILE_SECONDS => _gs(:per_run, "Jacobian compile seconds shown (3b)"),
    :_USER_INTERRUPT     => _gs(:per_run, "a Ctrl+C that landed in a background task; cleared when an entry call begins (3b)"),
    :_OPEN_PRELINE       => _gs(:per_run, "open pre-line on the screen (3b)"),
    :_ENTRY_PRELINE_T0   => _gs(:per_run, "entry pre-line start time (3b)"),
    :_FD_PRELINE_T0      => _gs(:per_run, "FD pre-line start time (3b)"),
    :_LAST_MODEL_SETUP_SECONDS => _gs(:per_run, "model-setup seconds shown (3b)"),
    :_LAST_HET_BRANCHES  => _gs(:per_run, "branch count printed by the build (3c)"),
    :_egm_strategy_log   => _gs(:per_run, "EGM strategy lines drained at the compile ✓ (3c)"),
    :_STAGE_COMPILE_T0   => _gs(:per_run, "compile counter at the current stage's start (3b)"),
    :_SETUP_TIMES        => _gs(:per_run, "the build's setup seconds, held for the solve summary (3b)"),
    :_RUN_TIMES          => _gs(:per_run, "the run's wall and compile seconds for the solve summary (3b)"),
    # ── The web server (Helix.Server, src/server/): state of one server ─────
    # process, set by `Server.run`. No solve reads any of it; a solve reaches
    # the server only through the scoped FLOW_EVENT_SINK and SOLVE_CANCEL.
    :CONTENT_TYPES          => _gs(:constant, "server: file extension → content type"),
    :_SETTINGS              => _gs(:session, "server: the running server's settings, set once by Server.run"),
    :SERVER                 => _gs(:session, "server: the listening HTTP server"),
    :JOBS_DIR               => _gs(:session, "server: this process's folder of job logs and staged files"),
    :CHECK_DIR              => _gs(:session, "server: this process's folder for the Build page's checks"),
    :JOB_QUEUE              => _gs(:session, "server: the one queue the serial job runner reads"),
    :SOLVER_STATE           => _gs(:session, "server: warm-up state reported by /api/health"),
    :SOLVER_WARMUP_SECONDS  => _gs(:session, "server: seconds the solver warm-up took"),
    :RESULTS_WARMUP_SECONDS => _gs(:session, "server: seconds the results warm-up took (hosted worker)"),
    :JOBS                   => _gs(:session, "server: the jobs of this process, by id; guarded by JOBS_LOCK"),
    :SESSIONS               => _gs(:session, "server: the browser sessions and their solved models; guarded by SESSIONS_LOCK"),
    :JOBS_LOCK              => _gs(:lock, "guards JOBS"),
    :SESSIONS_LOCK          => _gs(:lock, "guards SESSIONS"),
)

# Per-run globals that still exist, and shared ones that do not yet meet the
# :shared rule. This list only ever SHRINKS: Phase 3 removes entries as it moves
# them into the run context. Never add to it. (One exception, Vasudeva
# 2026-10-30: the solve summary's three times, added 2026-10-29 beside the
# feed's other per-run times, wait here for Phase 3b with them.)
const _PENDING_MIGRATION = Set{Symbol}([
    :_FEED_MAXLOG_COUNTS, :_FLOW_LOG_PATH, :_FLOW_LOG_LAST, :_LOG_PENDING_BUILD,
    :_LOG_SUSPENDED, :_SS_HB_ACTIVE, :_TR_HB_ACTIVE, :_STAGE_EVENTS,
    :_JAC_COMPILE_SECONDS, :_USER_INTERRUPT, :_OPEN_PRELINE, :_ENTRY_PRELINE_T0, :_FD_PRELINE_T0,
    :_LAST_MODEL_SETUP_SECONDS, :_LAST_HET_BRANCHES, :_egm_strategy_log,
    :_STAGE_COMPILE_T0, :_SETUP_TIMES, :_RUN_TIMES,
    # :shared without a lock (writes are not yet guarded):
    :_SPEC_LOG_PATHS,
])

# A declared global's value: in Helix itself, or in its server submodule.
_gsi_get(nm::Symbol) = isdefined(Helix, nm) ? getfield(Helix, nm) : getfield(Helix.Server, nm)

@testset "global state inventory (run isolation, Phase 1)" begin
    found    = Set(_gsi_state_bindings(Helix))
    declared = Set(keys(_GLOBAL_STATE))

    @testset "every state-holding global is declared" begin
        undeclared = sort!(collect(setdiff(found, declared)))
        isempty(undeclared) || @info "Undeclared Helix globals — classify them in test/global_state_inventory.jl" undeclared
        @test isempty(undeclared)
        stale = sort!(collect(setdiff(declared, found)))
        isempty(stale) || @info "Declared globals that no longer exist — remove them" stale
        @test isempty(stale)
    end

    @testset "kinds follow their rules" begin
        for (nm, e) in _GLOBAL_STATE
            nm in found || continue
            v = _gsi_get(nm)
            if e.kind === :per_run
                @test nm in _PENDING_MIGRATION
            elseif e.kind === :shared
                if e.lock === nothing
                    @test nm in _PENDING_MIGRATION
                else
                    @test getfield(Helix, e.lock) isa ReentrantLock
                end
            elseif e.kind === :lock
                @test v isa ReentrantLock
            elseif e.kind === :scoped
                @test v isa Base.ScopedValues.ScopedValue
            elseif e.kind === :probe
                # Probes are developer tools: their switch is off by default.
                if e.switch === :self
                    @test v[] === nothing
                elseif e.switch === :HELIX_SS_TIMING
                    @test !Helix._ss_timing_on()
                else
                    @test getfield(Helix, e.switch)[] === false
                end
            end
        end
        # The pending list only names globals that are really pending.
        for nm in _PENDING_MIGRATION
            @test haskey(_GLOBAL_STATE, nm)
            @test _GLOBAL_STATE[nm].kind === :per_run ||
                  (_GLOBAL_STATE[nm].kind === :shared && _GLOBAL_STATE[nm].lock === nothing)
        end
    end
end
