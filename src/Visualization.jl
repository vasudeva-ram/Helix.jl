# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

# Visualization.jl — Publication-quality figures from a SolvedModel
#
# Public API (exported from Helix.jl):
#   plot_var_irfs(solved; periods, variables, cols, rows, save_path)
#       → IRF line plots for declared aggregate variables only (aggregate_block
#         vars + the agent blocks' Σ-aggregates), read from solved.sequences.
#         No aggregation happens in this file — that is the main pipeline's job.
#         Returns a single Plot or Vector{Plot} (one per page of rows×cols).
#
#   plot_dist_irfs(solved; dimension, y_value, periods, save_path)
#       → Distribution figure for one heterogeneity dimension.
#         Single period → bar chart.
#         Vector of periods → ridgeline ("joyplot") with vertical offsets.
#
#   steady_state_values(ss; steady_state)
#       → DataFrame: every variable's value and the parameters found in the
#         steady state (the Results tab's Values view).
#   plot_ss_distribution(ss; dimension, y_value, split_by, steady_state, bins,
#                        cumulative, xrange, save_path)   (data: ss_distribution)
#       → Shares of the agents, or of the total of a policy, over one dimension.
#   plot_ss_policies(ss; dimension, y_values, split_by, steady_state, xrange,
#                    save_path)                           (data: ss_policies)
#       → The policies' values over one dimension.
#   plot_ss_lorenz(ss; y_values, steady_state, save_path)  (data: ss_lorenz)
#       → Lorenz curves, Gini coefficients and top shares at a steady state.
#
#   gini_path(solved, var) / plot_gini(solved; var, periods, save_path)
#       → Cross-sectional Gini of a household policy (e.g. :c, :a) at every
#         transition period / its line plot. Negative values (wealth) included
#         as-is, so the Gini is not capped at 1.
#
#   compare_steady_states(solved | ssr | ss1, ss2; variables, labels)
#       → DataFrame comparing two steady states (variable, both values,
#         % diff). Labels reflect provenance (Initial/Ending vs 1/2);
#         variables absent from one side show `missing`.
#
# Internal helpers (not exported):
#   _dist_profile(solved, dimension, y_value, t) → Vector{Float64}
#   _ss_profiles(D, policies, het; ...) → profile Vector/Matrix
#   _var_description(model, varname) → String
#   _weighted_gini(x, w) → Float64

using Plots


# ─────────────────────────────────────────────────────────────────────────────
# Internal helpers
# ─────────────────────────────────────────────────────────────────────────────

"""
    _var_description(model::SequenceModel, varname::Symbol) -> String

Returns the description string for `varname` from the model's variable metadata.
Falls back to `String(varname)` if the description is empty.
"""
function _var_description(model::SequenceModel, varname::Symbol)
    desc = model.variables[varname].description
    isempty(desc) ? String(varname) : desc
end


"""
    _dist_profile(solved::SolvedModel, dimension::Symbol,
                  y_value::Union{Symbol,Nothing}, t::Int) -> Vector{Float64}

Core computation for `plot_dist_irfs`. Returns a profile vector of length
`model.heterogeneity[dimension].n` for one transition period `t`.

## State-space convention

The flat distribution vector and policy matrices both use the same indexing:
endogenous dimensions are the fast (inner) index, exogenous dimensions are the
slow (outer) index — matching the convention established in `ForwardIteration.jl`.

For the KS model with n_a=200 wealth points and n_e=7 productivity states:
  flat index j = (e-1)*200 + a,  so  reshape(D, 200, 7) → D_nd[a, e]

Both `D_nd` and `policy_nd` are reshaped to `dim_sizes` (the tuple of all dimension
sizes in declaration order), ensuring element-wise operations are always correct.

## Returns

- `y_value = nothing`: marginal distribution over `dimension`, summed over all
  other dimensions. `sum(result) ≈ 1.0`.

- `y_value = :KD` (or any het variable symbol): distribution-weighted policy at
  each grid point of `dimension`, summed over all other dimensions.
  `sum(result) ≈ aggregate value of y_value at period t`.
"""
function _dist_profile(solved::SolvedModel,
                       dimension::Symbol,
                       y_value::Union{Symbol,Nothing},
                       t::Int)
    het  = solved.model.heterogeneity
    dim_keys   = keys(het)
    dim_sizes  = Tuple(het[k].n for k in dim_keys)

    # Find which axis corresponds to `dimension`
    dim_idx    = findfirst(==(dimension), collect(dim_keys))
    isnothing(dim_idx) &&
        helix_error(:HX_RES_DIM_NOTFOUND; role = :dimension, dim = dimension,
                    available = join(collect(dim_keys), ", "))
    other_dims = Tuple(i for i in 1:length(dim_sizes) if i != dim_idx)

    # Reshape the flat distribution to the ND array D_nd[a, e1, e2, ...]
    D_nd = reshape(solved.distributions[t], dim_sizes...)

    if isnothing(y_value)
        # Branch A: marginal distribution over `dimension`
        if isempty(other_dims)
            # Only one dimension — nothing to sum over
            return vec(D_nd)
        end
        return dropdims(sum(D_nd; dims=other_dims), dims=other_dims)

    else
        # Branch B: distribution-weighted policy
        if !haskey(solved.policies, y_value)
            isempty(solved.policies) &&
                helix_error(:HX_RES_NO_POLICIES; caller = :dist_weighted,
                            tail = :dist_weighted, y = y_value)
            helix_error(:HX_RES_POLICY_NOTFOUND; name = y_value, where = :transition,
                        available = join(collect(keys(solved.policies)), ", "))
        end

        policy_mat = solved.policies[y_value][t]   # (n_a, n_exog_prod)

        # Reshape the policy to the shape of D_nd, one axis per dimension. The
        # policy matrix is (all endogenous points) × (all exogenous states), with
        # the same flat order as the distribution (endogenous dimensions fast), so
        # one reshape serves any number of endogenous dimensions. (Until
        # 2026-11-29 it took the first endogenous dimension's size only, and a
        # model with two endogenous states ended in a raw DimensionMismatch.)
        policy_nd  = reshape(policy_mat, dim_sizes...)

        # Element-wise product: weighted[i,...] = D_nd[i,...] * policy_nd[i,...]
        weighted = D_nd .* policy_nd

        if isempty(other_dims)
            return vec(weighted)
        end
        return dropdims(sum(weighted; dims=other_dims), dims=other_dims)
    end
end


# ─────────────────────────────────────────────────────────────────────────────
# plot_var_irfs
# ─────────────────────────────────────────────────────────────────────────────

