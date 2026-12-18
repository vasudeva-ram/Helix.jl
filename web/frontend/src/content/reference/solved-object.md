---
title: The solved object
standfirst: This page describes what a solve returns, how to read it, and how to save it and load it again.
---

## What `solve_model` returns

`solve_model(model)` returns a `SolvedModel` with these fields:

| Field | What it holds |
|---|---|
| `sequences` | the path of every aggregate variable, in levels, for periods 1 to $T-1$ |
| `irfs` | the same paths, as deviations from the initial steady state |
| `irfs_by_shock` | after a perturbation solve, the response to each shock (see below) |
| `steady_states` | the initial and ending steady states |
| `policies` | the household policies, period by period |
| `distributions` | the distribution of households, period by period |
| `jacobian` | the sequence-space Jacobian at the ending steady state |
| `model` | the model that was solved |
| `diagnostics` | information on how the solve went |
| `method` | the solution method, `:perturbation` or `:perfect_foresight` |

Period 0 is the initial steady state.
The economy reaches the ending steady state after period $T-1$.
The first entry of a path is therefore the first period of the experiment.

```julia
solved.sequences.Y                          # the path of output
solved.steady_states.initial.vars.Y         # output in the initial steady state
100 .* (solved.sequences.Y ./ solved.steady_states.initial.vars.Y .- 1)   # in percent
```

