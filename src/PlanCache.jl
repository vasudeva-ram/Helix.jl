# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# ═════════════════════════════════════════════════════════════════════════════
# PlanCache.jl — on-disk `Expr`-plan cache for the EGM compile
#
# Caches the OUTPUT of the expensive symbolic derivation (`_derive_stage_plan`,
# an `EGMStagePlan` of plain-data `Expr` recipes) to disk, so a rebuild of the
# same (model, params, library-versions) skips the ~331 s derivation and only
# pays the ~1 s `_materialize_stage` cook + JIT. A memo, not an elimination:
# the first build of any key still pays in full.
#
# WHERE IT SPLICES IN.  `_mtk_compile_stage` = materialize ∘ derive.
# This layer wraps the DERIVE half only (materialize always runs live — RGF
# closures are world-age bound and cannot be cached). See `_maybe_cached_derive`.
#
# WHY IT IS SAFE.  Three independent guards against the one real hazard — a stale
# entry silently yielding a WRONG model:
#   1. Key = the FULL argument tuple of `_derive_stage_plan` (floats hashed
#      bitwise), salted with compiler-source hash + Symbolics/SymbolicUtils/MTK
#      versions + Julia VERSION + the symbolic-solve timeout. You cannot forget
#      an input, because the key *is* the input. `param_vals` is in the key, so a
#      parameter bit-change invalidates by construction.
#   2. FAIL-CLOSED on any doubt. The full key text is stored IN the entry; the
#      loader re-checks it against the requested key and treats a mismatch
#      (hash collision, format drift, corruption) as a MISS → recompute. Never a
#      wrong plan.
#   3. `HELIX_CACHE_VERIFY=1` recompiles from scratch on every hit and asserts
#      the fresh plan equals the cached one (modulo LineNumberNodes, which do not
#      affect cooked arithmetic) — turning "I believe the key is complete" into
#      "the key is checked", over the model corpus in CI.
#
# DETERMINISM PRECONDITION.  A cache assumes the derivation is a deterministic
# function of its inputs. It is NOT under a concurrent branch compile without
# both library locks (scheduling flips analytic_joint↔triangular).
# `_cache_write_safe` refuses to WRITE unless the compile is serial or both locks
# are held — so a scheduling accident is never persisted.
#
# STRATEGY-LOG PRESERVATION.  `_detect_strategy` emits the strategy line (analytic
# vs Newton counts) via `_egm_log!` DURING derive. A cache hit skips derive, so
# the line is captured into the entry and RE-EMITTED on load — a fully-cached
# build produces a bit-identical `_egm_strategy_log`, keeping the only detector of
# silent analytic→Newton downgrades alive.
# ═════════════════════════════════════════════════════════════════════════════

import SHA: sha256

const _PLAN_CACHE_SRC_DIR = @__DIR__            # .../src
const _PLAN_CACHE_FORMAT  = "v1"                # bump ⇒ old entries ignored

# The compiler sources whose bytes are folded into the salt: a change to how a
# closed form is derived MUST invalidate every cached plan derived the old way.
const _PLAN_CACHE_SALTED_SOURCES = ("ModelCompilation.jl",
                                    "SSAnalyzer.jl",
                                    "HeterogeneousBlockCompiler.jl")

# Runtime toggles (env-seeded at load; also settable via the `set_*` helpers).
const _PLAN_CACHE_ENABLED = Ref(get(ENV, "HELIX_CACHE",        "0") == "1")
const _PLAN_CACHE_VERIFY  = Ref(get(ENV, "HELIX_CACHE_VERIFY", "0") == "1")
const _PLAN_CACHE_DIR     = Ref{Union{Nothing,String}}(get(ENV, "HELIX_CACHE_DIR", nothing))

# Cached static salt (source hashes + versions + Julia); the volatile timeout is
# added fresh into each key so a mid-session `set_symbolic_solve_timeout!` invalidates.
const _PLAN_CACHE_STATIC_SALT = Ref{Union{Nothing,String}}(nothing)

