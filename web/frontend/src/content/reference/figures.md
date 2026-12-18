---
title: Figures
standfirst: This page describes each figure that Helix draws, what it shows, what it needs from the solve, and the Julia call that draws it.
---

## What each figure needs

Helix draws seven kinds of figure and one table.
They differ in what they need from the solve:

| Figure | Function | Needs | In the workspace |
|---|---|---|---|
| Paths of aggregate variables | `plot_var_irfs` | any transition | **Paths** |
| The steady-state values (a table) | `steady_state_values` | a steady state | **Values** |
| The steady-state distribution | `plot_ss_distribution` | a steady state | **Distribution** |
| The steady-state policies | `plot_ss_policies` | a steady state | **Policies** |
| Lorenz curves and Gini coefficients | `plot_ss_lorenz` | a steady state | **Inequality** |
| The distribution along the path | `plot_dist_irfs` | any transition (a perfect-foresight solve for the policies) | not shown |
| Household responses at the steady state | `plot_ss_policy_jacobian` | a steady state | not shown |
| Inequality along the path | `plot_gini` | a perfect-foresight solve | not shown |

A perturbation solve does not store the household policies (see [The solved object](/reference/solved-object#policies)).
The figures that need the policies therefore require a perfect-foresight solve.
The figures on this page come from the model of the [one-asset HANK](/tutorials/one-asset) tutorial, solved by perfect foresight.
The model file of the tutorial sets `method: "perturbation"`, so this setting was changed to `"perfect_foresight"` for these figures.

Each function returns the figure, and the Julia REPL displays it.
`plot_var_irfs` returns a list of figures when the variables do not fit on one page.
When `save_path` is given, the function also saves the figure to a file.
The figures are drawn with the Plots.jl package.

## Paths: `plot_var_irfs`

```julia
plot_var_irfs(solved; variables = [:Y, :π, :r, :C], cols = 2, rows = 2)
```

![The paths of output, inflation, the real rate, and consumption after a rate cut](/figures/irfs_subset.png)

The figure has one panel for each aggregate variable.
Each panel shows the path of the variable as a deviation from the initial steady state, in the units of the variable.
Without `variables`, every aggregate variable is drawn.
The panels are placed on as many pages of `rows` × `cols` panels as needed.

| Keyword | Default | Meaning |
|---|---|---|
| `variables` | all aggregate variables | the variables to draw, such as `[:Y, :C]` |
| `periods` | `25` | the number of periods drawn |
| `rows`, `cols` | `3`, `2` | the panels on each page |
| `compare` | none | a second solved model, drawn in gray behind the first |
| `labels` | `("This model", "Compared model")` | the names of the two models in the legend |
| `percent` | `false` | `true`, or the variables to draw as a percentage of their steady-state value |
| `save_path` | none | the file to save to (one file per page when there are several pages) |

Only aggregate variables can be drawn.
For example, `:C` can be drawn, but the household policy `:c` cannot.

In the workspace, the **Paths** view draws the same paths as a percentage deviation from the steady state.
It draws the deviation in percentage points for a variable whose steady state is zero, and for a rate that the model file writes as `1 + r`.
A steady-state value counts as zero when it is smaller than the tolerance of the steady-state search, because a percentage change from such a value has no meaning.
With **Level**, it draws the values of the variable themselves, with the steady state as the reference line.
In every view of the Results tab, a number smaller than $10^{-9}$ in absolute value is shown as 0, and a downloaded CSV file keeps the number as Helix computed it.


### Comparing two models

```julia
plot_var_irfs(hank; variables = [:Y, :C, :π, :i], compare = rank,
              labels = ("One-asset HANK", "RANK"), percent = [:Y, :C])
```

With `compare`, the paths of a second solved model are drawn in gray behind the paths of the first.
A variable is compared by its name, and each path is a deviation from the initial steady state of its own model.
`labels` names the two models in the legend, the first model first.
A variable that is asked for by name must exist in both models.

With `percent = true`, each path is drawn as a percentage of the initial steady-state value of its variable.
`percent` also accepts the names of the variables to draw in this way, as above, and the other variables keep their own units.
A variable whose steady-state value is zero keeps its own units, and the y axis of each panel says which of the two it shows.

## The steady state

The **Steady state** group of the Results tab has four views: **Values**, **Distribution**, **Policies**, and **Inequality**.
Each view calls one of the functions in this section.
These functions need only the steady state, so they work after a perturbation solve as well as after a perfect-foresight solve.
Each function accepts a steady-state result from `get_steady_state`, so no transition is needed, and it also accepts a solved model.

Every function in this section takes the keyword `steady_state`.
With `:initial` (the default), it uses the initial steady state.
With `:ending`, it uses the ending steady state.
With `:both`, it uses the two steady states together: a table gets a column for each and a column for the change, and a figure draws the two on the same axes.

### Values: `steady_state_values`

```julia
steady_state_values(ss)
steady_state_values(ss; steady_state = :both)
```

The table lists every variable of the model with its value in the steady state.
The variables are grouped by the agent or the market that determines them, as in the model file.
Below the variables are the parameters that the model file does not give as a number: `STEADY()`, `STEADY(x)`, `HETERO(…)`, and expressions.
Each of these parameters is listed with what the model file says and with its value.
The variables of an agent on a grid, such as consumption at each grid point, are not listed.
An agent without a grid, such as the households of the [TANK](/tutorials/tank) tutorial, has one copy of each variable for each type, and each copy is listed.

With `steady_state = :both`, the table gives the change between the two steady states.
The change is in percent of the initial value, or in percentage points for a variable whose initial value is zero or that the model file writes as `1 + r`.
As in **Paths**, a value smaller than the tolerance of the steady-state search counts as zero.
The parameters found in the steady state are found in the initial steady state and are held at those values in the ending one, so their change is zero.

The function returns a `DataFrame`.

### The distribution: `plot_ss_distribution`

```julia
plot_ss_distribution(ss; dimension = :b, bins = 40, xrange = :support)
plot_ss_distribution(ss; dimension = :b, y_value = :c, cumulative = true)
```

![The share of total consumption held at each level of bond holdings](/figures/ss_c_weighted.png)

The figure shows how a share of something is spread over one dimension of the state of the agent, such as wealth.
Without `y_value`, it is the share of agents.
With `y_value`, it is the share of the total of a policy.
Let $D(x, j)$ be the mass of agents at grid point $x$ of the chosen dimension and state $j$ of the other dimensions, and let $c(x, j)$ be the policy.
The amount of $c$ held at grid point $x$ is

$$
y(x) = \sum_j D(x, j)\, c(x, j) \tag{F-1}
$$

These amounts add up to the aggregate of $c$, and the figure divides each of them by that aggregate.
The figure therefore shows where on the wealth grid aggregate consumption comes from.

The figure can show these shares in three ways.
With `bins`, it shows a histogram on that many bins of equal width.
With `cumulative = true`, it shows the share at or below each value.
Without either, it shows the mass at each grid point.
`bins` and `cumulative = true` cannot be given together ([HX-RES-PLOT-ARG](/reference/errors#HX-RES-PLOT-ARG)).
The grid points of an asset are usually closer together near the borrowing limit than far from it, so the mass at each grid point depends on how the grid was drawn.
A histogram or the cumulative curve does not.

With `split_by`, one curve is drawn for each state of a second dimension, such as productivity.
Each curve gives the shares within its own group.

| Keyword | Default | Meaning |
|---|---|---|
| `dimension` | required | the dimension on the horizontal axis, such as `:b` |
| `y_value` | the agents | a policy, such as `:c`: the share of its total |
| `split_by` | none | a second dimension, drawn as one curve per state |
| `steady_state` | `:initial` | `:initial`, `:ending` or `:both` |
| `bins` | none | the number of bins of a histogram |
| `cumulative` | `false` | the share at or below each value |
| `xrange` | `:grid` | `:grid` (the whole grid) or `:support` (where 99.9% of the agents are) |
| `save_path` | none | the file to save to |

`ss_distribution` returns the same numbers without drawing them, as amounts rather than shares.

### Policies: `plot_ss_policies`

```julia
plot_ss_policies(ss; dimension = :b, y_values = [:c, :b], split_by = :e)
```

![The consumption policy over bond holdings, one curve for each productivity state](/figures/ss_c_levels.png)

The figure shows the value of each policy over one dimension of the state of the agent, one panel for each policy.
Over the dimensions that are not shown, the value is the average weighted by the distribution:

$$
y(x) = \frac{\sum_j D(x, j)\, c(x, j)}{\sum_j D(x, j)} \tag{F-2}
$$

With `split_by`, one curve is drawn for each state of a second dimension, which is the usual plot of a policy function, $c(x, e)$.
A curve stops where no agent of its group is, because the average in F-2 is not defined there.
In the panel of the policy that is also the dimension, such as bond holdings, the figure draws the 45° line.

| Keyword | Default | Meaning |
|---|---|---|
| `dimension` | required | the dimension on the horizontal axis |
| `y_values` | every policy | the policies to draw, such as `[:c, :b]` |
| `split_by` | none | a second dimension, drawn as one curve per state |
| `steady_state` | `:initial` | `:initial`, `:ending` or `:both` |
| `xrange` | `:grid` | `:grid` or `:support` |
| `save_path` | none | the file to save to |

`ss_policies` returns the same numbers without drawing them.

### Inequality: `plot_ss_lorenz`

```julia
plot_ss_lorenz(ss; y_values = [:c, :b])
```

![Lorenz curves of consumption and bond holdings](/figures/ss_lorenz.png)

A Lorenz curve ranks the whole population by one policy, from the lowest value to the highest.
A point on the curve gives a share of the population, counted from the lowest value, and the share of the total that this part of the population holds.
If every agent held the same amount, the curve would be the diagonal line.
The Gini coefficient is twice the area between the diagonal line and the curve.
It is 0 when every agent holds the same amount, and it is close to 1 when a very small part of the population holds almost everything.

The workspace gives, for each policy, the Gini coefficient and the shares of the total held by the bottom 50%, the top 10%, and the top 1% of the population.
Negative values, such as debt, are kept as they are.
The curve of such a policy then falls below zero before it rises, and its Gini coefficient can be larger than 1.

| Keyword | Default | Meaning |
|---|---|---|
| `y_values` | every policy | the policies to draw |
| `steady_state` | `:initial` | `:initial`, `:ending` or `:both` |
| `save_path` | none | the file to save to |

`ss_lorenz` returns the curves, the Gini coefficients, and the shares without drawing them.

### Reading the steady-state figures

#### The range of the horizontal axis

A steady-state figure can show the whole grid or only the part of the grid where the agents are.
**Full grid** draws the horizontal axis from the first grid point to the last.
**99.9% support** ends the horizontal axis at the grid point below which 99.9% of the agents lie.
When both steady states are shown, the axis ends at the larger of the two such points.
The grid for an asset usually reaches far beyond what almost every agent holds, so 99.9% support is the default in the workspace.

#### The mass at the lower bound

When a borrowing limit binds, many agents hold exactly the lowest grid value.
Their mass sits at a single point and is not spread over a range, so in a histogram it would make one bar far taller than the rest.
With **Separate mass at lower bound** ticked, the figure leaves that grid point out and prints its mass under the figure.

#### What the distribution figure counts

The distribution figure shows how a share of something is spread over the state of the agent, as chosen under **Share of**.
With **Agents**, it is the share of agents.
With the total of a policy, such as consumption, it is the share of that total held by the agents at each value of the state.
For example, it gives the share of aggregate consumption held by agents with bond holdings between 2 and 3.

#### Both steady states in one figure

The initial steady state is drawn as a pale band, or as filled bars, and the ending steady state as a dashed line on top of it.
Color never marks the steady state: color marks the variable, or the group of a split.
Both steady states use the same bins.

#### An agent without a grid

The households of the [TANK](/tutorials/tank) tutorial have no grid: every household of a type makes the same choice.
The population of such an agent is a few point masses, one for each type.
The distribution figure draws each type as a single bar at the value that the type holds, and the policies figure draws each type as a single point.
The Lorenz curve has one kink for each type.

## The distribution along the path: `plot_dist_irfs`

```julia
plot_dist_irfs(solved; dimension = :b)
```

The figure shows how the distribution over one dimension changes along the transition.
When `periods` is a single number, the figure shows the distribution in that period as bars.
Otherwise, it shows one curve for each period, stacked as a ridgeline plot, with earlier periods lower.
With `y_value`, it shows a policy weighted by the distribution, as in F-1.
This requires a perfect-foresight solve.

| Keyword | Default | Meaning |
|---|---|---|
| `dimension` | required | the dimension on the horizontal axis |
| `y_value` | the distribution | a household policy, weighted as in F-1 |
| `periods` | 25 periods spread over the horizon | one period, or a range such as `1:10:100` |
| `save_path` | none | the file to save to |

`distribution_path` returns the same numbers without drawing them.

## Household responses: `plot_ss_policy_jacobian`

```julia
plot_ss_policy_jacobian(ss; input = :D, policy = :c, dimension = :b, split_by = :e)
```

![The response of consumption to a one-period rise in dividends, over bond holdings](/figures/mpc_div.png)

The figure shows how a household policy responds to a one-period change in an aggregate input.
It shows the response at each point of the grid, at the ending steady state.
With `policy = :c` and `input = :D`, this is the marginal propensity to consume out of dividends.
The curve shows the average response of the households at each grid point, as in F-2.
It can therefore be read as the response of a household at that point.

| Keyword | Default | Meaning |
|---|---|---|
| `input` | required | the aggregate input that changes, such as `:D`, `:r` or `:w` |
| `policy` | `:c` | the household policy that responds |
| `dimension`, `split_by` | required, none | as for `plot_ss_distribution` |
| `t_shock` | `1` | the period in which the input changes |
| `t_response` | `t_shock` | the period of the response (an earlier period shows the response in anticipation) |
| `jac` | none | the result of `ss_policy_jacobian`, to reuse it across figures |
| `save_path` | none | the file to save to |

`ss_policy_jacobian` computes the responses once, so that several figures can share them.

## Inequality: `plot_gini`

```julia
plot_gini(solved; var = :b)
```

![The Gini coefficient of bond holdings along the transition](/figures/gini_b.png)

The figure shows the Gini coefficient of a household policy across households, in each period of the transition.
It needs a perfect-foresight solve.
`gini_path(solved, :b)` returns the numbers.

| Keyword | Default | Meaning |
|---|---|---|
| `var` | `:a` | the household policy, such as `:b` |
| `periods` | all | the number of periods drawn |
| `save_path` | none | the file to save to |
