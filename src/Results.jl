# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

"""
    Results — portable on-disk format for the numeric subset of a SolvedModel.

The format:

  <run-dir>/
  ├── results.json   — schema, metadata, scalars, params, exog grids, SS, diagnostics
  └── results.npz    — sequences, irfs, policies, distributions, sparse Jacobian (CSC)

Public API:
  save_results(solved::SolvedModel, dir)            → dir
  load_results(dir)                                 → LoadedResults
  diff_results(a, b; atol, rtol)                    → ResultsDiff

`a` and `b` can each be a `SolvedModel`, a `LoadedResults`, or a directory path.
"""

const RESULTS_SCHEMA_VERSION = 1
const NPZ_KEY_SEP = "__"
const HELIX_DIR_SUFFIX = ".helix"

# Append `.helix` if not already present. The `.helix` suffix is the convention
# (and is gitignored) so `save_results` always writes to a `.helix`-suffixed dir.
_with_helix_suffix(path::AbstractString) =
    endswith(path, HELIX_DIR_SUFFIX) ? String(path) : String(path) * HELIX_DIR_SUFFIX

# ─────────────────────────────────────────────────────────────────────────────
# Loaded form: a flat plain-data mirror of the saved subset.
# Deliberately NOT a SolvedModel — the on-disk format and the live struct
# can evolve independently.
# ─────────────────────────────────────────────────────────────────────────────

struct LoadedResults
    schema_version :: Int
    meta           :: Dict{String, Any}
    params         :: Dict{Symbol, Float64}
    exog_grids     :: Dict{Symbol, Vector{Float64}}
    sequences      :: Dict{Symbol, Vector{Float64}}
    # PF: Dict{var => Vector{Float64}}. Pert: Dict{shock => Dict{var => Vector{Float64}}}.
    irfs           :: Dict{Symbol, Any}
    # PF: Dict{var => Array{Float64,3}} of shape (T-1, d1, d2). Pert: empty.
    policies       :: Dict{Symbol, Array{Float64, 3}}
    # One row per stored period, N cells; zeros(0, 0) when the solve stored none.
    distributions  :: Matrix{Float64}
    steady_states  :: NamedTuple
    jacobian       :: SparseMatrixCSC{Float64, Int}
    diagnostics    :: Dict{String, Any}
end

struct FieldDiff
    name         :: String
    pass         :: Bool
    max_abs_diff :: Float64
    message      :: String
end

struct ResultsDiff
    fields :: Vector{FieldDiff}
    pass   :: Bool
    atol   :: Float64
    rtol   :: Float64
end

function Base.show(io::IO, ::MIME"text/plain", d::ResultsDiff)
    status = d.pass ? "PASS" : "FAIL"
    println(io, "ResultsDiff [", status, "]  (atol=", d.atol, ", rtol=", d.rtol, ")")
    namew = max(8, maximum(length(f.name) for f in d.fields; init=8))
    for f in d.fields
        tag = f.pass ? " ok " : "FAIL"
        println(io, "  [", tag, "]  ", rpad(f.name, namew),
                "  max_abs=", _fmt(f.max_abs_diff),
                "  ", f.message)
    end
end

_fmt(x::Real) = isnan(x) ? "  NaN " : (@sprintf "%.3e" x)

# ─────────────────────────────────────────────────────────────────────────────
# Save
# ─────────────────────────────────────────────────────────────────────────────

"""
    save_results(solved::SolvedModel, dir::AbstractString) -> dir

Write the portable subset of `solved` to `dir/results.json` + `dir/results.npz`.
The `.helix` suffix is appended to `dir` if not already present (convention,
also gitignored). Creates the directory (and parents) if needed. Returns the
actual path written to.
"""
function save_results(solved::SolvedModel, dir::AbstractString)
    dir = _with_helix_suffix(dir)
    mkpath(dir)

    method = _detect_method(solved)
    name_to_slug, name_map = _build_slug_machinery(solved, method)

    npz_data = Dict{String, Any}()

    # ── sequences ────────────────────────────────────────────────────────────
    # Schema lists original Unicode names; NPZ keys use ASCII slugs.
    seq_vars = String[]
    for (k, v) in pairs(solved.sequences)
        kstr = String(k)
        push!(seq_vars, kstr)
        npz_data[_npz_key("sequences", name_to_slug[kstr])] = collect(Float64, v)
    end

    # ── irfs ─────────────────────────────────────────────────────────────────
    irfs_schema = if method == "perfect_foresight"
        var_keys = collect(keys(solved.irfs))
        for v in var_keys
            vstr = String(v)
            npz_data[_npz_key("irfs", name_to_slug[vstr])] = collect(Float64, solved.irfs[v])
        end
        Dict{String, Any}(
            "kind" => "pf",
            "shocks" => String[],
            "variables" => [String(v) for v in var_keys],
        )
    else
        # No shock (a permanent change whose paths jump at once to their new
        # values, found 2026-12-07): no impulse response, and the paths are in
        # `sequences`.
        shock_keys = collect(keys(solved.irfs))
        var_keys = isempty(shock_keys) ? Symbol[] : collect(keys(solved.irfs[shock_keys[1]]))
        for s in shock_keys, v in var_keys
            sstr = String(s); vstr = String(v)
            npz_data[_npz_key("irfs", name_to_slug[sstr], name_to_slug[vstr])] =
                collect(Float64, solved.irfs[s][v])
        end
        Dict{String, Any}(
            "kind" => "pert",
            "shocks" => [String(s) for s in shock_keys],
            "variables" => [String(v) for v in var_keys],
        )
    end

    # ── policies ─────────────────────────────────────────────────────────────
    policy_vars = String[]
    policy_shapes = Dict{String, Vector{Int}}()
    for (k, v) in pairs(solved.policies)
        T = length(v)
        T == 0 && continue
        d1, d2 = size(v[1])
        arr = Array{Float64}(undef, T, d1, d2)
        for t in 1:T
            arr[t, :, :] = v[t]
        end
        kstr = String(k)
        npz_data[_npz_key("policies", name_to_slug[kstr])] = arr
        push!(policy_vars, kstr)
        policy_shapes[kstr] = [T, d1, d2]
    end

    # ── distributions ────────────────────────────────────────────────────────
    dist_shape = [0, 0]
    if !isempty(solved.distributions)
        T = length(solved.distributions)
        N = length(solved.distributions[1])
        all(length(d) == N for d in solved.distributions) ||
            helix_error(:HX_RES_SAVE_NONUNIFORM)
        arr = Array{Float64}(undef, T, N)
        for t in 1:T
            arr[t, :] = solved.distributions[t]
        end
        npz_data["distributions"] = arr
        dist_shape = [T, N]
    end

    # ── jacobian (CSC, 0-based on disk) ──────────────────────────────────────
    J = solved.jacobian
    npz_data[_npz_key("jacobian", "nzval")]  = collect(Float64, J.nzval)
    npz_data[_npz_key("jacobian", "rowval")] = collect(Int, J.rowval) .- 1
    npz_data[_npz_key("jacobian", "colptr")] = collect(Int, J.colptr) .- 1

    # ── JSON payload ─────────────────────────────────────────────────────────
    schema = Dict{String, Any}(
        "npz_key_sep" => NPZ_KEY_SEP,
        "indexing"    => "0-based",
        "sequences"   => Dict{String, Any}("variables" => seq_vars),
        "irfs"        => irfs_schema,
        "policies"    => Dict{String, Any}("variables" => policy_vars,
                                            "shape"     => policy_shapes),
        "distributions" => Dict{String, Any}("shape" => dist_shape),
        "jacobian"    => Dict{String, Any}("format" => "csc",
                                            "shape"  => [size(J, 1), size(J, 2)]),
        "name_map"    => name_map,
    )

    helix_v = try string(pkgversion(@__MODULE__)) catch; "unknown" end
    meta = Dict{String, Any}(
        "helix_version" => helix_v,
        "julia_version" => string(VERSION),
        "method"        => method,
        "timestamp"     => string(now(UTC)) * "Z",
    )

    json_payload = Dict{String, Any}(
        "schema_version" => RESULTS_SCHEMA_VERSION,
        "meta"           => meta,
        "params"         => _params_to_jsonable(solved.model.params),
        "exog_grids"     => _grids_to_jsonable(solved.model.exog_grids),
        "steady_states"  => _ss_to_jsonable(solved.steady_states),
        "diagnostics"    => _diag_to_jsonable(solved.diagnostics),
        "schema"         => schema,
    )

    open(joinpath(dir, "results.json"), "w") do io
        JSON3.pretty(io, json_payload)
    end
    npzwrite(joinpath(dir, "results.npz"), npz_data)

    return dir