"""
    set_plan_cache!(on::Bool; dir=nothing, verify=nothing)

Enable/disable the on-disk `Expr`-plan compile cache. Off by default.
`dir` overrides the cache directory (default: `<repo>/.helix_cache`). `verify`
turns on the recompile-and-compare gate (`HELIX_CACHE_VERIFY`).
"""
function set_plan_cache!(on::Bool; dir=nothing, verify=nothing)
    _PLAN_CACHE_ENABLED[] = on
    dir    === nothing || (_PLAN_CACHE_DIR[]    = dir)
    verify === nothing || (_PLAN_CACHE_VERIFY[] = verify)
    return on
end

set_plan_cache_verify!(on::Bool) = (_PLAN_CACHE_VERIFY[] = on)

_plan_cache_dir() = _PLAN_CACHE_DIR[] === nothing ?
    joinpath(dirname(_PLAN_CACHE_SRC_DIR), ".helix_cache") : _PLAN_CACHE_DIR[]

# ─────────────────────────────────────────────────────────────────────────────
# LineNumberNode stripping — the ONLY thing that differs across a text round-trip
# of a generated `Expr`. Debug metadata; irrelevant to cooked arithmetic. Used
# both when serializing recipes and when comparing plans.
# ─────────────────────────────────────────────────────────────────────────────
_strip_lnn(x) = x
function _strip_lnn(e::Expr)
    args = Any[]
    for a in e.args
        a isa LineNumberNode && continue
        push!(args, _strip_lnn(a))
    end
    return Expr(e.head, args...)
end

# ─────────────────────────────────────────────────────────────────────────────
# Value → AST: turn a plan (and every field) into a Julia `Expr` literal that,
# when `Core.eval`'d in this module, reconstructs the value exactly. Numbers and
# strings are self-evaluating; a Symbol becomes `QuoteNode`; a recipe `Expr`
# becomes `Expr(:quote, strip_lnn(e))` (so it evaluates back to the Expr); the
# struct/collection cases recurse. Text is then `string(...)` of the whole tree.
# ─────────────────────────────────────────────────────────────────────────────
_to_ast(x::Union{Integer,AbstractFloat,Bool}) = x
_to_ast(x::AbstractString) = String(x)
_to_ast(x::Symbol)         = QuoteNode(x)
_to_ast(::Nothing)         = :nothing
_to_ast(e::Expr)           = Expr(:quote, _strip_lnn(e))
_to_ast(x::AbstractVector) = Expr(:vect, Any[_to_ast(v) for v in x]...)
_to_ast(x::Tuple)          = Expr(:tuple, Any[_to_ast(v) for v in x]...)
_to_ast(x::SequentialStep) =
    Expr(:call, :SequentialStep, _to_ast(x.var), x.eq_idx, String(x.rhs_str))
function _to_ast(x::NamedTuple)
    Expr(:tuple, Any[Expr(:(=), k, _to_ast(getfield(x, k))) for k in keys(x)]...)
end
function _to_ast(p::EGMStagePlan)
    Expr(:call, :EGMStagePlan,
         Any[_to_ast(getfield(p, f)) for f in fieldnames(EGMStagePlan)]...)
end

# ─────────────────────────────────────────────────────────────────────────────
# Canonical (LineNumberNode-insensitive) equality — for the verify gate.
# ─────────────────────────────────────────────────────────────────────────────
# Compare recipe Exprs by canonical STRING form, not structural `==`.
#
# The cache's correctness criterion is "identical PRINTED code ⟺ identical cooked
# function ⟺ identical numerics". Structural `==` (isequal-based) is STRICTER than
# that: a text serialization round-trip normalizes representation-level details
# that `show` renders identically but `isequal` distinguishes — the fresh codegen
# and its re-parsed form can differ in a numeric-literal type or subexpression
# nesting that printing collapses. Empirically (two-asset stage1 `jac_expr`), the
# fresh and round-tripped recipes print byte-identically and cook to a
# bit-identical model (‖F₀‖), yet `==` reports them unequal. Comparing the printed
# code is therefore both correct and exactly what the cache needs.
# LineNumberNodes are stripped first so a source path/line change is never read as
# a code change. (`dump`-equality is NOT a safe check here: it truncates at depth
# 8 and hid this very difference; `string` does not truncate.)
_canon_eq(x::Expr, y::Expr)       = string(_strip_lnn(x)) == string(_strip_lnn(y))
_canon_eq(::Expr, ::Any)          = false
_canon_eq(::Any, ::Expr)          = false
_canon_eq(x::AbstractVector, y::AbstractVector) =
    length(x) == length(y) && all(_canon_eq(a, b) for (a, b) in zip(x, y))
