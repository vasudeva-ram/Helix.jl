---
title: Solution and solver options
standfirst: This page describes the solution method, the solvers, the horizon, and the tolerance. It also describes the switches that change how Helix solves a model.
---

## The `solution` block

The `solution:` block is a top-level key:

```yaml
solution:
  method: "perturbation"
  solver: "gmres"
  ss_solver: "newton"
  computational_params:
    - param: "T"
      value: 150
    - param: "ε"
      value: 1.0e-8
```

Every key is optional.
Each key has the default shown below.
Helix checks the names of these keys.
A key that Helix does not know, such as a misspelled one, stops the build, and the message lists the keys that are allowed ([HX-PARSE-SCHEMA-KEY](/reference/errors#HX-PARSE-SCHEMA-KEY)).
A value that a key does not take also stops the build ([HX-PARSE-SOLUTION-UNKNOWN](/reference/errors#HX-PARSE-SOLUTION-UNKNOWN), [HX-PARSE-COMP-PARAM](/reference/errors#HX-PARSE-COMP-PARAM)).
The exception is `order`, which is described below.

## Method

### `method`

`method` sets how the transition path is solved.

| Value | Meaning |
|---|---|
| `"perturbation"` | A first-order solution around the steady state, from one linear solve. |
| `"perfect_foresight"` | The full nonlinear path, solved with Newton's method. |

*Default:* `"perturbation"`, when the key is absent.
The tutorial models all set `method:` explicitly.

**Perturbation** is the usual choice for impulse responses.
Once the Jacobian is known, it is fast, because each shock takes one linear solve (see [The method](/reference/the-method#perturbation)).
For a permanent change, it includes the first-order effect of the move between the two steady states.

**Perfect foresight** solves the equations of the model without linearizing them.
It takes longer.
It is the right choice when a shock is large enough for nonlinearities to matter.
It starts from the perturbation path and improves on it (see [The method](/reference/the-method#perfect-foresight)).
The difference between the results of the two methods shows how much the nonlinearities matter for the question being studied.

### `order`

`order` is the order of the perturbation.
*Default:* `1`.
Only the first order is implemented.
Any other value prints an advisory, and Helix uses 1 ([HX-PARSE-PERT-ORDER](/reference/errors#HX-PARSE-PERT-ORDER)).

## Solvers

### `solver`

`solver` is the linear solver used in each Newton step of a perfect-foresight solve.
A perturbation solve does not use it.

| Value | Meaning |
|---|---|
| `"gmres"` | GMRES, using the Jacobian at the current iterate and the steady-state Jacobian $\bar{J}$ as a preconditioner. |
| `"adaptive_richardson"` | The adaptive Richardson iteration of @boehl2025, preconditioned with $\bar{J}$. |
| `"chord"` | $\bar{J}$ in every step. |
| `"lm"` | A damped least-squares step with $\bar{J}$, for a Jacobian that is nearly singular. |

*Default:* `"gmres"`.
If $\bar{J}$ is singular by the measure of [How Helix solves a model](/reference/the-method#perturbation), the solve stops before Newton's method starts ([HX-TR-PERT-SINGULAR](/reference/errors#HX-TR-PERT-SINGULAR)).
If the other solvers find a direction in which $\bar{J}$ is nearly singular, they switch to `"lm"` automatically, and Helix prints a message ([HX-TR-LM-SWITCH](/reference/errors#HX-TR-LM-SWITCH)).
Newton's method uses a backtracking line search.
It stops after 100 iterations ([HX-TR-NOCONV](/reference/errors#HX-TR-NOCONV)).
The search also ends early when the norm of the residual, $\lVert f \rVert$, has fallen by less than half over the last 20 iterations ([HX-TR-GRIND](/reference/errors#HX-TR-GRIND)).
The returned `SolvedModel` then holds the path that the search reached, with `converged = false`.

### `ss_solver`

`ss_solver` is the solver for the steady-state search.

| Value | Meaning |
|---|---|
| `"newton"` | Newton's method, with a line search. |
| `"broyden"` | Broyden's method. |
| `"anderson"` | Anderson acceleration. |
| `"lm"` | The Levenberg–Marquardt method alone. |

*Default:* `"newton"`.
The search proceeds in up to three steps:

1. The search starts with the method chosen here. When the system has more equations than unknowns, `newton`, `broyden`, and `anderson` cannot be used, and the search starts with the Levenberg–Marquardt method ([HX-SS-SOLVER-NONSQUARE](/reference/errors#HX-SS-SOLVER-NONSQUARE)).
2. If `newton`, `broyden`, or `anderson` stops making progress, fails, or leaves the bounds of the guesses, Helix continues with the Levenberg–Marquardt method from the best point found so far. It prints a message when it does so ([HX-SS-LM-FALLBACK](/reference/errors#HX-SS-LM-FALLBACK)).
3. If that search does not converge either, Helix runs the Levenberg–Marquardt method once more, from the guesses of the model file. This step is left out when the second step already started from the guesses. After this step, the search ends.

A search stops making progress when its best $\lVert F \rVert$ has fallen by less than half over 50 evaluations.
The last step of a search has no step after it, and it is given more room: it ends only when its best $\lVert F \rVert$ has fallen by less than 1% over 50 evaluations.
Every method stops at the first point where $\lVert F \rVert$ is below `ε`.
With `"lm"`, there is no fallback.
Each search stops after 300 iterations.

## `computational_params`

`computational_params` is a list of `{param, value}` entries.
The computational parameters are `T` and `ε`.
Any other name stops the build ([HX-PARSE-SCHEMA-KEY](/reference/errors#HX-PARSE-SCHEMA-KEY)).

### `T`

`T` is the horizon.
Helix solves for the path in periods 1 to $T-1$.
The initial steady state is in period 0, and the ending steady state is in period $T$.
*Default:* `150`.
`T` is a whole number, 2 or larger ([HX-PARSE-COMP-PARAM](/reference/errors#HX-PARSE-COMP-PARAM)).

The ending steady state is the terminal condition of the path.
`T` must therefore be much longer than the time the economy takes to reach the ending steady state.
If `T` is too short, the path is forced to the ending steady state too early.
The path is then distorted.
A longer `T` costs more computation.
`T` is long enough when a longer horizon, for example 300 instead of 150, leaves the paths unchanged.

### `ε`

`ε` is the convergence tolerance for both the steady-state search and the perfect-foresight solve.
*Default:* `1e-12`.
`ε` is a positive number ([HX-PARSE-COMP-PARAM](/reference/errors#HX-PARSE-COMP-PARAM)).
The tutorial models use `1.0e-8`.
Helix sets the tolerances of its inner iterations from `ε`.
For example, the value-function iteration of the household uses $\varepsilon/10^4$.

## Switches

These keys change how Helix solves the model.
They do not change the model itself.
They are mostly useful when a solve fails or gives unexpected results.
`ss_reduction`, `transition_reduction`, and `vfi_acceleration` take `true` or `false` only ([HX-PARSE-COMP-PARAM](/reference/errors#HX-PARSE-COMP-PARAM)).

### `ss_reduction`

`true` or `false`. *Default:* `true`.
With `false`, the steady-state search works on the full system, without the reduction described in [The method](/reference/the-method#model-reduction).
The answer does not change, but the search is harder.

### `transition_reduction`

`true` or `false`. *Default:* `true`.
With `false`, the Jacobian and the transition work on the full system.

### `vfi_acceleration`

`true` or `false`. *Default:* `true`.
With `false`, the iteration of the heterogeneous agent problem at the steady state runs without Anderson acceleration ([The heterogeneous agent iteration](/reference/the-method#the-heterogeneous-agent-iteration)).
The fixed point is the same.

### `jbi_mode`

`jbi_mode` sets how the backward part of the Jacobian is computed.
It is `"ad"` or `"fd_secant"`.
*Default:* `"ad"`.

- `"ad"` differentiates the backward iteration of the household exactly, by automatic differentiation.
- `"fd_secant"` uses finite differences, with a step the size of a typical shock.
  This option suits models whose steady state lies on a kink of the household problem, such as models where many households are at a borrowing constraint.
  The step is set by `jbi_fd_h`.
  Its default is `2.5e-3`.
  The step for a variable is `jbi_fd_h` times the absolute steady-state value of the variable, or `jbi_fd_h` itself when that value is smaller than one.

### `ordered_backward`

`"auto"`, `"on"`, or `"off"`. *Default:* `"auto"`.
For a household with an age dimension, the steady-state household problem can be solved one age at a time, from the oldest to the youngest.
This is much faster.
With `"auto"`, Helix does this whenever the model allows it.

## Settings from Julia

A few settings are made in Julia rather than in the model file:

- `solve_transition(ss, J; max_iter = 200)` raises the limit on Newton iterations for one solve.
- `get_steady_state(model; ss_reduction = false)` overrides `ss_reduction` for one call.
- `set_vfi_accel!(false)` turns off the value-function acceleration for the whole session.

The [Julia API](/reference/julia-api) page lists every function and its keywords.
