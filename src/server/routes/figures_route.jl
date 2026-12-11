# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# figures_route.jl — the Results figure-data layer.
#
# The browser draws the figures itself, so these routes return plot-ready data,
# not images: they call the PUBLIC data twins of the plotting functions —
# steady_state_values / ss_distribution / ss_policies / ss_lorenz /
# distribution_path — so the website
# plots exactly what the package API returns, same arguments, same guards
# (the HX-RES-* registry entries fire here exactly as in the REPL).
#
#   GET /api/figure/options?id=            → what the figure controls offer
#   GET /api/figure/ss_values?id=&steady_state=                   (steady_state_values)
#   GET /api/figure/ss_distribution?id=&dimension=&y_value=&split_by=&steady_state=
#   GET /api/figure/ss_policies?id=&dimension=&y_values=&split_by=&steady_state=
#   GET /api/figure/ss_lorenz?id=&y_values=&steady_state=
#   GET /api/figure/dist_irfs?id=&dimension=&y_value=&from=&to=&every=
#   GET /api/figure/bundle?id=             → all of the above but dist_irfs (below)
#
# The steady-state routes always answer
# with a list `results`, one entry per steady state asked for (two for
# steady_state=both), so the browser reads one shape.
#
# Argument errors (unknown dimension, policy, …) return 400 with the registry
# message — the same text the REPL would print.

function _figure_solved(params)
    session_id = get(params, "id", nothing)
    isnothing(session_id) && return nothing, error_response(400, "Missing query param: id")
    return session_solved(session_id)
end

_opt_symbol(params, key) = begin
    v = get(params, key, "")
    isempty(v) ? nothing : Symbol(v)
end

function handle_figure_options(req::HTTP.Request)
    params = HTTP.queryparams(HTTP.URI(req.target))
    solved, err = _figure_solved(params)
    isnothing(solved) && return err

    model = solved.model
    rec   = model.record
    het   = model.heterogeneity
    ddesc(k) = get(rec.dim_description, k, "")
    dims = Dict{String,Any}[Dict{String,Any}("name" => string(k), "type" => string(het[k].dim_type),
                                             "n" => het[k].n, "description" => ddesc(k)) for k in keys(het)]
    # An agent without a grid (TANK): its states, and its types as the
    # exogenous dimension (one value per type).
    gl = rec.gridless
    if isempty(het) && !isempty(gl)
        ag = gl[1]
        for s in ag.states
            push!(dims, Dict{String,Any}("name" => string(s), "type" => "endogenous",
                             "n" => length(ag.labels), "description" => ddesc(s)))
        end
        for (a, v) in ag.attrs
            push!(dims, Dict{String,Any}("name" => string(a), "type" => "exogenous",
                             "n" => length(unique(v)), "description" => ddesc(a)))
        end
    end

    policies = try
        [string(k) for k in Helix._ss_policy_names(solved, :initial)]
    catch
        String[]   # slim solved object: no stored SS state
    end
    # Kept for the distribution-through-time view (off the tabs).
    y_values = try
        sstate = Helix._explorer_ss(solved, :initial)
        [string(k) for k in keys(sstate.policies) if !startswith(string(k), "_")]
    catch
        String[]
    end

    ini = solved.steady_states.initial
    fin = solved.steady_states.ending
    ending_same = NamedTuple(ini.vars) == NamedTuple(fin.vars)
    has_dist = (!isempty(het) && !isempty(policies)) || !isempty(gl)

    descriptions = Dict{String,String}()
    for (k, v) in pairs(model.variables)
        isempty(v.description) || (descriptions[string(k)] = v.description)
    end
    for (k, d) in rec.description
        isempty(d) || (descriptions[string(k)] = d)   # the file's own words win
    end
    for (k, d) in rec.dim_description
        isempty(d) || (descriptions[string(k)] = d)
    end

    path_y_values = [string(k) for k in keys(solved.policies) if !startswith(string(k), "_")]

    return json_response(200, Dict(
        "dimensions"       => dims,
        "policies"         => policies,
        "y_values"         => y_values,
        "ending_same"      => ending_same,
        "has_distribution" => has_dist,
        "gridless"         => isempty(het) && !isempty(gl),
        "descriptions"     => descriptions,
        "order"            => string.(rec.order),
        "role"             => Dict(string(k) => string(v) for (k, v) in rec.role),
        "one_plus"         => string.(rec.one_plus),
        # Below this a steady-state value is zero (the search's tolerance).
        "zero_tol"         => max(1e-12, Float64(model.compspec.ε)),
        "dist_periods"     => length(solved.distributions),
        "path_y_values"    => path_y_values,
    ))
