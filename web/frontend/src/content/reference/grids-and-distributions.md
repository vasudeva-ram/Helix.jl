---
title: Grids and distributions
standfirst: This page describes how Helix builds the grids, the transition matrices, and the distribution of a heterogeneous agent.
---

Helix describes each dimension of heterogeneity by three things: a vector of states, a transition matrix, and an equilibrium distribution.
The model file gives some of them, and Helix builds the rest.
The [Agent blocks](/reference/agent-blocks#kinds-of-transition) page lists what the model file gives for each kind of dimension.
This page describes the methods that Helix uses.

The notation is close to that of the [Krusell-Smith tutorial](/tutorials/krusell-smith#41-states-the-dimensions-of-heterogeneity).
Productivity $e$ takes the values $e_1, \dots, e_n$, and $\pi_{kl}$ is the probability of moving from $e_k$ to $e_l$.
Assets $a$ take the values of a grid $a_1 < a_2 < \dots < a_N$.
$D_t(a_i, e_k)$ is the mass of households with assets $a_i$ and productivity $e_k$ at the start of period $t$.

## The Rouwenhorst discretization {#rouwenhorst}

`rouwenhorst_discretization` approximates an AR(1) process for log productivity,

$$
\log e' = \rho \log e + \sigma \sqrt{1-\rho^2}\, \varepsilon, \qquad \varepsilon \sim N(0, 1),
$$

by a Markov chain with $n$ states [@rouwenhorst1995].
Here $\rho$ is the persistence of $\log e$, and $\sigma$ is its standard deviation across households in the long run.
$\rho$ lies between -1 and 1, $\sigma$ is positive, and $n$ is 2 or larger ([HX-PARSE-DIM-FIELD](/reference/errors#HX-PARSE-DIM-FIELD)).

The transition matrix is built up one state at a time.
With $p = (1 + \rho)/2$, the matrix for two states is

$$
\Pi_2 = \begin{bmatrix} p & 1-p \\ 1-p & p \end{bmatrix}.
$$

The matrix for $m$ states is built from the matrix for $m - 1$ states:

$$
\Pi_m = p \begin{bmatrix} \Pi_{m-1} & \mathbf{0} \\ \mathbf{0}' & 0 \end{bmatrix}
+ (1-p) \begin{bmatrix} \mathbf{0} & \Pi_{m-1} \\ 0 & \mathbf{0}' \end{bmatrix}
+ (1-p) \begin{bmatrix} \mathbf{0}' & 0 \\ \Pi_{m-1} & \mathbf{0} \end{bmatrix}
+ p \begin{bmatrix} 0 & \mathbf{0}' \\ \mathbf{0} & \Pi_{m-1} \end{bmatrix},
$$

where $\mathbf{0}$ is a column of $m - 1$ zeros.
Every row except the first and the last is then divided by two, so that each row sums to one.

The values of $\log e$ are evenly spaced, $2\sigma / \sqrt{n-1}$ apart.
With this spacing, the chain has exactly the persistence $\rho$ and the long-run standard deviation $\sigma$ of the AR(1) process.
Finally, the values of $e$ are scaled so that the average of $e$ under the long-run distribution of the chain is 1.
The scaling does not change the persistence or the standard deviation of $\log e$.

The method works well for highly persistent processes, such as productivity in the Krusell-Smith model, where $\rho = 0.966$ [@kopecky2010].

## The double-exponential grid {#double-exponential}

`double_exponential` places $N$ points between `grid_min`, written $\underline{a}$, and `grid_max`, written $\bar{a}$:

$$
a_i = \underline{a} + \exp\big(\exp(u_i) - 1\big) - 1,
$$

where $u_1, \dots, u_N$ are evenly spaced between $0$ and $\log\big(1 + \log(1 + \bar{a} - \underline{a})\big)$.
The first point is $\underline{a}$, and the last point is $\bar{a}$.
The grid has at least 2 points, and $\underline{a}$ is below $\bar{a}$.
The points are close together near $\underline{a}$ and far apart near $\bar{a}$.
Near the borrowing constraint, the policy functions bend the most, so more points are needed there.

## Ergodic matrices and their distribution {#ergodic}

A transition matrix is _ergodic_ when it is irreducible and aperiodic.
It is irreducible when every state can be reached from every other state in some number of periods.
It is aperiodic when the chain does not cycle through the states in a fixed pattern.
For example, the matrix

$$
\begin{bmatrix} 0 & 1 \\ 1 & 0 \end{bmatrix}
$$

is irreducible, but it is not aperiodic: the households in the first state move to the second state, and back again, every period.

An ergodic matrix leaves exactly one distribution $d$ unchanged:

$$
d_l = \sum_{k=1}^{n} d_k \, \pi_{kl} \quad \text{for } l = 1, \dots, n, \qquad \sum_{l=1}^{n} d_l = 1.
$$

From any starting distribution, the distribution of households converges to $d$.
Helix checks both properties when it reads the model, and reports an error if either fails ([HX-PARSE-MARKOV-REDUCIBLE](/reference/errors#HX-PARSE-MARKOV-REDUCIBLE), [HX-PARSE-MARKOV-PERIODIC](/reference/errors#HX-PARSE-MARKOV-PERIODIC)).

A transition matrix that reads variables of the model has no single value when the file is read.
Helix checks such a matrix at the values under `guesses:` and `fixed:` of the initial steady state: no entry is negative, every row sums to one, every state can be reached, and the matrix does not move between its states in a fixed cycle ([HX-PARSE-TRANSITION-GUESSES](/reference/errors#HX-PARSE-TRANSITION-GUESSES)).

Helix computes $d$ by solving a linear system, rather than an eigenvalue problem.
It sets the mass of one state to one, solves the remaining equations for the other entries, and then divides every entry by their sum.
The state that is set to one is the first state.
A state with no mass cannot be set to one, so Helix checks the result.
If the first state holds less than a hundred-millionth of the mass of the heaviest state, Helix solves the system again with the heaviest state set to one.
Helix computes the joint distribution below in the same way.

## Frozen matrices and the equilibrium distribution {#identity}

Some exogenous states never change.
A patient household stays patient, and a household without access to credit never gains it.
The transition matrix of such a state is the identity matrix:

$$
\begin{bmatrix} 1 & 0 \\ 0 & 1 \end{bmatrix}.
$$

A matrix of this kind is called _frozen_, because no agent ever leaves its state.
The identity matrix is not ergodic, because no state can be reached from another state.
It also leaves every distribution unchanged.
A split of $[0.5, 0.5]$ across the two states stays as it is, and so does a split of $[0.2, 0.8]$.
The matrix therefore does not determine how the agents are split across the states.
The split is a fact about the economy, and it is given in the model file, under `equilibrium_distribution:` ([Agent blocks](/reference/agent-blocks#kinds-of-transition)).
For any other matrix, Helix computes the distribution itself, and a given `equilibrium_distribution` stops the build ([HX-PARSE-REGIME-CONFLICT](/reference/errors#HX-PARSE-REGIME-CONFLICT)).

No agent ever moves between the states of an identity matrix.
The agents in each state are therefore a separate population, with their own distribution over the other dimensions of the agent.
Helix computes the distribution of each population separately, with the linear system of the previous section.
It then multiplies the distribution of each population by the share of that population under `equilibrium_distribution:`.
When an agent has two dimensions with an identity matrix, each combination of their states is one population, and its share is the product of the two shares.

## Leaky matrices and the entry of new agents {#leaky}

In some models, agents leave the distribution.
In an OLG model, for example, households die.
The transition matrix of such a state has a row that sums to less than one.
The part of the row that is missing is the probability of leaving.
Take a household that lives for at most three periods.
It survives from age 1 to age 2 with probability 0.9, and from age 2 to age 3 with probability 0.8.
After age 3 it dies.
The transition matrix over the three ages is

$$
\begin{bmatrix} 0 & 0.9 & 0 \\ 0 & 0 & 0.8 \\ 0 & 0 & 0 \end{bmatrix}.
$$

The third row sums to zero, because every household of age 3 dies.
A matrix of this kind is called _leaky_, because mass leaves the distribution through it every period.

A leaky matrix on its own empties the distribution.
Some agents leave every period, and after enough periods no agent is left.
The only distribution that the matrix leaves unchanged is zero in every state.
A steady state with agents in it therefore needs new agents to enter every period.
Where they enter is a fact about the economy, and the matrix does not contain it.
It is given in the model file, in the `entry:` section of the agent ([Agent blocks](/reference/agent-blocks#entry)).
In the example, every new household enters at age 1.

When the `entry:` section leaves out the mass of new agents, the new agents replace exactly the agents who leave.
Helix then adds the entry of new agents to the matrix itself.
The mass that leaves each state is sent to the states where new agents enter.
In the example, the households who die at each age are replaced by new households at age 1, and the matrix becomes

$$
\begin{bmatrix} 0.1 & 0.9 & 0 \\ 0.2 & 0 & 0.8 \\ 1 & 0 & 0 \end{bmatrix}.
$$

Every row of this matrix sums to one.
Helix computes its distribution with the linear system of the section on ergodic matrices.
In the example, the distribution is $[0.382, 0.344, 0.275]$.

When the `entry:` section gives the mass $b$ of new agents, the total mass of the distribution is not fixed in advance.
Helix then solves the steady-state condition directly:

$$
d_l = \sum_{k=1}^{n} d_k \, \pi_{kl} + b \, e_l \quad \text{for } l = 1, \dots, n,
$$

where $e_l$ is the share of new agents who enter in state $l$.
In the example, with $b = 0.3333$, the distribution is $[0.333, 0.300, 0.240]$, and its total mass is 0.873.
The page [Population and scaling](/reference/population-and-scaling) explains the mass of new agents and a growing population with the same example.

Helix adds the new agents only to compute the distribution.
In the problem of the agent, the matrix is used as it is written, so an agent who leaves has no continuation value.

## The lottery {#the-lottery}

The savings policy $a'(a_i, e_k)$ rarely falls on a grid point.
When $a_j \le a' < a_{j+1}$, Helix places the household at $a_j$ with probability

$$
\omega = \frac{a_{j+1} - a'}{a_{j+1} - a_j},
$$

and at $a_{j+1}$ with probability $1 - \omega$ [@young2010].
The expected position of the household is then exactly its savings: $\omega\, a_j + (1 - \omega)\, a_{j+1} = a'$.
A policy below the first grid point is placed on the first point, and a policy above the last grid point on the last point.

For each value $e_k$ of productivity, these probabilities make a matrix $\Lambda^{e_k}_t$.
Its entry in row $i$ and column $j$ is the probability of moving from $a_i$ to $a_j$.
Each row has at most two non-zero entries, next to each other.
The matrix carries the subscript $t$ because the savings policy changes from period to period along a transition.

When an agent has two endogenous states, as in the two-asset HANK model, the lottery is applied to each of them.
The household is then spread over the four grid points around its choice, with the products of the two sets of probabilities.
An agent has one or two endogenous states with a grid, and a third stops the build when Helix reads the model file ([HX-PARSE-ENDOG-STATES](/reference/errors#HX-PARSE-ENDOG-STATES)).

## The joint distribution {#joint}

In period $t$, assets move by the lottery, and then productivity moves by $\Pi$:

$$
D_{t+1}(a_j, e_l) = \sum_{i=1}^{N} \sum_{k=1}^{n} D_t(a_i, e_k)\, \Lambda^{e_k}_t(a_i, a_j)\, \pi_{kl}.
$$

Together, the two steps make one transition matrix over all $N \times n$ positions.
The [Solution method](/reference/the-method#distribution-dynamics) page writes the same step as $\mu_{t+1} = \Lambda_t \mu_t$.

At the steady state, the savings policy is the same in every period, and so is the matrix.
The equilibrium distribution is the distribution that this matrix leaves unchanged.
Helix computes it with the same linear system as the distribution of an ergodic matrix.
Two cases differ.
When a state of the agent has the identity matrix, Helix solves the system for each population separately, as in the section [Frozen matrices and the equilibrium distribution](#identity).
When agents leave a state and new agents enter, Helix solves the system with the new agents added, as in the section [Leaky matrices and the entry of new agents](#leaky).

Adding up $D_t$ over the asset levels gives the distribution of productivity.
Productivity moves by $\Pi$ whatever the assets of the household, so this sum moves as in the previous section, and it stays at $d$ when it starts there.