"""
    plot_var_irfs(solved::SolvedModel;
                  periods::Int = 25,
                  variables = nothing,
                  cols::Int = 2,
                  rows::Int = 3,
                  compare::Union{SolvedModel,Nothing} = nothing,
                  labels = ("This model", "Compared model"),
                  percent = false,
                  save_path::Union{String,Nothing} = nothing)
        -> Union{Plots.Plot, Vector{Plots.Plot}}

Plots impulse response functions for the scalar aggregate variables in `solved`.

## Arguments

- `periods`: number of transition periods to display (default 25; capped at T-1).
- `variables`: which variables to plot. Only *declared aggregate* variables
  are accepted: the endogenous and exogenous variables of the model, the
  agents' Σ-aggregates among them.
  All of these live in `solved.sequences`, computed by the main solution
  pipeline — this function never aggregates policies against distributions
  itself. Household policies without a declared Σ-aggregate cannot be
  plotted here; declare an aggregate for them in the YAML instead. Accepts:
  - `nothing` (default) — every declared aggregate variable (compiler-internal
    names starting with `_` are skipped).
  - A single `Symbol`, e.g. `:Y` or `:c`.
  - A `Vector{Symbol}` or `Tuple{Vararg{Symbol}}`
- `cols`, `rows`: subplot grid dimensions per page (default 2×3 = 6 per page).
- `compare`: a second solved model whose paths are drawn in gray behind those
  of `solved`, for example the representative-agent model a heterogeneous-agent
  model builds on. A variable is compared by its name: the gray path of `:Y` is
  the compared model's `:Y`, as a deviation from the compared model's own
  initial steady state. With the default `variables`, a variable the compared
  model does not have is drawn without a gray path; a variable asked for by
  name must exist in both models. The two models may have different numbers of
  periods; each path is drawn for the periods it has, up to `periods`.
- `labels`: the names of the two models in the legend, `solved` first. Used
  only with `compare`. The legend is drawn in the first panel.
- `percent`: `false` (default) draws the deviation from the initial steady
  state in the units of the variable. `true` draws it as a percentage of the
  initial steady-state value, for every variable. A `Symbol` or a collection
  of `Symbol`s, e.g. `percent = [:Y, :C]`, does so for those variables only,
  which suits a figure that mixes quantities with rates (the deviation of an
  interest rate is usually read in its own units). A variable whose
  steady-state value is zero (an inflation rate, for example) has no
  percentage deviation, and its panel shows the deviation in its own units;
  each panel's y axis says which it shows.
- `save_path`: optional file path. If multiple pages are produced, the extension
  is stripped and pages are saved as `basename_1.ext`, `basename_2.ext`, etc.,
  with the same extension (`.pdf` when `save_path` has none).

## Returns

A single `Plots.Plot` when ≤ rows×cols variables fit on one page; a
`Vector{Plots.Plot}` (one element per page) otherwise.
"""
function plot_var_irfs(solved::SolvedModel;
                       periods::Int  = 25,
                       variables     = nothing,
                       cols::Int     = 2,
                       rows::Int     = 3,
                       compare::Union{SolvedModel,Nothing} = nothing,
                       labels::NTuple{2,AbstractString} = ("This model", "Compared model"),
                       percent::Union{Bool,Symbol,AbstractVector{Symbol},Tuple{Vararg{Symbol}}} = false,
                       save_path::Union{String,Nothing} = nothing)

    mod = solved.model

    # ── Resolve variable list ─────────────────────────────────────────────────
    # IRFs are computed at plot time as `sequences[k] - ss_initial[k]`. This is
    # the joint deviation from initial SS — uniform across PF and perturbation.
    # For per-shock decomposition under perturbation, the user can plot directly
    # from `solved.irfs[shocked_exog]`. Only declared aggregates are plottable:
    # aggregate-block vars (endogenous/exogenous) and Σ-aggregates from the
    # heterogeneous block (type :heterogeneous). All of them are in
    # solved.sequences under both solution methods; no aggregation is (or may
    # be) performed here — that is the main pipeline's job.
    # `:heterogeneous` also types the household POLICY a Σ reads (KS: `c` in
    # C = Σ(c)), which has no aggregate sequence — so only names with a
    # sequence are allowed; a policy asked for by name gets the policy error.
    allowed = Symbol[v for v in (vars_of_type(mod, :endogenous)...,
                                 vars_of_type(mod, :heterogeneous)...,
                                 vars_of_type(mod, :exogenous)...)
                     if haskey(solved.sequences, v)]
    var_list = if isnothing(variables)
        [v for v in allowed if !startswith(String(v), "_")]
    elseif variables isa Symbol
        [variables]
    else
        collect(Symbol, variables)
    end

    isempty(var_list) && helix_error(:HX_RES_EMPTY_VARLIST; what = :plot)
    for v in var_list
        v ∈ allowed && continue
        if v ∈ policy_var_names(mod) || haskey(solved.policies, v)
            helix_error(:HX_RES_POLICY_NO_AGGREGATE; v = v)
        end
        public_allowed = sort([x for x in allowed if !startswith(String(x), "_")])
        helix_error(:HX_RES_NOT_AGGREGATE; v = v,
                    available = join(public_allowed, ", "))
    end

    # A variable asked for by name must exist in the compared model too; with
    # the default list, a variable the compared model lacks has no gray path.
    if !isnothing(compare) && !isnothing(variables)
        for v in var_list
            haskey(compare.sequences, v) && continue
            public = sort([k for k in keys(compare.sequences) if !startswith(String(k), "_")])
            helix_error(:HX_RES_VAR_NOTFOUND; name = v, where = :compare_sequences,
                        available = join(public, ", "))
        end
    end

    # The deviation of one variable from its model's own initial steady state,
    # and whether it is in percent. Percent needs a steady-state value that is
    # not zero; otherwise the deviation stays in the variable's units.
    in_percent(v::Symbol) = percent isa Bool ? percent :
                            percent isa Symbol ? v == percent : v in percent
    any_percent = percent isa Bool ? percent : true
    function deviation(s::SolvedModel, varname::Symbol)
        ss  = NamedTuple(s.steady_states.initial.vars)
        seq = s.sequences[varname]
        haskey(ss, varname) || return (seq, false)
        ss_v = Float64(ss[varname])
        dev  = seq .- ss_v
        (in_percent(varname) && abs(ss_v) > 1e-12) ? (100 .* dev ./ abs(ss_v), true) : (dev, false)
    end

    # ── Time axis ─────────────────────────────────────────────────────────────
    n_plot = min(periods, mod.compspec.T - 1)
    t_axis = 1:n_plot

    # ── Paginate ──────────────────────────────────────────────────────────────
    n_per_page = rows * cols
    chunks     = [var_list[i:min(i + n_per_page - 1, end)]
                  for i in 1:n_per_page:length(var_list)]

    pages = map(chunks) do chunk
        n_chunk = length(chunk)

        # Build one subplot per variable in this chunk. IRFs are computed at plot
        # time as `sequences[varname] - ss_initial[varname]` — the joint deviation
        # from initial SS (uniform across PF and perturbation).
        subplots = map(chunk) do varname
            haskey(solved.sequences, varname) ||
                helix_error(:HX_RES_VAR_NOTFOUND; name = varname, where = :sequences,
                            available = join(collect(keys(solved.sequences)), ", "))
            y_full, in_pct = deviation(solved, varname)
            y = y_full[t_axis]
            ttl = _var_description(mod, varname)
            # The legend names the two models once, in the first panel of a page.
            with_cmp = !isnothing(compare) && haskey(compare.sequences, varname)
            show_legend = with_cmp && varname == first(v for v in chunk
                                                       if haskey(compare.sequences, v))
            p = plot(; title         = ttl,
                       xlabel        = "Period",
                       ylabel        = any_percent ? (in_pct ? "% deviation" : "deviation") : "",
                       legend        = show_legend ? :best : false,
                       framestyle    = :box,
                       grid          = false,
                       titlefontsize = 10,
                       tickfontsize  = 8,
                       labelfontsize = 9,
                       legendfontsize = 8)
            if with_cmp
                # The compared model first, so that it lies behind. Its
                # deviation is in the same units as this panel's.
                c_full, c_pct = deviation(compare, varname)
                if c_pct != in_pct
                    c_ss   = NamedTuple(compare.steady_states.initial.vars)
                    c_full = compare.sequences[varname] .-
                             (haskey(c_ss, varname) ? Float64(c_ss[varname]) : 0.0)
                end
                n_c = min(n_plot, length(c_full))
                plot!(p, 1:n_c, c_full[1:n_c];
                      linewidth = 2, linecolor = RGB(0.62, 0.62, 0.62),
                      label = String(labels[2]))
            end
            plot!(p, t_axis, y; linewidth = 2, linecolor = :black,
                  label = String(labels[1]))
            p
        end

        # Pad with blank plots if the last page is not full
        n_blank = n_per_page - n_chunk
        blanks  = [plot(; axis=nothing, border=:none, background_color=:white)
                   for _ in 1:n_blank]

        all_subplots = [subplots..., blanks...]
        plot(all_subplots...;
             layout = (rows, cols),
             size   = (900, rows * 220))
    end

    # ── Save ──────────────────────────────────────────────────────────────────
    if !isnothing(save_path)
        if length(pages) == 1
            savefig(pages[1], save_path)
        else
            base, ext = splitext(save_path)
            ext = isempty(ext) ? ".pdf" : ext
            for (i, p) in enumerate(pages)
                savefig(p, "$(base)_$(i)$(ext)")
            end
        end
    end

    return length(pages) == 1 ? pages[1] : pages
end


# ─────────────────────────────────────────────────────────────────────────────
# distribution_path / plot_dist_irfs
# ─────────────────────────────────────────────────────────────────────────────

"""
    distribution_path(solved::SolvedModel;
                      dimension::Symbol,
                      y_value::Union{Symbol,Nothing} = nothing,
                      periods::Union{Nothing,Int,AbstractVector{<:Integer}} = nothing)
        -> NamedTuple

The data behind `plot_dist_irfs`: the distribution's path through the
transition as profiles over one heterogeneity dimension. Same argument
semantics as the plot twin — see [`plot_dist_irfs`](@ref) — except the
default: `periods = nothing` returns *every* stored period (`1:T-1`); the
plot twin's 25-period spread is a plotting default, not a data default.

Returns `(x, periods, profiles)`:
- `x::Vector{Float64}` — `dimension`'s own grid values.
- `periods::Vector{Int}` — the periods actually returned.
- `profiles::Matrix{Float64}` — size `(het[dimension].n, length(periods))`,
  one column per period.

`solved.distributions[t]` is the distribution at the *beginning* of period
`t`, and `distributions[1]` is the initial steady state's — so at
`periods = 1` a probability-mass profile equals
`ss_distribution(solved; dimension).y` exactly, while a `y_value`-weighted
profile already uses period-1 policies (the impact response) and differs.

The web workspace's Distributions figures draw exactly this function's output.
"""
function distribution_path(solved::SolvedModel;
                           dimension::Symbol,
                           y_value::Union{Symbol,Nothing} = nothing,
                           periods::Union{Nothing,Int,AbstractVector{<:Integer}} = nothing)
    het = solved.model.heterogeneity
    haskey(het, dimension) ||
        helix_error(:HX_RES_DIM_NOTFOUND; role = :dimension, dim = dimension,
                    available = join(collect(keys(het)), ", "))
    n_dist = length(solved.distributions)
    ps = isnothing(periods) ? collect(1:n_dist) :
         periods isa Int    ? [periods] : collect(Int, periods)
    for t in ps
        1 <= t <= n_dist ||
            helix_error(:HX_RES_PERIOD_RANGE; arg = :periods, tmax = n_dist, got = t)
    end
    profiles = Matrix{Float64}(undef, het[dimension].n, length(ps))
    for (j, t) in enumerate(ps)
        profiles[:, j] = _dist_profile(solved, dimension, y_value, t)
    end
    return (x = collect(Float64, het[dimension].grid), periods = ps,
            profiles = profiles)
end