end

# ─────────────────────────────────────────────────────────────────────────────
# Load
# ─────────────────────────────────────────────────────────────────────────────

"""
    load_results(dir::AbstractString) -> LoadedResults

Load a saved run from `dir/results.json` + `dir/results.npz`. If `dir` does not
exist, also tries `dir.helix/` (the convention used by `save_results`), so
`load_results("myrun")` finds `myrun.helix/` automatically.
"""
function load_results(dir::AbstractString)::LoadedResults
    candidates = endswith(dir, HELIX_DIR_SUFFIX) ?
                 [String(dir)] :
                 [String(dir), _with_helix_suffix(dir)]
    actual = nothing
    for d in candidates
        if isfile(joinpath(d, "results.json"))
            actual = d
            break
        end
    end
    actual === nothing &&
        helix_error(:HX_RES_LOAD_NOTFOUND; issue = :json,
                    candidates = join(candidates, ", "))
    dir = actual
    json_path = joinpath(dir, "results.json")
    npz_path  = joinpath(dir, "results.npz")
    isfile(npz_path) || helix_error(:HX_RES_LOAD_NOTFOUND; issue = :npz, dir = dir)

    json_root = JSON3.read(read(json_path, String))
    sv = Int(json_root.schema_version)
    sv == RESULTS_SCHEMA_VERSION ||
        helix_error(:HX_RES_LOAD_SCHEMA; got = sv, supported = RESULTS_SCHEMA_VERSION)

    npz = npzread(npz_path)
    schema = json_root.schema
    sep = String(schema.npz_key_sep)

    # name_map: original Unicode name → ASCII slug used as NPZ key. ASCII names
    # are absent from the map; the lookup helper falls back to identity.
    nm = Dict{String, String}()
    for (k, v) in pairs(schema.name_map)
        nm[String(k)] = String(v)
    end
    slug_of(name_str::AbstractString) = get(nm, name_str, name_str)

    # sequences
    sequences = Dict{Symbol, Vector{Float64}}()
    for v in schema.sequences.variables
        vstr = String(v)
        sequences[Symbol(vstr)] = Vector{Float64}(npz["sequences" * sep * slug_of(vstr)])
    end

    # irfs (shape depends on kind: "pf" → flat NT-equivalent; "pert" → nested)
    irfs = Dict{Symbol, Any}()
    irfs_kind = String(schema.irfs.kind)
    if irfs_kind == "pert"
        for s in schema.irfs.shocks
            sstr = String(s)
            inner = Dict{Symbol, Vector{Float64}}()
            for v in schema.irfs.variables
                vstr = String(v)
                inner[Symbol(vstr)] = Vector{Float64}(npz["irfs" * sep * slug_of(sstr) * sep * slug_of(vstr)])
            end
            irfs[Symbol(sstr)] = inner
        end
    elseif irfs_kind == "pf"
        for v in schema.irfs.variables
            vstr = String(v)
            irfs[Symbol(vstr)] = Vector{Float64}(npz["irfs" * sep * slug_of(vstr)])
        end
    end

    # policies
    policies = Dict{Symbol, Array{Float64, 3}}()
    for v in schema.policies.variables
        vstr = String(v)
        policies[Symbol(vstr)] = Array{Float64, 3}(npz["policies" * sep * slug_of(vstr)])
    end

    # distributions
    dist_shape = [Int(x) for x in schema.distributions.shape]
    distributions = if dist_shape[1] == 0
        zeros(Float64, 0, 0)
    else
        Matrix{Float64}(npz["distributions"])
    end

    # jacobian (re-add 1 to indices)
    jshape = [Int(x) for x in schema.jacobian.shape]
    nzval  = Vector{Float64}(npz["jacobian" * sep * "nzval"])
    rowval = Vector{Int}(npz["jacobian" * sep * "rowval"]) .+ 1
    colptr = Vector{Int}(npz["jacobian" * sep * "colptr"]) .+ 1
    jacobian = SparseMatrixCSC(jshape[1], jshape[2], colptr, rowval, nzval)

    # params, exog_grids
    params = Dict{Symbol, Float64}()
    for (k, v) in pairs(json_root.params)
        params[Symbol(k)] = Float64(v)
    end
    exog_grids = Dict{Symbol, Vector{Float64}}()
    for (k, v) in pairs(json_root.exog_grids)
        exog_grids[Symbol(k)] = Float64.(collect(v))
    end

    # steady_states. (A file saved before 2026-12-04 also holds an `aux` entry
    # beside `vars`, from the auxiliary equations Helix had then; it is not read.)
    ss_initial = (vars = _jsonable_to_nt(json_root.steady_states.initial.vars),)
    ss_ending  = (vars = _jsonable_to_nt(json_root.steady_states.ending.vars),)
    steady_states = (initial = ss_initial, ending = ss_ending)

    # meta and diagnostics: keep as plain Dict{String, Any}
    meta = _json_obj_to_dict(json_root.meta)
    diagnostics = _json_obj_to_dict(json_root.diagnostics)

    return LoadedResults(sv, meta, params, exog_grids, sequences, irfs,
                         policies, distributions, steady_states, jacobian, diagnostics)