end

# JSON has no NaN or Inf: null, which the browser draws as a gap.
_j(v::Real) = isfinite(v) ? Float64(v) : nothing
_j(::Missing) = nothing
_j(::Nothing) = nothing
_cols(M::AbstractMatrix) = [[_j(x) for x in view(M, :, j)] for j in axes(M, 2)]
_cols(v::AbstractVector) = [[_j(x) for x in v]]

_ss_param(params) = Symbol(get(params, "steady_state", "initial"))
_ss_list_of(res, ss::Symbol) = ss === :both ? [res.initial, res.ending] : [res]

function _ss_route(f, req::HTTP.Request)
    params = HTTP.queryparams(HTTP.URI(req.target))
    solved, err = _figure_solved(params)
    isnothing(solved) && return err
    data = try
        f(solved, params)
    catch e
        return error_response(400, sprint(showerror, e))
    end
    return json_response(200, data)
end

handle_figure_ss_values(req::HTTP.Request) = _ss_route(req) do solved, params
    ss = _ss_param(params)
    df = Helix.steady_state_values(solved; steady_state = ss)
    cols = Helix.DataFrames.names(df)
    rows = [Dict(c => (v = df[i, c]; v isa Symbol ? string(v) : v isa Real ? _j(v) :
                       v isa Missing ? nothing : v) for c in cols) for i in 1:Helix.DataFrames.nrow(df)]
    Dict("rows" => rows)
end

handle_figure_ss_distribution(req::HTTP.Request) = _ss_route(req) do solved, params
    dimension = _opt_symbol(params, "dimension")
    isnothing(dimension) && error("Missing query param: dimension")
    ss  = _ss_param(params)
    res = Helix.ss_distribution(solved; dimension, y_value = _opt_symbol(params, "y_value"),
                                split_by = _opt_symbol(params, "split_by"), steady_state = ss)
    Dict("results" => [Dict("steady_state" => string(r.steady_state), "x" => [_j(x) for x in r.x],
                            "curves" => _cols(r.y), "split_values" => r.split_values,
                            "split_labels" => r.split_labels, "gridless" => r.gridless)
                       for r in _ss_list_of(res, ss)])
end

_opt_symbols(params, key) = begin
    v = strip(get(params, key, ""))
    isempty(v) ? nothing : [Symbol(strip(s)) for s in split(v, ",") if !isempty(strip(s))]
end

handle_figure_ss_policies(req::HTTP.Request) = _ss_route(req) do solved, params
    dimension = _opt_symbol(params, "dimension")
    isnothing(dimension) && error("Missing query param: dimension")
    ss  = _ss_param(params)
    res = Helix.ss_policies(solved; dimension, y_values = _opt_symbols(params, "y_values"),
                            split_by = _opt_symbol(params, "split_by"), steady_state = ss)
    Dict("results" => [Dict("steady_state" => string(r.steady_state), "x" => [_j(x) for x in r.x],
                            "policies" => Dict(string(k) => _cols(v) for (k, v) in pairs(r.y)),
                            "split_values" => r.split_values, "split_labels" => r.split_labels,
                            "gridless" => r.gridless)
                       for r in _ss_list_of(res, ss)])
end