"""
    plot_dist_irfs(solved::SolvedModel;
                   dimension::Symbol,
                   y_value::Union{Symbol,Nothing} = nothing,
                   periods::Union{Nothing,Int,AbstractVector{<:Integer}} = nothing,
                   save_path::Union{String,Nothing} = nothing)
        -> Plots.Plot

Plots the distribution (or a distribution-weighted policy) over one
heterogeneity dimension, at one or more transition periods.

## Arguments

- `dimension`: name of a `HeterogeneityDimension` from the model (e.g. `:wealth`).
  The grid values of this dimension form the x-axis.
- `y_value`: which quantity to show on the y-axis.
  - `nothing` (default): marginal distribution over `dimension`, summed over all
    other dimensions. Each point is the total probability mass at that grid point.
    The profile sums to 1.0.
  - A `Symbol` (e.g. `:KD`): must be a key in `solved.policies`. The y-axis shows
    the distribution-weighted policy summed over all other dimensions:
    `y[i] = Σ_{other dims} D[i,...] * policy[i,...]`. The profile sums to the
    aggregate value of that variable at the requested period.
- `periods`:
  - `nothing` (default): ridgeline with 25 equally-spaced periods spanning 1 to T-1.
  - `Int`: single-period bar chart.
  - `AbstractVector{<:Integer}` (e.g. `1:5:50`): ridgeline with one ridge per
    period. Earlier periods sit lower; a light-to-dark gray gradient is used for
    the fills and all ridge outlines are drawn in black.
- `save_path`: optional output file path.

## Notes on x-axis

The x-axis uses the actual grid values of `dimension` (e.g. 0 to 200 for the
KS wealth grid). For non-linearly spaced grids (double-exponential, Rouwenhorst),
the bar/line positions follow the true grid, so denser regions near 0 appear
denser in the plot — correctly reflecting where most agents are.
"""
function plot_dist_irfs(solved::SolvedModel;
                        dimension::Symbol,
                        y_value::Union{Symbol,Nothing} = nothing,
                        periods::Union{Nothing,Int,AbstractVector{<:Integer}} = nothing,
                        save_path::Union{String,Nothing} = nothing)

    # ── Resolve default periods: 25 equally spaced from 1 to T-1 ─────────────
    T_minus_1 = solved.model.compspec.T - 1
    periods_resolved = if isnothing(periods)
        unique(round.(Int, range(1, T_minus_1, length=25)))
    else
        periods
    end

    path = distribution_path(solved; dimension = dimension, y_value = y_value,
                             periods = periods_resolved)
    x_grid = path.x

    # ── Labels ────────────────────────────────────────────────────────────────
    xlabel_str = String(dimension)
    ylabel_str = isnothing(y_value) ? "Mass" : "D-weighted Σ $(y_value)"

    p = if periods_resolved isa Int
        # ── Single-period bar chart ───────────────────────────────────────────
        y_vec = path.profiles[:, 1]

        title_str = isnothing(y_value) ?
            "Distribution over $(dimension),  t = $(periods_resolved)" :
            "$(y_value) by $(dimension),  t = $(periods_resolved)"

        bar(x_grid, y_vec;
            title         = title_str,
            xlabel        = xlabel_str,
            ylabel        = ylabel_str,
            legend        = false,
            linewidth     = 0,
            color         = RGB(0.4, 0.4, 0.4),
            fillalpha     = 0.75,
            framestyle    = :box,
            grid          = false,
            titlefontsize = 11,
            tickfontsize  = 8,
            labelfontsize = 9,
            size          = (700, 380))

    else
        # ── Ridgeline (joyplot) ───────────────────────────────────────────────
        n_periods = length(path.periods)
        profiles  = [path.profiles[:, j] for j in 1:n_periods]

        # Uniform vertical step: 85% of the max profile height so ridges overlap
        # slightly, giving the "stacked" joyplot effect without obscuring each other.
        max_y = maximum(maximum(pr) for pr in profiles)
        step  = max_y * 0.85

        # Light gray (early periods) → dark gray (late periods)
        # gray_value runs from 0.82 (light) down to 0.18 (near-black)
        gray_values  = range(0.82, 0.18, length=n_periods)
        fill_colors  = [RGB(g, g, g) for g in gray_values]

        # Y-axis tick positions = each ridge's baseline; labels = period numbers.
        baselines    = [(i - 1) * step for i in 1:n_periods]
        ytick_labels = ["t = $t" for t in periods_resolved]

        title_str = isnothing(y_value) ?
            "Distribution over $(dimension)  [$(n_periods) periods]" :
            "$(y_value) by $(dimension)  [$(n_periods) periods]"

        p_ridge = plot(;
            title         = title_str,
            xlabel        = xlabel_str,
            ylabel        = "",
            yticks        = (baselines, ytick_labels),
            framestyle    = :box,
            legend        = false,
            size          = (700, max(350, 280 + 28 * n_periods)),
            titlefontsize = 11,
            tickfontsize  = 7,
            labelfontsize = 9,
            grid          = false,
            left_margin   = 10Plots.mm)

        # periods[1] at the bottom, periods[end] at the top
        for (i, t) in enumerate(periods_resolved)
            baseline = baselines[i]
            y_off    = profiles[i] .+ baseline
            plot!(p_ridge, x_grid, y_off;
                  fillrange = baseline,
                  fillalpha = 0.60,
                  fillcolor = fill_colors[i],
                  linecolor = :black,
                  linewidth = 1.0,
                  label     = "")
        end

        p_ridge
    end

    isnothing(save_path) || savefig(p, save_path)
    return p
end


# ─────────────────────────────────────────────────────────────────────────────
# The steady state: values, distribution, policies, Lorenz curves
# ─────────────────────────────────────────────────────────────────────────────
#
# Three figures and their data twins, one table (2026-11-22, the Results tab
# redesign):
#
#   steady_state_values(ss; steady_state)                      → DataFrame
#   ss_distribution / plot_ss_distribution(ss; dimension, y_value, split_by,
#                                          steady_state, …)    → shares of agents or of a total
#   ss_policies / plot_ss_policies(ss; dimension, y_values, split_by,
#                                  steady_state, …)            → the policies' values
#   ss_lorenz / plot_ss_lorenz(ss; y_values, steady_state)     → Lorenz curves, Gini, top shares
#
# `ss` is a SolvedModel or a SteadyStateResult; `steady_state` is :initial,
# :ending or :both (the twins then return `(initial = …, ending = …)`). An
# agent without a grid (TANK's household) works too: its types are point
# masses, rebuilt from the per-type copies of its variables and the record the
# parser keeps (`GridlessAgent`).

const _SS_CHOICES = (:initial, :ending, :both)

function _ss_list(steady_state::Symbol)
    steady_state ∈ _SS_CHOICES || helix_error(:HX_RES_WHICH_ARG; got = steady_state)
    return steady_state === :both ? [:initial, :ending] : [steady_state]
end
_ss_pack(steady_state::Symbol, res) =
    steady_state === :both ? (initial = res[1], ending = res[2]) : res[1]

"""
    _explorer_ss(src, steady_state::Symbol) -> SteadyState

Resolves the `SteadyState` object (policies, Λ, D) for the steady-state
views from either entry point: a `SteadyStateResult` (step-by-step API) or a
`SolvedModel`. Both hold it as `initial` and `ending`.
"""
_explorer_ss(src::SteadyStateResult, steady_state::Symbol) =
    steady_state === :initial ? src.initial : src.ending
_explorer_ss(src::SolvedModel, steady_state::Symbol) =
    getproperty(src.steady_states, steady_state)

# Every value of one steady state.
_ss_values(src::SolvedModel, w::Symbol) = NamedTuple(getproperty(src.steady_states, w).vars)
_ss_values(src::SteadyStateResult, w::Symbol) = NamedTuple(_explorer_ss(src, w).vars)

# ── Agents without a grid ────────────────────────────────────────────────────
_gl_agents(model) = model.record.gridless
function _gl_agent_for(model, name::Symbol)
    for ag in _gl_agents(model)
        (name in ag.states || haskey(ag.attrs, name) || name in ag.policies) && return ag
    end
    return nothing
end
_gl_copy(name::Symbol, label::AbstractString) = Symbol(name, "__", label)
# The value of `d` for each type: a copy of a variable (a state or a policy), or
# the attribute of an exogenous dimension.
function _gl_coord(ag::GridlessAgent, vals, d::Symbol)
    haskey(ag.attrs, d) && return ag.attrs[d]
    return Float64[Float64(vals[_gl_copy(d, ℓ)]) for ℓ in ag.labels]
end
function _gl_check(ag::GridlessAgent, role::Symbol, name::Symbol)
    ok = role === :dimension ? (name in ag.states || haskey(ag.attrs, name)) :
         role === :split_by  ? haskey(ag.attrs, name) : name in ag.policies
    ok && return
    role === :policy &&
        helix_error(:HX_RES_POLICY_NOTFOUND; name, where = :steady_state,
                    available = join(ag.policies, ", "))
    avail = role === :dimension ? vcat(ag.states, collect(keys(ag.attrs))) : collect(keys(ag.attrs))
    helix_error(:HX_RES_DIM_NOTFOUND; role, dim = name, available = join(avail, ", "))
end
# Sums `f(k)` over the types k that sit at each value of `dimension` (and in
# each group of `split_by`): the point masses of an agent without a grid.
# −0.0 and 0.0 are one value: `unique` and `searchsortedfirst` tell them apart,
# so a type at −0.0 (the bonds of a TANK saver) would be a second point at zero.
_gl_one_zero(v) = iszero(v) ? zero(v) : v

function _gl_profile(ag::GridlessAgent, vals, dimension::Symbol, split_by, f)
    xk = _gl_one_zero.(_gl_coord(ag, vals, dimension))
    x  = sort(unique(xk))
    at(k) = searchsortedfirst(x, xk[k])
    if split_by === nothing
        y = zeros(length(x))
        for k in eachindex(xk); y[at(k)] += f(k); end
        return x, y, nothing, nothing
    end
    sk = _gl_one_zero.(_gl_coord(ag, vals, split_by))
    sv = unique(sk)
    M  = zeros(length(x), length(sv))
    for k in eachindex(xk); M[at(k), findfirst(==(sk[k]), sv)] += f(k); end
    labels = ["$(split_by) = $(_label_value(v)) (" *
              join((ag.labels[k] for k in eachindex(sk) if sk[k] == v), ", ") * ")" for v in sv]
    return x, M, sv, labels
end

# A grid value in a label: three significant digits, and no ".0" on a whole number.
_label_value(v::Real) = (r = round(v; sigdigits = 3); isinteger(r) ? string(Int(r)) : string(r))
_split_labels(split_by, vals) =
    vals === nothing ? nothing : ["$(split_by) = $(_label_value(v))" for v in vals]

function _dim_check(model, dimension::Symbol, split_by)
    het = model.heterogeneity
    if haskey(het, dimension)
        if split_by !== nothing
            split_by === dimension &&
                helix_error(:HX_RES_SPLIT_SAME; split = split_by, dim = dimension)
            haskey(het, split_by) ||
                helix_error(:HX_RES_DIM_NOTFOUND; role = :split_by, dim = split_by,
                            available = join(collect(keys(het)), ", "))
        end
        return nothing
    end
    ag = _gl_agent_for(model, dimension)
    if ag === nothing
        avail = vcat(collect(keys(het)),
                     [n for a in _gl_agents(model) for n in vcat(a.states, collect(keys(a.attrs)))])
        helix_error(:HX_RES_DIM_NOTFOUND; role = :dimension, dim = dimension,
                    available = join(avail, ", "))
    end
    _gl_check(ag, :dimension, dimension)
    if split_by !== nothing
        split_by === dimension &&
            helix_error(:HX_RES_SPLIT_SAME; split = split_by, dim = dimension)
        _gl_check(ag, :split_by, split_by)
    end
    return ag
end