end

# ─────────────────────────────────────────────────────────────────────────────
# Diff
# ─────────────────────────────────────────────────────────────────────────────

"""
    diff_results(a, b; atol=1e-10, rtol=1e-8) -> ResultsDiff

Compare two result sets. Each of `a` and `b` may be a `SolvedModel`,
a `LoadedResults`, or a directory path containing a saved run.

The returned `ResultsDiff` has a per-field breakdown and an overall pass/fail.
Numeric arrays are compared with `isapprox(a, b; atol, rtol)` and the maximum
elementwise absolute diff is reported.
"""
function diff_results(a, b; atol::Real=1e-10, rtol::Real=1e-8)::ResultsDiff
    A = _ensure_loaded(a)
    B = _ensure_loaded(b)

    fields = FieldDiff[]

    push!(fields, _diff_named_scalars("params",     A.params,     B.params,     atol, rtol))
    push!(fields, _diff_named_arrays("exog_grids",  A.exog_grids, B.exog_grids, atol, rtol))
    push!(fields, _diff_named_arrays("sequences",   A.sequences,  B.sequences,  atol, rtol))
    push!(fields, _diff_irfs(A.irfs, B.irfs, atol, rtol))
    push!(fields, _diff_named_arrays("policies",    A.policies,   B.policies,   atol, rtol))
    push!(fields, _diff_array("distributions",      A.distributions, B.distributions, atol, rtol))
    push!(fields, _diff_steady_states(A.steady_states, B.steady_states, atol, rtol))
    push!(fields, _diff_jacobian(A.jacobian, B.jacobian, atol, rtol))

    pass = all(f.pass for f in fields)
    return ResultsDiff(fields, pass, Float64(atol), Float64(rtol))
end

_ensure_loaded(x::LoadedResults)   = x
_ensure_loaded(x::SolvedModel)     = _to_loaded(x)
_ensure_loaded(x::AbstractString)  = load_results(x)

# ─────────────────────────────────────────────────────────────────────────────
# Internals: name → ASCII slug machinery
#
# NPZ keys must be ASCII to dodge cross-platform ZIP-filename quirks. Variable,
# policy, and shock names with Unicode (e.g. `λ`, `π`, `ε_i`) are transliterated
# via `_UNICODE_TO_ASCII`. The original Unicode names live in `results.json`
# (schema.variables, params, etc.) and the original→slug map lives in
# `schema.name_map`, so loaders restore the original Symbols.
#
# Extending the table: add an entry for any new Unicode codepoint that should
# have a readable key. Any other character is written as its code point
# ("u0416" for Ж), so every name can be saved; only two names that give one
# key stop the save (HX-RES-SAVE-BADNAME).
# ─────────────────────────────────────────────────────────────────────────────

const _UNICODE_TO_ASCII = Dict{Char, String}(
    # The accents a name may carry, as combining marks after their letter
    # (`\tilde`, `\hat`, `\bar`; 2026-12-07): K̃ → "Ktilde", β̂ → "betahat".
    '\u0303' => "tilde", '\u0302' => "hat", '\u0304' => "bar",
    # Lowercase Greek (U+03B1–U+03C9)
    'α' => "alpha", 'β' => "beta",  'γ' => "gamma", 'δ' => "delta",
    'ε' => "epsilon",'ζ' => "zeta", 'η' => "eta",   'θ' => "theta",
    'ι' => "iota",  'κ' => "kappa", 'λ' => "lambda",'μ' => "mu",
    'ν' => "nu",    'ξ' => "xi",    'ο' => "omicron",'π' => "pi",
    'ρ' => "rho",   'σ' => "sigma", 'τ' => "tau",   'υ' => "upsilon",
    'φ' => "phi",   'χ' => "chi",   'ψ' => "psi",   'ω' => "omega",
    # Uppercase Greek
    'Α' => "Alpha", 'Β' => "Beta",  'Γ' => "Gamma", 'Δ' => "Delta",
    'Ε' => "Epsilon",'Ζ' => "Zeta", 'Η' => "Eta",   'Θ' => "Theta",
    'Ι' => "Iota",  'Κ' => "Kappa", 'Λ' => "Lambda",'Μ' => "Mu",
    'Ν' => "Nu",    'Ξ' => "Xi",    'Ο' => "Omicron",'Π' => "Pi",
    'Ρ' => "Rho",   'Σ' => "Sigma", 'Τ' => "Tau",   'Υ' => "Upsilon",
    'Φ' => "Phi",   'Χ' => "Chi",   'Ψ' => "Psi",   'Ω' => "Omega",
    # Common math-italic / variant Greek
    'ϵ' => "epsilon", 'ϕ' => "phi", 'ϱ' => "rho", 'ϑ' => "theta", 'ϖ' => "pi",
    # Micro sign (U+00B5) — distinct codepoint from μ (U+03BC), shows up in some fonts
    'µ' => "mu",
    # Prime (rare but possible in primed variable names)
    '′' => "prime",
)

_npz_key(parts::AbstractString...) = join(parts, NPZ_KEY_SEP)

# The method that solved the model, as the solve recorded it. Until 2026-12-07
# it was inferred from the shape of `irfs`, and an empty `irfs` (a perturbation
# solve whose paths jump at once to their new values) read as perfect foresight.
_detect_method(solved::SolvedModel) = String(solved.method)

# Compute the ASCII slug for a name. Returns the slug on success, `nothing` on
# failure (and pushes a human-readable diagnostic into `bad`).
function _try_slug(name::AbstractString, where_::AbstractString, bad::Vector{String})
    # Gridless blocks mint per-state names `v__label` (k__C, Vk__P), so a name
    # may itself contain the NPZ separator. Map each `__` to `-` — not a legal
    # identifier character, so no user name can collide with the result; the
    # mapping lands in schema.name_map, which every loader resolves through.
    # Decomposed (NFD), so that an accented letter is its letter and its mark:
    # ã (U+00E3) and K̃ (K, U+0303) give "atilde" and "Ktilde" (2026-12-07).
    parts = String[]
    for c in Base.Unicode.normalize(replace(name, NPZ_KEY_SEP => "-"), :NFD)
        if UInt32(c) < 0x80
            push!(parts, string(c))
        elseif haskey(_UNICODE_TO_ASCII, c)
            push!(parts, _UNICODE_TO_ASCII[c])
        else
            # Any other character is written as its code point, Ж → "u0416"
            # (Vasudeva, 2026-12-07). The key only has to be unique and ASCII:
            # `name_map` restores the name. Before, such a name stopped the
            # save (HX-RES-SAVE-BADNAME).
            push!(parts, "u" * string(UInt32(c), base = 16, pad = 4))
        end
    end
    return join(parts)
