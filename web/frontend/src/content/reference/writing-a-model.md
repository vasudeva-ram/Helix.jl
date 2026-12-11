---
title: Writing a model in Helix
standfirst: This page explains the ideas behind a Helix model. It describes what you write and what Helix does, how a model is written as agents who interact in markets, and how Helix describes heterogeneity. It is a good page to read before the first tutorial.
---

## You write the economics, and Helix does the numerical work

A DSGE model has two parts.
The first part is the economics: who the agents are, what they choose, which constraints they face, and how markets bring their choices together.
The second part is the numerical work: finding a steady state, computing derivatives, and solving for the path of every variable after a shock.

Helix is designed so that you can *focus on the economics*.
You write the first part, and Helix does the second.

This is what you write:

- the agents of the model, with the equations that come from the problem of each agent;
- the markets in which the agents meet;
- the parameters, and what you know about the steady state;
- the shock, or the change in policy, that you want to study.

This is what Helix does with it:

- it works out the order in which the equations can be solved;
- it finds the steady state;
- it computes the Jacobian of the model;
- it solves for the path of every variable.

You write the model, and not the solution method.
This holds for every model that Helix solves.
An RBC model, a New Keynesian model, a model with heterogeneous households and a model with a life cycle are all written in the same way, and Helix solves them with the same steps.

The rest of this page describes the two ideas that a Helix model is built on.
The first idea is that a model is a set of agents who interact in markets.
The second idea is a simple way to describe how agents differ from each other.

## A model is a set of agents who interact in markets {#agents-in-markets}

Every macroeconomic model has agents: households, firms, a central bank, a government.
Each agent has a problem.
A household chooses consumption and savings to maximize utility, subject to a budget constraint.
A firm chooses capital and labor to maximize profits.
The equations of the model come from these problems.

In Helix, the model is organized in the same way.
Each agent has its own part of the model, and that part holds everything that the problem of the agent determines.

### The parts of an agent

The equations of an agent are written in a few lists:

- **States** (`state_spec:`) are the state variables of the agent. Each state that the agent chooses is written with its envelope condition.
- **Policies** (`policies:`) are the first-order conditions of the agent, one for each choice. Each policy determines one variable, which is the choice.
- **Constraints** (`constraints:`) are the budget constraints, production constraints and inequality constraints of the problem. Each constraint determines its multiplier.
- **Definitions** (`definitions:`) are identities that follow from the problem. Two examples are the Fisher equation, which follows from the nominal budget of a household, and `r = rk − δ`, which follows from the rental decision of a firm. Each definition determines one variable.
- **Aggregates** (`aggregates:`) belong to a heterogeneous agent only. They are sums over the distribution of the agent, such as `K = Σ(a)`. The section on heterogeneity below describes them.

Not every agent optimizes.
A central bank that follows a Taylor rule, a government that balances its budget, and a union that sets a wage all follow rules of behavior.
Such an agent is written in the same way, and its rule takes the place of a first-order condition.

A definition that holds for the whole economy, such as the interest rate that every household faces, may be written with any representative agent.
The model is easier to read when each definition is placed with the problem it follows from.

You may also enter equations that you simplified by hand.
For example, the Phillips curve of a representative-agent model can be entered as one equation, with its first-order and envelope conditions already combined.
A heterogeneous agent is different.
Its states and envelope conditions must be written out, because Helix builds the solution of its problem from them.

### Markets

The agents meet in **markets**.
A market has a demand, a supply, and a price.
Each of the three is either determined by an agent or free.
The clearing condition of the market determines the one that is free.
Usually this is the price.
When an agent sets the price, as a union sets the wage, the clearing condition determines a quantity instead.

You write the clearing condition as one equation, and you name the variable that it determines (`clearing_var:`).
Helix does not check the economics of a market.
That is left to you.

When none of the three is free, the clearing condition is implied by the other equations of the model.
This is Walras' law.
Such a market is not written in the model.
In the tutorials, the table of markets still names it, so that you can see which condition was left out and why.

