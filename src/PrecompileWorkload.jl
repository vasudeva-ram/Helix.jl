# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# PrecompileWorkload.jl — tutorials solved while Helix precompiles.
#
# PrecompileTools runs the block below while Julia precompiles Helix; the
# native code compiled during it is saved in Helix's package image, and every
# later `using Helix` loads it. A tutorial in the workload then solves in a
# fresh process with no compile at all.
#
# Which tutorials: the preference `precompile_tutorials` (Preferences.jl; a
# change of it makes Julia precompile Helix again). Not `precompile_workload`:
# PrecompileTools reads that one itself, for every package, as true or false
# (false switches the package's workload off, whatever this setting says).
#   "all"    the ten tutorials (the default, Vasudeva 2026-12-07; also what
#            the hosted site sets for itself)
#   "light"  RBC and Krusell–Smith
#   "none"   no workload
#   or model files under tutorials/, comma-separated, e.g.
#   "rbc/RBC-Tutorial.yaml,nk/NK-Tutorial.yaml".
# With no setting given, Helix chooses while it precompiles: "all" on a
# computer with 12 GB of memory or more, "none" on a smaller one, with a notice
# (Vasudeva, 2026-12-07). The reason is the install tests of that day: with
# "all", the precompile failed for lack of memory on GitHub's Linux machine
# (7.7 GB) and its Windows machine (8 GB), after 30 to 55 minutes and with no
# reason printed, and passed on its macOS machine (14 GB) and on the 16 GB Mac.
# A user on a small computer could not have chosen "none" through
# `set_precompile_tutorials` either, which needs Helix loaded. A setting that
# is given is always followed.
# Measured on the Mac on 2026-12-06 with the small grids:
#            Helix's precompile   peak memory   image    first solve of a tutorial
#   "all"    420 s                6.3 GB        624 MB   about 1 s of compile each
#   "light"  126 s                6.5 GB        187 MB   24–60 s outside the two (two-asset 170 s)
#   "none"    27 s                1.4 GB          8 MB   one to four minutes each
# Set it with `Helix.set_precompile_tutorials("light")` (below), or in the
# active project's LocalPreferences.toml:  [Helix]  precompile_tutorials = "light"
# HELIX_PRECOMPILE_LOG (environment, optional): a file for the workload's output
# (Helix's stage lines); by default it is discarded.
#
# Grid sizes: the preference `precompile_grids`.
#   "small"  every endogenous grid capped at 20 points, the horizon at T = 61
#            (the default)
#   "full"   the tutorials as written
# The workload's time is the numerics of its solves, and Julia runs a package's
# precompile on one thread (JULIA_NUM_THREADS=1): of the 1580 s the ten took on
# the Mac, about 1415 s were numerics, 910 s of them the two-asset tutorial; on
# Railway's builder the step passed its 60-minute limit. The compiled methods
# take sizes as values (array lengths, `n_a`, `T`), not as types, so a solve on
# small grids compiles the code the full-size solve runs. One type does depend
# on a size: ForwardDiff's chunk width, `pickchunksize(L)` for an input of
# length L. The forward-iteration Jacobian (`_jfi_forwarddiff`) differentiates
# an input of length n_track·(T − 1); the width is 12 for every L ≥ 144 (the
# tutorials' T = 150 and 300) and for every multiple of 12, so T − 1 = 60 gives
# the full-size width. Exogenous grids (the Markov chains, 2 to 7 states) keep
# their sizes.
#
# What the image must NOT carry is solve state (Vasudeva's rule: no state carried
# from one solve to the next). Every mutable global of Helix — the transition-
# reduction cache, the log tables, the debug slots, the last-run figures — is
# copied before the workload and put back after it, so the image holds them as an
# image without the workload would. Two are kept on purpose; both are compiled
# code rather than results:
#   - the body cache of the generated functions (RuntimeGeneratedFunctions keeps
#     each function's expression in Helix; a rebuild of the same model makes the
#     same functions, with the same ids, and finds their code compiled);
#   - the registry of opaque symbolic stubs (`_OPAQUE_REGISTRY`, with
#     `_OPAQUE_SYMTYPE_DEFINED`), which records the functions and methods the
#     workload defined in Helix; emptying it while the methods stay would make
#     the next build define them again.

using PrecompileTools: @setup_workload, @compile_workload
using Preferences: @load_preference, set_preferences!
using Base.ScopedValues: ScopedValue, with

const _WORKLOAD_LIGHT = ("rbc/RBC-Tutorial.yaml", "krusell_smith/KrusellSmith-Tutorial.yaml")
# The heavy two first, while the process is small.
const _WORKLOAD_ALL = ("two-asset-hank/TwoAssetHANK-Tutorial.yaml",
                       "labor-search-hank/LaborSearch-Tutorial.yaml",
                       "rbc/RBC-Tutorial.yaml", "nk/NK-Tutorial.yaml", "nk2/NK2-Tutorial.yaml",
                       "krusell_smith/KrusellSmith-Tutorial.yaml",
                       "one-asset-hank/OneAssetHANK-Tutorial.yaml", "tank/TANK-Tutorial.yaml",
                       "two-beta/TwoBeta-Tutorial.yaml", "olg/OLG-Tutorial.yaml")