end

# Walk every name that will become an NPZ key and return:
#   name_to_slug :: Dict{String, String}  — original → slug, for every original
#   name_map     :: Dict{String, String}  — original → slug, only for transliterated entries (this is what goes into JSON)
# Errors loudly on bad chars or slug collisions.
function _build_slug_machinery(solved::SolvedModel, method::AbstractString)
    slug_to_orig  = Dict{String, String}()
    name_to_slug  = Dict{String, String}()
    name_map      = Dict{String, String}()
    bad           = String[]

    register = function(name_str::AbstractString, where_::AbstractString)
        haskey(name_to_slug, name_str) && return
        slug = _try_slug(name_str, where_, bad)
        slug === nothing && return
        if haskey(slug_to_orig, slug) && slug_to_orig[slug] != name_str
            push!(bad, "'$(slug_to_orig[slug])' and '$name_str' both give the key '$slug' ($where_)")
            return
        end
        slug_to_orig[slug] = name_str
        name_to_slug[name_str] = slug
        if slug != name_str
            name_map[name_str] = slug
        end
    end

    for k in keys(solved.sequences); register(String(k), "sequences"); end
    for k in keys(solved.policies);  register(String(k), "policies");  end
    if method == "perturbation"
        for s in keys(solved.irfs)
            register(String(s), "irfs.shocks")
            for v in keys(solved.irfs[s])
                register(String(v), "irfs.variables")
            end
        end
    else  # perfect_foresight: irfs is a flat NT keyed by variable
        for v in keys(solved.irfs)
            register(String(v), "irfs.variables")
        end
    end

    if !isempty(bad)
        helix_error(:HX_RES_SAVE_BADNAME; api = :results, list = join(bad, ", "))
    end
    return name_to_slug, name_map
end

# ─────────────────────────────────────────────────────────────────────────────
# Internals: in-memory normalization (SolvedModel → LoadedResults)
# ─────────────────────────────────────────────────────────────────────────────

function _to_loaded(solved::SolvedModel)::LoadedResults
    method = _detect_method(solved)

    sequences = Dict{Symbol, Vector{Float64}}()
    for (k, v) in pairs(solved.sequences)
        sequences[k] = collect(Float64, v)
    end

    irfs = Dict{Symbol, Any}()
    if method == "perturbation"
        for (s, inner_nt) in pairs(solved.irfs)
            inner = Dict{Symbol, Vector{Float64}}()
            for (v, x) in pairs(inner_nt)
                inner[v] = collect(Float64, x)
            end
            irfs[s] = inner
        end
    else  # PF: flat NT keyed by variable
        for (v, x) in pairs(solved.irfs)
            irfs[v] = collect(Float64, x)
        end
    end

    policies = Dict{Symbol, Array{Float64, 3}}()
    for (k, v) in pairs(solved.policies)
        T = length(v); T == 0 && continue
        d1, d2 = size(v[1])
        arr = Array{Float64}(undef, T, d1, d2)
        for t in 1:T
            arr[t, :, :] = v[t]
        end
        policies[k] = arr
    end

    distributions = if isempty(solved.distributions)
        zeros(Float64, 0, 0)
    else
        T = length(solved.distributions)
        N = length(solved.distributions[1])
        arr = Array{Float64}(undef, T, N)
        for t in 1:T
            arr[t, :] = solved.distributions[t]
        end
        arr
    end

    params = Dict{Symbol, Float64}()
    for (k, v) in pairs(solved.model.params)
        params[k] = Float64(v)
    end

    exog_grids = Dict{Symbol, Vector{Float64}}()
    for (k, v) in solved.model.exog_grids
        exog_grids[k] = collect(Float64, v)
    end

    steady_states = (
        initial = (vars = solved.steady_states.initial.vars,),
        ending  = (vars = solved.steady_states.ending.vars,),
    )

    diagnostics = Dict{String, Any}()
    for (k, v) in pairs(solved.diagnostics)
        diagnostics[String(k)] = _jsonify_value(v)
    end

    meta = Dict{String, Any}("method" => method)

    return LoadedResults(
        RESULTS_SCHEMA_VERSION, meta, params, exog_grids,
        sequences, irfs, policies, distributions, steady_states,
        SparseMatrixCSC(solved.jacobian), diagnostics,
    )
end

# ─────────────────────────────────────────────────────────────────────────────
# Internals: JSON-friendly conversion of NTs / Dicts / Symbols
# ─────────────────────────────────────────────────────────────────────────────

_params_to_jsonable(nt) = Dict{String, Any}(String(k) => Float64(v) for (k, v) in pairs(nt))

function _grids_to_jsonable(d::AbstractDict)
    Dict{String, Any}(String(k) => collect(Float64, v) for (k, v) in d)
end

function _ss_to_jsonable(ss::NamedTuple)
    Dict{String, Any}(
        "initial" => Dict{String, Any}(
            "vars" => _nt_scalars_to_jsonable(ss.initial.vars),
        ),
        "ending" => Dict{String, Any}(
            "vars" => _nt_scalars_to_jsonable(ss.ending.vars),
        ),
    )
end

_nt_scalars_to_jsonable(nt::NamedTuple) =
    Dict{String, Any}(String(k) => Float64(v) for (k, v) in pairs(nt))

function _diag_to_jsonable(diag::NamedTuple)
    Dict{String, Any}(String(k) => _jsonify_value(v) for (k, v) in pairs(diag))
end

# Coerce common Julia types to JSON-friendly forms (Symbol → String, Vector{Symbol} → Vector{String}).
# Bool method must be present so that Bool isn't promoted via the Integer method.
_jsonify_value(x::Bool)    = x
_jsonify_value(x::Integer) = Int(x)
_jsonify_value(x::Real)    = Float64(x)
_jsonify_value(x::Symbol)  = String(x)
_jsonify_value(x::AbstractVector{Symbol}) = String[String(s) for s in x]
_jsonify_value(x::AbstractVector{<:Integer}) = Int[Int(v) for v in x]
_jsonify_value(x::AbstractVector{<:Real})    = collect(Float64, x)
_jsonify_value(x::AbstractString) = String(x)
_jsonify_value(x) = x

# Reverse direction: JSON3 object → Dict{String, Any} (one level deep is enough for meta/diag).
function _json_obj_to_dict(obj)
    d = Dict{String, Any}()
    for (k, v) in pairs(obj)
        d[String(k)] = _json_unwrap(v)
    end
    return d