### An example {#side-by-side}

Here is the firm of the Krusell-Smith model, and the two markets in which it meets the household:

```yaml
agents:
  - agent_name: "Firm"
    policies:
      - description: "Capital services demanded"
        policy: "K̃"
        expression: "rk = α * Z * K̃^(α-1) * Ld^(1-α)"
      - description: "Labor demand"
        policy: "Ld"
        expression: "w = (1-α) * Z * K̃^α * Ld^(-α)"
    definitions:
      - description: "Net interest rate"
        defined_var: "r"
        expression: "r = rk - δ"

markets:
  - description: "Real wage"
    clearing_var: "w"
    expression: "Ld = Ls"
  - description: "Rental rate of capital"
    clearing_var: "rk"
    expression: "K̃ = K(-1)"
```

The firm chooses capital services and labor, so it has two policies, and each policy is the first-order condition for that choice.
The interest rate is a definition.
The wage clears the labor market, and the rental rate clears the market for capital services.
Nothing in the file declares `K̃`, `Ld`, `w`, `rk` or `r`.
Each is introduced by the entry that determines it.

### Two things to know from the start

**Every entry introduces one variable and gives one equation.**
There is no separate list of variables to declare.
A variable enters the model as the policy of an agent, the multiplier of a constraint, a definition, an aggregate, or the clearing variable of a market.
The model therefore always has as many equations as variables, and you can see at a glance where each variable comes from.
Every tutorial has a table with the heading "the model is square", which names the agent or the market that determines each variable.
The model file follows that table.

**The equations are written as the problem gives them.**
The first-order conditions, the constraints with their multipliers, and both sides of every market appear as separate equations.
You do not need to substitute one equation into another to make the model smaller.
Helix does that work when it solves the model.
The model stays close to the mathematics on paper, and it is easier to check.

A model written in this way must also state some assumptions that textbooks often leave implicit.
Two examples are a goods price of one in a real model, and output that is determined by demand in a New Keynesian model.

### What Helix checks

