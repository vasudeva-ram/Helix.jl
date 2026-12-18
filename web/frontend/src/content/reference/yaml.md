---
title: YAML reference
standfirst: This page describes the model file as a whole. It lists the parts of the file, and the rules that apply to the whole file. Each part has its own page.
---

## A complete model file

A Helix model is written in one YAML file.
The file below is the Krusell-Smith model from the [tutorials](/tutorials/krusell-smith), with its comments removed:

```yaml
name: "Krusell-Smith (RBC with heterogeneous households)"

agents:

  - agent_name: "Household"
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
    policies:
      - description: "Consumption (KS-3)"
        policy: "c"
        expression: "λ = c^(-γ)"
      - description: "Assets (KS-4)"
        policy: "a"
        expression: "β * Va(+1) + μ = λ"
      - description: "Labor hours supplied (KS-6)"
        policy: "n"
        expression: "n = 1"
    constraints:
      - description: "Budget-constraint multiplier (KS-1)"
        multiplier: "λ"
        expression: "c + a = (1 + r)*a(-1) + (w*e*n)"
      - description: "Borrowing-constraint multiplier (KS-2)"
        multiplier: "μ"
        expression: "a >= 0"
    aggregates:
      - description: "Aggregate capital stock (KS-12)"
        aggregate_var: "K"
        expression: "K = Σ(a)"
      - description: "Aggregate consumption (KS-13)"
        aggregate_var: "C"
        expression: "C = Σ(c)"
      - description: "Aggregate effective labor supply (KS-14)"
        aggregate_var: "Ls"
        expression: "Ls = Σ(n*e)"

  - agent_name: "Firm"
    policies:
      - description: "Capital services demanded (KS-7)"
        policy: "K̃"
        expression: "rk = α * Z * K̃^(α-1) * Ld^(1-α)"
      - description: "Labor demand (KS-8)"
        policy: "Ld"
        expression: "w = (1-α) * Z * K̃^α * Ld^(-α)"
    definitions:
      - description: "Net interest rate (KS-11)"
        defined_var: "r"
        expression: "r = rk - δ"
      - description: "Aggregate output (KS-A1)"
        defined_var: "Y"
        expression: "Y = Z * K̃^α * Ld^(1-α)"
      - description: "Gross investment (KS-A2)"
        defined_var: "I"
        expression: "I = K - (1-δ) * K(-1)"
      - description: "Price level (KS-15)"
        defined_var: "P"
        expression: "P = 1"

markets:
  - description: "Real wage (KS-9)"
    clearing_var: "w"
    expression: "Ld = Ls"
  - description: "Rental rate of capital (KS-10)"
    clearing_var: "rk"
    expression: "K̃ = K(-1)"

calibration:
  parameters:
    - param: "β"
      description: "Household discount factor (the value found by the calibrated version targeting r = 0.005)"
      value: 0.9930354021996971
    - param: "γ"
      description: "Coefficient of relative risk aversion"
      value: 1.0
    - param: "α"
      description: "Capital share in production"
      value: 0.33
    - param: "δ"
      description: "Depreciation rate"
      value: 0.08

  steady_states:
    initial:
      fixed:
        Z: 1.0
      guesses:
        w: 1.3, (0.0, Inf)
        K̃: 7.5, (0.0, Inf)
        rk: 0.085, (0.0, 1.0)

exogenous_vars:
  - variable: "Z"
    description: "Aggregate technology"
    path: "ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)"

solution:
  method: "perturbation"
  solver: "gmres"
  computational_params:
    - param: "T"
      description: "Truncation horizon: number of transition periods"
      value: 150
    - param: "ε"
      description: "Convergence tolerance"
      value: 1.0e-8
```

## The parts of the file