"""
    _ss_profiles(D, policies, het;
                 dimension, y_value, split_by, weighted)
        -> Union{Vector{Float64}, Matrix{Float64}}

Core computation for the steady-state figures of an agent on a grid. Operates
directly on a flat distribution vector `D` and a NamedTuple of policy matrices
(the fields of a `SteadyState`), so it is independent of any transition solve.

Returns a `Vector` (length `het[dimension].n`) when `split_by === nothing`,
otherwise a `Matrix` of size `(het[dimension].n, het[split_by].n)` — one
column per state of the split dimension.

Semantics per (`y_value`, `weighted`):
- `y_value = nothing`            → probability mass (marginal, or joint with split).
- `y_value = :c, weighted=true`  → distribution-weighted policy `Σ D .* c`.
- `y_value = :c, weighted=false` → conditional-mean policy level
  `Σ(D .* c) ./ Σ(D)` over the collapsed dimensions (zero-mass cells → NaN,
  which Plots renders as gaps).
"""
function _ss_profiles(D::Vector{Float64}, policies::NamedTuple, het;
                      dimension::Symbol,
                      y_value::Union{Symbol,Nothing},
                      split_by::Union{Symbol,Nothing},
                      weighted::Bool)
    dim_keys  = collect(keys(het))
    dim_sizes = Tuple(het[k].n for k in dim_keys)

    dim_idx = findfirst(==(dimension), dim_keys)
    isnothing(dim_idx) &&
        helix_error(:HX_RES_DIM_NOTFOUND; role = :dimension, dim = dimension,
                    available = join(dim_keys, ", "))

    split_idx = nothing
    if !isnothing(split_by)
        split_by === dimension &&
            helix_error(:HX_RES_SPLIT_SAME; split = split_by, dim = dimension)
        split_idx = findfirst(==(split_by), dim_keys)
        isnothing(split_idx) &&
            helix_error(:HX_RES_DIM_NOTFOUND; role = :split_by, dim = split_by,
                        available = join(dim_keys, ", "))
    end

    keep       = isnothing(split_idx) ? (dim_idx,) : (dim_idx, split_idx)
    other_dims = Tuple(i for i in 1:length(dim_sizes) if i ∉ keep)

    # Same flat-index convention as `_dist_profile`: endogenous dims fast,
    # exogenous dims slow, in declaration order.
    D_nd = reshape(D, dim_sizes...)

    collapse(A) = isempty(other_dims) ? copy(A) :
                  dropdims(sum(A; dims=other_dims), dims=other_dims)

    M = if isnothing(y_value)
        collapse(D_nd)
    else
        haskey(policies, y_value) ||
            helix_error(:HX_RES_POLICY_NOTFOUND; name = y_value, where = :steady_state,
                        available = join(collect(keys(policies)), ", "))
        policy_nd = reshape(policies[y_value], dim_sizes...)
        if weighted
            collapse(D_nd .* policy_nd)
        elseif isempty(other_dims)
            # Nothing to average over — the conditional mean is the policy
            # itself, defined on the whole grid regardless of mass.
            copy(policy_nd)
        else
            num  = collapse(D_nd .* policy_nd)
            mass = collapse(D_nd)
            ifelse.(mass .> 0, num ./ mass, NaN)
        end
    end

    # Orient split results as (n_dimension, n_split): dropdims preserves the
    # original axis order, so transpose when the split axis comes first.
    if !isnothing(split_idx) && split_idx < dim_idx
        M = permutedims(M)
    end
    return M
end

# The policies of the agent: on a grid, every stored policy on the full state
# space; without a grid, the agent's own policies.
function _ss_policy_names(ss, w::Symbol)
    model = ss.model
    if !isempty(model.heterogeneity)
        st = _explorer_ss(ss, w)
        return Symbol[k for (k, p) in pairs(st.policies)
                      if !startswith(String(k), "_") && length(p) == length(st.D)]
    end
    ags = _gl_agents(model)
    return isempty(ags) ? Symbol[] : copy(ags[1].policies)
end

function _ss_profile_one(ss, w::Symbol; dimension::Symbol, y_value, split_by, weighted::Bool)
    model = ss.model
    ag = _dim_check(model, dimension, split_by)
    if ag === nothing
        sstate = _explorer_ss(ss, w)
        isempty(sstate.D) &&
            helix_error(:HX_RES_SS_DEGRADED; which = w, lacks = :distribution)
        het = model.heterogeneity
        M = _ss_profiles(sstate.D, sstate.policies, het; dimension, y_value, split_by, weighted)
        sv = split_by === nothing ? nothing : collect(Float64, het[split_by].grid)
        return (x = collect(Float64, het[dimension].grid), y = M, dimension = dimension,
                split_values = sv, split_labels = _split_labels(split_by, sv),
                steady_state = w, gridless = false)
    end
    vals = _ss_values(ss, w)
    y_value === nothing || _gl_check(ag, :policy, y_value)
    pv = y_value === nothing ? nothing : _gl_coord(ag, vals, y_value)
    f  = y_value === nothing ? (k -> ag.weights[k]) : (k -> ag.weights[k] * pv[k])
    x, M, sv, labels = _gl_profile(ag, vals, dimension, split_by, f)
    if y_value !== nothing && !weighted
        # The conditional mean: the weighted average over the types at each point.
        _, mass, _, _ = _gl_profile(ag, vals, dimension, split_by, k -> ag.weights[k])
        M = ifelse.(mass .> 0, M ./ mass, NaN)
    end
    return (x = x, y = M, dimension = dimension, split_values = sv, split_labels = labels,
            steady_state = w, gridless = true)
end

"""
    ss_distribution(ss::Union{SteadyStateResult,SolvedModel};
                    dimension::Symbol,
                    y_value::Union{Symbol,Nothing}  = nothing,
                    split_by::Union{Symbol,Nothing} = nothing,
                    steady_state::Symbol = :initial) -> NamedTuple

The data behind [`plot_ss_distribution`](@ref): how the agents, or the total of
one policy, are spread over one dimension of the agent's state at a steady
state.

- `y_value = nothing`: the mass of agents at each grid point (summed over the
  other dimensions; sums to 1).
- `y_value = :c`: the amount of `c` held by the agents at each grid point,
  `Σ D .* c` (sums to the aggregate of `c`).
- `split_by`: one column per state of a second dimension, in place of the sum
  over it.
- `steady_state`: `:initial` (default), `:ending`, or `:both`, which returns
  `(initial = …, ending = …)`.

Returns `(x, y, dimension, split_values, split_labels, steady_state, gridless)`:
`x` is the dimension's grid; `y` a `Vector`, or a `Matrix` with one column per
state of `split_by`. For an agent without a grid (TANK), each type is a point
mass: `x` holds the values its types take, types at the same value are one
point with their masses added, and `gridless = true`.

The web workspace's steady-state figures draw exactly this function's output.
See also [`distribution_path`](@ref) for the same profiles along the
transition path.
"""
function ss_distribution(ss::Union{SteadyStateResult,SolvedModel};
                         dimension::Symbol,
                         y_value::Union{Symbol,Nothing}  = nothing,
                         split_by::Union{Symbol,Nothing} = nothing,
                         steady_state::Symbol = :initial)
    W = _ss_list(steady_state)
    return _ss_pack(steady_state,
        [_ss_profile_one(ss, w; dimension, y_value, split_by, weighted = true) for w in W])
end

"""
    ss_policies(ss::Union{SteadyStateResult,SolvedModel};
                dimension::Symbol,
                y_values = nothing,
                split_by::Union{Symbol,Nothing} = nothing,
                steady_state::Symbol = :initial) -> NamedTuple

The data behind [`plot_ss_policies`](@ref): the value of each policy over one
dimension of the agent's state. Over the dimensions that are not shown, the
value is the average weighted by the distribution (`NaN` where no agent is);
with `split_by`, one column per state of that dimension. `y_values` is a
`Symbol` or a list of them; `nothing` (default) gives every policy.

Returns `(x, y, dimension, split_values, split_labels, steady_state, gridless)`
with `y` a NamedTuple keyed by policy. `steady_state = :both` returns
`(initial = …, ending = …)`.
"""
function ss_policies(ss::Union{SteadyStateResult,SolvedModel};
                     dimension::Symbol,
                     y_values = nothing,
                     split_by::Union{Symbol,Nothing} = nothing,
                     steady_state::Symbol = :initial)
    W = _ss_list(steady_state)
    res = map(W) do w
        names = y_values === nothing ? _ss_policy_names(ss, w) :
                y_values isa Symbol ? [y_values] : collect(Symbol, y_values)
        isempty(names) && helix_error(:HX_RES_EMPTY_VARLIST; what = :plot)
        profs = [_ss_profile_one(ss, w; dimension, y_value = y, split_by, weighted = false)
                 for y in names]
        p1 = profs[1]
        if p1.gridless   # the points can differ by policy only through the dimension: same x
            all(p.x == p1.x for p in profs) || error("internal: gridless policy points differ")
        end
        (x = p1.x, y = NamedTuple{Tuple(names)}(Tuple(p.y for p in profs)),
         dimension = dimension, split_values = p1.split_values,
         split_labels = p1.split_labels, steady_state = w, gridless = p1.gridless)
    end
    return _ss_pack(steady_state, res)
end

# The Lorenz curve of values `x` held by population weights `w`: the ordering
# and trapezoid rule of `_weighted_gini`, kept point by point.
function _lorenz(x::AbstractVector, w::AbstractVector)
    ord   = sortperm(x)
    Wtot  = sum(w)
    total = sum(w[j] * x[j] for j in ord)
    p = Float64[0.0]; L = Float64[0.0]
    Wc = 0.0; S = 0.0
    for j in ord
        w[j] == 0 && continue
        Wc += w[j]; S += w[j] * x[j]
        push!(p, Wc / Wtot); push!(L, S / total)
    end
    G = 1.0
    for i in 2:length(p)
        G -= (p[i] - p[i-1]) * (L[i] + L[i-1])
    end
    # L at a population share q: linear inside a cell (everyone in one cell
    # holds the same value), so the shares are exact.
    Lat(q) = begin
        i = searchsortedfirst(p, q)
        i <= 1 && return L[1]
        i > length(p) && return L[end]
        p[i] == p[i-1] ? L[i] : L[i-1] + (L[i] - L[i-1]) * (q - p[i-1]) / (p[i] - p[i-1])
    end
    held = [x[j] for j in eachindex(x) if w[j] > 0]
    lo, hi = isempty(held) ? (0.0, 0.0) : extrema(held)
    return (p = p, L = L,
            gini     = total > 0 ? G : NaN,
            mean     = total / Wtot,
            bottom50 = Lat(0.5), top10 = 1 - Lat(0.9), top1 = 1 - Lat(0.99),
            share_negative = sum((w[j] for j in eachindex(x) if x[j] < 0); init = 0.0) / Wtot,
            share_zero     = sum((w[j] for j in eachindex(x) if x[j] == 0); init = 0.0) / Wtot,
            constant = hi - lo <= 1e-12 * max(1.0, abs(hi)))