# A Lorenz curve for drawing: every kink (a cell holding much of the
# population) and one point per 1/400 of the population; the shares are
# computed from the whole curve.
function _thin_lorenz(p, L; npts = 400)
    n = length(p)
    n <= 2 * npts && return p, L
    keep = Int[1]
    for i in 2:n-1
        if p[i] - p[keep[end]] >= 1 / npts || (p[i] - p[i-1]) > 0.5 / npts || (p[i+1] - p[i]) > 0.5 / npts
            push!(keep, i)
        end
    end
    push!(keep, n)
    return p[keep], L[keep]
end

handle_figure_ss_lorenz(req::HTTP.Request) = _ss_route(req) do solved, params
    ss  = _ss_param(params)
    res = Helix.ss_lorenz(solved; y_values = _opt_symbols(params, "y_values"), steady_state = ss)
    one(c) = begin
        p, L = _thin_lorenz(c.p, c.L)
        Dict("p" => [_j(round(x; digits = 6)) for x in p], "L" => [_j(round(x; digits = 6)) for x in L],
             "gini" => _j(c.gini), "mean" => _j(c.mean), "bottom50" => _j(c.bottom50),
             "top10" => _j(c.top10), "top1" => _j(c.top1), "share_negative" => _j(c.share_negative),
             "share_zero" => _j(c.share_zero), "constant" => c.constant)
    end
    Dict("results" => [Dict("steady_state" => (ss === :both ? ("initial", "ending")[k] : string(ss)),
                            "curves" => Dict(string(y) => one(c) for (y, c) in pairs(r)),
                            "order" => [string(y) for y in keys(r)])
                       for (k, r) in enumerate(_ss_list_of(res, ss))])
end

function handle_figure_dist_irfs(req::HTTP.Request)
    params = HTTP.queryparams(HTTP.URI(req.target))
    solved, err = _figure_solved(params)
    isnothing(solved) && return err

    dimension = _opt_symbol(params, "dimension")
    isnothing(dimension) && return error_response(400, "Missing query param: dimension")
    y_value = _opt_symbol(params, "y_value")

    data = try
        isempty(solved.distributions) &&
            error("This solve stored no distribution path — only steady-state figures are available.")
        n_dist = length(solved.distributions)
        # Left alone, 25 periods spread across the whole stored path (the
        # plot_dist_irfs default); from/to/every narrows that.
        from  = parse(Int, get(params, "from", "1"))
        to    = parse(Int, get(params, "to", string(n_dist)))
        every = parse(Int, get(params, "every", "0"))
        1 <= from <= to <= n_dist ||
            error("Period range $from – $to is outside the stored path (1 – $n_dist).")
        periods = every > 0 ? collect(from:every:to) :
                              unique(round.(Int, range(from, to, length = min(25, to - from + 1))))
        path = Helix.distribution_path(solved; dimension = dimension,
                                       y_value = y_value, periods = periods)
        Dict("x" => path.x, "periods" => path.periods,
             "profiles" => [collect(Float64, view(path.profiles, :, j))
                            for j in axes(path.profiles, 2)],
             "xlabel" => string(dimension))
    catch e
        return error_response(400, sprint(showerror, e))
    end
    return json_response(200, data)
end

# ── The figure bundle ────────────────────────────────────────────────────────
#
#   GET /api/figure/bundle?id=  → {"answers": {key: {"status", "body"}}}
#
# Every answer the Results tab can ask the figure routes for, for this
# session's solved model, so the hosted front (web/front) can answer the
# figures after the worker has gone. The answers come from the routes' own
# handlers; each body is written into the bundle as the handler wrote it.
#
# A key is the route and its query without `id`, the parameters sorted by
# name: "ss_policies|dimension=b|split_by=z|steady_state=initial|y_values=c,b".
# web/front/lib/figures.mjs builds the same key from a request, so neither side
# lists the choices twice. The choices are those of the Results tab's views
# (web/frontend/src/components/results: ValuesView, DistributionView,
# PoliciesView, InequalityView), which leave an
# empty parameter out of the request:
#   ss_values        steady_state
#   ss_lorenz        steady_state                       (a model with policies)
#   ss_distribution  dimension, y_value, split_by, steady_state
#   ss_policies      dimension, y_values (every policy), split_by, steady_state
# steady_state is "initial" alone when the ending steady state is the initial
# one, else "initial", "ending" and "both"; dimension is an endogenous
# dimension (the Across control); y_value is none or a policy; split_by is
# none or another dimension (an exogenous one, for an agent without a grid).
# The distribution through time (dist_irfs) is off the tabs and not bundled.