| Key | Holds | Page |
|---|---|---|
| `name` | the name of the model | — |
| `function_file` | a Julia file of functions that the model uses (optional) | [Custom functions](/reference/user-functions) |
| `agents` | the agents, each with its states, policies, constraints, definitions, and aggregates | [Agent blocks](/reference/agent-blocks), [Aggregate variables and equations](/reference/aggregates#representative-agents) |
| `markets` | the markets, each with its clearing variable | [Aggregate variables and equations](/reference/aggregates#markets) |
| `calibration` | `parameters` and `steady_states` | [Parameters](/reference/parameters), [Steady state](/reference/steady-state) |
| `exogenous_vars` | the exogenous variables and their paths | [Aggregate variables and equations](/reference/aggregates#exogenous-variables) |
| `solution` | the method, the solvers, and the horizon | [Solution and solver options](/reference/solution) |

The page [Writing a model in Helix](/reference/writing-a-model#agents-in-markets) describes the idea behind this arrangement of the file.

## Rules for the whole file

### Names

Variables, parameters, and states are named with Julia identifiers.
Names are case-sensitive, so `e` and `E` are different names.
Unicode names such as `β`, `π`, or `ε_m` are encouraged, because they keep the file close to the equations as they are written on paper.
In the workspace and in the Julia REPL, a Greek letter is typed as its LaTeX name followed by Tab.
For example, `\beta` followed by Tab gives `β`.
A letter with an accent is typed in the same way.
In the workspace, `\tilde{K}` followed by Tab gives `K̃`, and `\hat{x}` and `\bar{x}` give `x̂` and `x̄`.
In the Julia REPL the accent is typed after its letter, as `K\tilde` followed by Tab, and the workspace accepts this form too.
In a file written in a text editor, the simplest way is to copy the name from the workspace or from the REPL.
Helix does not read `\tilde{K}` in a file: only the workspace turns it into `K̃`.
Inside double quotes, a name can also be written with the code of its accent: `"K\u0303"` is read as `K̃`, and `\u0302` and `\u0304` give a hat and a bar.
This works in an expression, as in `"Y = Z * K\u0303^α * Ld^(1-α)"`, and in a key under `guesses:` when the key is in quotes, as in `"K\u0303": 7.5, (0.0, Inf)`.
A file that passes through the form is written with `K̃` itself.
`K̃` is a name of its own, different from `K`.

The names `T`, `ε`, `dx`, and `n_v` are reserved for Helix's own use, and a variable cannot have one of them ([HX-PARSE-RESERVED-NAME](/reference/errors#HX-PARSE-RESERVED-NAME)).
Every name that an expression uses must be declared in the model.
The only exceptions are `Inf` and `NaN`, and the constants defined in the function file of the model.
Helix does not fall back on the names that Julia defines.
An undeclared `π` therefore stops the build ([HX-PARSE-EXPR-UNKNOWN](/reference/errors#HX-PARSE-EXPR-UNKNOWN)) instead of meaning 3.14159.
A model may still declare `π` as a variable, as the tutorials do for inflation (see [Parameters](/reference/parameters#names-that-julia-already-uses)).

### Descriptions

`description:` is optional everywhere.
A variable's description is its label in figures and messages.
For this reason, it should be short: a few words that name the variable, such as "Consumption" rather than "FOC for consumption".
The tutorial files end each description with the tag of the equation, such as `(KS-3)`, so that a search for the tag finds the same equation in the file and in the tutorial.

### Expressions and time shifts

An equation is a string with one `=` sign.
A variable's value in another period is written with an integer shift.
`K(-1)` is the value in the previous period, and `π(+1)` is the value in the next period.
Stocks follow the end-of-period convention, as in Dynare.
`K` is chosen at the end of the period, and the stock used in production in period $t$ is therefore `K(-1)`.
An endogenous state of a heterogeneous agent is declared with its lag, as `a(-1)`.
The functions that an expression may use are listed on the page [Aggregate variables and equations](/reference/aggregates#functions).
Helix reads a model file as mathematics, and never runs it as Julia code.
An expression may contain numbers, the names declared in the model, time shifts, the functions on that list, and the functions in the function file of the model.
Nothing else is allowed.

$\Sigma(\cdot)$ is allowed only in the `aggregates:` list of a heterogeneous agent.

### Numbers and strings

A number may be written as it is, such as `0.33` or `1.0e-8`.
Anything that Helix evaluates, such as an equation, an expression-valued parameter, or a `STEADY()` tag, is written as a string.
In YAML, quotes are optional for most strings.
Using them anyway prevents YAML from reading a string in a way that was not intended.
The tutorial files quote every expression.
Comments start with `#`.

### Checks

Helix checks the keys of every section of the file, `solution:` included.
It stops at a key that it does not recognize, and the message lists the keys that are allowed there ([HX-PARSE-SCHEMA-KEY](/reference/errors#HX-PARSE-SCHEMA-KEY)).
A model file has an `agents:` section, and a file without one is refused ([HX-PARSE-NO-AGENTS](/reference/errors#HX-PARSE-NO-AGENTS)).

## The workspace form

The **Build** tab of the workspace writes the same file from a form.
The **YAML** view shows the file as the form is filled in.
The sections of the form correspond to the parts of the file:

| Form section | File |
|---|---|
| The name, at the top | `name` |
| The function file, shown when the model has one, or added with **Add function file** under **More** | `function_file` |
| Agents | `agents` |
| Markets | `markets` |
| Exogenous variables | `exogenous_vars` |
| Parameters | `calibration.parameters` |
| Steady state | `calibration.steady_states` |
| Solution settings | `solution` |

A file written in an editor can be uploaded into the workspace.
A model built in the workspace can be downloaded as a file and solved from Julia.