If a steady state cannot be found, `solve_model` returns the steady-state result instead of a `SolvedModel` (see [below](#the-steady-state-result)).

### `sequences`

A path for every endogenous and exogenous aggregate variable.
Each path is a vector of length $T-1$, in levels.
Household-level variables, such as `c` or `a`, are not stored.
Their aggregates, such as `C = Σ(c)`, are stored.
In the Julia REPL, a Greek name is typed as its LaTeX name followed by Tab.
For example, `\pi` followed by Tab gives `π`.

### `irfs`

The impulse responses: the path of every variable, as its deviation from the **initial** steady state.
For example, `solved.irfs.Y` is the same as `solved.sequences.Y .- solved.steady_states.initial.vars.Y`.
The shape is the same under both solution methods.
After a perturbation solve with several shocks, `irfs` holds the joint response to all of them.
When the ending steady state differs from the initial one, a response does not return to zero: it ends at the difference between the two steady states.

### `irfs_by_shock`

After a perturbation solve, the response to each shock on its own.
A shock is an exogenous variable whose path differs from its initial steady-state value in some period.
It does not matter whether the variable returns to that value or settles at a new one.
For example, `solved.irfs_by_shock.ε_m.Y` is the response of output to the shock `ε_m`.
Each response has the same shape as `irfs`, and it is also a deviation from the initial steady state.

- With one shock, its response is the same as `irfs`.
- With several shocks and one steady state, the responses add up to `irfs`.
- With several shocks and two different steady states, the responses do not add up to `irfs`.
  The response to a shock is then the path on which that variable follows its own path, while every other exogenous variable is at its ending value from the first period.
  Each response therefore contains the whole move from the initial steady state to the ending one.

After a perfect-foresight solve, `irfs_by_shock` is empty, because a nonlinear path is not a sum of responses.

### `steady_states`

`steady_states.initial` and `steady_states.ending`.
Each is a steady state, with these fields:

| Field | What it holds |
|---|---|
| `vars` | the value of every variable |
| `policies` | the policies of the heterogeneous agent, each a matrix over its grid |
| `D` | the distribution of the agents over the grid |
| `Λ` | the transition matrix of the distribution |
| `marg_value` | the marginal values of the agent: one matrix for each envelope variable |

```julia
solved.steady_states.ending.vars.Y          # output in the ending steady state
solved.steady_states.initial.D              # the initial distribution
```

For a model without a heterogeneous agent, `policies` and `D` are empty.
A solution that was loaded with `load_results` has `vars` only.
For a transitory experiment, the two steady states are the same.

### `policies`

For each household policy, a vector of $T-1$ matrices over the grid of the household.
The policies are stored only after a perfect-foresight solve.
After a perturbation solve, and for a model without a heterogeneous agent, `policies` is empty.
The figures that need the policies therefore require a perfect-foresight solve.

### `distributions`

The distribution of households over the grid at the beginning of each period.
It is a vector of $T-1$ vectors.
The first vector is the initial steady-state distribution.
The distributions are available under both methods.
For a model without a heterogeneous agent, `distributions` is empty.

### `jacobian`

The sequence-space Jacobian at the ending steady state.
When the transition reduction applies, it is the Jacobian of the reduced system.

### `diagnostics`

- After a perturbation solve, the diagnostics are `residual_norms`, `residual_norm_joint`, `linear_solve_residual`, `elapsed`, `shocked_exogs`, `n_lu_solves`, and `steady_state_change`.
  The accuracy of the solve is `linear_solve_residual`: the largest relative residual of the linear solves, one for each shock.
  `residual_norms` and `residual_norm_joint` measure the size of the shocks in the equations, not the accuracy.
- After a perfect-foresight solve, the diagnostics are `converged`, `n_iterations`, and `final_residual`.
  A solve that did not converge still returns a `SolvedModel`, with `converged = false`.
  Its paths are not a solution.

## The steady-state result

`get_steady_state(model)` returns a `SteadyStateResult`, with the fields `initial` and `ending` (the two steady states), `model`, `spec`, and `diagnostics`.
The two steady states are the same objects as `steady_states.initial` and `steady_states.ending` of a `SolvedModel`:

```julia
ss = get_steady_state(model);
ss.initial.vars.Y                     # output in the initial steady state
ss.model.params.β                     # a parameter, including calibrated ones
ss.diagnostics.initial.converged      # whether the search converged
ss.diagnostics.initial.resid_norm     # the size of the remaining error
```

`compare_steady_states(ss)` shows the two steady states side by side in a table, with the percentage change between them.
It also accepts a `SolvedModel`.
The keyword `variables = [...]` chooses the rows.

## Saving and loading a solution

### `save_results`

```julia
save_results(solved, "results/baseline")
```

This writes the folder `results/baseline.helix/`, which holds two files:

- `results.json` holds the parameters, the steady states, the diagnostics, and information about the run (the Helix and Julia versions, the method, and the time).
  It is readable text.
- `results.npz` holds the paths, the impulse responses, the policies, the distributions, and the Jacobian, as NumPy arrays.

In the `.npz` file, each array is named after its field and its variable, joined by `__`.
An example is `sequences__Y`.
Other examples are `irfs__Y`, and, after a perturbation solve, `irfs_by_shock__epsilon_m__Y`, the response of `Y` to the shock `ε_m`.
A name that is not plain ASCII is written in ASCII letters instead.
A name that itself contains `__`, such as `c__S`, is written with `-` in place of `__`.
For example, `λ` becomes `lambda`, and `ε_m` becomes `epsilon_m`.
The file `results.json` lists every changed name under `name_map`.
Indices in the stored Jacobian start at 0, as in Python.

The `.npz` file is an ordinary NumPy archive.
The results can therefore be read from Python with `numpy.load`.

### `load_results`

```julia
base = load_results("results/baseline");
base.sequences[:Y]                     # the path of output
base.params[:β]                        # a parameter
```

The loaded result holds the numbers only.
It is not a `SolvedModel`.
For this reason, it cannot be passed to the plotting functions or used to continue a solve.
However, a saved `.helix` folder can be named in the `use:` line of a model file, to reuse its steady states.

### `diff_results`

```julia
diff_results(solved, "results/baseline")
```

`diff_results` compares two solutions field by field.
It prints the largest difference in each field, and whether that field passes or fails.
Each argument may be a `SolvedModel`, a loaded result, or the location of a saved one.
The default tolerances are `atol = 1e-10` and `rtol = 1e-8`.
It is a quick way to see the effect of a change to a model.
It is also a quick way to check that a rerun reproduces an earlier result.

### Saving a steady state

```julia
save_steady_state(ss, "baseline_ss")
```

This writes the file `baseline_ss.helixss`, with both steady states.
The file holds every variable, every parameter, and the value function of the household.
`save_steady_state` accepts a steady-state result or a `SolvedModel`.
A model file can then reuse the saved steady states with `use: baseline_ss` (see [Steady state](/reference/steady-state#use)).
The search for the steady states is then skipped.

## In the workspace

The **Results** tab of the workspace shows the same objects.
**Paths** draws `sequences`.
**Steady state** draws the steady states and their distributions.
The [Figures](/reference/figures) page describes each view and the Julia function that draws the same figure.