end

"""
    ss_lorenz(ss::Union{SteadyStateResult,SolvedModel};
              y_values = nothing,
              steady_state::Symbol = :initial) -> NamedTuple

The data behind [`plot_ss_lorenz`](@ref): for each policy (`y_values`, default
every policy), the Lorenz curve over the whole population at a steady state —
the agents ranked by the policy, from the lowest value — with its Gini
coefficient and the shares held by the bottom 50%, the top 10%, and the top 1%.

Each entry is `(p, L, gini, mean, bottom50, top10, top1, share_negative,
share_zero, constant)`: `p` the cumulative share of the population, `L` the
cumulative share of the total. Negative values (borrowing) are kept as they
are, so `L` can dip below zero and the Gini exceed 1 (see
[`_weighted_gini`](@ref)). `constant` is true when every agent holds the same
value. `steady_state = :both` returns `(initial = …, ending = …)`.

Works after a perturbation solve too: it reads only the steady state.
"""
function ss_lorenz(ss::Union{SteadyStateResult,SolvedModel};
                   y_values = nothing,
                   steady_state::Symbol = :initial)
    W = _ss_list(steady_state)
    model = ss.model
    res = map(W) do w
        names = y_values === nothing ? _ss_policy_names(ss, w) :
                y_values isa Symbol ? [y_values] : collect(Symbol, y_values)
        isempty(names) && helix_error(:HX_RES_EMPTY_VARLIST; what = :plot)
        curves = if !isempty(model.heterogeneity)
            st = _explorer_ss(ss, w)
            isempty(st.D) && helix_error(:HX_RES_SS_DEGRADED; which = w, lacks = :distribution)
            map(names) do y
                haskey(st.policies, y) ||
                    helix_error(:HX_RES_POLICY_NOTFOUND; name = y, where = :steady_state,
                                available = join(_ss_policy_names(ss, w), ", "))
                _lorenz(vec(st.policies[y]), st.D)
            end
        else
            ags = _gl_agents(model)
            isempty(ags) && helix_error(:HX_RES_SS_DEGRADED; which = w, lacks = :distribution)
            ag, vals = ags[1], _ss_values(ss, w)
            map(names) do y
                _gl_check(ag, :policy, y)
                _lorenz(_gl_coord(ag, vals, y), ag.weights)
            end
        end
        NamedTuple{Tuple(names)}(Tuple(curves))
    end
    return _ss_pack(steady_state, res)
end

"""
    steady_state_values(ss::Union{SolvedModel,SteadyStateResult};
                        steady_state::Symbol = :initial) -> DataFrame

The steady-state values table: every variable of the model with its value, then
every parameter the model file gives without a number (`STEADY()`,
`STEADY(x)`, `HETERO(…)`, an expression), with what the file wrote. The
variables of an agent on a grid (its policies at each grid point) are not
listed; an agent without a grid lists the copy of each variable for each type.

Columns: `name`, `description`, `group` (the agent or market that determines
the variable, `"Exogenous variables"`, `"Parameters"`), `kind` (`:variable` or
`:parameter`), `type` (the agent's type for a per-type copy, else `""`),
`written` (a parameter's text in the file), `fixed` (`:none`, `:initial`,
`:ending`, or `:both`: the steady states whose `fixed:` list holds it), then

- `steady_state = :initial` or `:ending`: `value`;
- `steady_state = :both`: `initial`, `ending`, `change`, and `unit` — the change
  in percent of the initial value, or in percentage points (`"pp"`) for a
  variable whose initial value is 0 (below the tolerance of the steady-state
  search, `ε`) or that the file writes as `1 + x`.

The parameters are found in the initial steady state and held in the ending
one, so their change is 0.
"""
function steady_state_values(ss::Union{SolvedModel,SteadyStateResult};
                             steady_state::Symbol = :initial)
    W     = _ss_list(steady_state)
    both  = steady_state === :both
    model = ss.model
    rec   = model.record
    vals  = Dict(w => _ss_values(ss, w) for w in W)
    first_vals = vals[W[1]]

    # Per-type copies of a gridless agent's variables: name → (agent, base, label).
    typed = Dict{Symbol, Tuple{String, Symbol, String}}()
    for ag in rec.gridless, ℓ in ag.labels
        sfx = "__" * ℓ
        for k in keys(first_vals)
            s = String(k)
            endswith(s, sfx) && (typed[k] = (ag.name, Symbol(chop(s; tail = length(sfx))), ℓ))
        end
    end

    hidden = (:heterogeneous, :heterogeneous_policy)
    names = Symbol[]
    for k in keys(first_vals)
        startswith(String(k), "_") && continue
        haskey(model.variables, k) && model.variables[k].var_type in hidden && continue
        push!(names, k)
    end
    base(k)  = haskey(typed, k) ? typed[k][2] : k
    group(k) = haskey(typed, k) ? typed[k][1] : get(rec.owner, k, "")
    # Groups in the order of the file: agents by their first name, then the
    # markets, the exogenous variables, and what has no owner.
    pos(k) = (i = findfirst(==(base(k)), rec.order); i === nothing ? typemax(Int) ÷ 2 : i)
    grank(g) = g == "Markets" ? 10^7 : g == "Exogenous variables" ? 2 * 10^7 :
               g == "" ? 3 * 10^7 : minimum(pos(k) for k in names if group(k) == g)
    # A gridless agent's copies in the order of its types (R before K, as written).
    tpos(k) = haskey(typed, k) ?
        something(findfirst(ag -> ag.name == typed[k][1], rec.gridless) |> i -> findfirst(==(typed[k][3]), rec.gridless[i].labels), 0) : 0
    sort!(names; by = k -> (grank(group(k)), pos(k), tpos(k)))

    fixed_of(k) = (i = base(k) in rec.fixed_initial || k in rec.fixed_initial;
                   e = base(k) in (isempty(rec.fixed_ending) ? rec.fixed_initial : rec.fixed_ending) ||
                       k in rec.fixed_ending;
                   i && e ? :both : i ? :initial : e ? :ending : :none)
    desc(k) = haskey(typed, k) ? get(rec.description, base(k), "") :
              haskey(model.variables, k) ? model.variables[k].description :
              get(rec.description, k, "")
    # Zero to the accuracy of the steady-state search: a value below its
    # tolerance (ε, 1e-8 in the tutorials) is a numerical zero — inflation at
    # 1.3e-11 in the two-asset tutorial — and a percent change from it means
    # nothing, so it is read in percentage points.
    ztol = max(1e-12, Float64(model.compspec.ε))
    pp(k, v0) = abs(v0) < ztol || base(k) in rec.one_plus

    n_rows = length(names) + length(rec.params)
    col_name = Symbol[]; col_desc = String[]; col_group = String[]; col_kind = Symbol[]
    col_type = String[]; col_written = String[]; col_fixed = Symbol[]
    v_a = Union{Float64,Missing}[]; v_b = Union{Float64,Missing}[]
    v_c = Union{Float64,Missing}[]; col_unit = String[]
    num(x) = x === nothing ? missing : Float64(x)
    for k in names
        push!(col_name, k); push!(col_desc, desc(k))
        push!(col_group, group(k) == "" ? "Other variables" : group(k))
        push!(col_kind, :variable); push!(col_type, haskey(typed, k) ? typed[k][3] : "")
        push!(col_written, ""); push!(col_fixed, fixed_of(k))
        if both
            v0 = num(get(vals[:initial], k, nothing)); v1 = num(get(vals[:ending], k, nothing))
            unit = !ismissing(v0) && pp(k, v0) ? "pp" : "%"
            ch = ismissing(v0) || ismissing(v1) ? missing :
                 unit == "pp" ? 100 * (v1 - v0) : 100 * (v1 - v0) / abs(v0)
            push!(v_a, v0); push!(v_b, v1); push!(v_c, ch); push!(col_unit, unit)
        else
            push!(v_a, num(get(vals[W[1]], k, nothing)))
        end
    end
    for p in rec.params
        v = haskey(model.params, p.name) ? Float64(model.params[p.name]) : missing
        push!(col_name, p.name); push!(col_desc, p.description); push!(col_group, "Parameters")
        push!(col_kind, :parameter); push!(col_type, ""); push!(col_written, p.written)
        push!(col_fixed, :none)
        if both
            push!(v_a, v); push!(v_b, v); push!(v_c, 0.0)
            push!(col_unit, !ismissing(v) && abs(v) < ztol ? "pp" : "%")
        else
            push!(v_a, v)
        end
    end
    df = DataFrame(name = col_name, description = col_desc, group = col_group,
                   kind = col_kind, type = col_type, written = col_written, fixed = col_fixed)
    if both
        df.initial = v_a; df.ending = v_b; df.change = v_c; df.unit = col_unit
    else
        df.value = v_a
    end
    @assert nrow(df) == n_rows
    return df
end


# ── The figures ──────────────────────────────────────────────────────────────

const _SS_SERIES = ("#8c2f28", "#1f6f9a", "#a8781a", "#3a352e")
const _SS_RAMP   = ("#d98a5c", "#8c2f28", "#2b0d0a")
_hexrgb(h) = RGB(parse(Int, h[2:3]; base = 16) / 255, parse(Int, h[4:5]; base = 16) / 255,
                 parse(Int, h[6:7]; base = 16) / 255)
# Light to dark, in the order of the grid (the site's ramp; linear in RGB here).
function _ss_ramp(j::Int, n::Int)
    n <= 1 && return _hexrgb(_SS_RAMP[2])
    u = (j - 1) / (n - 1) * 2; k = min(1, floor(Int, u)); f = u - k
    a, b = _hexrgb(_SS_RAMP[k+1]), _hexrgb(_SS_RAMP[k+2])
    return RGB(a.r + (b.r - a.r) * f, a.g + (b.g - a.g) * f, a.b + (b.b - a.b) * f)