_canon_eq(x::Tuple, y::Tuple) =
    length(x) == length(y) && all(_canon_eq(a, b) for (a, b) in zip(x, y))
_canon_eq(x::NamedTuple, y::NamedTuple) =
    keys(x) == keys(y) && all(_canon_eq(x[k], y[k]) for k in keys(x))
_canon_eq(x::SequentialStep, y::SequentialStep) =
    x.var == y.var && x.eq_idx == y.eq_idx && x.rhs_str == y.rhs_str
_canon_eq(x, y) = x == y

_plans_equal(a::EGMStagePlan, b::EGMStagePlan) =
    all(_canon_eq(getfield(a, f), getfield(b, f)) for f in fieldnames(EGMStagePlan))

# Human-readable first-mismatch report for a failed verify (which field, with a
# repr snippet of each side). Returns "" when the plans are canon-equal.
function _plan_diff_report(a::EGMStagePlan, b::EGMStagePlan)
    for f in fieldnames(EGMStagePlan)
        va, vb = getfield(a, f), getfield(b, f)
        _canon_eq(va, vb) && continue
        return string("field :", f, "\n  A(", typeof(va), ") = ", first(repr(va), 600),
                      "\n  B(", typeof(vb), ") = ", first(repr(vb), 600))
    end
    return ""
end

# ─────────────────────────────────────────────────────────────────────────────
# Key + salt
# ─────────────────────────────────────────────────────────────────────────────
# Canonical text for one param value. Floats BITWISE (never `==`/rounded print),
# so two distinct bit patterns that print the same never collide.
_canon_val(x::AbstractFloat) = "f64:" * string(reinterpret(UInt64, Float64(x)))
_canon_val(x::Integer)       = "int:" * string(x)
_canon_val(x::Bool)          = "bool:" * string(x)
_canon_val(x::AbstractString)= "str:" * String(x)
_canon_val(x::Symbol)        = "sym:" * String(x)
_canon_val(x::AbstractArray) = "arr[" * join((_canon_val(v) for v in x), ",") * "]"
_canon_val(x)                = "raw:" * repr(x)

function _lib_version(name::Symbol)
    for (_, m) in Base.loaded_modules
        if nameof(m) === name
            try
                return string(pkgversion(m))
            catch
                return "unknown"
            end
        end
    end
    return "absent"
end

function _source_hash()
    io = IOBuffer()
    for f in _PLAN_CACHE_SALTED_SOURCES
        print(io, f, "\0")
        write(io, read(joinpath(_PLAN_CACHE_SRC_DIR, f)))
        print(io, "\0")
    end
    return bytes2hex(sha256(take!(io)))
end

function _static_salt()
    s = _PLAN_CACHE_STATIC_SALT[]
    s === nothing || return s
    s = join(("fmt=" * _PLAN_CACHE_FORMAT,
              "julia=" * string(VERSION),
              "symbolics=" * _lib_version(:Symbolics),
              "symbolicutils=" * _lib_version(:SymbolicUtils),
              "mtk=" * _lib_version(:ModelingToolkit),
              "src=" * _source_hash()), ";")
    _PLAN_CACHE_STATIC_SALT[] = s
    return s
end

