---
title: Population and scaling
standfirst: This page describes how Helix counts agents when some of them leave and new ones enter. It covers the number of entrants, the growth factor, the size of the population, and what the aggregates measure.
---

## The distribution step {#the-distribution-step}

In a model where agents leave, such as an OLG model, the distribution moves from one period to the next in two parts.
First, the agents who stay move to their new states.
Then, new agents enter.

Let $D_t$ denote the distribution in period $t$: the mass of agents at each state.
Let $S_t$ denote the mass of the agents who stay, at the states they move to.
$S_t$ comes from $D_t$, the transition matrices, and the policies, as in any other model.
The next distribution is

$$
D_{t+1} = \frac{S_t + b \cdot e}{g}.
$$

The three new objects come from the `entry:` section of the agent ([Agent blocks](/reference/agent-blocks)):

| Symbol | Key | Meaning | When the key is left out |
|---|---|---|---|
| $e$ | `distribution` | where the entrants start, as shares that sum to 1 | see [Agent blocks](/reference/agent-blocks) |
| $b$ | `mass` | the mass of entrants each period | entrants replace exactly the agents who left |
| $g$ | `growth` | the factor by which the population grows each period | 1 |

The rest of this page explains $b$ and $g$ with one small example.

## A worked example: three ages {#three-ages}

A household lives for at most three periods.
It survives from age 1 to age 2 with probability 0.9, and from age 2 to age 3 with probability 0.8.
After age 3 it dies.
All entrants start at age 1.

### Giving the mass of entrants {#given-mass}

Suppose the `entry:` section says `mass: 0.3333`, so one third enters each period, and leaves out `growth`, so $g = 1$.
In the steady state, the mass at each age is

| Age | Mass | Why |
|---|---|---|
| 1 | 0.333 | the entrants |
| 2 | 0.300 | 0.9 of age 1 |
| 3 | 0.240 | 0.8 of age 2 |
| Total | 0.873 | |

The total mass of the population is 0.873, not 1.
Helix does not require it to be 1.
With a given mass of entrants, the size of the population is an outcome of the model.

There is a simple formula for it.
In the steady state, the population is the same size every period, so the entrants replace exactly the agents who die.
If $s$ is the share of the population that survives from one period to the next, then $\text{Pop} = s \cdot \text{Pop} + b$, and

$$
\text{Pop} = \frac{b}{1 - s}.
$$

Here $s = (0.9 \times 0.333 + 0.8 \times 0.300)/0.873 = 0.618$, and $0.333 / (1 - 0.618) = 0.873$.

### Leaving the mass out {#default-mass}

When `mass` is left out, Helix chooses the mass of entrants each period so that the total mass is 1.
In the example, this mass is 0.382, because $0.382 \times (1 + 0.9 + 0.9 \times 0.8) = 1$.

| Age | Mass |
|---|---|
| 1 | 0.382 |
| 2 | 0.344 |
| 3 | 0.275 |
| Total | 1.000 |

The shares across ages are the same as before: 0.382, 0.344, and 0.275 are 0.333, 0.300, and 0.240 divided by 0.873.
Only the scale differs.
At given prices, the mass of entrants scales the distribution and nothing else.
It matters for the model only through the equations that read totals, such as a market-clearing condition that sets the total supply of labor.

## A growing population {#growth}

With `growth: 1.02`, the population grows by 2% each period.
Helix then measures the distribution in units of the growing population, so that it can have a steady state.
This is the usual detrending: in the step above, everything is divided by $g$.

In the example, with `mass` left out, the masses become

| Age | Mass |
|---|---|
| 1 | 0.388 |
| 2 | 0.343 |
| 3 | 0.269 |
| Total | 1.000 |

The young are a larger share than before, because each cohort is 2% larger than the one before it.
The mass of entrants that keeps the total at 1 is now $b = 0.396$: it replaces the agents who died, and it adds the 2% growth.
In general, with both keys given, $\text{Pop} = b/(g - s)$.

The transition matrix is written as it is, with the survival probabilities 0.9 and 0.8.
It is not divided by $g$.

## What the aggregates measure {#aggregates}

An aggregate such as `K = Σ(a)` sums a quantity over the distribution: $K = \sum_i a_i D_i$.
It is therefore measured in the units of $D$.

- With `mass` left out, the total mass is 1, so $K$ is the average per head of the population.
- With `mass` given, $K$ is the total for a population of size $\text{Pop}$. The aggregate equations must be written for totals, and `Σ(1)` gives $\text{Pop}$ itself.
- With `growth`, $K$ is measured in units of the growing population.

## Three different "sums to 1" {#sums-to-one}

Three different things in a model sum to 1, and only the first is a requirement.

1. The shares of entrants, $e$. Each vector under `distribution:` must sum to 1, and Helix checks it.
2. The stationary distribution of an ergodic transition matrix, and the `equilibrium_distribution` of a frozen state. These are shares, so they sum to 1.
3. A normalization of the model, such as productivity with a mean of 1 in the Rouwenhorst discretization. The built-in `rouwenhorst_discretization` normalizes the mean to 1 itself. For a grid that is written out or that comes from a function, the normalization is a choice of the modeler, and Helix does not require it.

The total mass of the distribution, $\sum_i D_i$, is 1 only when `mass` is left out.

## Growth and the aggregate equations {#growth-and-stocks}

With `growth`, the aggregate equations must be written in the same detrended units as the distribution.
The rule is this: a stock carried from one period to the next is divided by $g$.
Last period's capital per head, $K_{t-1}$, is spread over a population that is $g$ times larger this period, so this period it is $K_{t-1}/g$ per head.

For example, a model with the growth factor $g = 1 + n_{pop}$ writes its production function, its capital accumulation, and its government budget in this way:

```yaml
- expression: "Y = Z * (K(-1)/(1 + n_pop))^α * LD^(1 - α)"
- expression: "K = (1 - δ)*K(-1)/(1 + n_pop) + I"
- expression: "Bg = (1 + rb)*Bg(-1)/(1 + n_pop) - (Rev - Tr)"
```

Each lagged stock, `K(-1)` and `Bg(-1)`, is divided by $1 + n_{pop}$.

Helix cannot check this rule.
If a lagged stock is not divided by $g$, the equations describe a different model, and Helix solves that model without a warning.