function _bundle_answer!(io::IO, first::Ref{Bool}, key::String, r::HTTP.Response)
    first[] || write(io, ',')
    first[] = false
    JSON3.write(io, key)
    write(io, ":{\"status\":", string(r.status), ",\"body\":")
    write(io, r.body)
    write(io, '}')
    return nothing
end

_figure_request(path::String, q::Vector{Pair{String,String}}) =
    HTTP.Request("GET", "/api/figure/$path?" * join(("$k=$(HTTP.escapeuri(v))" for (k, v) in q), "&"))

"The bundle's key of a figure request: the route, then its query sorted by name."
_bundle_key(path::String, q) =
    join(vcat([path], ["$k=$v" for (k, v) in sort(collect(q); by = first)]), "|")

"""
The figure requests the Results tab can send for a model whose options are
`opts` (the parsed /api/figure/options answer), without `id`: (path, query).
"""
function _bundle_requests(opts)
    reqs = Tuple{String, Vector{Pair{String,String}}}[]
    sss  = opts.ending_same ? ["initial"] : ["initial", "ending", "both"]
    pols = String[string(p) for p in opts.policies]
    dims = [(name = string(d.name), type = string(d.type)) for d in opts.dimensions]
    for ss in sss
        push!(reqs, ("ss_values", ["steady_state" => ss]))
        isempty(pols) || push!(reqs, ("ss_lorenz", ["steady_state" => ss]))
    end
    opts.has_distribution || return reqs
    # q drops an empty value, as the site's apiUrl does.
    q(pairs...) = Pair{String,String}[p for p in pairs if !isempty(p.second)]
    for d in dims
        d.type == "endogenous" || continue
        splits = vcat([""], [e.name for e in dims
                             if e.name != d.name && (!opts.gridless || e.type == "exogenous")])
        for ss in sss, sp in splits
            for y in vcat([""], pols)
                push!(reqs, ("ss_distribution",
                             q("dimension" => d.name, "y_value" => y, "split_by" => sp, "steady_state" => ss)))
            end
            isempty(pols) || push!(reqs, ("ss_policies",
                q("dimension" => d.name, "y_values" => join(pols, ","), "split_by" => sp, "steady_state" => ss)))
        end
    end
    return reqs
end

# The route that answers a bundled request. A function, not a table: a global
# Dict would count as state (test/global_state_inventory.jl).
function _figure_handler(path::AbstractString)
    path == "ss_values"       && return handle_figure_ss_values
    path == "ss_lorenz"       && return handle_figure_ss_lorenz
    path == "ss_distribution" && return handle_figure_ss_distribution
    path == "ss_policies"     && return handle_figure_ss_policies
    error("figure bundle: no route $path")
end

function handle_figure_bundle(req::HTTP.Request)
    params = HTTP.queryparams(HTTP.URI(req.target))
    solved, err = _figure_solved(params)
    isnothing(solved) && return err
    sid = params["id"]

    opts_r = handle_figure_options(_figure_request("options", ["id" => sid]))
    opts_r.status == 200 || return opts_r

    io = IOBuffer()
    isfirst = Ref(true)
    write(io, "{\"answers\":{")
    _bundle_answer!(io, isfirst, "options", opts_r)
    for (path, q) in _bundle_requests(JSON3.read(opts_r.body))
        r = _figure_handler(path)(_figure_request(path, vcat(["id" => sid], q)))
        _bundle_answer!(io, isfirst, _bundle_key(path, q), r)
    end
    write(io, "}}")
    return HTTP.Response(200, vcat(cors_headers(), ["Content-Type" => "application/json"]), take!(io))
end