"""
    _plan_cache_keytext(args...; normalizer, param_vals, label, definitions) -> String

The canonical text of every input that `_derive_stage_plan`'s output depends on.
Dict/Set inputs are emitted in sorted-key order (they have no stable iteration
order); param values go through `_canon_val` (floats bitwise). The digest of this
text is the content-addressed filename, and the text itself is stored in the
entry and re-checked on load (fail-closed).
"""
function _plan_cache_keytext(stage::Symbol, eq_strs, unknowns, knowns,
                             x_syms, θ_fields, endog_states, env_vars;
                             normalizer, param_vals, label,
                             definitions = Tuple{Symbol,String}[])
    io = IOBuffer()
    println(io, "HELIX_PLAN_KEY ", _PLAN_CACHE_FORMAT)
    println(io, "stage=", stage)
    println(io, "label=", label)
    println(io, "normalizer=", nameof(normalizer))
    println(io, "timeout=", _canon_val(_SYMBOLIC_SOLVE_TIMEOUT_S[]))
    println(io, "eq_strs=[")
    for e in eq_strs; println(io, "  ", e); end
    println(io, "]")
    println(io, "unknowns=", join(unknowns, ","))
    println(io, "endog_states=", join(endog_states, ","))
    println(io, "env_vars=", join(env_vars, ","))
    println(io, "knowns=", join(sort!(collect(knowns)), ","))
    println(io, "x_syms=[")
    for k in sort!(collect(keys(x_syms))); println(io, "  ", k, "=>", x_syms[k]); end
    println(io, "]")
    println(io, "θ_fields=[")
    for k in sort!(collect(keys(θ_fields))); println(io, "  ", k, "=>", θ_fields[k]); end
    println(io, "]")
    println(io, "param_vals=[")
    for k in sort!(collect(keys(param_vals))); println(io, "  ", k, "=>", _canon_val(param_vals[k])); end
    println(io, "]")
    # Only when present, so keys of blocks without definitions are unchanged.
    isempty(definitions) ||
        println(io, "definitions=", join(["$(v) := $(d)" for (v, d) in definitions], " ∥ "))
    # The grid check's reference point shapes the plan.
    env = _STAGE_REF_ENV[]
    env === nothing || println(io, "ref_env=", env.digest)
    println(io, "salt=", _static_salt())
    return String(take!(io))
end

_plan_cache_digest(keytext::AbstractString) = bytes2hex(sha256(keytext))

# ─────────────────────────────────────────────────────────────────────────────
# Store / load
# ─────────────────────────────────────────────────────────────────────────────
# Only persist a derivation that is reproducible: serial, or parallel with BOTH
# library locks held (which `set_parallel_branch_compile!(true)` forces). Never
# persist a scheduling accident.
_cache_write_safe() =
    !_PARALLEL_BRANCH_COMPILE[] || (_LOCK_SYMBOLIC[] && _LOCK_MTK[])

function _plan_cache_store(keytext::AbstractString, digest::AbstractString,
                          plan::EGMStagePlan, log_lines::Vector{String})
    _cache_write_safe() || return nothing

    # Cheap round-trip self-check on every write when the gate is on: catches a
    # serialization bug immediately, on the real corpus, before it reaches disk.
    if _PLAN_CACHE_VERIFY[]
        rt = Core.eval(@__MODULE__, Meta.parse(string(_to_ast(plan))))
        _plans_equal(plan, rt) ||
            error("HELIX_CACHE_VERIFY: plan round-trip mismatch (stage=$(plan.stage))\n",
                  _plan_diff_report(plan, rt))
    end

    dir = _plan_cache_dir()
    mkpath(dir)
    body = string("#HELIX_PLAN_CACHE ", _PLAN_CACHE_FORMAT, "\n",
                  string(_to_ast((String(keytext), plan, log_lines))))
    path = joinpath(dir, digest * ".jl")
    tmp, io = mktemp(dir)          # unique temp on the SAME filesystem
    try
        write(io, body); close(io)
        mv(tmp, path; force = true)  # atomic rename ⇒ readers see all-or-nothing
    catch
        close(io)
        isfile(tmp) && rm(tmp; force = true)
        rethrow()
    end
    return nothing
end

"""
    _plan_cache_load(keytext, digest) -> (plan, log_lines) | nothing

Return the cached plan + its strategy-log lines, or `nothing` (⇒ recompute) on
ANY doubt: missing file, wrong format tag, a stored-key mismatch (hash collision
or drift), a wrong-typed payload, or corruption. Fail-closed by construction.
"""
function _plan_cache_load(keytext::AbstractString, digest::AbstractString)
    path = joinpath(_plan_cache_dir(), digest * ".jl")
    isfile(path) || return nothing
    try
        content = read(path, String)
        nl = findfirst('\n', content)
        nl === nothing && return nothing
        SubString(content, 1, nl - 1) == "#HELIX_PLAN_CACHE " * _PLAN_CACHE_FORMAT || return nothing
        stored_key, plan, log_lines = Core.eval(@__MODULE__, Meta.parse(content[nl+1:end]))
        (plan isa EGMStagePlan) || return nothing
        (stored_key isa AbstractString && stored_key == keytext) || return nothing  # fail-closed
        lines = Vector{String}(log_lines)
        return (plan = plan, log_lines = lines)
    catch
        return nothing
    end