end
# The initial steady state as a pale band, the ending one dashed on top.
_ss_style(w::Symbol, both::Bool) =
    !both ? (linewidth = 2, linealpha = 1.0, linestyle = :solid) :
    w === :initial ? (linewidth = 5, linealpha = 0.32, linestyle = :solid) :
                     (linewidth = 2, linealpha = 1.0, linestyle = :dash)
# The key: each group once (from the first steady state shown), then the two
# steady states as gray entries.
_ss_glabel(pr, j, split_by, w, W) = split_by === nothing || w !== W[1] ? "" : pr.split_labels[j]
function _ss_style_key!(p, both::Bool)
    both || return p
    for w in (:initial, :ending)
        plot!(p, [NaN], [NaN]; color = :gray, label = String(w), _ss_style(w, true)...)
    end
    return p
end

function _ss_plot_arg(name::Symbol, got, allowed::AbstractString)
    helix_error(:HX_RES_PLOT_ARG; arg = name, got = repr(got), allowed)
end

# The last grid point shown: where 99.9% of the agents are (over the steady
# states shown), or the whole grid.
function _ss_xend(ss, dimension::Symbol, W, xrange::Symbol)
    xrange ∈ (:grid, :support) || _ss_plot_arg(:xrange, xrange, ":grid or :support")
    mass = [_ss_profile_one(ss, w; dimension, y_value = nothing, split_by = nothing,
                            weighted = true) for w in W]
    n = length(mass[1].x)
    xrange === :grid && return n
    iend = 1
    for m in mass
        c = cumsum(m.y) ./ sum(m.y)
        iend = max(iend, something(findfirst(>=(0.999), c), n))
    end
    return min(n, iend + 1)
end

# Mass at grid points as shares in even bins: each grid point's mass is spread
# over its cell (half-way to its neighbours).
function _ss_bins(x::AbstractVector, y::AbstractVector, iend::Int, nb::Int)
    x0, x1 = x[1], x[iend]; wd = (x1 - x0) / nb
    v = zeros(nb)
    for i in 1:iend
        lo = i == 1 ? x[1] : (x[i-1] + x[i]) / 2
        hi = i == length(x) ? x[i] : min(x1, (x[i] + x[i+1]) / 2)
        if hi <= lo
            v[clamp(floor(Int, (x[i] - x0) / wd) + 1, 1, nb)] += y[i]; continue
        end
        for b in max(1, floor(Int, (lo - x0) / wd) + 1):nb
            a = max(lo, x0 + (b - 1) * wd); c = min(hi, x0 + b * wd)
            c > a && (v[b] += y[i] * (c - a) / (hi - lo))
            x0 + b * wd >= hi && break
        end
    end
    return range(x0; step = wd, length = nb + 1), v
end

"""
    plot_ss_distribution(ss::Union{SteadyStateResult,SolvedModel};
                         dimension::Symbol,
                         y_value::Union{Symbol,Nothing}  = nothing,
                         split_by::Union{Symbol,Nothing} = nothing,
                         steady_state::Symbol = :initial,
                         bins::Union{Int,Nothing} = nothing,
                         cumulative::Bool = false,
                         xrange::Symbol = :grid,
                         save_path::Union{String,Nothing} = nothing) -> Plots.Plot

The distribution of the agents, or of the total of one policy, over one
dimension of the agent's state at a steady state, as shares.

- `y_value = nothing` (default): the share of agents; `y_value = :c`: the share
  of total `c` held at each point.
- `split_by`: one curve per state of a second dimension; each curve is the
  share within its group.
- `steady_state`: `:initial` (default), `:ending`, or `:both` (the initial one
  as a pale band or filled bars, the ending one dashed).
- `bins = 40`: a histogram on 40 even bins. `cumulative = true`: the share at or
  below each value. Neither: the mass at each grid point.
- `xrange = :support`: the axis ends where 99.9% of the agents are; `:grid`
  (default) shows the whole grid.

The data are [`ss_distribution`](@ref)'s.

## Examples

```julia
plot_ss_distribution(ss; dimension = :a, bins = 40, xrange = :support)
plot_ss_distribution(ss; dimension = :a, y_value = :c, cumulative = true)
plot_ss_distribution(ss; dimension = :a, split_by = :e, steady_state = :both, bins = 30)
```
"""
function plot_ss_distribution(ss::Union{SteadyStateResult,SolvedModel};
                              dimension::Symbol,
                              y_value::Union{Symbol,Nothing}  = nothing,
                              split_by::Union{Symbol,Nothing} = nothing,
                              steady_state::Symbol = :initial,
                              bins::Union{Int,Nothing} = nothing,
                              cumulative::Bool = false,
                              xrange::Symbol = :grid,
                              save_path::Union{String,Nothing} = nothing)
    W = _ss_list(steady_state); both = length(W) == 2
    bins === nothing || bins >= 1 || _ss_plot_arg(:bins, bins, "a positive integer or nothing")
    bins !== nothing && cumulative &&
        _ss_plot_arg(:cumulative, cumulative, "false when bins is given (a histogram or a cumulative curve, not both)")
    profs = [_ss_profile_one(ss, w; dimension, y_value, split_by, weighted = true) for w in W]
    gridless = profs[1].gridless
    bins !== nothing && gridless &&
        _ss_plot_arg(:bins, bins, "nothing for an agent without a grid (its types are points)")
    iend = gridless ? typemax(Int) : _ss_xend(ss, dimension, W, xrange)

    what = y_value === nothing ? "agents" : "total $(y_value)"
    p = plot(; xlabel = String(dimension), framestyle = :box, grid = false,
             legend = split_by === nothing && !both ? false : :outertopright,
             titlefontsize = 11, tickfontsize = 8, labelfontsize = 9, size = (760, 400),
             title = "Distribution of $(what) over $(dimension)",
             ylabel = cumulative ? "share at or below" : "share of $(what)")
    for pr in profs
        w = pr.steady_state
        M = pr.y isa AbstractMatrix ? pr.y : reshape(pr.y, :, 1)
        n = min(iend, size(M, 1)); x = pr.x[1:n]
        for j in axes(M, 2)
            col = split_by === nothing ? _hexrgb(_SS_SERIES[1]) : _ss_ramp(j, size(M, 2))
            lab = _ss_glabel(pr, j, split_by, w, W)
            tot = sum(view(M, :, j)); tot == 0 && continue
            y = view(M, 1:n, j) ./ tot
            st = _ss_style(w, both)
            if cumulative
                plot!(p, x, cumsum(y); color = col, label = lab, st...,
                      seriestype = gridless ? :steppost : :path)
            elseif bins !== nothing
                edges, v = _ss_bins(x, y, n, bins)
                if !both && split_by === nothing || both && w === :initial && split_by === nothing
                    bar!(p, (edges[1:end-1] .+ edges[2:end]) ./ 2, v; bar_width = step(edges),
                         color = col, fillalpha = both ? 0.45 : 0.75, linewidth = 0, label = lab)
                else
                    plot!(p, edges, vcat(v, v[end]); seriestype = :steppost, color = col,
                          label = lab, st...)
                end
            else
                plot!(p, x, y; seriestype = :sticks, color = col, label = lab,
                      linewidth = gridless ? 6 : 1.4, linealpha = both && w === :initial ? 0.45 : 1.0,
                      linestyle = both && w === :ending ? :dash : :solid)
            end
        end
    end
    _ss_style_key!(p, both)
    isnothing(save_path) || savefig(p, save_path)
    return p
end

"""
    plot_ss_policies(ss::Union{SteadyStateResult,SolvedModel};
                     dimension::Symbol,
                     y_values = nothing,
                     split_by::Union{Symbol,Nothing} = nothing,
                     steady_state::Symbol = :initial,
                     xrange::Symbol = :grid,
                     save_path::Union{String,Nothing} = nothing) -> Plots.Plot

The agent's policies over one dimension of its state, one panel per policy
(`y_values`, default every policy): the value of the policy, averaged over the
dimensions not shown, or one curve per state of `split_by`. `steady_state =
:both` draws the initial steady state as a pale band and the ending one dashed.
`xrange = :support` ends the axis where 99.9% of the agents are. A 45° line is
drawn in the panel of the policy that is also the dimension (savings).

The data are [`ss_policies`](@ref)'s.

## Example

```julia
plot_ss_policies(ss; dimension = :a, y_values = [:c, :a], split_by = :e)
```
"""
function plot_ss_policies(ss::Union{SteadyStateResult,SolvedModel};
                          dimension::Symbol,
                          y_values = nothing,
                          split_by::Union{Symbol,Nothing} = nothing,
                          steady_state::Symbol = :initial,
                          xrange::Symbol = :grid,
                          save_path::Union{String,Nothing} = nothing)
    W = _ss_list(steady_state); both = length(W) == 2
    profs = [ss_policies(ss; dimension, y_values, split_by, steady_state = w) for w in W]
    gridless = profs[1].gridless
    iend = gridless ? typemax(Int) : _ss_xend(ss, dimension, W, xrange)
    names = collect(keys(profs[1].y))
    panels = map(enumerate(names)) do (iy, y)
        p = plot(; title = "$(y) — $(_ss_desc(ss.model, y))", xlabel = String(dimension),
                 framestyle = :box, grid = false, titlefontsize = 10, tickfontsize = 8,
                 labelfontsize = 9,
                 legend = (split_by === nothing && !both) || iy > 1 ? false : :best)
        for pr in profs
            w = pr.steady_state
            M = pr.y[y] isa AbstractMatrix ? pr.y[y] : reshape(pr.y[y], :, 1)
            n = min(iend, size(M, 1)); x = pr.x[1:n]
            for j in axes(M, 2)
                col = split_by === nothing ? _hexrgb(_SS_SERIES[1]) : _ss_ramp(j, size(M, 2))
                lab = _ss_glabel(pr, j, split_by, w, W)
                if gridless
                    scatter!(p, x, M[1:n, j]; color = col, label = lab, markersize = 6,
                             markerstrokewidth = 0, markeralpha = both && w === :initial ? 0.45 : 1.0)
                else
                    plot!(p, x, M[1:n, j]; color = col, label = lab, _ss_style(w, both)...)
                end
            end
        end
        if y === dimension && !gridless
            x = profs[1].x[1:min(iend, length(profs[1].x))]
            plot!(p, x, x; color = :gray, linestyle = :dot, label = "45° line")
        end
        iy == 1 && _ss_style_key!(p, both)
        p
    end
    p = plot(panels...; layout = length(panels), size = (760, 320 * cld(length(panels), 2)))
    isnothing(save_path) || savefig(p, save_path)
    return p