"""
    _workload_models(setting) -> Vector{String}

The model files (under tutorials/) that the setting of the preference
`precompile_tutorials` names: "light", "all", "none", or a comma-separated list.
"""
function _workload_models(setting::AbstractString)
    s = strip(setting)
    s == "light" && return collect(String, _WORKLOAD_LIGHT)
    s == "all"   && return collect(String, _WORKLOAD_ALL)
    (s == "none" || isempty(s)) && return String[]
    return String[strip(m) for m in split(s, ',') if !isempty(strip(m))]
end

"The memory (GB) a computer needs for Helix to choose \"all\" when no setting is given."
const _WORKLOAD_MIN_MEMORY_GB = 12

"The setting Helix chooses when none is given, on a computer with `total_bytes` of memory."
_default_workload_setting(total_bytes::Integer) =
    total_bytes >= _WORKLOAD_MIN_MEMORY_GB * 2^30 ? "all" : "none"

"What a user reads when Helix chose \"none\" because the computer has `total_bytes` of memory."
_small_memory_notice(total_bytes::Integer) =
    "This computer has $(round(Int, total_bytes / 2^30)) GB of memory. Preparing the tutorials " *
    "while Helix is installed needs about $(_WORKLOAD_MIN_MEMORY_GB) GB, so Helix was installed " *
    "without that preparation. As a result, the first solve of each model in a Julia session " *
    "will take longer. Helix, however, works in full. Change this choice with " *
    "`Helix.set_precompile_tutorials`."

# The preference as given ("" when none is), and the setting that follows.
# Both are fixed when Helix precompiles, on the computer that precompiles it.
const _WORKLOAD_PREFERENCE = String(strip(@load_preference("precompile_tutorials", "")))
const _WORKLOAD_SETTING = isempty(_WORKLOAD_PREFERENCE) ?
    _default_workload_setting(Sys.total_memory()) : _WORKLOAD_PREFERENCE

"Did Helix choose \"none\" itself, for a computer with little memory?"
const _WORKLOAD_REDUCED_FOR_MEMORY = isempty(_WORKLOAD_PREFERENCE) && _WORKLOAD_SETTING == "none"

# Said once, while Helix precompiles (Pkg shows a package's output at the end
# of the precompile).
if _WORKLOAD_REDUCED_FOR_MEMORY && ccall(:jl_generating_output, Cint, ()) == 1
    println(stderr, _small_memory_notice(Sys.total_memory()))
end
const _WORKLOAD_GRIDS   = @load_preference("precompile_grids", "small")

"Does this package image hold compiled tutorials (any setting but \"none\")?"
_workload_in_image() = !isempty(_workload_models(_WORKLOAD_SETTING))

"""
    Helix.set_precompile_tutorials(setting)

Choose the tutorials that Helix solves while Julia precompiles it. The compiled
code of those solves is kept with the package, so the first solve of such a
tutorial in a new Julia session does not wait for compilation.

- `"all"`: the ten tutorials. The precompile takes several minutes and several
  gigabytes of memory, once for each version of Helix.
- `"light"`: the RBC and Krusell–Smith tutorials. The precompile is shorter.
  The first solve of another tutorial in each session compiles for longer.
- `"none"`: no tutorial. The precompile is the shortest and uses the least
  memory. Every first solve in a session compiles for longer.

When no setting was chosen, Helix chooses by the memory of the computer: `"all"`
with 12 GB or more, and `"none"` with less, because the precompile of `"all"`
does not finish on a computer with 8 GB.

The setting is written to the `LocalPreferences.toml` of the active project. It
takes effect the next time Julia starts: Helix is then precompiled again.
"""
function set_precompile_tutorials(setting::AbstractString)
    s = String(strip(setting))
    root = joinpath(dirname(@__DIR__), "tutorials")
    if !(s in ("all", "light", "none"))
        files = _workload_models(s)
        (isempty(files) || !all(m -> isfile(joinpath(root, m)), files)) && error(
            "Helix.set_precompile_tutorials: \"$setting\" is not a setting. The settings are " *
            "\"all\", \"light\", and \"none\".")
    end
    set_preferences!(@__MODULE__, "precompile_tutorials" => s; force = true)
    println("The precompile setting of Helix is now \"$s\". Restart Julia for it to take " *
            "effect; Helix is precompiled again at the next `using Helix`.")
    return nothing
end

# The caps of the "small" setting (see the header for why T − 1 is 60).
const _WORKLOAD_SMALL = (n = 20, T = 61)

# Set only around the workload's builds; `build_model_from_yaml` reads it.
const _WORKLOAD_SIZES = ScopedValue{Union{Nothing, @NamedTuple{n::Int, T::Int}}}(nothing)

"""
    _workload_sizes(setting) -> Union{Nothing, NamedTuple}

The caps the setting of the preference `precompile_grids` asks for: the small
caps for "small", `nothing` (the model as written) for "full".
"""
function _workload_sizes(setting::AbstractString)
    s = strip(setting)
    s == "small" && return _WORKLOAD_SMALL
    s == "full"  && return nothing
    error("precompile_grids: \"$setting\" is not a setting; use \"small\" or \"full\"")
