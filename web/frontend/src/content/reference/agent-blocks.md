---
title: Agent blocks
standfirst: This page describes how to write a heterogeneous agent, with its states, policies, constraints, definitions, and aggregates. It also describes how Helix builds the solver and the distribution of the agent from them.
---

## Representative and heterogeneous agents {#representative-or-heterogeneous}

An agent is written as an entry under `agents:`.
Each entry has these keys:

| Key | Holds |
|---|---|
| `agent_name` | the name of the agent |
| `description` | a few words that describe the agent (optional) |
| `state_spec` | the states of the agent |
| `entry` | where new agents enter the distribution (only when agents leave it) |
| `policies` | first-order conditions, one for each choice |
| `constraints` | constraints, each with its multiplier |
| `definitions` | household-level definitions |
| `aggregates` | sums over the distribution |

Helix decides from the states whether an agent is representative or heterogeneous.
An agent is **heterogeneous** if any of its states is exogenous or has a grid.
Otherwise, it is **representative**.
There is no separate key that declares the kind of agent.
Every agent has a name under `agent_name:`, and no two agents have the same name ([HX-PARSE-AGENT-NAME](/reference/errors#HX-PARSE-AGENT-NAME)).
This page is about heterogeneous agents.
Representative agents are described on [Aggregate variables and equations](/reference/aggregates#representative-agents).

A heterogeneous agent is usually solved on a grid.
Its endogenous states, such as assets, have grids, and Helix tracks the distribution of agents over these grids.
An agent whose endogenous states have no grid is called *gridless*.
The [TANK tutorial](/tutorials/tank) has an example, and [Gridless agents](#gridless-agents) below describes them.
A model may have one agent on a grid and any number of gridless agents ([HX-PARSE-HET-ONEGRIDDED](/reference/errors#HX-PARSE-HET-ONEGRIDDED)).

## `state_spec`

*Required.* The states of the agent, with one entry for each dimension of heterogeneity.
A dimension of heterogeneity is a set of states that the agent can be in, together with a rule for moving between them.
There are two kinds of state:

- An **endogenous** state, such as assets, changes with the choices of the agent. The file gives its grid. Helix builds its transitions from the policy of the agent.
- An **exogenous** state, such as productivity, changes at random. The file gives its grid and its transition matrix.

```yaml
    state_spec:
      - description: "Household assets"
        state: "a(-1)"
        type: "endogenous"
        grid: "double_exponential(n = 200, grid_min = 0.0, grid_max = 200.0)"
        envelope_var: "Va"
        envelope_condition: "Va = λ * (1 + r)"
      - description: "Labor productivity"
        state: "e"
        type: "exogenous"
        process: "rouwenhorst_discretization(n = 7, ρ = 0.966, σ = 0.283)"
```

An endogenous state with a grid has `grid:`.
An exogenous state has either `process:` alone, or `grid:` and `transition:` together ([HX-PARSE-DIM-STATESPEC](/reference/errors#HX-PARSE-DIM-STATESPEC)).

### `state`

*Required.* The name of the state.
An endogenous state is written with its lag, `"a(-1)"`, because it is the choice of `a` made in the previous period.
An exogenous state is written without a time shift, as `"e"`.

### `type`

*Required.* `"endogenous"` or `"exogenous"` ([HX-PARSE-DIM-TYPE](/reference/errors#HX-PARSE-DIM-TYPE)).

### `grid`

The grid points of the state.
`grid:` takes one of the following forms.

| Form | Example | Rule |
|---|---|---|
| A vector written in the file | `grid: "[0.0, 0.5, 1.0, 2.0, 5.0]"` | The grid points, in order |
| The built-in function `double_exponential` | `grid: "double_exponential(n = 200, grid_min = 0.0, grid_max = 200.0)"` | `n` points from `grid_min` to `grid_max`, closer together near `grid_min` |
| A function of the function file | `grid: "income_grid(n = 7, ρ = 0.9)"` | The function returns a vector of numbers |
| Several named vectors (exogenous states only) | see below | Each vector has a name, and the equations use these names |

For `double_exponential`, `n` is a whole number, 2 or larger ([HX-PARSE-DIM-N](/reference/errors#HX-PARSE-DIM-N), [HX-PARSE-DIM-FIELD](/reference/errors#HX-PARSE-DIM-FIELD)).
`grid_min` must be below `grid_max` ([HX-PARSE-DIM-BOUNDS](/reference/errors#HX-PARSE-DIM-BOUNDS)).
Each of the three arguments is a number or an expression in parameters, as in `grid_max = a_max`.

The grid of an endogenous state is one vector, with at least two points, finite and strictly increasing ([HX-PARSE-SV-INVALID](/reference/errors#HX-PARSE-SV-INVALID)).
The name of the state stands for the values of the grid in the equations.

A grid has to cover the part of the state space that the agents occupy.
A grid that is too coarse near a borrowing constraint gives an inaccurate mass of constrained agents.
A `grid_max` that is too small truncates the top of the wealth distribution.
A grid is checked by making it finer and larger, and confirming that the results do not change.

An exogenous state may carry several vectors on one dimension.
Each vector is written under `grid:` with its name:

```yaml
      - description: "Household type"
        state: "h"
        type: "exogenous"
        grid:
          β: [0.9666, 0.9866]
          is_P: [0.0, 1.0]
        transition: "[1.0 0.0; 0.0 1.0]"
        equilibrium_distribution: [0.5, 0.5]
```

The equations use the names of the vectors, here `β` and `is_P`.
The vectors have the same length, and they move together.
A household in the second state has both the second value of `β` and the second value of `is_P`.
The [two-beta tutorial](/tutorials/two-beta#4-the-yaml-the-type-dimension) explains this in more detail.
A single vector is written under `grid:` without a name, and the name of the state stands for its values.

### `transition`

*Exogenous states only.* The transition matrix of the state.
The matrix is square, with one row for each point of the grid.
It is written in the file, or returned by a function of the function file:

```yaml
      - description: "Household type"
        state: "is_S"
        type: "exogenous"
        grid: "[1.0, 0.0]"
        transition: "[1.0 0.0; 0.0 1.0]"
        labels: ["S", "H"]
        equilibrium_distribution: "[1 - sH, sH]"
```

An entry of a matrix that is written in the file is a number, or an expression in parameters and variables of the model.
A matrix that reads variables of the model is described in [Transitions that depend on the economy](#transitions-that-depend-on-the-economy).
A function of the function file returns a matrix of numbers.
An endogenous state has no `transition:` and no `equilibrium_distribution:`, because Helix builds the transition of an endogenous state from the choices of the agents.

### `process`

*Exogenous states only.* One function call that gives the whole state: its grid and its transition matrix together.
A state with `process:` has no `grid:`, no `transition:` and no `equilibrium_distribution:` beside it.

| Form | Example | Rule |
|---|---|---|
| The built-in function `rouwenhorst_discretization` | `process: "rouwenhorst_discretization(n = 7, ρ = 0.966, σ = 0.283)"` | An AR(1) process for $\log e$, discretized by the Rouwenhorst method |
| A function of the function file | `process: "income_process(n = 7)"` | The function returns the grid and the matrix under their names |

For `rouwenhorst_discretization`, `ρ` is the persistence of $\log e$, and `σ` is its standard deviation across agents.
The standard deviation of the innovation is then $\sigma\sqrt{1-\rho^2}$.
The grid is scaled so that the average of $e$ under the long-run distribution is 1.
`n` is a whole number, 2 or larger.
`ρ` lies between -1 and 1, and `σ` is positive ([HX-PARSE-DIM-FIELD](/reference/errors#HX-PARSE-DIM-FIELD)).

`rouwenhorst_discretization` is written under `process:` only, and `double_exponential` under `grid:` only ([HX-PARSE-DIM-GENERATOR](/reference/errors#HX-PARSE-DIM-GENERATOR), [HX-PARSE-DIMFN-CALL](/reference/errors#HX-PARSE-DIMFN-CALL)).

A function of the function file under `process:` returns a named tuple, with the names of the keys of the model file:

```julia
function income_process(; n)
    # ... compute the vector `points` and the matrix `P` ...
    return (grid = points, transition = P)
end
```

`grid` is a vector of numbers, and `transition` is a square matrix of numbers with one row for each point of the grid.
When the matrix is the identity matrix, the named tuple also gives `equilibrium_distribution`, a vector of shares.
Several named vectors are returned as a named tuple under `grid`, as in `grid = (ηj = [0.6, 1.4, 1.0], ret = [0.0, 0.0, 1.0])`.

### How a vector, a matrix, and a function call are written {#writing-values}

The same rules hold in `grid:`, `transition:`, `process:`, and `equilibrium_distribution:`, in the [`entry` section](#entry), and in the `path:` of an exogenous variable.

- **A vector** is written as Julia writes it, with commas between its entries: `"[0.0, 0.5, 1.0]"`. A vector may also be a YAML list. An entry is a number or an expression in parameters.
- **A matrix** is written as Julia writes it. Rows are separated by `;`, and the entries of a row are separated by spaces: `"[1-f f; s 1-s]"`. A matrix may also be a YAML list of rows. Julia reads `1-s` and `1 - s` as one entry, and `1 -s` as two entries.
- **A function** is called with its parentheses, and with its arguments between them: `"income_grid(n = 7, ρ = 0.9)"`. A function that takes no arguments is written `"income_grid()"`. A name without parentheses is never read as a function ([HX-PARSE-DIMFN-CALL](/reference/errors#HX-PARSE-DIMFN-CALL)).
- **The arguments of a built-in function** are written with their names, as `n = 200` ([HX-PARSE-DIM-FIELD](/reference/errors#HX-PARSE-DIM-FIELD)).
- **An argument** is a number, or an expression in parameters that have a value in the model file. A parameter that the steady state calibrates cannot be used, because Helix calls the function once, when it reads the model file.

Helix checks what a function returns in the same way as a value written in the file.
[Custom functions](/reference/user-functions) describes the function file.

### `envelope_var` and `envelope_condition`

*Required on every endogenous state, and not allowed on exogenous ones.*
The envelope condition gives the derivative of the value function with respect to the state.
For this reason, it is written together with its state:

```yaml
        envelope_var: "Va"
        envelope_condition: "Va = λ * (1 + r)"
```

The condition must read `<envelope_var> = <expression>` ([HX-PARSE-WELLPOSED](/reference/errors#HX-PARSE-WELLPOSED)).
In the first-order conditions, `Va(+1)` stands for the *expected* marginal value in the next period.
Helix takes the expectation over the exogenous states.

### `equilibrium_distribution`, `labels`

Whether `equilibrium_distribution` is needed depends on the kind of transition matrix, as described in [Kinds of transition](#kinds-of-transition).
`labels` gives a name to each state of a gridless agent, and is read for such an agent only ([Gridless agents](#gridless-agents)).
`equilibrium_distribution` is a probability vector.
It is written as a vector, such as `[0.7, 0.3]` or `"[1 - sH, sH]"`, or as a call to a function of the function file that returns the vector ([How a vector, a matrix, and a function call are written](#writing-values)).
An entry is a number, or an expression in parameters that have a value in the model file. A parameter that the steady state calibrates cannot be used, because Helix fixes the shares when it reads the model file ([HX-PARSE-PROBVEC](/reference/errors#HX-PARSE-PROBVEC)).
It is given only when the transition matrix is the identity matrix; for any other matrix, Helix computes the distribution, and a given one stops the build ([HX-PARSE-REGIME-CONFLICT](/reference/errors#HX-PARSE-REGIME-CONFLICT)).
Where new agents enter is not a field of a state.
It is written once for the agent, in the [`entry` section](#entry).

## Kinds of transition

Helix reads the kind of an exogenous state from its transition matrix.
The kind is not declared in the file.

| Kind | The matrix | Example | What the model file adds |
|---|---|---|---|
| Ergodic | rows sum to one, not the identity | productivity | nothing more |
| Frozen | the identity | a permanent type | `equilibrium_distribution` |
| Leaky | some rows sum to less than one | age, with death | the shares of new agents, in the [`entry` section](#entry) |
| Dynamic | contains model variables | employment | nothing more |

Under an **ergodic** matrix, the long-run distribution follows from the matrix, and Helix computes it.
The matrix must be a valid Markov matrix.
Its entries must be non-negative, its rows must sum to one, and it must be irreducible and aperiodic ([HX-PARSE-MARKOV-REDUCIBLE](/reference/errors#HX-PARSE-MARKOV-REDUCIBLE), [HX-PARSE-MARKOV-PERIODIC](/reference/errors#HX-PARSE-MARKOV-PERIODIC)).
If an `equilibrium_distribution` is given for an ergodic state, the build stops, because the field would have no effect ([HX-PARSE-REGIME-CONFLICT](/reference/errors#HX-PARSE-REGIME-CONFLICT)).

A **frozen** matrix is the identity matrix, under which any split of the population across the states stays as it is.
The matrix therefore does not determine the split.
The split is given in `equilibrium_distribution`, for example `[0.5, 0.5]`.

A **leaky** matrix has a row that sums to less than one, and that row loses mass.
In an age dimension, the lost mass represents the oldest agents, who die.
For expectations, Helix uses the matrix as it is written.
The continuation value of an agent who dies is therefore zero.
For the distribution, new agents enter every period.
Where they enter is written in the [`entry` section](#entry) of the agent, which must name every leaky state.
The [OLG HANK tutorial](/tutorials/olg) has a worked example of a leaky dimension.

A **dynamic** matrix contains model variables, and it is rebuilt in every period from the values of that period.
Its derivative with respect to those variables is included in the Jacobian.
The [labor-search tutorial](/tutorials/labor-search) has an example.

An agent may have more than one leaky dimension, and a frozen dimension together with a leaky one.
This version of Helix does not support the following combinations:

- a dynamic dimension with `equilibrium_distribution` ([HX-PARSE-REGIME-CONFLICT](/reference/errors#HX-PARSE-REGIME-CONFLICT));
- a dimension that is both dynamic and leaky, such as a death rate that changes with the model variables ([HX-PARSE-LEAKY-DYNAMIC](/reference/errors#HX-PARSE-LEAKY-DYNAMIC)).

### Transitions that depend on the economy

In a dynamic matrix, every symbol that is not a parameter is read as a variable of the model:

```yaml
        transition: "[1-f f; s 1-s]"
```

A name that is neither a parameter nor a variable of the model stops the build, and the message gives the name ([HX-PARSE-EXPR-UNKNOWN](/reference/errors#HX-PARSE-EXPR-UNKNOWN)).
A matrix is constant when every name in it is a parameter with a value in the model file.

A dynamic matrix takes a different value at each point of the steady-state search and in each period of the path.
Helix checks the matrix at the point where the search starts, which is given by the values under `guesses:` and `fixed:` of the initial steady state.
Every variable that the matrix reads therefore needs a value there ([HX-PARSE-TRANSITION-EVAL](/reference/errors#HX-PARSE-TRANSITION-EVAL)).
At these values, every entry must be zero or positive, no row may sum to more than one, every state must be reachable from every other state, and the matrix must not move between its states in a fixed cycle ([HX-PARSE-TRANSITION-GUESSES](/reference/errors#HX-PARSE-TRANSITION-GUESSES)).
A dynamic matrix can be written in the file only.
A function of the function file returns a matrix of numbers.

## `entry` {#entry}

*Required when agents leave the distribution.* In some models, agents leave the distribution every period.
In an OLG model, for example, households die.
Agents leave along a leaky state, whose transition matrix has a row that sums to less than one ([Kinds of transition](#kinds-of-transition)).
The `entry:` section of the agent says where new agents enter the distribution.
It is written once for the agent, usually after `state_spec:` and before `policies:`:

```yaml
    entry:
      distribution:
        j: [1.0, 0.0, 0.0]    # all new agents enter at age 1
```

Under `distribution:`, each state that is named gets a vector of shares, one for each grid point of the state.
The shares must be zero or more, and they must sum to one.
The shares are given by grid position on every state, the endogenous states included: the third number is the share at the third grid point.
The vector is a YAML list of numbers, a vector expression in parameters such as `"[1 - m, m, 0]"`, or a call to a function in the function file that returns the vector, such as `"newborn_shares(3)"`.

Every leaky state must be named.
If a leaky state is not named, the build stops and names the state ([HX-PARSE-ENTRY](/reference/errors#HX-PARSE-ENTRY)).
A state that is not named takes a default:

- an endogenous state: all new agents start at the first grid point;
- an ergodic state: its stationary distribution. For a dynamic state, this is the stationary distribution at the steady-state values;
- a frozen state: its `equilibrium_distribution`. If a frozen state is named, its shares must agree with its `equilibrium_distribution`.

Instead of a vector for each state, `distribution:` may be one call to a function in the function file that returns the whole joint array.
The array has one axis for each state, in the order in which the states are declared.

The section has two more keys, and both are optional.
`mass` is the mass of the new agents each period.
When `mass` is left out, the new agents replace exactly the agents who leave, and the total mass of the distribution stays one.
`growth` is the factor by which the population grows each period, such as `"1 + n_pop"`.
When `growth` is left out, it is one.
The page [Population and scaling](/reference/population-and-scaling) explains `mass` and `growth` with a worked example.

The values of the section may read parameters, but not model variables.
In this version of Helix, the `entry:` section is for agents with a leaky state.

In the workspace form, this section is the Entry section of the agent, under the table of its states.
The Entry section shows the leaky states first, because each of them must be named.
The other states, `mass`, `growth`, and the function for the joint array are under **Additional specifications**.

## `policies`

*Required.* One entry for each choice of the agent, with its first-order condition:

```yaml
    policies:
      - description: "Consumption"
        policy: "c"
        expression: "λ = c^(-γ)"
      - description: "Assets"
        policy: "a"
        expression: "β * Va(+1) + μ = λ"
```

Every entry gives one equation under `expression:`, with one `=` sign and an expression on each side of it ([HX-PARSE-EQUATION-FORM](/reference/errors#HX-PARSE-EQUATION-FORM)).
The same holds for the entries of `constraints:`, `definitions:` and `aggregates:`.
The only entry that is not an equation is an inequality constraint.
Every endogenous state `a(-1)` needs exactly one policy named `a` ([HX-PARSE-HET-STRUCTURE](/reference/errors#HX-PARSE-HET-STRUCTURE)).
Other policies, such as hours, are added as needed.
The first-order condition is written in the form that the maximization gives.
It does not have to be solved for the policy.

In the equations of the agent, the timing is read as follows:

- A bare `a` is the choice made in this period, and `a(-1)` is the state the agent starts the period with.
- `Va(+1)` is the expected marginal value in the next period, evaluated at the chosen `a`.
- Aggregate variables, such as `r` and `w`, take their values in the current period.
- A lead on a state, such as `a(+1)`, is not allowed ([HX-PARSE-ESV-LEAD](/reference/errors#HX-PARSE-ESV-LEAD)).

Helix builds the solver for the agent from these equations.
It inverts the first-order conditions to obtain the steps of the endogenous grid method [@carroll2006].
Each group of equations that must be solved together may have at most three unknowns ([HX-BUILD-SCC](/reference/errors#HX-BUILD-SCC)).

## `constraints`

*Required on an agent with a grid.* One entry for each constraint, with its multiplier:

```yaml
    constraints:
      - description: "Budget-constraint multiplier"
        multiplier: "λ"
        expression: "c + a = (1 + r)*a(-1) + w*e*n"
      - description: "Borrowing-constraint multiplier"
        multiplier: "μ"
        expression: "a >= 0"
```

An **equality** constraint, such as the budget constraint, is solved together with the first-order conditions.
The solution also determines its multiplier.

An **inequality** constraint may bind at some points of the grid and not at others.
Helix considers every combination of binding and slack constraints.
With $M$ inequality constraints, there are $2^M$ such combinations, called branches.
Each point of the grid is solved on the branch whose complementary-slackness conditions hold at that point.
The model file gives only the constraint, and Helix derives the Karush-Kuhn-Tucker conditions from it.
An inequality must be written as a lower bound on the policy of an endogenous state, `a >= bound`.
The name of the policy stands alone on the left, and the bound is a number or a parameter.
The sign may be written `>=` or `≥`.
A constraint written with `>` or `<`, or with a sum on the left, stops the build ([HX-PARSE-CONSTRAINT-FORM](/reference/errors#HX-PARSE-CONSTRAINT-FORM)).
A constraint written with `<=` also stops the build, because Helix does not solve an upper bound on a policy ([HX-PARSE-CONSTRAINT-UPPER](/reference/errors#HX-PARSE-CONSTRAINT-UPPER)).
The multiplier is zero where the constraint is slack, and positive where it binds.
For this reason, the first-order condition is written with `+ μ`, as in the example above.

## `definitions`

*Optional.* Named quantities at the level of the household, each determined by its own equation:

```yaml
    definitions:
      - description: "Labor hours supplied"
        defined_var: "n"
        expression: "n = 1"
```

A definition takes a value at every point of the state space of the agent.
It may use choices, states, aggregate variables, parameters, and other definitions.
The other equations of the agent may use it by name.
The expression must read `<defined_var> = …` ([HX-PARSE-SCHEMA-KEY](/reference/errors#HX-PARSE-SCHEMA-KEY)).

A definition is a household-level quantity, so it is not an aggregate variable.
Aggregate equations cannot use it.
A quantity that is the same for every household, such as the interest rate, is defined by a representative agent instead.
An aggregate is made from a definition by adding the definition up with $\Sigma(\cdot)$.

## `aggregates`

*Optional.* Sums over the distribution, each of which determines an aggregate variable:

```yaml
    aggregates:
      - description: "Aggregate capital stock"
        aggregate_var: "K"
        expression: "K = Σ(a)"
      - description: "Aggregate effective labor supply"
        aggregate_var: "Ls"
        expression: "Ls = Σ(n*e)"
```

The expression must read `<aggregate_var> = Σ(<expression>)`, with a single $\Sigma$ as the whole right-hand side ([HX-PARSE-AGG-MALFORMED](/reference/errors#HX-PARSE-AGG-MALFORMED)).
Inside $\Sigma$, the expression may use policies, definitions, exogenous states, and the vectors named under their `grid:`, parameters, the current values of aggregate variables, and the lagged endogenous state, `a(-1)`.
Other time shifts are not allowed ([HX-BUILD-HET-AUX-SHIFT](/reference/errors#HX-BUILD-HET-AUX-SHIFT)).
An indicator vector is 1 for the households in a group and 0 for all other households.
With an indicator vector, $\Sigma$ gives the total for that group.
For example, `Bp = Σ(is_P*b)` is the bond holdings of the patient type.

$\Sigma$ adds up over the distribution at the beginning of the period.
`K = Σ(a)` is therefore the capital held at the end of the period.
The capital used in production in the next period is `K(-1)`.
Each aggregate is an ordinary variable of the model, introduced by its entry.
The character is `Σ`, the Greek capital sigma, and not the summation sign `∑`.

## Gridless agents

An agent whose endogenous states have no grid is *gridless*.
Every exogenous state of a gridless agent has the identity matrix as its transition matrix ([HX-PARSE-GL-IDENTITY](/reference/errors#HX-PARSE-GL-IDENTITY)), and an `equilibrium_distribution` ([HX-PARSE-GL-EQDIST](/reference/errors#HX-PARSE-GL-EQDIST)).
Within each exogenous state, all agents are the same.
The distribution is therefore concentrated at one point in each state, and no grid is needed.
The TANK model is the standard example.
It has two types of household, savers and hand-to-mouth households, in fixed proportions.

Helix writes a gridless agent into the aggregate system, with one copy of each equation for each state.
The copies are named after the state labels.
For example, with `labels: ["S", "H"]`, the consumption policy `c` becomes `c__S` and `c__H`.
Without `labels:`, the types are labeled `s1`, `s2`, and so on.
The Results tab of the workspace shows the copies with the type label as a subscript, as $c_S$ and $c_H$.
The population weights come from `equilibrium_distribution`.
$\Sigma$ becomes the weighted sum over the states.

The constraints of a gridless agent must be equalities ([HX-PARSE-GL-KKT](/reference/errors#HX-PARSE-GL-KKT)).
In some states, a constraint may reduce to `0 = 0`.
An example is a market-access restriction that applies to only one type.
In such a state, Helix replaces the constraint by setting its multiplier to zero.

## Limits of this version {#limits}

This version of Helix has the following limits:

- A model may have one agent on a grid and any number of gridless agents.
- A heterogeneous agent has at least one endogenous state ([HX-PARSE-HET-STRUCTURE](/reference/errors#HX-PARSE-HET-STRUCTURE)).
- An agent on a grid has at least one exogenous state whose transition matrix is not the identity matrix. Without such a state, nothing moves agents along the grid ([HX-PARSE-GRID-UNMOVED](/reference/errors#HX-PARSE-GRID-UNMOVED)).
- The endogenous states of an agent either all have a grid or all have none ([HX-PARSE-MIXED-GRIDS](/reference/errors#HX-PARSE-MIXED-GRIDS)).
- An agent on a grid has one or two endogenous states with a grid, as in the two-asset HANK model. A third stops the build when Helix reads the model file ([HX-PARSE-ENDOG-STATES](/reference/errors#HX-PARSE-ENDOG-STATES)).
- A group of the equations of the agent that must be solved together may have at most three unknowns.
- A transition matrix that reads model variables may not be leaky, and the `entry:` section may read parameters only.
- Inequality constraints may only be lower bounds on endogenous states, and only an agent with a grid may have them.

The [What Helix can do](/about) page lists the extensions we plan to build.