end

_ss_desc(model, y::Symbol) =
    haskey(model.variables, y) && !isempty(model.variables[y].description) ?
        model.variables[y].description : get(model.record.description, y, String(y))

"""
    plot_ss_lorenz(ss::Union{SteadyStateResult,SolvedModel};
                   y_values = nothing,
                   steady_state::Symbol = :initial,
                   save_path::Union{String,Nothing} = nothing) -> Plots.Plot

Lorenz curves of the agent's policies over the whole population at a steady
state: the agents ranked by each policy, from the lowest value, against the
share of the total they hold. The legend gives each Gini coefficient. With
`steady_state = :both`, the initial steady state is a pale band and the ending
one dashed. The data are [`ss_lorenz`](@ref)'s.

## Example

```julia
plot_ss_lorenz(ss; y_values = [:c, :a])
```
"""
function plot_ss_lorenz(ss::Union{SteadyStateResult,SolvedModel};
                        y_values = nothing,
                        steady_state::Symbol = :initial,
                        save_path::Union{String,Nothing} = nothing)
    W = _ss_list(steady_state); both = length(W) == 2
    res = [ss_lorenz(ss; y_values, steady_state = w) for w in W]
    p = plot([0, 1], [0, 1]; color = :gray, linestyle = :dot, label = "equal shares",
             xlabel = "share of the population, from the lowest value",
             ylabel = "share of the total", title = "Lorenz curves", framestyle = :box,
             grid = false, legend = :topleft, size = (560, 520), titlefontsize = 11,
             tickfontsize = 8, labelfontsize = 9)
    for (i, y) in enumerate(keys(res[1])), (k, r) in enumerate(res)
        c = r[y]
        g = isnan(c.gini) ? "—" : string(round(c.gini; digits = 3))
        plot!(p, c.p, c.L; color = _hexrgb(_SS_SERIES[mod1(i, length(_SS_SERIES))]),
              label = k == 1 ? "$(y), Gini $(g)" * (both ? " (initial)" : "") : "",
              _ss_style(W[k], both)...)
    end
    _ss_style_key!(p, both)
    isnothing(save_path) || savefig(p, save_path)
    return p
end


# ─────────────────────────────────────────────────────────────────────────────
# ss_policy_jacobian / plot_ss_policy_jacobian — MPC/MPS explorer
# ─────────────────────────────────────────────────────────────────────────────

"""
    ss_policy_jacobian(ss::Union{SteadyStateResult,SolvedModel};
                       input::Symbol,
                       t_shock::Int = 1) -> NamedTuple

Per-grid-cell policy derivatives at the steady state: for every household
policy `p` and every period `t`, the derivative matrix

    d p_t[grid cell] / d input_{t_shock}

computed with one ForwardDiff-dual sweep through `BackwardIteration` at the
(ending) steady state — the same per-grid-cell object the fake-news Jacobian
(`JBI`) materializes internally but does not retain.

`input` must be an *endogenous aggregate* variable (an input the household
block sees, e.g. `:r`, `:w`, `:Div`, `:Tax` in the one-asset model). The
perturbation is a unit change of that variable in period `t_shock` only.

Returns a NamedTuple keyed by policy name; each entry is a `Vector` of length
`T-1` whose element `t` is a matrix shaped like the SS policy (grid cells ×
exogenous states). By backward induction, entries with `t > t_shock` are zero
(the shock is in their past); `t = t_shock` is the impact response — e.g. for
`input=:Div`, `result.c[t_shock]` is a grid-level marginal propensity to
consume out of dividend income, and `result.a[t_shock]` the corresponding
propensity to save.

The sweep costs roughly one backward pass (seconds); reuse the returned object
across multiple plots.
"""
function ss_policy_jacobian(ss::Union{SteadyStateResult,SolvedModel};
                            input::Symbol,
                            t_shock::Int = 1)
    model = ss.model
    is_rank(model) && helix_error(:HX_RES_RANK_MODEL)
    sstate = _explorer_ss(ss, :ending)
    isempty(sstate.policies) &&
        helix_error(:HX_RES_SS_DEGRADED; which = :ending, lacks = :policies)

    T          = model.compspec.T
    endog_keys = vars_of_type(model, :endogenous)
    exog_keys  = vars_of_type(model, :exogenous)
    n_endog    = length(endog_keys)

    1 <= t_shock <= T - 1 ||
        helix_error(:HX_RES_PERIOD_RANGE; arg = :t_shock, tmax = T - 1, got = t_shock)
    j = findfirst(==(input), collect(endog_keys))
    isnothing(j) &&
        helix_error(:HX_RES_JAC_INPUT; input = input,
                    available = join(collect(endog_keys), ", "))

    # SS paths: every endogenous/exogenous variable constant at its SS value
    # (same construction as getSteadyStateJacobian).
    xVec = repeat(Float64[sstate.vars[k] for k in endog_keys], T - 1)
    exog_paths_ss = NamedTuple{exog_keys}(
        Tuple(fill(Float64(sstate.vars[k]), T - 1) for k in exog_keys))
    idx = (t_shock - 1) * n_endog + j

    pol_keys   = keys(sstate.policies)
    pol_shapes = [size(sstate.policies[k]) for k in pol_keys]

    # One dual sweep: g(ε) = flat policy sequences at x_ss + ε·e_idx.
    function g(ε::TT) where TT
        x_p = Vector{TT}(undef, length(xVec))
        x_p .= xVec
        x_p[idx] += ε
        seqs = BackwardIteration(x_p, exog_paths_ss, model, sstate)
        return vcat([vec(mat) for k in pol_keys for mat in seqs[k]]...)
    end
    flat = ForwardDiff.derivative(g, 0.0)

    # Unflatten: key-major, then period-major within each key.
    out = Vector{Vector{Matrix{Float64}}}(undef, length(pol_keys))
    pos = 1
    for (ki, k) in enumerate(pol_keys)
        sz    = pol_shapes[ki]
        len   = prod(sz)
        mats  = Vector{Matrix{Float64}}(undef, T - 1)
        for t in 1:T-1
            mats[t] = reshape(flat[pos:pos+len-1], sz)
            pos += len
        end
        out[ki] = mats
    end
    pos - 1 == length(flat) ||
        error("internal error: policy-sequence layout mismatch " *
              "($(pos-1) ≠ $(length(flat))).")
    return NamedTuple{pol_keys}(Tuple(out))
end


# One curve per value of `split_by`, in the colours of the steady-state
# figures (`_ss_ramp`), for `plot_ss_policy_jacobian`.
function _plot_split_curves(x_grid, M::AbstractMatrix, split_grid, split_by::Symbol;
                            style...)
    n_split = size(M, 2)
    p = plot(; legend = :topright, style...)
    for j in 1:n_split
        plot!(p, x_grid, M[:, j];
              label = "$(split_by) = $(round(split_grid[j]; sigdigits = 3))",
              linewidth = 2, linecolor = _ss_ramp(j, n_split))
    end
    return p
end

"""
    plot_ss_policy_jacobian(ss::Union{SteadyStateResult,SolvedModel};
                            input::Symbol,
                            policy::Symbol = :c,
                            dimension::Symbol,
                            split_by::Union{Symbol,Nothing} = nothing,
                            t_shock::Int = 1,
                            t_response::Int = t_shock,
                            jac::Union{NamedTuple,Nothing} = nothing,
                            save_path::Union{String,Nothing} = nothing)
        -> Plots.Plot

Steady-state Jacobian explorer: plots the grid-level derivative of a household
policy with respect to a one-period aggregate input change — e.g. marginal
propensities to consume (`policy=:c`) or save (`policy=:a`) out of `input`.

The plotted profile is the distribution-conditional mean derivative
`E_D[ d policy / d input | dimension (, split_by) ]` — a policy-level object
(not distribution-weighted mass), so curves read as "the MPC of an agent at
this grid point".

## Arguments

- `input`: endogenous aggregate to perturb (e.g. `:Div`, `:r`, `:w`, `:Tax`).
- `policy`: household policy to differentiate (default `:c`).
- `dimension` / `split_by`: as in [`plot_ss_distribution`](@ref).
- `t_shock`, `t_response`: shock and response periods (defaults: impact
  response, `t_response = t_shock = 1`). `t_response ≤ t_shock` shows
  anticipation responses.
- `jac`: pass the result of [`ss_policy_jacobian`](@ref) to reuse one dual
  sweep across several plots; when `nothing` it is computed here.

## Examples

```julia
jac = ss_policy_jacobian(ss; input=:Div)
plot_ss_policy_jacobian(ss; input=:Div, policy=:c, dimension=:a, split_by=:e, jac=jac)
plot_ss_policy_jacobian(ss; input=:Div, policy=:a, dimension=:a, split_by=:e, jac=jac)
```
"""
function plot_ss_policy_jacobian(ss::Union{SteadyStateResult,SolvedModel};
                                 input::Symbol,
                                 policy::Symbol = :c,
                                 dimension::Symbol,
                                 split_by::Union{Symbol,Nothing} = nothing,
                                 t_shock::Int = 1,
                                 t_response::Int = t_shock,
                                 jac::Union{NamedTuple,Nothing} = nothing,
                                 save_path::Union{String,Nothing} = nothing)
    jac_nt = isnothing(jac) ? ss_policy_jacobian(ss; input=input, t_shock=t_shock) : jac
    haskey(jac_nt, policy) ||
        helix_error(:HX_RES_POLICY_NOTFOUND; name = policy, where = :jacobian,
                    available = join(collect(keys(jac_nt)), ", "))
    T = ss.model.compspec.T
    1 <= t_response <= T - 1 ||
        helix_error(:HX_RES_PERIOD_RANGE; arg = :t_response, tmax = T - 1,
                    got = t_response)

    dmat   = jac_nt[policy][t_response]
    sstate = _explorer_ss(ss, :ending)
    het    = ss.model.heterogeneity
    haskey(het, dimension) ||
        helix_error(:HX_RES_DIM_NOTFOUND; role = :dimension, dim = dimension,
                    available = join(collect(keys(het)), ", "))
    x_grid = het[dimension].grid

    # Conditional-mean derivative profile: reuse the SS profile core with the
    # derivative matrix standing in for a policy, weighted=false.
    M = _ss_profiles(sstate.D, NamedTuple{(policy,)}((dmat,)), het;
                     dimension=dimension, y_value=policy,
                     split_by=split_by, weighted=false)

    dlabel    = "∂$(policy)/∂$(input)"
    title_str = "$dlabel  (shock t=$t_shock, response t=$t_response)"
    style = (xlabel = String(dimension), ylabel = dlabel, title = title_str,
             framestyle = :box, grid = false, titlefontsize = 11,
             tickfontsize = 8, labelfontsize = 9, size = (700, 380))

    p = if isnothing(split_by)
        plot(x_grid, M; legend = false, linewidth = 2, linecolor = :black, style...)
    else
        _plot_split_curves(x_grid, M, het[split_by].grid, split_by; style...)
    end

    isnothing(save_path) || savefig(p, save_path)
    return p
