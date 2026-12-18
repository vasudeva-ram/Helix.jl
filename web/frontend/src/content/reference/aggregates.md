---
title: Aggregate variables and equations
standfirst: This page describes how the aggregate part of a model is written. It also describes how equations, time shifts, and exogenous paths are written, and which functions an equation may use.
---

## Agents in markets

Every aggregate variable is introduced by the entry that determines it.
There is no separate list of variables.

### Representative agents

A representative agent is an entry under `agents:` that has no grid and no exogenous state.
Its entries are written in four lists:

| Section | Variable field | Holds |
|---|---|---|
| `policies:` | `policy` | first-order conditions, or rules of behavior |
| `constraints:` | `multiplier` | constraints, each determining its multiplier |
| `definitions:` | `defined_var` | definitions |
| `state_spec:` | `envelope_var` | states, each with its envelope condition |

Every entry has the same three parts: an optional `description`, the variable it determines, and an `expression`:

```yaml
agents:
  - agent_name: "Firm"
    policies:
      - description: "Labor demand"
        policy: "Ld"
        expression: "w = (1-α) * Z * K̃^α * Ld^(-α)"
    definitions:
      - description: "Output"
        defined_var: "Y"
        expression: "Y = Z * K̃^α * Ld^(1-α)"
```

Each entry adds one variable and one equation.
The system is therefore always square, with as many equations as variables.
The expression does not have to be solved for its variable.
In the example above, `policy: Ld` is determined by the equation for `w`.
The state of a representative agent is written without a grid.
It has only its envelope variable and its envelope condition:

```yaml
    state_spec:
      - state: "K(-1)"
        type: "endogenous"
        envelope_var: "Vk"
        envelope_condition: "Vk = λ * (1 + rk - δ)"
```

