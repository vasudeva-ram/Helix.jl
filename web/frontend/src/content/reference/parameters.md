---
title: Parameters
standfirst: This page describes how the parameters of a model are declared and given values, and how Helix can find some of them in the steady state.
---

## Where parameters are written

The parameters are a list under `calibration:`, next to the steady states:

```yaml
calibration:
  parameters:
    - param: "β"
      description: "Household discount factor"
      value: "1 / 1.005"
    - param: "γ"
      value: 1.0
  steady_states:
    # …
```

A top-level `parameters:` key in an agents-in-markets file is an error ([HX-PARSE-SCHEMA-MIXED](/reference/errors#HX-PARSE-SCHEMA-MIXED)).
A map written where a list is expected is also an error ([HX-PARSE-SHAPE](/reference/errors#HX-PARSE-SHAPE)).

## The parameter entry

### `param`

*Required.* The name of the parameter, as it appears in the equations.

Any Julia identifier can be used, including Unicode names such as `β`, `σ_e`, or `χ1`.
Names are case-sensitive.
The names `T`, `ε`, `dx`, and `n_v` are reserved for Helix's own use.
A variable with one of these names stops the build ([HX-PARSE-RESERVED-NAME](/reference/errors#HX-PARSE-RESERVED-NAME)).
A parameter may have one of these names.
Every entry has `param:` and `value:`, and a parameter is declared once ([HX-PARSE-PARAM-ENTRY](/reference/errors#HX-PARSE-PARAM-ENTRY)).
A parameter cannot have the name of a variable ([HX-PARSE-PARAM-VARIABLE](/reference/errors#HX-PARSE-PARAM-VARIABLE)).
A parameter may not have the same name as a function in the function file of the model ([HX-PARSE-USERFN-CLASH](/reference/errors#HX-PARSE-USERFN-CLASH)).

### `value`

*Required.* The value of the parameter.
It can be written in one of the following forms:

| Form | Example | Meaning |
|---|---|---|
| A number | `0.99` | The value. |
| An expression | `"1 / 1.005"` | Evaluated when the model is built. |
| An expression in other parameters | `"1 / β - 1"` | Evaluated when the model is built, with the values of the parameters it names. Each of them is declared above it, and its value is a number or an expression. |
| `STEADY()` | `"STEADY()"` | Found in the steady state, either by the search or from a `fixed:` entry. |
| `STEADY(var)` | `"STEADY(Y)"` | The steady-state value of the variable `var`. |
| `HETERO(expr)` | `"HETERO(b.n)"` | Computed from the grids of the heterogeneous agent. |

The sections below describe each form.

### `description`

*Optional.* A few words that describe the parameter.
The workspace shows the description next to the parameter.
For a parameter whose value is not a number, the table of steady-state values shows it too.

## Expressions

An expression is a quoted string that evaluates to a number.
It is written with the arithmetic of Julia, but it is not run as Julia code.
Two examples are `"1 / 1.005"` and `"10.0 ^ (-0.325 / 0.985)"`.
Writing the value as an expression records where the number comes from.

An expression may use:

- numbers, the arithmetic operations `+`, `-`, `*`, `/`, and `^`, and the functions `exp`, `log`, `ln`, `log10`, `log2`, `sqrt`, `cbrt`, `abs`, and `sign`;
- the names of parameters declared *above* it in the list;
- functions and constants from the function file of the model, and `Inf` or `NaN`.

Parameters are evaluated in the order in which they are declared.
An expression can therefore refer only to parameters declared before it.
An expression cannot refer to variables, or to parameters whose value is `STEADY()`, `STEADY(var)`, or `HETERO(…)`.
The Julia constants `pi`, `π`, and `ℯ` are not accepted.
Write the number instead.
An expression that cannot be evaluated stops the build with [HX-PARSE-PARAM-EVAL](/reference/errors#HX-PARSE-PARAM-EVAL).
An expression that calls any other function stops the build with [HX-PARSE-EXPR-FN](/reference/errors#HX-PARSE-EXPR-FN).
An expression that uses anything else, such as an index or a dotted name, stops the build with [HX-PARSE-EXPR-SYNTAX](/reference/errors#HX-PARSE-EXPR-SYNTAX).

## `STEADY()`: parameters found in the steady state

A parameter whose value is `STEADY()` is not given a number.
Instead, Helix finds it in the initial steady state, from a target set in the `fixed:` block.
This is how a model is calibrated in Helix.
The [Krusell-Smith tutorial](/tutorials/krusell-smith#5-calibration-with-steady) introduces this way of calibrating.

Helix can find a `STEADY()` parameter in two ways: by searching for it, or by computing it from the targets.

### A `STEADY()` parameter that Helix searches for

The parameter is given a guess in `guesses:`, and a target is pinned in `fixed:`.
The steady-state search then solves for the parameter together with the other unknowns of the model.

```yaml
  parameters:
    - param: "β"
      value: "STEADY()"
  steady_states:
    initial:
      fixed:
        r: 0.005            # the target
      guesses:
        β: 0.99, [0.9, 1.0)
```

Each `STEADY()` parameter adds one unknown to the steady-state system.
Each target adds one equation.
A parameter and its target together therefore keep the system square, with as many equations as unknowns.

### A `STEADY()` parameter that Helix computes

The parameter is given an entry in `fixed:` itself, with an expression.
Helix then computes the parameter and does not search for it.
This form is for a parameter that the targets determine exactly:

```yaml
      fixed:
        K: 10.0
        α: "(r + δ) * (K / mc)"   # the capital FOC at Q = 1 forces this share
```

The model of the [two-asset RANK tutorial](/tutorials/two-asset-nk#5-calibration-by-construction) is calibrated this way.

### The rules for `STEADY()` parameters

The following rules apply to every `STEADY()` parameter:

- In the `initial:` block, each `STEADY()` parameter needs an entry in `fixed:`, a guess in `guesses:`, or a `use:` line. Otherwise the build stops with [HX-PARSE-STEADY-UNPINNED](/reference/errors#HX-PARSE-STEADY-UNPINNED).
- The parameter is found in the **initial** steady state only. The ending steady state and the transition use the value found there. For this reason, the `ending:` block cannot name a parameter, under `fixed:` or under `guesses:` ([HX-PARSE-ENDING-PARAM](/reference/errors#HX-PARSE-ENDING-PARAM)).
- `STEADY()` must be the whole value. Writing it inside an expression, such as `"2 * STEADY()"`, is an error ([HX-PARSE-STEADY-EMBED](/reference/errors#HX-PARSE-STEADY-EMBED)).

## `STEADY(var)`: steady-state values of variables

A parameter whose value is `STEADY(Y)` takes the steady-state value of the variable `Y`.
This form is used when an equation needs a reference level, such as output relative to its steady state:

```yaml
    - param: "ybar"
      value: "STEADY(Y)"
```

During the initial steady-state search, the parameter is equal to the current value of `Y`.
After the search, the parameter is held at the initial steady-state value of `Y`.
It keeps this value in the ending steady state and along the transition.
It needs no guess.

Only a variable name, on its own, is accepted inside the parentheses.
A name that the model does not declare stops the build ([HX-PARSE-EXPR-UNKNOWN](/reference/errors#HX-PARSE-EXPR-UNKNOWN)).
A name that the model declares, but that is not an aggregate variable, stops the steady-state stage ([HX-SS-STEADY-UNKNOWN](/reference/errors#HX-SS-STEADY-UNKNOWN)).
To use a steady-state value inside an expression, first declare it as a `STEADY(var)` parameter of its own.

## `HETERO(expr)`: values computed from the grids

A parameter whose value is `HETERO(expr)` is computed from the dimensions of the heterogeneous agent when the model is built.
Inside the expression, each dimension is referred to by the name of its state.
Each dimension has two fields:

| Field | Meaning |
|---|---|
| `.n` | the number of points |
| `.grid` | the grid, as a vector |

For example, `"HETERO(b.n)"` is the number of points on the grid of the state `b(-1)`.
Inside `HETERO(…)`, `sum`, `maximum`, `minimum`, `length`, `first`, and `last` may be applied to a grid, as in `"HETERO(maximum(b.grid))"`.
The expression may also use the parameters that have a number or an ordinary expression as their value, and the `HETERO(…)` parameters declared above it.
The expression evaluates to one number.
`HETERO(…)` must be the whole value.
Only the dimensions of the agent on a grid are available.
An expression that fails stops the build with [HX-PARSE-HETERO-FAIL](/reference/errors#HX-PARSE-HETERO-FAIL).

## Names that Julia already uses

Julia defines names of its own, such as `π`, `pi`, and `ℯ`.
In a model file, these names mean nothing unless the model declares them.
An equation that uses an undeclared `π` stops the build ([HX-PARSE-EXPR-UNKNOWN](/reference/errors#HX-PARSE-EXPR-UNKNOWN)).
A model may use `π` as the name of a variable or a parameter, as the tutorials do for inflation.
To use the number π, write its value, or declare a parameter with that value.
`Inf` and `NaN`, and the constants of the function file, are the only names that a model may use without declaring them.