end

# ─────────────────────────────────────────────────────────────────────────────
# The wrapper: cache-aware derive. Called by `_mtk_compile_stage` in place of a
# bare `_derive_stage_plan`. Preserves the `_egm_strategy_log` on hits.
# ─────────────────────────────────────────────────────────────────────────────
function _maybe_cached_derive(stage::Symbol, eq_strs, unknowns, knowns,
                              x_syms, θ_fields, endog_states, env_vars;
                              normalizer, param_vals, label,
                              definitions = Tuple{Symbol,String}[])
    # Search-cost trace: record this stage-compile's cache-key digest (even with the cache
    # off) so `search_report` can count duplicate derive inputs across branches —
    # the empirical sizing for the session-level derive memo. Zero effect on the
    # derivation itself.
    if _SEARCH_LOG_ON[]
        kt = _plan_cache_keytext(stage, eq_strs, unknowns, knowns,
                                 x_syms, θ_fields, endog_states, env_vars;
                                 normalizer = normalizer, param_vals = param_vals,
                                 label = label, definitions = definitions)
        _search_log!(:plan_key, :digest, length(eq_strs), length(unknowns), 0.0, true;
                     what = _plan_cache_digest(kt))
    end

    # Bypass: cache off, or the offline jac-check diagnostic sink is active (it
    # needs the derivation to actually RUN so it can capture the stage equations).
    if !_PLAN_CACHE_ENABLED[] || _debug_stage_eqs[] !== nothing
        return _derive_stage_plan(stage, eq_strs, unknowns, knowns,
                                  x_syms, θ_fields, endog_states, env_vars;
                                  normalizer = normalizer, param_vals = param_vals,
                                  label = label, definitions = definitions)
    end

    keytext = _plan_cache_keytext(stage, eq_strs, unknowns, knowns,
                                  x_syms, θ_fields, endog_states, env_vars;
                                  normalizer = normalizer, param_vals = param_vals,
                                  label = label, definitions = definitions)
    digest  = _plan_cache_digest(keytext)
    # The sink `_egm_log!` would write to right now (per-branch buffer under a
    # parallel compile, else the global log). We re-emit into it on a hit.
    outer_sink = _EGM_LOG_SINK[] === nothing ? _egm_strategy_log[] : _EGM_LOG_SINK[]

    hit = _plan_cache_load(keytext, digest)
    if hit !== nothing
        if _PLAN_CACHE_VERIFY[]
            fresh_buf = String[]
            fresh = @with _EGM_LOG_SINK => fresh_buf _derive_stage_plan(
                        stage, eq_strs, unknowns, knowns, x_syms, θ_fields,
                        endog_states, env_vars; normalizer = normalizer,
                        param_vals = param_vals, label = label,
                        definitions = definitions)
            _plans_equal(fresh, hit.plan) ||
                error("HELIX_CACHE_VERIFY: cached plan ≠ fresh derivation (stage=$stage, $label)\n",
                      _plan_diff_report(fresh, hit.plan))
            fresh_buf == hit.log_lines ||
                error("HELIX_CACHE_VERIFY: cached strategy log ≠ fresh (stage=$stage, $label)")
        end
        append!(outer_sink, hit.log_lines)
        return hit.plan
    end

    # Miss: derive under a capture buffer so the emitted strategy-log line(s) can
    # be stored (for future hits) AND forwarded to the sink that was active.
    buf = String[]
    plan = @with _EGM_LOG_SINK => buf _derive_stage_plan(
               stage, eq_strs, unknowns, knowns, x_syms, θ_fields,
               endog_states, env_vars; normalizer = normalizer,
               param_vals = param_vals, label = label,
               definitions = definitions)
    append!(outer_sink, buf)
    _plan_cache_store(keytext, digest, plan, buf)
    return plan
end