The constraints of a representative agent must be equalities.
An inequality, such as `b >= 0`, can only be written in a heterogeneous agent ([HX-PARSE-INEQ-REP](/reference/errors#HX-PARSE-INEQ-REP)).
The [Agent blocks](/reference/agent-blocks) page describes heterogeneous agents.

### `markets`

A market is an entry with a description, a clearing variable, and the clearing condition:

```yaml
markets:
  - description: "Real wage"
    clearing_var: "w"
    expression: "Ld = Ls"
```

The `clearing_var` is the one variable of the market that no agent determines.
Usually it is the price in the market.
It may also be a quantity.
For example, when a union sets the wage, hours adjust to clear the labor market.
The clearing variable does not have to appear in the expression.
A market without a `clearing_var` stops the build ([HX-PARSE-MARKET-NOVAR](/reference/errors#HX-PARSE-MARKET-NOVAR)).

By Walras' law, if every market but one clears, the remaining market clears as well.
In Helix models, the goods market is the one that is left out, and every asset market is written.

### What Helix checks

When Helix reads the file, it checks the following:

- **A name from inside the problem of a heterogeneous agent**, read by another agent or by a market, stops the build ([HX-PARSE-AGENT-SCOPE](/reference/errors#HX-PARSE-AGENT-SCOPE)). The names inside the problem are the states, policies, multipliers, envelope variables, and definitions of the agent. The other agents and the markets read the aggregates of the agent.
- **A variable that is determined twice** stops the build ([HX-PARSE-DECLARED-TWICE](/reference/errors#HX-PARSE-DECLARED-TWICE)).
- **A symbol that is used but not determined**, and that is not a parameter or an exogenous variable, produces an advisory ([HX-PARSE-UNDETERMINED](/reference/errors#HX-PARSE-UNDETERMINED)). The cause is usually a missing entry or a misspelling. If the model declares the name nowhere, the build then stops at that name ([HX-PARSE-EXPR-UNKNOWN](/reference/errors#HX-PARSE-EXPR-UNKNOWN)).
- **An unknown key** in an entry stops the build ([HX-PARSE-SCHEMA-KEY](/reference/errors#HX-PARSE-SCHEMA-KEY)).
- **An entry with a variable and no equation**, or with an equation and no variable, stops the build ([HX-PARSE-ENTRY-HALF](/reference/errors#HX-PARSE-ENTRY-HALF)).
- **An expression that is not an equation** stops the build. An equation has one `=`, with something on each side ([HX-PARSE-EQUATION-FORM](/reference/errors#HX-PARSE-EQUATION-FORM)).
- **A top-level key that belongs elsewhere**, such as `parameters:` written outside `calibration:`, stops the build ([HX-PARSE-SCHEMA-MIXED](/reference/errors#HX-PARSE-SCHEMA-MIXED)).

## Exogenous variables

An exogenous variable is a path given in the model file, with a value for each period of the transition.

```yaml
exogenous_vars:
  - variable: "Z"
    description: "Aggregate technology"
    path: "ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)"
```

### `variable`

*Required.* The name of the variable.

### `path`

*Optional.* The path, in one of four forms:

| Form | Example | Meaning |
|---|---|---|
| A number | `path: 0.0` | The same value in every period. |
| A vector | `path: [1.01, 1.005, 1.0025, 1.0]` | The path written out, with one number for each period. |
| The built-in function `ar1_path` | `path: "ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)"` | A path made by Helix, from the arguments of the call. |
| A function of the function file | `path: "reform_path(level = 0.21)"` | A path made by a function in the function file of the model. |

`path:` takes a number, a vector, or a function call, and a function is called with its parentheses ([HX-PARSE-EXOGPATH](/reference/errors#HX-PARSE-EXOGPATH)).
A vector has one number for each period of the path, which is $T-1$ numbers.
It is written as the grid of a state is written, as a YAML list or as a vector in quotes.
The page [Agent blocks](/reference/agent-blocks#writing-values) gives the rules for a function call and its arguments.
An exogenous variable without `path:` stays at its steady-state value in every period.

**`ar1_path`** is the only built-in path.
It takes three arguments, each written with its name:

| Name | Meaning |
|---|---|
| `z_0` | the steady-state level |
| `σ_e` | the size of the impulse in period 1, in the units of the variable |
| `z_1` | the persistence: the deviation from `z_0` is multiplied by `z_1` each period |

The path is therefore $z_0 + \sigma_e$ in period 1, and it returns to $z_0$ at the rate $z_1$.
`z_1` lies between -1 and 1, so that the path returns to `z_0` ([HX-PARSE-DIM-FIELD](/reference/errors#HX-PARSE-DIM-FIELD)).
An argument is a number, or an expression in parameters that have a value in the model file.

**A function of the function file** is called with its arguments, and returns a function of the number of periods.
That function returns the path as a vector, with one number for each period.
The [Custom functions](/reference/user-functions#paths-of-exogenous-variables) page gives an example.

Helix evaluates every path once while it reads the model file ([HX-PARSE-PATH-EVAL](/reference/errors#HX-PARSE-PATH-EVAL)).
A path ends at the value of its variable in the ending steady state, which is the initial steady state when the file writes no `ending:`.
Helix checks this while it reads the file, under both solution methods, and it stops if a path ends at another value ([HX-TR-EXOG-TERMINAL](/reference/errors#HX-TR-EXOG-TERMINAL)).

A model file in which no path moves is still solved.
Its paths are flat lines at the steady state.

### Steady-state values, shocks, and permanent changes

The steady-state value of an exogenous variable is its entry under `fixed:` of each steady state.
Every exogenous variable needs this entry, in the initial steady state and in the ending one when the file writes it ([HX-PARSE-EXOG-NOVALUE](/reference/errors#HX-PARSE-EXOG-NOVALUE)).
The [Steady state](/reference/steady-state#exogenous-variables) page describes this.

- **A shock** is a path that moves away from the steady-state value and returns to it. Under perturbation, Helix computes a separate impulse response for each exogenous variable whose path differs from its ending steady-state value.
- **A permanent change** is a path that ends at a new value. The new value is pinned in the `ending:` block. Helix checks that the path ends at this value, and it stops if the path does not ([HX-TR-EXOG-TERMINAL](/reference/errors#HX-TR-EXOG-TERMINAL)).

The whole path is known in period 1.
A path that starts to change in a later period is therefore an *anticipated* change.

## Writing an equation

An equation is written in its usual form, with one `=`.
Helix moves all terms to one side.
The residual is the left side minus the right side.

### Time shifts

The value of a variable in another period is written with an integer in parentheses:

- `K(-1)` is the value in the previous period, and `K(-2)` is the value two periods back.
- `π(+1)` is the value in the next period.
- A plain `K` is the value in the current period.

Any integer shift is allowed, on endogenous and exogenous variables alike.
Helix follows the end-of-period convention for stocks, as Dynare does.
`K` is the stock chosen at the end of the period, so the stock available for production in period $t$ is `K(-1)`.
In the first period of the transition, a lagged variable takes its initial steady-state value.
In the last period, a lead takes its ending steady-state value.

### Functions

These are the functions an expression may use, in every equation and every stage of the solve:

`+`, `-`, `*`, `/`, `^`, `exp`, `log` (also `ln`), `log10`, `log2`, `sqrt`, `cbrt`, `abs`, `sign`

Functions from the function file of the model can also be used.
The [Custom functions](/reference/user-functions#aggregate-equations) page describes how.
Any other function, such as `max`, `min`, or `sin`, stops the build ([HX-PARSE-EXPR-FN](/reference/errors#HX-PARSE-EXPR-FN)).

Helix reads a model file as mathematics.
It never runs the file as Julia code.
An expression may contain numbers, the names in the model, time shifts, the functions above, one `=` between the two sides of an equation, and a comparison such as `>=` as the whole of a constraint.
Other Julia syntax, such as indexing, text in quotes, or a name with a dot, stops the build ([HX-PARSE-EXPR-SYNTAX](/reference/errors#HX-PARSE-EXPR-SYNTAX)).

### Names

Variables and parameters are referred to by name, and names are case-sensitive.
Parameters are written by their name alone.
`STEADY(…)` cannot be used inside an equation.
A steady-state value enters an equation through a parameter with the value `STEADY(Y)`, as described on [Parameters](/reference/parameters#steadyvar-steady-state-values-of-variables).

### Where $\Sigma(\cdot)$ is allowed

$\Sigma(\cdot)$ adds up a household-level expression over the distribution.
It may appear only as the whole right-hand side of an entry in the `aggregates:` list of a heterogeneous agent, as in `K = Σ(a)`.
Anywhere else, including markets and representative agents, it is an error ([HX-PARSE-SIGMA-PLACEMENT](/reference/errors#HX-PARSE-SIGMA-PLACEMENT)).

## The horizon

`T`, set under `solution:`, is the length of the horizon.
Helix solves for the path in periods 1 to $T-1$.
Period 0 is the initial steady state, and period $T$ is the ending steady state.
`T` must be long enough for the economy to reach the ending steady state.
[Solution and solver options](/reference/solution#t) has more on `T`.