end

# Convert JSON3 leaf-ish values to plain Julia. Recursive for arrays.
function _json_unwrap(v)
    if v isa AbstractString
        return String(v)
    elseif v isa Bool
        return v
    elseif v isa Real
        return v isa Integer ? Int(v) : Float64(v)
    elseif v isa AbstractVector || v isa JSON3.Array
        return [_json_unwrap(x) for x in v]
    elseif v isa JSON3.Object || v isa AbstractDict
        return _json_obj_to_dict(v)
    else
        return v
    end
end

# Build a flat NamedTuple of Float64 from a JSON3.Object (or any pairs-iterable).
function _jsonable_to_nt(obj)
    syms = Symbol[]
    vals = Float64[]
    for (k, v) in pairs(obj)
        push!(syms, Symbol(k))
        push!(vals, Float64(v))
    end
    return NamedTuple{Tuple(syms)}(Tuple(vals))
end

# ─────────────────────────────────────────────────────────────────────────────
# Internals: diff helpers
# ─────────────────────────────────────────────────────────────────────────────

function _diff_named_scalars(name, A::AbstractDict, B::AbstractDict, atol, rtol)
    kA = sort(collect(keys(A))); kB = sort(collect(keys(B)))
    if kA != kB
        return FieldDiff(name, false, NaN,
                         "key set mismatch (only-a: $(setdiff(kA, kB)), only-b: $(setdiff(kB, kA)))")
    end
    isempty(kA) && return FieldDiff(name, true, 0.0, "empty")
    # Per-key comparison — never trust values() iteration order across two Dicts.
    max_abs = 0.0; worst = ""; pass = true
    for k in kA
        d = abs(A[k] - B[k])
        if d > max_abs
            max_abs = d; worst = String(k)
        end
        pass &= isapprox(A[k], B[k]; atol=atol, rtol=rtol)
    end
    return FieldDiff(name, pass, max_abs, pass ? "ok ($(length(kA)) keys)" : "worst key: $worst")
end

function _diff_named_arrays(name, A::AbstractDict, B::AbstractDict, atol, rtol)
    kA = sort(collect(keys(A))); kB = sort(collect(keys(B)))
    if kA != kB
        return FieldDiff(name, false, NaN,
                         "key set mismatch (only-a: $(setdiff(kA, kB)), only-b: $(setdiff(kB, kA)))")
    end
    isempty(kA) && return FieldDiff(name, true, 0.0, "empty")
    max_abs = 0.0; worst = ""; pass = true
    for k in kA
        a = A[k]; b = B[k]
        if size(a) != size(b)
            return FieldDiff(name, false, NaN, "$k: shape mismatch $(size(a)) vs $(size(b))")
        end
        d = maximum(abs.(a .- b); init=0.0)
        if d > max_abs
            max_abs = d; worst = String(k)
        end
        pass &= isapprox(a, b; atol=atol, rtol=rtol)
    end
    return FieldDiff(name, pass, max_abs, pass ? "ok ($(length(kA)) keys)" : "worst key: $worst")
end

function _diff_array(name, a::AbstractArray, b::AbstractArray, atol, rtol)
    if size(a) != size(b)
        return FieldDiff(name, false, NaN, "shape mismatch $(size(a)) vs $(size(b))")
    end
    if isempty(a) && isempty(b)
        return FieldDiff(name, true, 0.0, "empty")
    end
    d = maximum(abs.(a .- b); init=0.0)
    pass = isapprox(a, b; atol=atol, rtol=rtol)
    return FieldDiff(name, pass, d, pass ? "ok" : "")
end

function _diff_irfs(A::AbstractDict, B::AbstractDict, atol, rtol)
    if isempty(A) && isempty(B)
        return FieldDiff("irfs", true, 0.0, "empty")
    end
    if isempty(A) || isempty(B)
        return FieldDiff("irfs", false, NaN, "one side empty, other populated")
    end
    # Detect shape: PF (flat var → Vector) vs pert (nested shock → Dict).
    sample_a = first(values(A)); sample_b = first(values(B))
    a_nested = sample_a isa AbstractDict
    b_nested = sample_b isa AbstractDict
    if a_nested != b_nested
        return FieldDiff("irfs", false, NaN, "shape mismatch (one nested, one flat)")
    end
    if !a_nested
        # PF flat — same logic as named-array diff
        return _diff_named_arrays("irfs", A, B, atol, rtol)
    end
    # Pert nested
    sA = sort(collect(keys(A))); sB = sort(collect(keys(B)))
    if sA != sB
        return FieldDiff("irfs", false, NaN,
                         "shock set mismatch (only-a: $(setdiff(sA, sB)), only-b: $(setdiff(sB, sA)))")
    end
    max_abs = 0.0; worst = ""; pass = true
    for s in sA
        sub = _diff_named_arrays(String(s), A[s], B[s], atol, rtol)
        pass &= sub.pass
        if !isnan(sub.max_abs_diff) && sub.max_abs_diff > max_abs
            max_abs = sub.max_abs_diff; worst = String(s)
        end
    end
    return FieldDiff("irfs", pass, max_abs, pass ? "ok ($(length(sA)) shocks)" : "worst shock: $worst")
end

function _diff_steady_states(A::NamedTuple, B::NamedTuple, atol, rtol)
    parts = [
        ("initial.vars", A.initial.vars, B.initial.vars),
        ("ending.vars",  A.ending.vars,  B.ending.vars),
    ]
    max_abs = 0.0; worst = ""; pass = true; first_fail = ""
    for (label, ant, bnt) in parts
        ad = Dict{Symbol, Float64}(pairs(ant))
        bd = Dict{Symbol, Float64}(pairs(bnt))
        sub = _diff_named_scalars(label, ad, bd, atol, rtol)
        pass &= sub.pass
        if !sub.pass && isempty(first_fail)
            first_fail = "$label ($(sub.message))"
        end
        if !isnan(sub.max_abs_diff) && sub.max_abs_diff > max_abs
            max_abs = sub.max_abs_diff; worst = label
        end
    end
    msg = pass            ? "ok" :
          !isempty(worst) ? "worst block: $worst" :
                            first_fail
    return FieldDiff("steady_states", pass, max_abs, msg)
end