end

"""
    _workload_resize!(yaml) -> yaml

Called by `build_model_from_yaml` on the lowered model. Inside the precompile
workload with small grids (`_WORKLOAD_SIZES` set) it caps every endogenous
grid at `n` points and the horizon at `T` periods, in place; everywhere else it
returns `yaml` untouched.
"""
function _workload_resize!(yaml)
    sz = _WORKLOAD_SIZES[]
    sz === nothing && return yaml
    for blk in get(yaml, "heterogeneous_blocks", Any[]), st in get(blk, "state_spec", Any[])
        # The grid of an endogenous state written as a call with `n = <whole
        # number>`, as `double_exponential(n = 200, …)`: the number is capped.
        g = get(st, "grid", nothing)
        (get(st, "type", nothing) == "endogenous" && g isa AbstractString) || continue
        mm = match(r"^(.*?[(,]\s*n\s*=\s*)(\d+)(\s*[,)].*)$"s, g)
        mm === nothing && continue
        st["grid"] = mm[1] * string(min(parse(Int, mm[2]), sz.n)) * mm[3]
    end
    sol = get!(yaml, "solution", Dict{Any,Any}())
    cps = get!(sol, "computational_params", Any[])
    i = findfirst(cp -> get(cp, "param", nothing) == "T", cps)
    if i === nothing
        push!(cps, Dict{Any,Any}("param" => "T", "value" => sz.T))
    else
        cps[i]["value"] = min(cps[i]["value"], sz.T)
    end
    return yaml
end

const _WORKLOAD_KEEP = Set{Symbol}([:_OPAQUE_REGISTRY, :_OPAQUE_SYMTYPE_DEFINED,
                                    Symbol("#_RuntimeGeneratedFunctions_cache")])

_workload_state(v) = v isa Union{AbstractDict, AbstractSet, AbstractVector, Base.RefValue}

# Compiler-generated `#…` names (the docstring table, the RGF body cache) are
# not solve state and are left alone; anything else that cannot be copied is
# reported in the workload log, not restored.
function _workload_snapshot(io)
    snap = Pair{Symbol, Any}[]
    for n in names(@__MODULE__; all = true)
        (n in _WORKLOAD_KEEP || startswith(string(n), '#') ||
         !isdefined(@__MODULE__, n) || !isconst(@__MODULE__, n)) && continue
        v = getfield(@__MODULE__, n)
        _workload_state(v) || continue
        try
            push!(snap, n => deepcopy(v))
        catch err
            println(io, "workload: not snapshotted ", n, ": ", sprint(showerror, err))
        end
    end
    println(io, "workload: snapshotted ", length(snap), " globals: ", join(first.(snap), ", "))
    return snap
end

function _workload_restore!(snap, io)
    for (n, old) in snap
        v = getfield(@__MODULE__, n)
        try
            if v isa Base.RefValue
                v[] = old[]
            elseif v isa AbstractDict
                empty!(v); merge!(v, old)
            elseif v isa AbstractSet
                empty!(v); union!(v, old)
            elseif v isa AbstractVector
                resize!(v, length(old)); copyto!(v, old)
            end
        catch err
            println(io, "workload: could not restore ", n, ": ", sprint(showerror, err))
        end
    end
end

@setup_workload begin
    _models = _workload_models(_WORKLOAD_SETTING)
    _root = joinpath(dirname(@__DIR__), "tutorials")
    for _m in _models
        isfile(joinpath(_root, _m)) ||
            error("precompile_tutorials: no model file tutorials/$_m")
    end
    _sizes = _workload_sizes(_WORKLOAD_GRIDS)
    if !isempty(_models)
        _log = get(ENV, "HELIX_PRECOMPILE_LOG", "")
        _io = isempty(_log) ? devnull : open(_log, "w")
        println(_io, "workload: grids ", _sizes === nothing ? "as written" :
                     "capped at n = $(_sizes.n), T = $(_sizes.T)")
        _snap = _workload_snapshot(_io)
        @compile_workload begin
            _load_registry!()            # what __init__ does at load
            for _m in _models
                _src = joinpath(_root, _m)
                _path = joinpath(mktempdir(), basename(_src))
                cp(_src, _path)
                _t = time()
                _r = with(_WORKLOAD_SIZES => _sizes) do
                    redirect_stdio(; stdout = _io, stderr = _io) do
                        solve_model(build_model(_path))
                    end
                end
                # A solve that stops at the steady state compiles only part of
                # the code; the image would miss the rest without a word.
                _r isa SolvedModel ||
                    error("precompile workload: tutorials/$_m did not solve" *
                          (_sizes === nothing ? "" : " on the small grids") *
                          " (no steady state); see HELIX_PRECOMPILE_LOG")
                println(_io, "workload: ", _m, " solved in ", round(time() - _t; digits = 1), " s")
                flush(_io)
            end
        end
        _workload_restore!(_snap, _io)
        _io === devnull || close(_io)
    end
end
