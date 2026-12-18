---
title: Custom functions
standfirst: This page explains how to write parts of a model as Julia functions. It also lists where a model can use these functions, and what each use requires.
---

## The function file

Most models are written entirely in YAML.
Some parts of a model are easier to write in Julia, such as a grid, a transition matrix, a reform path, or a tax schedule.
For these parts, the model can name a file of Julia functions:

```yaml
name: "My model"
function_file: "MyModel.jl"
agents:
  # …
```

`function_file:` is a top-level key.
Helix looks for the file in the folder of the model file.
In the workspace on your own computer, Helix uses the function file chosen in the workspace.
The other fields of the model then refer to the functions in the file by name.

Helix only runs models with function files when they solve on your own computer, or from the Julia package.
The hosted site does not run Julia code that comes with a model.
It refuses such a model before the solve starts ([HX-SITE-FUNCTION-FILE](/reference/errors#HX-SITE-FUNCTION-FILE); see [Ways to run Helix](/ways-to-run)).
In the workspace on your own computer, `function_file:` takes only a file name, such as `MyModel.jl`, without a folder ([HX-SITE-FUNCTION-FILE-NAME](/reference/errors#HX-SITE-FUNCTION-FILE-NAME)).

### Each model keeps its own functions

Every time a model is built, Helix reads the function file into a separate space that belongs only to that model.
As a result, an edit to the file takes effect the next time the model is built.
Julia does not need to be restarted.
A model built before the edit keeps the old functions.
A model built after the edit gets the new ones.
Two models whose function files use the same names do not affect each other.

Inside the file, the functions that Helix exports are available, as in any Julia code that uses Helix.
Other Helix functions are written with their module name, such as `Helix.ar1_path`.

A function name in the model file can refer only to the following functions:

- a function that the function file of the model defines;
- the three built-in functions of Helix, each in its own field: `double_exponential` under `grid:`, `rouwenhorst_discretization` under `process:`, and `ar1_path` under `path:`.

Neither the functions built into Julia nor the functions defined in the Julia session can be used.
A name that is found in neither place stops the build ([HX-PARSE-DIMFN-CALL](/reference/errors#HX-PARSE-DIMFN-CALL)).
A function of the file that fails when Helix calls it also stops the build ([HX-PARSE-DIMFN-THREW](/reference/errors#HX-PARSE-DIMFN-THREW)).
An equation that calls a function that the file does not define also stops the build ([HX-PARSE-EXPR-FN](/reference/errors#HX-PARSE-EXPR-FN)).
Constants that the file defines may be used by name in parameter values and in `fixed:` entries.

## Where a function can be used

### The states of an agent {#states}

Each field of a state may take its value from a function of the function file.
The fields are `grid:`, each named vector under `grid:`, `transition:`, `process:` and `equilibrium_distribution:`.
A field holds either a value written in the file or a call to a function:

```julia
linear_grid(; n, a_max) = collect(range(0.0, a_max; length = n))
income_grid(; n, ρ, σ) = …        # returns the vector of income levels
income_matrix(; n, ρ) = …         # returns the n × n transition matrix
```

```yaml
      - state: "a(-1)"
        type: "endogenous"
        grid: "linear_grid(n = 100, a_max = 50.0)"
        # …
      - state: "e"
        type: "exogenous"
        grid: "income_grid(n = 7, ρ = 0.9, σ = 0.5)"
        transition: "income_matrix(n = 7, ρ = 0.9)"
```

Helix calls each function once, when it reads the model file, and uses the array that the function returns as if it had been written in the field.
A function is always called with its parentheses, as in `income_grid(n = 7, ρ = 0.9, σ = 0.5)`, or `income_grid()` for a function that takes no arguments.
A name without parentheses is never read as a function ([HX-PARSE-DIMFN-CALL](/reference/errors#HX-PARSE-DIMFN-CALL)).
The arguments of a function of the function file may be positional or named.
Each argument is a number, or an arithmetic expression in parameters that have a value in the model file.
A parameter that the steady state calibrates has no value yet when Helix reads the states, so it cannot be an argument ([HX-PARSE-DIMFN-CALL](/reference/errors#HX-PARSE-DIMFN-CALL)).

A function under `grid:` returns a vector of numbers ([HX-PARSE-SV-INVALID](/reference/errors#HX-PARSE-SV-INVALID)).
A function under `transition:` returns a matrix of numbers, and takes what it needs, such as the value of a parameter, as an argument ([HX-PARSE-MANUAL-PI](/reference/errors#HX-PARSE-MANUAL-PI)).
A transition matrix that reads variables of the model is written out in the model file, as in `"[1-f f; s 1-s]"`, and is not returned by a function.
An `equilibrium_distribution:` is given only when the transition matrix is the identity matrix ([Kinds of transition](/reference/agent-blocks#kinds-of-transition)).
When the matrix comes from a function, Helix checks this rule when it reads the model file.

A function under `process:` gives the whole exogenous state in one call.
It returns a named tuple, with the names of the keys of the model file:

```julia
function income_process(; n, ρ, σ)
    # ... compute the vector `points` and the matrix `P` ...
    return (grid = points, transition = P)
end
```

```yaml
      - state: "e"
        type: "exogenous"
        process: "income_process(n = 7, ρ = 0.9, σ = 0.5)"
```

`grid` is a vector of numbers, and `transition` is a square matrix of numbers with one row for each point of the grid.
When the matrix is the identity matrix, the named tuple also gives `equilibrium_distribution`, a vector of shares.
Several named vectors are returned as a named tuple under `grid`, as in `grid = (ηj = [0.6, 1.4, 1.0], ret = [0.0, 0.0, 1.0])`.
A state with `process:` has no `grid:`, `transition:` or `equilibrium_distribution:` beside it ([HX-PARSE-DIM-STATESPEC](/reference/errors#HX-PARSE-DIM-STATESPEC)).
The page [Agent blocks](/reference/agent-blocks#process) describes `process:` with the built-in function `rouwenhorst_discretization`.

The same holds for the [`entry` section](/reference/agent-blocks#entry) of the agent: each vector under `distribution:`, `distribution:` itself (a function that returns the joint array), `mass` and `growth` may each be a call to a function, with the same rules for the arguments.
A function under `distribution:` must return a vector or an array, and a function for `mass` or `growth` must return a number.

### Paths of exogenous variables

A function called under `path:` builds the path of an exogenous variable.
The call is written with its parentheses and its arguments, as everywhere in the model file.
The function returns a function of the number of periods, and that function returns the path as a vector with one number for each period ([HX-PARSE-EXOGPATH](/reference/errors#HX-PARSE-EXOGPATH), [HX-PARSE-PATH-EVAL](/reference/errors#HX-PARSE-PATH-EVAL)):

```julia
tax_path(; level) = (T::Int) -> fill(level, T)
```

```yaml
exogenous_vars:
  - variable: "τ_c"
    path: "tax_path(level = 0.21)"
```

The last value of the path must equal the value of the variable in the ending steady state, which is the initial steady state when the file writes no `ending:` ([HX-TR-EXOG-TERMINAL](/reference/errors#HX-TR-EXOG-TERMINAL)).
Helix checks this while it reads the model file.

### Aggregate equations

An aggregate equation may call a function, such as `L = labor_demand(Y)`.
Helix adds one extra first argument to the call, `scope`.
The model file does not write this argument:

```julia
labor_demand(scope, Y) = Y / scope.params.Z
```

`scope.params` holds the parameters of the model.
The function works on one period at a time.
It takes numbers and returns numbers, and Helix applies it to every period of the path.
Helix differentiates the function automatically.
It must therefore work with the number types that automatic differentiation uses in Julia.
For this reason, its arguments must not be restricted to `Float64`.

Each argument in the call must be a variable (with or without a time shift), a parameter, or a number.
An expression such as `labor_demand(2*Y)` is not accepted as an argument ([HX-PARSE-USERFN-ARG](/reference/errors#HX-PARSE-USERFN-ARG)).
A function may not have the same name as a parameter ([HX-PARSE-USERFN-CLASH](/reference/errors#HX-PARSE-USERFN-CLASH)).

### The equations of a heterogeneous agent

The equations of a heterogeneous agent may call functions in the same way.
These equations are its policies, constraints, envelope conditions, and definitions.
An example is `λ = marginal_utility(c)`.
The function receives `scope` as its first argument.
It works on one point of the grid at a time.
The same holds inside $\Sigma(\cdot)$, for example in `N = Σ(eff_labor(n, e))`.

### Parameters and `fixed:` entries

The `value:` expression of a parameter, and the expressions in `fixed:`, may also call functions.
These functions are called with plain numbers, and without `scope`.

## Known limits

- When a model is built again, Helix recompiles the aggregate equations that call functions. This adds a few seconds to the build.

## Examples

The folder `test/models/user_fn_demo/` of the [Helix repository](https://github.com/vasudeva-ram/Helix.jl/tree/main/test/models/user_fn_demo) holds three model files that use functions:

- `OneAssetUserFn.yaml` is a one-asset HANK model with the function `labor_demand` in an aggregate equation;
- `OneAssetUserFn_het.yaml` is the same model with the function `marginal_utility` in a first-order condition of the household;
- `UserFnDemo.yaml` is a New Keynesian model with the function `nkpc_slope` in an aggregate equation.