function _diff_jacobian(A::SparseMatrixCSC, B::SparseMatrixCSC, atol, rtol)
    if size(A) != size(B)
        return FieldDiff("jacobian", false, NaN, "shape mismatch $(size(A)) vs $(size(B))")
    end
    # Compare as full dense diff — Jacobians here are at most a few thousand on a side,
    # and any structural-sparsity discrepancy is itself a real difference worth flagging.
    diff = abs.(Matrix(A) - Matrix(B))
    d = maximum(diff; init=0.0)
    pass = isapprox(Matrix(A), Matrix(B); atol=atol, rtol=rtol)
    nnz_a, nnz_b = nnz(A), nnz(B)
    nnz_msg = nnz_a == nnz_b ? "" : "  nnz: $nnz_a vs $nnz_b"
    return FieldDiff("jacobian", pass, d, (pass ? "ok" : "") * nnz_msg)
end


# ─────────────────────────────────────────────────────────────────────────────
# Pre-computed steady states (`use:` / save_steady_state / .helixss)
#
# `save_steady_state(result, path)` writes BOTH of a run's steady states to one
# `.helixss` file, a zip archive (since 2026-10-30; a folder before, no longer
# read):
#
#   <name>.helixss
#   ├── ss.json        — schema, metadata, per-label {vars, params, value-shapes}
#   └── <key>.npy …    — one entry per array: the converged envelope
#                        (marginal-value) matrices value__<label>__<slug> and
#                        the household warm start egm__<label>__…  [none for
#                        RANK models]
#
# — an `.npz` archive with a JSON entry. One file is what a browser's file
# dialog picks and what a download hands back.
#
# The YAML `use:` entry points a steady-state spec at such a store — or at a
# `save_results` `.helix` results directory, whose results.json already
# carries the per-label scalars (no value matrices; the verification then
# runs with a cold household solve). `_load_use_ss` resolves the location,
# picks the requested label, and returns a uniform payload; `find_ss`
# verifies it against the model's own residual and either accepts it (no
# search) or STOPS the solve. Nothing on this path ever writes a file —
# saving is only ever the explicit `save_steady_state` call.
#
# ALL variables are saved, and the params block carries the full resolved
# parameter set: the loader matches by name onto whatever unknown vector the
# current reduction produces, so a store stays valid under
# `ss_reduction: false` and across changes to the structural reduction.
# Extra names are ignored; missing names keep their YAML guesses. Floats
# round-trip exactly (JSON3 writes shortest-round-trip Float64), so the
# acceptance eval sees the solved point bit-for-bit.
# ─────────────────────────────────────────────────────────────────────────────

const SS_STORE_SCHEMA_VERSION = 1
const HELIXSS_SUFFIX = ".helixss"

# A store on disk: `ss.json` (the text `json`) plus `<key>.npy` per array,
# written to a temporary name and moved into place, so a failed save leaves no
# half-written store.
function _write_helixss(path::AbstractString, json::AbstractString, arrays::AbstractDict)
    isdir(path) && error("$path is a folder; a steady-state store is a single " *
                         "$HELIXSS_SUFFIX file — remove the folder or save under another name")
    tmp = path * ".part"
    w = ZipFile.Writer(tmp)
    try
        f = ZipFile.addfile(w, "ss.json"; method = ZipFile.Deflate)
        write(f, json)
        for (k, arr) in arrays
            f = ZipFile.addfile(w, k * ".npy"; method = ZipFile.Deflate)
            NPZ.npzwritearray(f, arr)
        end
    finally
        close(w)
    end
    mv(tmp, path; force = true)
    return path
end

# `(json, arrays)` from a store: the text of `ss.json` and, unless
# `arrays = false`, every `<key>.npy` entry by key.
function _read_helixss(path::AbstractString; arrays::Bool = true)
    r = ZipFile.Reader(path)
    try
        json = nothing
        arrs = Dict{String, Any}()
        for f in r.files
            if f.name == "ss.json"
                json = read(f, String)
            elseif arrays && endswith(f.name, ".npy")
                arrs[chop(f.name; tail = 4)] = NPZ.npzreadarray(f)
            end
        end
        json === nothing && error("$path is not a steady-state store (it has no ss.json)")
        return json, arrs
    finally
        close(r)
    end
end

# `use: saved` — Helix's own collection of saved steady states. A store is chosen by the
# model's SHAPE for the steady state being provided: its variable names and
# its STEADY() parameter names. Nothing else enters the choice — not the
# model's name, its parameter values or its equations; the verification in
# `_find_ss_provided` decides whether the chosen point is this model's steady
# state. A store records its STEADY() names (`steady_params`) only when saved
# from a `SteadyStateResult`, which is how the collection is built
# (`saved/build.jl`); other stores are never chosen.
const SAVED_USE = "saved"

"""
The collection's folder: `HELIX_SAVED_DIR`; else `saved/` in the Helix checkout
when it holds a saved steady state (a development checkout, the hosted image);
else the release's artifact (an installed copy, ReleaseArtifacts.jl); else
`saved/`, which is where saved/build.jl writes a new collection.
"""
function saved_steady_states_dir()
    haskey(ENV, "HELIX_SAVED_DIR") && return ENV["HELIX_SAVED_DIR"]
    own = joinpath(pkgdir(@__MODULE__), "saved")
    (isdir(own) && any(f -> endswith(f, ".helixss"), readdir(own))) && return own
    return something(release_artifact_dir(SAVED_ARTIFACT), own)
end

"""
    _load_saved_ss(spec, label) -> payload
    _load_saved_ss(vars, steady, known_params, label) -> payload

The `use: saved` payload for `label`: the collection's store whose `label`
steady state has exactly the variables `vars` and the STEADY() parameters
`steady` (by name); among several, the one whose parameter values differ
from `known_params` in the fewest places. Stops with HX-SS-SAVED-NONE when
none fits. The second form serves the parser, which needs the point before a
spec exists (`_use_build_values`); both make the same choice.
"""
_load_saved_ss(spec::ModelSpec, label::Symbol) =
    _load_saved_ss(Set(String.(var_names(spec))),
                   Set(String.(collect(keys(spec.unknown_params)))),
                   spec.known_params, label)

function _load_saved_ss(vars::Set{String}, steady::Set{String}, known_params, label::Symbol)
    dir    = saved_steady_states_dir()
    stores = isdir(dir) ? filter(f -> endswith(f, HELIXSS_SUFFIX) && isfile(joinpath(dir, f)),
                                 readdir(dir)) :
                          String[]
    isempty(stores) && helix_error(:HX_SS_SAVED_NONE; label, issue = :empty, dir)

    best, best_diff = nothing, typemax(Int)
    for d in stores
        root = try JSON3.read(first(_read_helixss(joinpath(dir, d); arrays = false))) catch; continue end
        get(root, :schema_version, -1) == SS_STORE_SCHEMA_VERSION || continue
        haskey(root.steady_states, label) || continue
        sec = root.steady_states[label]
        haskey(sec, :steady_params) || continue
        Set(String(k) for k in keys(sec.vars)) == vars || continue
        Set(String.(sec.steady_params)) == steady || continue
        ndiff = count(pairs(known_params)) do (k, v)
            pv = get(sec.params, k, nothing)
            pv === nothing && return true
            try !isapprox(Float64(pv), Float64(v); rtol = 1e-8, atol = 1e-12) catch; true end
        end
        ndiff < best_diff && ((best, best_diff) = (d, ndiff))
    end
    best === nothing && helix_error(:HX_SS_SAVED_NONE; label, issue = :nofit)

    name = chop(best; tail = length(HELIXSS_SUFFIX))
    pl   = _load_helixss(joinpath(dir, best), label)
    return merge(pl, (; origin = "saved steady state `$name`, $label", saved = String(name)))
