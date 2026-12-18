---
title: Steady state
standfirst: This page describes how the steady state that a transition starts from, and the steady state that it ends at, are written in the model file. It also describes what Helix does with each description.
---

## The two steady states

A solution in Helix is a transition path.
The economy starts at the initial steady state.
A shock or a policy change then takes place.
By the end of the horizon, the economy has reached the ending steady state.
Both steady states are described in the model file, under `steady_states:`.

```yaml
  steady_states:
    initial:
      fixed:
        Z: 1.0
      guesses:
        K: 7.5, (0.0, Inf)
    ending:            # optional
      fixed:
        # …
```

The section `steady_states:` is placed under `calibration:`.
The `initial:` block is required ([HX-PARSE-SS-MISSING](/reference/errors#HX-PARSE-SS-MISSING)).

### `initial`

*Required.* The steady state that the economy starts from.

### `ending`

*Optional.* The steady state that the economy ends at.

- **Without `ending:`**, the experiment is *transitory*.
  The economy returns to the steady state it started from, and the initial steady state is used at both ends of the path.
  Helix prints "Same as initial (transitory experiment)".
- **With `ending:`**, the experiment is *permanent*.
  A policy reform is an example.
  Helix searches for a second steady state.
  Parameters declared `STEADY()` or `STEADY(var)` keep the values found in the initial steady state.

If the search for the initial steady state fails, the search for the ending steady state is skipped.
When the file writes an `ending:` block, every exogenous variable needs a value under its `fixed:` (see [Exogenous variables](#exogenous-variables) below).
An `ending:` block with no other entry under `fixed:` is searched with no targets at all.
In most experiments, this is not what is intended.

Each block can have three entries: `fixed:`, `guesses:`, and `use:`.

## `fixed`

*Optional.* The values *imposed* on the steady state.
These are targets, normalizations, and policy choices.

```yaml
      fixed:
        Z: 1.0                 # a number
        r: "r_ss"              # an expression over parameters
        A: "14.0 - B"          # … and over other fixed entries
```

| Form | Example | Rule |
|---|---|---|
| A number | `Z: 1.0` | The value. |
| An expression | `r: "r_ss"` | May use parameters and other entries of the same `fixed:` block, in any order. |

What Helix does with an entry depends on its name:

- **A variable of the model** (including exogenous variables and $\Sigma$-aggregates) is pinned at that value.
- **A parameter declared `STEADY()`** is computed from the expression instead of being searched for (see [Parameters](/reference/parameters#steady-parameters-found-in-the-steady-state)).
  This is allowed in the `initial:` block only.
- **A name that is neither a variable nor a parameter** is an intermediate value.
  Later entries can use it, but it is not stored anywhere.
  Helix does not warn about such names.
  A misspelled variable name therefore becomes an intermediate value, and no message is printed.
  For this reason, the names in `fixed:` should be checked carefully.

Two kinds of name are refused.
A parameter that has a value in `parameters:` cannot also be given a value under `fixed:` ([HX-PARSE-FIXED-PARAM](/reference/errors#HX-PARSE-FIXED-PARAM)).
The `ending:` block cannot name a parameter at all, under `fixed:` or under `guesses:` ([HX-PARSE-ENDING-PARAM](/reference/errors#HX-PARSE-ENDING-PARAM)).
The parameters keep the values of the initial steady state.

Helix evaluates the entries in an order that their dependencies allow.
An entry that cannot be evaluated stops the build ([HX-PARSE-FIXED-EVAL](/reference/errors#HX-PARSE-FIXED-EVAL)).
Entries that depend on each other in a cycle also stop the build ([HX-PARSE-FIXED-CYCLE](/reference/errors#HX-PARSE-FIXED-CYCLE)).

A value under `fixed:` cannot contradict an equation of the model.
Helix checks every equation in which each name is a parameter or has a value under `fixed:`.
If such an equation does not hold with these values, Helix stops and shows both sides of the equation ([HX-PARSE-FIXED-CONTRADICTS](/reference/errors#HX-PARSE-FIXED-CONTRADICTS)).

### Exogenous variables

The steady-state value of an exogenous variable is its `fixed:` entry.
Every exogenous variable has a value under `fixed:`, in the initial steady state and in the ending one when the file writes it ([HX-PARSE-EXOG-NOVALUE](/reference/errors#HX-PARSE-EXOG-NOVALUE)).
A shock, such as `ε_m`, is usually given the value 0.
A level, such as technology `Z` or a tax rate, is given its steady-state level.
A steady state that is given with `use:` needs no such entry.
For a permanent change, the new value is pinned in the `ending:` block, and the variable has a path that ends at that value (see [Aggregate variables and equations](/reference/aggregates#exogenous-variables)).

## `guesses`

*Optional.* Starting points and bounds for the steady-state search.

```yaml
      guesses:
        K: 7.5, (0.0, Inf)
        β: 0.99, [0.9, 1.0)
        C: 1.0
```

| Form | Example | Rule |
|---|---|---|
| A number | `C: 1.0` | A starting point, with no bounds. |
| A number and bounds | `K: 7.5, (0.0, Inf)` | A starting point, and bounds that the search stays within. |

The bounds may use `Inf` and `-Inf`.
Round and square brackets are treated the same way.
Both give inclusive bounds.
Guesses must be numbers.
Expressions are not accepted ([HX-PARSE-GUESS-SYNTAX](/reference/errors#HX-PARSE-GUESS-SYNTAX)).
The lower bound is smaller than the upper bound, and the guess lies between them ([HX-PARSE-GUESS-BOUNDS](/reference/errors#HX-PARSE-GUESS-BOUNDS)).
A guess that is equal to one of its bounds is accepted.
A name that is under `fixed:` and also under `guesses:` is held at its `fixed:` value, and Helix prints a note ([HX-PARSE-GUESS-FIXED](/reference/errors#HX-PARSE-GUESS-FIXED)).

Helix reduces the steady-state system before it searches (see [The method](/reference/the-method#model-reduction)).
The search covers only the variables that remain after the reduction, together with the `STEADY()` parameters that are searched for.
It starts from their guesses.
A remaining variable without a guess starts at 1.0.
A `STEADY()` parameter that is searched for has no such default: it needs a guess in the `initial:` block ([HX-PARSE-STEADY-UNPINNED](/reference/errors#HX-PARSE-STEADY-UNPINNED)).
It is not always clear in advance which variables will remain.
For this reason, it is good practice to give guesses for the economically important variables.
The guesses should also be *consistent with each other* through the equations of the model.
Guesses that are consistent with each other help the search more than guesses that are each close to their own value.

Helix also uses the guesses in two other places.
During the reduction, they are the reference values at which Helix checks the equations of the model.
In a perfect-foresight solve, the bounds written in the `initial:` block are also the bounds on the transition path.

## `use`

*Optional.* Reuses a steady state that was found and saved earlier, instead of searching for it.

```yaml
  steady_states:
    initial:
      use: baseline_ss
    ending:
      use: baseline_ss
```

The location is read relative to the folder of the model file.
The name may be written with or without its ending.
Helix looks for a `.helixss` file first, and then for a `.helix` folder.
`save_steady_state` writes a `.helixss` file, and `save_results` writes a `.helix` folder (see [The solved object](/reference/solved-object#saving-a-steady-state)).
If nothing is found at the location, or the file cannot be read, the solve stops ([HX-SS-USE-BADFILE](/reference/errors#HX-SS-USE-BADFILE)).
By default, the `initial:` block reads the saved initial steady state, and the `ending:` block reads the saved ending steady state.
Either one is chosen explicitly with `, initial` or `, ending` after the name.
For example, `use: reform_ss, ending` reads the ending steady state saved in `reform_ss`.

`use:` replaces the search.
For this reason, a block with `use:` may not also have `fixed:` or `guesses:` ([HX-PARSE-USE-EXCLUSIVE](/reference/errors#HX-PARSE-USE-EXCLUSIVE)).

`use:` reads a file or a folder on the computer that solves the model.
The hosted site receives only the model file.
It therefore refuses a model whose `use:` names a saved file or folder, before the solve starts ([HX-SITE-USE](/reference/errors#HX-SITE-USE)).
The hosted site does accept `use: saved`, which reads the steady states that Helix has saved for its tutorial models.
On your own computer, and from the Julia package, `use:` works as described here.

Helix checks a saved steady state before it uses it.
It solves the heterogeneous agent problem once at the saved prices.
It then checks every equation of the model at the saved point.
If every equation holds, the steady state is accepted.
If not, the solve stops with [HX-SS-USE-REJECT](/reference/errors#HX-SS-USE-REJECT).
The usual reason is a parameter whose value has changed.
Helix then lists the parameters that differ ([HX-SS-USE-MISMATCH](/reference/errors#HX-SS-USE-MISMATCH)).
The value of a parameter that has one in the model file always comes from the model file, never from the saved steady state.
The value of a `STEADY()` parameter, which the search found, comes from the saved steady state.
A saved steady state that lacks a variable or a `STEADY()` parameter of the model is refused ([HX-SS-USE-INCOMPLETE](/reference/errors#HX-SS-USE-INCOMPLETE)).

In Julia, `get_steady_state(model; use = ss)` and `solve_model(model; use = ss)` do the same with a steady state held in memory.

## Tall systems: more pins than unknowns

A `fixed:` block may pin more values than the model strictly needs.
An example is a policy choice such as `π: 0.0` that the other pins of the model already imply.
The steady-state system then has more equations than unknowns.
Such a system is called *tall*.

Helix handles a tall system in two ways.

1. Helix sets the extra equations aside while it reduces the system, because the reduction needs as many equations as unknowns.
   It prints which equations it set aside ([HX-SS-TALL-DROP](/reference/errors#HX-SS-TALL-DROP)).
   It chooses equations that the other equations already determine.
   To choose them, it compares the derivatives of the equations at a point close to the guesses.
   When the values of the derivatives do not settle the choice, it uses the structure of the equations alone.
   It then searches the reduced system as usual.
2. If the reduction is not possible at all, Helix solves the full tall system by least squares ([HX-SS-OVERDET](/reference/errors#HX-SS-OVERDET)).

The equations that were set aside are not dropped from the steady state.
After the search, Helix checks them at the point it found.
If they hold, that point is the steady state.
If they do not hold, Helix searches again from that point, with every equation, by least squares ([HX-SS-TALL-RESOLVE](/reference/errors#HX-SS-TALL-RESOLVE)).
It does the same when the first search does not converge.
As a result, a steady state that Helix reports satisfies every equation of the model.
If a pin is inconsistent with the model, no exact steady state exists.
The search then ends with [HX-SS-NOCONV](/reference/errors#HX-SS-NOCONV).
For this reason, every pin must be consistent with the equations of the model.
The [nonlinear RANK tutorial](/tutorials/nonlinear-nk#52-tall-steady-state-systems-you-may-over-pin-if-you-are-consistent) gives an example.

## When the search does not converge

The default solver is Newton's method.
If it stops making progress, fails, or leaves the bounds of the guesses, Helix continues with the Levenberg–Marquardt method from the best point found so far, and prints a message that says so ([HX-SS-LM-FALLBACK](/reference/errors#HX-SS-LM-FALLBACK)).
If that search does not converge, Helix runs the Levenberg–Marquardt method once more, from the guesses of the model file.
This last search is left out when the second search already started from the guesses.
The page [Solution and solver options](/reference/solution#ss_solver) describes these steps.
If the last search also fails, Helix prints a warning ([HX-SS-NOCONV](/reference/errors#HX-SS-NOCONV)).
A second message names the unknowns of the search ([HX-SS-NOCONV-UNKNOWNS](/reference/errors#HX-SS-NOCONV-UNKNOWNS)).
The guesses and the bounds of these unknowns matter most: each needs a guess close to its steady-state value, and bounds that contain that value.
Helix returns the best point that the search reached, and this point is meant for diagnosis only.
`solve_model` then stops after the steady-state stage ([HX-SS-SOLVE-STOPPED](/reference/errors#HX-SS-SOLVE-STOPPED)).
`get_steady_state(model; strict = true)` stops with an error instead of returning the point.

Most failures come from guesses that are far from the solution, or from bounds that exclude it.
The following checks are worth making, in this order:

- The guesses are consistent with each other through the equations of the model.
- No bound cuts off the solution.
- `ss_svd(ss)` shows which equations remain unsolved and which unknowns the search cannot determine.
- A solve with `ss_reduction: false` under `solution:` searches the full system, without the reduction.
  If it succeeds where the default fails, please [report it](/about/work-with-us#feedback).