end


# ─────────────────────────────────────────────────────────────────────────────
# Gini coefficient over the transition path
# ─────────────────────────────────────────────────────────────────────────────

"""
    _weighted_gini(x::AbstractVector, w::AbstractVector) -> Float64

Population-weighted Gini coefficient of values `x` with weights `w`, computed
from the Lorenz curve by the trapezoid rule:

    G = 1 - Σᵢ (pᵢ - pᵢ₋₁)(Lᵢ + Lᵢ₋₁)

with `pᵢ` the cumulative population share and `Lᵢ` the cumulative value share
after sorting by `x` ascending.

## Negative values

Negative values (e.g. borrowing in a wealth distribution) are included as-is —
the standard practice for wealth data (Davies & Shorrocks; OECD wealth-
distribution guidelines): the Lorenz curve dips below zero and the resulting
"generalized" Gini is well-defined as long as the weighted mean is positive,
but is no longer bounded above by 1. No rescaling or truncation is applied, so
values slightly above 1 are meaningful, not a bug. If the weighted total is
≤ 0 the Gini is undefined and `NaN` is returned.
"""
function _weighted_gini(x::AbstractVector, w::AbstractVector)
    ord = sortperm(x)
    W     = 0.0   # cumulative population mass
    S     = 0.0   # cumulative value mass (running Σ w*x in sorted order)
    total = 0.0
    @inbounds for j in ord
        total += w[j] * x[j]
    end
    total > 0 || return NaN
    Wtot = sum(w)

    G      = 1.0
    prev_p = 0.0
    prev_L = 0.0
    @inbounds for j in ord
        W += w[j]
        S += w[j] * x[j]
        p  = W / Wtot
        L  = S / total
        G -= (p - prev_p) * (L + prev_L)
        prev_p = p
        prev_L = L
    end
    return G
end


"""
    gini_path(solved::SolvedModel, var::Symbol) -> Vector{Float64}

Cross-sectional Gini coefficient of household policy `var` (e.g. `:c`, `:a`)
at every transition period: `gini_path(solved, var)[t]` is the Gini of
`solved.policies[var][t]` under the distribution `solved.distributions[t]`
(the two are dated consistently — see the `SolvedModel` docstring). Length
`T-1`, no SS padding; period 1 is the initial-SS distribution
(`distributions[1] = ss_initial.D`) paired with the period-1 policy.

Negative policy values (e.g. borrowing) are handled as recommended for wealth
data — included as-is, so the Gini can exceed 1; see [`_weighted_gini`](@ref).

Requires a perfect-foresight solve: `solved.policies` is empty under
perturbation.
"""
function gini_path(solved::SolvedModel, var::Symbol)
    if !haskey(solved.policies, var)
        isempty(solved.policies) &&
            helix_error(:HX_RES_NO_POLICIES; caller = :gini, tail = :gini)
        helix_error(:HX_RES_POLICY_NOTFOUND; name = var, where = :transition,
                    available = join(collect(keys(solved.policies)), ", "))
    end
    pols  = solved.policies[var]
    dists = solved.distributions
    length(pols) == length(dists) ||
        helix_error(:HX_RES_GINI_LENGTH; np = length(pols), nd = length(dists))
    # vec(policy matrix) and the flat distribution share the same indexing
    # (endogenous dims fast, exogenous dims slow — see _dist_profile).
    return [_weighted_gini(vec(pols[t]), dists[t]) for t in eachindex(pols)]
end


"""
    plot_gini(solved::SolvedModel; var::Symbol = :a,
              periods = nothing,
              save_path::Union{String,Nothing} = nothing) -> Plots.Plot

Line plot of the cross-sectional Gini coefficient of household policy `var`
over the whole transition path (all `T-1` periods by default; pass an integer
`periods` to truncate). The series is computed by [`gini_path`](@ref);
negative values (e.g. negative wealth) are included as-is, following standard
practice for wealth data, so the Gini is not capped at 1.

Saves to `save_path` when given; returns the `Plots.Plot` either way.
"""
function plot_gini(solved::SolvedModel;
                   var::Symbol = :a,
                   periods = nothing,
                   save_path::Union{String,Nothing} = nothing)
    g = gini_path(solved, var)
    n_plot = isnothing(periods) ? length(g) : min(Int(periods), length(g))
    t_axis = 1:n_plot

    ttl = "Gini — $(_var_description(solved.model, var))"
    p = plot(t_axis, g[t_axis];
             title         = ttl,
             xlabel        = "Period",
             ylabel        = "Gini coefficient",
             legend        = false,
             linewidth     = 2,
             linecolor     = :black,
             framestyle    = :box,
             grid          = false,
             titlefontsize = 11,
             tickfontsize  = 8,
             labelfontsize = 9,
             size          = (700, 380))

    isnothing(save_path) || savefig(p, save_path)
    return p
end


# ─────────────────────────────────────────────────────────────────────────────
# Steady-state comparison table
# ─────────────────────────────────────────────────────────────────────────────

"""
    compare_steady_states(vars1::NamedTuple, vars2::NamedTuple;
                          labels = ("Steady State 1", "Steady State 2"),
                          variables = nothing) -> DataFrame

Core method: builds the comparison table from two NamedTuples of steady-state
values. Columns: `Variable`, `<labels[1]>`, `<labels[2]>`, `% diff`.

- `variables`: a `Symbol` or collection of `Symbol`s to display; defaults to
  all variables (union of both steady states, first-SS declaration order,
  internal `_`-prefixed names skipped unless explicitly requested).
- A variable present in only one steady state shows `missing` in the other
  column and in `% diff` (nothing to compare).
- `% diff` = `100 · (ss2 − ss1) / |ss1|`, rounded to 4 digits — the sign
  convention means positive ⇒ larger in the second steady state, also when
  the baseline value is negative (e.g. debt positions). `missing` when the
  baseline is exactly 0.

Convenience methods (provenance-aware labels):

    compare_steady_states(solved::SolvedModel; variables)          # initial vs ending
    compare_steady_states(ssr::SteadyStateResult; variables)       # initial vs ending
    compare_steady_states(ss1::SteadyState, ss2::SteadyState; labels, variables)
"""
function compare_steady_states(vars1::NamedTuple, vars2::NamedTuple;
                               labels::NTuple{2,AbstractString} =
                                   ("Steady State 1", "Steady State 2"),
                               variables = nothing)
    keys1    = collect(keys(vars1))
    all_keys = vcat(keys1, [k for k in keys(vars2) if k ∉ keys1])

    var_list = if isnothing(variables)
        [k for k in all_keys if !startswith(String(k), "_")]
    elseif variables isa Symbol
        [variables]
    else
        collect(Symbol, variables)
    end
    isempty(var_list) && helix_error(:HX_RES_EMPTY_VARLIST; what = :compare)
    for v in var_list
        v ∈ all_keys && continue
        public = sort([k for k in all_keys if !startswith(String(k), "_")])
        helix_error(:HX_RES_VAR_NOTFOUND; name = v, where = :steady_states,
                    available = join(public, ", "))
    end

    n   = length(var_list)
    v1  = Vector{Union{Float64,Missing}}(missing, n)
    v2  = Vector{Union{Float64,Missing}}(missing, n)
    pct = Vector{Union{Float64,Missing}}(missing, n)
    for (i, k) in enumerate(var_list)
        haskey(vars1, k) && (v1[i] = Float64(vars1[k]))
        haskey(vars2, k) && (v2[i] = Float64(vars2[k]))
        if !ismissing(v1[i]) && !ismissing(v2[i]) && v1[i] != 0.0
            pct[i] = round(100 * (v2[i] - v1[i]) / abs(v1[i]); digits = 4)
        end
    end

    return DataFrame("Variable"        => var_list,
                     String(labels[1]) => v1,
                     String(labels[2]) => v2,
                     "% diff"          => pct)
end

function compare_steady_states(solved::SolvedModel; variables = nothing)
    ini = NamedTuple(solved.steady_states.initial.vars)
    fin = NamedTuple(solved.steady_states.ending.vars)
    return compare_steady_states(ini, fin;
        labels = ("Initial Steady State", "Ending Steady State"),
        variables = variables)
end

function compare_steady_states(ssr::SteadyStateResult; variables = nothing)
    ini = NamedTuple(ssr.initial.vars)
    fin = NamedTuple(ssr.ending.vars)
    return compare_steady_states(ini, fin;
        labels = ("Initial Steady State", "Ending Steady State"),
        variables = variables)
end

compare_steady_states(ss1::SteadyState, ss2::SteadyState;
                      labels::NTuple{2,AbstractString} =
                          ("Steady State 1", "Steady State 2"),
                      variables = nothing) =
    compare_steady_states(NamedTuple(ss1.vars), NamedTuple(ss2.vars);
                          labels = labels, variables = variables)