end

# One label's saved content, as `find_ss` consumes it (also the shape the
# in-memory `use=` route produces — see `_use_payload`):
#   vars   :: Dict{Symbol, Float64}                    — all SS variable values
#   params :: Dict{Symbol, Float64}                    — resolved parameter values
#   value  :: Union{Nothing, Dict{Symbol, Matrix}}     — envelope matrices
#   origin :: String                                   — for messages

"Uniform `use` payload from in-memory objects (the programmatic route)."
function _use_payload(ss::SteadyState, params_nt; origin::String = "in-memory steady state",
                      egm = nothing)
    value = ss.value === nothing ? nothing :
            Dict{Symbol, Matrix{Float64}}(k => Matrix{Float64}(ss.value[k])
                                          for k in keys(ss.value))
    return (; vars   = Dict{Symbol, Float64}(k => Float64(v) for (k, v) in pairs(ss.vars)),
              params = Dict{Symbol, Float64}(k => Float64(v) for (k, v) in pairs(params_nt)),
              value, origin, path = nothing, sel = nothing, egm)
end

# ── Household warm start in the store ────────────────────────────────────────
# find_ss records the EGM Stage-1/Stage-3 caches at the converged steady state
# (`compiled_functions.ss_warmstart[]`, see `_restore_ss_warmstart!`). A `use:`
# verification that starts cold settles into a different, fragile cache state
# (on two-asset the next shocked-path evaluation is garbage), so the store
# carries the snapshot and the loader hands it back. Snapshot shapes:
#   single block   : (stage1, stage3)            stage = nothing | Vector{Matrix}
#   KKT branching  : [(stage1, stage3), …]       one tuple per branch
# Flattened to npz entries egm__<label>__b<i>_s<j>_k<m>; the shape list lives in
# ss.json under "egm" (layout + per-branch matrix counts, -1 = nothing).
_egm_branches(snap) = snap isa Tuple ? [snap] : snap
function _egm_store!(npz_data, ss_json_sec, lbl::String, snap)
    snap === nothing && return nothing
    brs    = _egm_branches(snap)
    counts = Vector{Vector{Int}}()
    for (i, br) in enumerate(brs)
        push!(counts, Int[br[1] === nothing ? -1 : length(br[1]),
                          br[2] === nothing ? -1 : length(br[2])])
        for (j, st) in enumerate(br)
            st === nothing && continue
            for (m, mat) in enumerate(st)
                npz_data[_npz_key("egm", lbl, "b$(i)_s$(j)_k$(m)")] = Matrix{Float64}(mat)
            end
        end
    end
    ss_json_sec["egm"] = Dict{String, Any}("layout" => snap isa Tuple ? "single" : "branches",
                                           "counts" => counts)
    return nothing
end
function _egm_load(npz, sec, lbl::String)
    (haskey(sec, :egm) && npz !== nothing) || return nothing
    eg     = sec.egm
    counts = eg.counts
    # The snapshot is a starting point, not part of the steady state: a store
    # whose arrays for it are missing is still a valid store, and the point is
    # verified from cold caches.
    for (i, cnt) in enumerate(counts), (j, n) in enumerate(cnt), m in 1:max(n, 0)
        haskey(npz, _npz_key("egm", lbl, "b$(i)_s$(j)_k$(m)")) || return nothing
    end
    brs    = Any[]
    for (i, cnt) in enumerate(counts)
        stages = Any[]
        for (j, n) in enumerate(cnt)
            if n < 0
                push!(stages, nothing)
            else
                push!(stages, Matrix{Float64}[Matrix{Float64}(npz[_npz_key("egm", lbl, "b$(i)_s$(j)_k$(m)")])
                                              for m in 1:n])
            end
        end
        push!(brs, (stages[1], stages[2]))
    end
    return String(eg.layout) == "single" ? brs[1] : brs
end

# The recorded warm start belongs to the ENDING steady state (find_ss solves it
# last; the backward iteration starts there) — the initial payload carries none.
_ss_warmstart_of(mod) =
    hasproperty(mod.compiled_functions, :ss_warmstart) ? mod.compiled_functions.ss_warmstart[] : nothing

# A model with one steady state (a transitory shock) reads only the `initial`
# label of a store, and its snapshot is that steady state's. Until 2026-11-29 the
# snapshot went to the `ending` label only, so `use:` verified such a model from
# cold household caches. With two steady states the
# snapshot is the ending one's, and the initial label carries none.
_initial_warmstart_of(ss_initial, ss_ending, mod) =
    ss_initial === ss_ending ? _ss_warmstart_of(mod) : nothing

"""
    save_steady_state(result, path) -> path

Write `result`'s steady states (both `initial` and `ending`) to the
`.helixss` file at `path` (the ending is appended if absent; an existing
store of that name is replaced).
`result` is a `SteadyStateResult` (from `get_steady_state`) or a
`SolvedModel` (from `solve_model` / `solve_transition`).

The store is what the YAML `use:` entry consumes:

    steady_states:
      initial:
        use: baseline_ss              # ← save_steady_state(result, "baseline_ss")

Scalars are saved for every variable plus the full resolved parameter set;
for heterogeneous-agent models the converged envelope (marginal-value)
matrices are saved too, so the later verification runs warm.
"""
function save_steady_state(result::SteadyStateResult, path::AbstractString)
    # The STEADY() names make the store findable by `use: saved`: unknowns of
    # the initial search; the ending search takes them as known.
    steady = sort!(String.(collect(keys(result.spec.unknown_params))))
    return _save_ss_store(path,
        (initial = _use_payload(result.ss_initial, result.model.params;
                                egm = _initial_warmstart_of(result.ss_initial, result.ss_ending, result.model)),
         ending  = _use_payload(result.ss_ending,  result.model.params;
                                egm = _ss_warmstart_of(result.model)));
        steady_params = (initial = steady, ending = String[]))
end