- A model has at least one agent ([HX-PARSE-NO-AGENTS](/reference/errors#HX-PARSE-NO-AGENTS)).
- Every agent has a name, and no two agents have the same name ([HX-PARSE-AGENT-NAME](/reference/errors#HX-PARSE-AGENT-NAME)).
- Every entry has both its variable and its equation ([HX-PARSE-ENTRY-HALF](/reference/errors#HX-PARSE-ENTRY-HALF)), and every equation has one `=` ([HX-PARSE-EQUATION-FORM](/reference/errors#HX-PARSE-EQUATION-FORM)).
- The states, policies, multipliers, envelope variables and definitions of a heterogeneous agent can be read only in the entries of that agent. The other agents and the markets read its aggregates instead ([HX-PARSE-AGENT-SCOPE](/reference/errors#HX-PARSE-AGENT-SCOPE)).

In the workspace, the **Build** tab has a form with one section for each agent and one for the markets.
The form writes the model file for you.
The [RBC tutorial](/tutorials/rbc) goes through a complete model in this way, one agent at a time.

## What heterogeneity means in Helix

In a representative-agent model, one household stands for all households.
In a heterogeneous-agent model, households differ from each other.
Some are rich and some are poor, some are young and some are old, and some have a job and some do not.
Helix then tracks a whole *distribution* of households, and not a single one.
The heterogeneous agent of a model does not have to be a household.

Agents differ along **dimensions**.
Productivity is one dimension, assets are another, and age is a third.
Each dimension is a state variable of the agent.
If the value function of a household is $V(a, e)$, with assets $a$ and productivity $e$, then the household has two dimensions of heterogeneity.

Helix describes every dimension by the same three things:

1. the **states** that the agent can be in, such as the levels of productivity;
2. a **transition matrix**, which gives the probability of moving from each state to each other state from one period to the next;
3. an **equilibrium distribution**, which gives the share of agents in each state in the steady state.

You do not provide all three.
For each dimension, you provide what only the economist can know, and Helix derives the rest.
The chart below shows what you provide, one question at a time.
The rest of this section explains each answer.

<div class="hx-flow" role="figure" aria-label="What Helix needs for each kind of agent and each kind of state">
<div class="hx-flow-step"><div class="hx-flow-q">Is the agent a representative agent?</div><div class="hx-flow-yes"><span class="hx-flow-lab">Yes</span></div><div class="hx-flow-out">Only the equations of the agent are needed.</div></div>
<div class="hx-flow-no"><span class="hx-flow-lab">No</span></div>
<div class="hx-flow-step"><div class="hx-flow-q">Are the agents of each type all the same, as in the TANK model?</div><div class="hx-flow-yes"><span class="hx-flow-lab">Yes</span></div><div class="hx-flow-out">Provide the endogenous states without a grid. For each exogenous state, provide its types, the identity matrix and the equilibrium distribution.</div></div>
<div class="hx-flow-no"><span class="hx-flow-lab">No</span></div>
<div class="hx-flow-act">Provide the states of each dimension of the agent, as a grid. The questions below are answered for each dimension.</div>
<div class="hx-flow-down"></div>
<div class="hx-flow-step"><div class="hx-flow-q">Is the state endogenous, that is, chosen by the agent?</div><div class="hx-flow-yes"><span class="hx-flow-lab">Yes</span></div><div class="hx-flow-out">Nothing else is needed. Helix works out how agents move between the states from their choices.</div></div>
<div class="hx-flow-no"><span class="hx-flow-lab">No</span></div>
<div class="hx-flow-act">Provide the transition matrix of the state.</div>
<div class="hx-flow-down"></div>
<div class="hx-flow-step"><div class="hx-flow-q">Is the transition matrix ergodic?</div><div class="hx-flow-yes"><span class="hx-flow-lab">Yes</span></div><div class="hx-flow-out">Nothing else is needed. Helix computes the distribution from the matrix.</div></div>
<div class="hx-flow-no"><span class="hx-flow-lab">No</span></div>
<div class="hx-flow-step"><div class="hx-flow-q">Is the transition matrix the identity matrix?</div><div class="hx-flow-yes"><span class="hx-flow-lab">Yes</span></div><div class="hx-flow-out">Provide the equilibrium distribution, which is the share of agents in each state.</div></div>
<div class="hx-flow-no"><span class="hx-flow-lab">No</span></div>
<div class="hx-flow-step"><div class="hx-flow-q">Is the transition matrix leaky, with a row that sums to less than one?</div><div class="hx-flow-yes"><span class="hx-flow-lab">Yes</span></div><div class="hx-flow-out">Provide the entry rules, which say where new agents enter the distribution.</div></div>
<div class="hx-flow-no"><span class="hx-flow-lab">No</span></div>
<div class="hx-flow-stop">This version of Helix does not support such a transition matrix.</div>
</div>

A heterogeneous agent whose members are identical within each type, such as the household of the TANK model, is called a *gridless* agent.
Within each type, the distribution is a single point, so the endogenous states need no grid.
Agents cannot move between types, because an agent who moved would differ from the agents already in the new type.
Each exogenous state of a gridless agent therefore has the identity matrix, and an equilibrium distribution that gives the share of each type.
The page [Agent blocks](/reference/agent-blocks#gridless-agents) describes gridless agents in full.

A transition matrix that contains variables of the model counts as ergodic when it is ergodic at the values where the steady-state search starts.
A matrix that is leaky and contains variables of the model is not supported in this version of Helix.
The page [Grids and distributions](/reference/grids-and-distributions#ergodic) explains ergodic, identity and leaky matrices, and what Helix does with each.

What you provide depends first on whether the state is endogenous or exogenous.

**An endogenous state** is a state that the agent chooses.
Assets are the usual example: the household decides how much to save, and its savings are its assets in the next period.
For an endogenous state, you provide only the states, as a grid.
You do not provide a transition matrix, because how agents move along the grid is the outcome of their own choices.
Helix works it out from the first-order conditions of the agent.
It changes whenever prices change, so it could not be written down in advance.
The distribution over the grid follows from it.

**An exogenous state** is a state that the agent does not choose.
It changes by chance, or with age, or not at all.
Productivity is the usual example.
Nothing in the problem of the agent says how such a state moves, so this is something that you must say.
For an exogenous state, you therefore provide the states and the transition matrix.
The matrix tells Helix what kind of state it is, and whether anything more is needed:

| The exogenous state | An example | Besides the states and the matrix, you provide | Helix derives |
|---|---|---|---|
| It changes by chance | productivity | nothing more | the distribution, which the matrix determines |
| It never changes | patient and impatient households | the share of each type, because a matrix in which no agent moves cannot determine the shares | nothing more |
| Agents leave it | age, with death at the end | where new agents start, because the matrix says only how agents leave | the distribution |
| Its transitions depend on the economy | employment, when the chance of finding a job depends on the labor market | nothing more; the matrix is written with variables of the model | the matrix in each period, and the distribution |

For productivity, a built-in function can give both the states and the matrix from two numbers, the persistence and the standard deviation of the process.
The page [Agent blocks](/reference/agent-blocks#kinds-of-transition) describes each kind of state in full.

A heterogeneous agent is written like any other agent, with policies, constraints and definitions.
Two things are added.
The first is the grid, and the transition matrix where one is needed, on each of its states.
The second is a list of **aggregates**, which add up the choices of all agents over the distribution, as in $K = \Sigma(a)$ for the capital stock.
The other agents and the markets see only these aggregates.

For this reason, heterogeneity can be added to a model one dimension at a time, and the rest of the model does not change.
The Krusell-Smith model is the RBC model in which households differ in productivity and in assets.
Its firm, its markets and its shock are the same as in the RBC model.
A model with age adds one more state to the same household, and so does a model with employment status.
Helix combines the dimensions of an agent, and builds the distribution over all of them together.

The [Krusell-Smith tutorial](/tutorials/krusell-smith) introduces the heterogeneous agent step by step.
The later tutorials each add one kind of dimension: a permanent type in the [two-beta model](/tutorials/two-beta) and the [TANK model](/tutorials/tank), age in the [OLG HANK model](/tutorials/olg), and employment status in the [labor-search model](/tutorials/labor-search).

## What Helix does with the model

When you solve a model, Helix goes through four steps.
You can follow them in the **Monitor** tab of the workspace.

1. **It reads the model and orders the equations.** Many equations can be solved one after another, each for one variable. Helix finds this order, and only a small group of equations is left to be solved together.
2. **It finds the steady state.** You give the values that you want to impose, and starting guesses for the search. Helix can also find the value of a parameter that makes the steady state hit a target, such as the discount factor that gives a chosen interest rate.
3. **It computes the Jacobian.** The Jacobian says how every equation responds to a change in every variable in every period. For a heterogeneous agent, this includes how the choices of the agents and their distribution respond.
4. **It solves for the paths.** By default, Helix computes a first-order solution around the steady state, which gives the impulse responses to a shock. With one setting, it instead solves the full nonlinear model, which matters when a shock is large.

The page [Solution method](/reference/the-method) describes each step in detail.
You do not need to read it to use Helix.

## Where to go next

- The [tutorials](/tutorials) each work through one model, from its equations to its results. The [RBC tutorial](/tutorials/rbc) is the place to start, and the [Krusell-Smith tutorial](/tutorials/krusell-smith) comes next.
- The page [Aggregate variables and equations](/reference/aggregates) is the full reference for representative agents, markets and equations.
- The page [Agent blocks](/reference/agent-blocks) is the full reference for a heterogeneous agent and its dimensions.
- The page [YAML reference](/reference/yaml) shows a complete model file and lists its parts.
