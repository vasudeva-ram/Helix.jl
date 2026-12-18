---
title: Julia API
standfirst: This page lists the functions of the Helix package, for building, solving, saving, and plotting a model from Julia.
---

The functions on this page are the interface of the package.
Helix also exports other names.
Those names are internal and may change without notice.
In the Julia REPL, `?` followed by the name of a function shows its full documentation, as in `?solve_model`.
The page [Ways to run Helix](/ways-to-run#install) describes how to install Helix.

## Building and solving

A model is built from its file once.
It is then solved, either in one step or stage by stage:

```julia
using Helix
model  = build_model("model.yaml");
solved = solve_model(model);                 # all stages in one call

ss   = get_steady_state(model);              # or stage by stage
J    = get_jacobian(ss);
pert = solve_perturbation(ss, J);
pf   = solve_transition(ss, J);
```

### build_model

Reads a model file and builds the model.
It reads the function file, if there is one.
It sets up the grids of the heterogeneous agent, and builds the solver of the agent from its equations.
It also compiles all of the equations of the model.
Nothing is solved at this stage.
The first build in a Julia session takes the longest, because Julia compiles code the first time it runs.

```julia
build_model(yaml_path::String) -> ModelSpec
```

A change to a model file takes effect only when the model is built again.

### check_model

Reads a model file as `build_model` does, without compiling or solving anything.
It is a quick way to find an error in a model file.

```julia
check_model("model.yaml")
```

It returns `(ok = true,)` when Helix accepts the file.
When Helix refuses the file, it returns `ok = false` together with the code of the message, its title, the message itself, what it means, what to do, and the section of the model file that it concerns.
Helix stops at the first problem that it finds, so one call reports one problem.
Nothing is printed.

### solve_model

Solves a model in one call.
The call finds the initial steady state, the ending steady state, the Jacobian, and the transition.
The transition is solved with the method set by `method:` in the model file.

```julia
solve_model(model; use = nothing) -> SolvedModel
```

| Keyword | Default | Meaning |
|---|---|---|
| `use` | `nothing` | a steady-state result or a solved model whose steady states are reused instead of searched for |

Returns a `SolvedModel` (see [The solved object](/reference/solved-object)).
Further keywords handle transition Jacobians that are singular.
`?NewtonRaphsonHANK` describes them.
If a steady state cannot be found, `solve_model` stops after the steady-state stage and prints a warning.
It returns the steady-state result instead ([HX-SS-SOLVE-STOPPED](/reference/errors#HX-SS-SOLVE-STOPPED)).

### get_steady_state

Finds the initial and ending steady states, and stops.

```julia
get_steady_state(model; strict = false, ss_reduction = nothing, use = nothing) -> SteadyStateResult
```

| Keyword | Default | Meaning |
|---|---|---|
| `strict` | `false` | with `true`, a search that fails stops with an error (by default, it prints a warning and returns the best point reached) |
| `ss_reduction` | from the file | `false` searches the full system, without the reduction |
| `use` | `nothing` | a steady-state result or a solved model to reuse, after checking it |

Returns a `SteadyStateResult` (see [The solved object](/reference/solved-object#the-steady-state-result)).
Many questions need only the steady states.
Examples are a calibration and the long-run effect of a reform.

### get_jacobian

Computes the sequence-space Jacobian of the model at the ending steady state.

```julia
get_jacobian(ss::SteadyStateResult) -> SparseMatrixCSC
```

The first Jacobian of a Julia session also compiles the automatic-differentiation code.
This can take a minute or more.

### solve_perturbation

Computes the first-order (perturbation) solution from the steady states and the Jacobian.

```julia
solve_perturbation(ss::SteadyStateResult, J) -> SolvedModel
```

Each shock takes one linear solve.
This step is therefore fast once the Jacobian is known.

### solve_transition

Computes the full nonlinear (perfect-foresight) solution with Newton's method, starting from the perturbation path.

```julia
solve_transition(ss::SteadyStateResult, J; max_iter = 100) -> SolvedModel
solve_transition(model, solved::SolvedModel; kwargs...) -> SolvedModel
```

The second form reuses the steady states and the Jacobian of an earlier solve, so that only the transition runs again.
If `solved` is a perturbation solve, Newton's method starts from its path.
A solve that did not converge can be given more iterations:

```julia
solved = solve_transition(model, solved; max_iter = 200);
```

## Saving and loading

### save_results

Writes a solution to a folder, `path.helix`, as a JSON file and a NumPy archive.

```julia
save_results(solved::SolvedModel, path::String) -> String
```

### load_results

Reads a saved solution.
The result holds the numbers only.
It cannot be plotted or used to continue a solve.

```julia
load_results(path::String) -> LoadedResults
```

### diff_results

Compares two solutions field by field, and prints the largest difference in each field.

```julia
diff_results(a, b; atol = 1e-10, rtol = 1e-8) -> ResultsDiff
```

Each of `a` and `b` may be a `SolvedModel`, a loaded result, or the location of a saved one.

### save_steady_state

Writes both steady states, including the value function of the household, to one file, `path.helixss`.
A model file can reuse the file with `use:`.

```julia
save_steady_state(ss, path::String) -> String
```

`ss` may be a `SteadyStateResult` or a `SolvedModel`.

### compare_steady_states

Returns a table with the initial and ending steady states side by side, and the percentage change between them.

```julia
compare_steady_states(ss; variables = nothing) -> DataFrame
```

`ss` may be a `SteadyStateResult` or a `SolvedModel`.

## Figures

The [Figures](/reference/figures) page describes each figure, with a picture of it and all of its keywords.

| Function | Draws | Data only |
|---|---|---|
| `plot_var_irfs(solved; variables, periods)` | the paths of aggregate variables | — |
| `steady_state_values(ss; steady_state)` | the steady-state values (a table) | — |
| `plot_ss_distribution(ss; dimension, y_value, split_by, steady_state, bins, cumulative, xrange)` | the share of the agents, or of a total, over the state | `ss_distribution` |
| `plot_ss_policies(ss; dimension, y_values, split_by, steady_state, xrange)` | the policies over the state | `ss_policies` |
| `plot_ss_lorenz(ss; y_values, steady_state)` | Lorenz curves and Gini coefficients | `ss_lorenz` |
| `plot_dist_irfs(solved; dimension, y_value, periods)` | the distribution along the path | `distribution_path` |
| `plot_ss_policy_jacobian(ss; input, policy, dimension)` | household responses at the steady state | `ss_policy_jacobian` |
| `plot_gini(solved; var)` | the Gini coefficient along the path | `gini_path(solved, var)` |

## Diagnostics

### ss_svd

Helps to diagnose a steady-state search that did not converge.
It computes the Jacobian of the steady-state system at the point that the search reached.
It then reports which equations remain unsolved and which unknowns the search cannot determine.

```julia
ss_svd(ss::SteadyStateResult; steady_state = :initial)
ss_svd(model; steady_state = :initial)            # runs the search first
```

`steady_state` chooses the initial or the ending steady state.

### transition_jacobian_svd

Reports the directions in which the transition Jacobian is singular or nearly singular.
It is meant for a perfect-foresight solve that has trouble converging.

```julia
transition_jacobian_svd(ss::SteadyStateResult; k = 8)
```

### solve_log_path

Returns the location of the log file of the most recent run.
Each run writes a log file in the folder of its model file.
The log file has the name of the model file, with `.helix.log` in place of its ending: `model.yaml` gives `model.helix.log`.
The log file holds the full record of the run.

```julia
solve_log_path() -> String
```

Before the first run of a session, it returns `nothing`.

### MESSAGE_REGISTRY

Every message that Helix prints has an entry in the registry.
The entry says what the message means and what to do about it.
The same entries are on the [Errors and messages](/reference/errors) page.

```julia
MESSAGE_REGISTRY["HX-SS-NOCONV"]["means"]
MESSAGE_REGISTRY["HX-SS-NOCONV"]["do"]
```

Some entries have no `means` and no `do`.
Their message already says what to do.

## Session settings

### set_vfi_accel!

Turns the acceleration of the household value-function iteration on or off for the rest of the session.
This setting overrides the setting in the model files.
`set_vfi_accel!(nothing)` returns to the setting in the model files.

```julia
set_vfi_accel!(false)
```

### prewarm

Compiles the code that every solve shares, using a small built-in model.
The first solve of a session is then faster.
In an interactive session (the REPL, VS Code, Jupyter) with more than one thread, Helix starts `prewarm` in the background as soon as the package is loaded.
It prints a notice when it does so.
The environment variable `HELIX_PREWARM=0` turns this off.
With one thread, Helix does not start it, because the compilation would block the REPL.
A script does not start it either.
In a script, the first solve follows at once, and the two would compete for the processor.
In a script, `prewarm()` helps only where the session waits before its first solve.

```julia
prewarm()
```