function save_steady_state(solved::SolvedModel, path::AbstractString)
    return _save_ss_store(path,
        (initial = _use_payload(solved.steady_states.initial.state, solved.model.params;
                                egm = _initial_warmstart_of(solved.steady_states.initial.state,
                                                            solved.steady_states.ending.state, solved.model)),
         ending  = _use_payload(solved.steady_states.ending.state,  solved.model.params;
                                egm = _ss_warmstart_of(solved.model))))
end

function _save_ss_store(path::AbstractString, labels::NamedTuple; steady_params = nothing)
    path = endswith(path, HELIXSS_SUFFIX) ? String(path) : String(path) * HELIXSS_SUFFIX
    mkpath(dirname(abspath(path)))

    npz_data = Dict{String, Any}()
    ss_json  = Dict{String, Any}()
    bad      = String[]
    for (lbl, pl) in pairs(labels)
        value_schema = Dict{String, Any}()
        slug_of      = Dict{String, String}()     # slug → the name that has it
        if pl.value !== nothing
            for (k, m) in pl.value
                kstr = String(k)
                slug = _try_slug(kstr, "value", bad)
                slug === nothing && continue
                # Two names with one key would overwrite each other in the file
                # (2026-12-07: `Ktilde` and `K̃` both give "Ktilde").
                if haskey(slug_of, slug) && slug_of[slug] != kstr
                    push!(bad, "'$(slug_of[slug])' and '$kstr' both give the key '$slug' (value functions)")
                    continue
                end
                slug_of[slug] = kstr
                npz_data[_npz_key("value", String(lbl), slug)] = Matrix{Float64}(m)
                value_schema[kstr] = Dict{String, Any}("slug"  => slug,
                                                       "shape" => collect(size(m)))
            end
        end
        ss_json[String(lbl)] = Dict{String, Any}(
            "vars"   => Dict{String, Any}(String(k) => v for (k, v) in pl.vars),
            "params" => Dict{String, Any}(String(k) => v for (k, v) in pl.params),
            "value"  => value_schema,
        )
        steady_params === nothing ||
            (ss_json[String(lbl)]["steady_params"] = steady_params[lbl])
        _egm_store!(npz_data, ss_json[String(lbl)], String(lbl),
                    hasproperty(pl, :egm) ? pl.egm : nothing)
    end
    isempty(bad) ||
        helix_error(:HX_RES_SAVE_BADNAME; api = :steady_state, list = join(bad, ", "))

    helix_v = try string(pkgversion(@__MODULE__)) catch; "unknown" end
    payload = Dict{String, Any}(
        "schema_version" => SS_STORE_SCHEMA_VERSION,
        "meta" => Dict{String, Any}(
            "helix_version" => helix_v,
            "julia_version" => string(VERSION),
            "timestamp"     => string(now(UTC)) * "Z",
        ),
        "steady_states" => ss_json,
    )

    _write_helixss(path, sprint(io -> JSON3.pretty(io, payload)), npz_data)
    helix_print(:HX_RUN_SS_SAVED; path, indent = 2)
    return path
end

"""
    _load_use_ss(location, label, which) -> payload

Resolve a YAML `use:` location and return the `(; vars, params, value,
origin, path, sel)` payload for one steady state (a `.helixss` store adds
`egm`, the household warm start). `label` is the requesting spec's own
label (`:initial`/`:ending`); `which` overrides it when the YAML gave a
selector (`use: runA.helix, ending`).

Resolution: a `.helixss` file at `location` or `<location>.helixss` (a
`save_steady_state` store), else a folder at `location` or `<location>.helix`
holding `results.json` (a `save_results` run; scalars only, no value
matrices). Throws a descriptive error when nothing resolves or the store
cannot be read — the caller (`find_ss`) wraps it in HX-SS-USE-BADFILE and
stops, per the read-only contract: an explicitly offered steady state that
cannot be used is a user error, not a fallback.
"""
function _load_use_ss(location::AbstractString, label::Symbol,
                      which::Union{Nothing, Symbol})
    sel = something(which, label)
    for cand in (String(location), location * HELIXSS_SUFFIX)
        endswith(cand, HELIXSS_SUFFIX) && isfile(cand) && return _load_helixss(cand, sel)
    end
    for cand in (String(location), location * HELIX_DIR_SUFFIX)
        isdir(cand) && isfile(joinpath(cand, "results.json")) && return _load_results_ss(cand, sel)
    end
    error("no saved steady state found at $location " *
          "(tried it and the .helixss / .helix endings; a usable location is a " *
          ".helixss file — written by save_steady_state — or a .helix folder " *
          "holding results.json — written by save_results)")
end

function _load_helixss(path::AbstractString, sel::Symbol)
    json, arrays = _read_helixss(path)
    root = JSON3.read(json)
    sv   = get(root, :schema_version, -1)
    sv == SS_STORE_SCHEMA_VERSION ||
        error("unsupported steady-state store schema version $sv " *
              "(supports $SS_STORE_SCHEMA_VERSION) in $path")
    haskey(root.steady_states, sel) ||
        error("$path has no `$sel` steady state " *
              "(has: $(join(keys(root.steady_states), ", ")))")
    sec    = root.steady_states[sel]
    vars   = Dict{Symbol, Float64}(Symbol(k) => Float64(v) for (k, v) in pairs(sec.vars))
    params = Dict{Symbol, Float64}(Symbol(k) => Float64(v) for (k, v) in pairs(sec.params))

    value = nothing
    npz   = isempty(arrays) ? nothing : arrays
    if !isempty(sec.value) && npz !== nothing
        value = Dict{Symbol, Matrix{Float64}}()
        for (kstr, entry) in pairs(sec.value)
            key = _npz_key("value", String(sel), String(entry.slug))
            haskey(npz, key) || error("$path: ss.json lists value '$kstr' for `$sel` " *
                                      "but the store has no '$key' entry")
            value[Symbol(String(kstr))] = Matrix{Float64}(npz[key])
        end
    end

    egm = _egm_load(npz, sec, String(sel))
    return (; vars, params, value, origin = "$path ($sel)", path = String(path), sel, egm)
end

function _load_results_ss(dir::AbstractString, sel::Symbol)
    root = JSON3.read(read(joinpath(dir, "results.json"), String))
    haskey(root, :steady_states) && haskey(root.steady_states, sel) ||
        error("$dir/results.json has no `$sel` steady state")
    vars   = Dict{Symbol, Float64}(Symbol(k) => Float64(v)
                                   for (k, v) in pairs(root.steady_states[sel].vars))
    params = Dict{Symbol, Float64}(Symbol(k) => Float64(v)
                                   for (k, v) in pairs(root.params))
    # Results dirs carry no steady-state value function — the verification
    # will run with a cold household solve (still no search).
    return (; vars, params, value = nothing, origin = "$dir ($sel)", path = String(dir), sel)
end
