---
title: Solution method
standfirst: An overview of the process Helix follows to solve a model.
---

## The sequence space

Helix solves models in the *sequence space*.
This means that the unknown is the whole time path of the aggregate variables, rather than a policy function of the aggregate state [@auclert2021].
Let $\mathbf{x} = (x_1, \ldots, x_{T-1})$ stack the endogenous aggregate variables over the $T-1$ periods of the transition.
The initial steady state is the boundary condition at the start of the path.
The ending steady state is the boundary condition at its end.
The equilibrium conditions form a system of equations in this path:

$$
\mathcal{F}(\mathbf{x}) = 0 \tag{M-1}
$$

Each component of $\mathcal{F}$ is one aggregate equation at one date.
The heterogeneous agent enters this system through its aggregates.
Given a path of prices, Helix first solves the heterogeneous agent problem backward in time.
It then moves the distribution of heterogeneous agents forward in time.
Finally, it adds up the distribution into the aggregates that the aggregate equations use, such as total assets or total consumption.

Both solution methods work with this system.
Perturbation solves its linearization around the steady state.
Perfect foresight solves the system itself, without linearizing it.
Both methods need the Jacobian of $\mathcal{F}$ at the steady state, which we write as $\bar{J}$.

## Model reduction

A model, as it is written, has many equations, but only a few of its unknowns must be solved for simultaneously.
For example, output is a function of capital and labor.
The interest rate is computed from the rental rate.
Investment is given by a definition.
Helix reduces the model before it solves it, in three places.

- **The steady-state system.** Helix reduces it when the steady-state stage starts.
  With time removed, Helix analyzes the aggregate equations symbolically.
  It matches each equation to the variable that the equation determines.
  It finds the groups of equations that must be solved together [@tarjan1972].
  It then substitutes out every variable that can be computed in sequence from the pinned values and the remaining unknowns.
  What remains are the variables that cannot be computed in sequence: those that are in a circular dependence with the heterogeneous agent aggregates, or with each other.
  These variables form the system that the root finder solves.
- **The transition system.** Helix reduces it when the Jacobian stage starts.
  Here the equations have leads and lags, so Helix does the same work on a graph of the equations that keeps track of the time shifts.
  In this way, a variable that is determined at date $t$ from a variable at date $t-1$ is handled correctly.
  The Jacobian and the solvers work with the reduced system.
- **The heterogeneous agent problem.** Helix reduces it when the model is built.
  The first-order conditions, constraints, and envelope conditions are compiled into the stages of an endogenous grid method.
  The stages set which equation is inverted for which variable, in which order, and on which grid.

The $\Sigma$-aggregates, such as `K = Σ(a)`, are never substituted out.
The heterogeneous agent is treated as a function of its input prices.
<!-- The reduction is applied to the equations outside the household block, and never to the block itself. -->
The heterogeneous agent aggregates always remain targets that the solver has to match.

Both aggregate reductions can be turned off in the model file.
To do so, set `ss_reduction: false` and `transition_reduction: false` under `solution:`.
The answer does not change.
The solvers only have more work to do.
Turning a reduction off is a useful first test when the model is thought to be correct but the solve gives unexpected results.

## The heterogeneous agent problem

Helix solves the heterogeneous agent problem with the endogenous grid method [@carroll2006].
Helix builds the method from the equations in the model file.
The backward step starts from the marginal value of next period on the grid.
It applies the first-order conditions to find the choices of this period.
It then interpolates the result back onto the grid.
Helix works with marginal values, which are the envelope variables such as $V_a$, rather than with the value function itself.
When a heterogeneous agent has two endogenous states, as in the two-asset HANK model, Helix solves the problem in sequential stages.
It then interpolates on the resulting curvilinear grids with the ENGINE method [@lujan2026].

### Occasionally binding constraints

An inequality constraint such as `a >= 0` may bind at some points of the grid and not at others.
With one endogenous state, Helix solves the problem as if no constraint were binding, and then holds the policy at its bound wherever the solution falls below the bound.
With two endogenous states, or with a state that agents leave, such as age, Helix considers every combination of binding and slack constraints.
With $M$ inequality constraints, there are $2^M$ such combinations, or branches.
Each point of the grid is then solved on the branch whose complementary-slackness conditions hold at that point.
Helix does not approximate the policy at the kink, where a constraint starts to bind.

### The heterogeneous agent iteration

At the steady state, the backward step is repeated until it reaches a fixed point.
On its own, this iteration converges slowly.
Helix therefore speeds it up with a safeguarded form of Anderson acceleration [@anderson1965; @walker2011].
The acceleration is on by default, for every heterogeneous agent.
It is used at the steady state only.
Along a transition path, the backward step runs once for each period, from the last period to the first, so there is no fixed point to speed up.

The acceleration does not start with the first step.
Helix first takes at least 20 and at most 50 steps of the plain iteration, until the rate at which the iteration converges has settled.
An iteration that converges within these steps is never accelerated.
After that, an accelerated step whose fixed-point residual is larger than every residual of the recent steps is rejected.
After three rejections in a row, Helix takes five steps of the plain iteration before it accelerates again.
The third time this happens, Helix returns to the best point that the iteration has reached, and uses the plain iteration from there until the end.
The fixed point is the same one that the plain iteration reaches.
If an iteration that started from an earlier solution stops making progress, Helix starts it again from the beginning, without the earlier solution.
The setting `vfi_acceleration` under `solution:` turns the acceleration off ([Solution and solver options](/reference/solution#vfi_acceleration)).

An agent with an age dimension does not need this iteration.
No agent returns to an age that it has left, so Helix solves the ages in order, from the oldest to the youngest, in one pass.
It then checks the result, and it uses the iteration only if the check fails.
The setting `ordered_backward` under `solution:` turns this off.

### Dimensions of heterogeneity

Helix requires at most three elements to set up and solve a heterogeneous agent problem: a vector of possible states, a transition matrix describing movement of agent mass between states, and a vector containing the equilibrium distribution of agent mass.
Not all of these elements need to be provided by the user for every model; in most cases, Helix can generate this information from a smaller subset of information provided by the user.
This approach idea covers most cases:

- Exogenous dimensions like idiosyncratic productivity.
- Households of a fixed saver/spender type without transitions between types.
- Age in OLG models where the matrix loses mass at the oldest age, and newborns enter at the youngest age.
- Employment status in search models where the transition probabilities depend on endogenous model variables.

Helix builds the grids, the transition operators, and the entry of new agents from the minimum set of information declared by the user.
The [Agent blocks](/reference/agent-blocks) page describes each case.

## The steady state

The steady-state search works on the reduced system.
The default root finder is Newton's method.
If Newton's method stops making progress, encounters a singular Jacobian, leaves the bounds of the guesses, or does not converge, Helix continues with the Levenberg–Marquardt method [@levenberg1944; @marquardt1963], which takes damped least-squares steps.
Broyden's method [@broyden1965] and Anderson acceleration are also available.
<!-- The setting `ss_solver: lm` uses the Levenberg–Marquardt method alone. -->

Every evaluation of the steady-state equations solves the heterogeneous agent problem at the candidate prices.
Each of these solves starts from the solution of the one before it, which keeps the search fast.

Parameters declared `STEADY()` are added to the unknowns of the search.
Their targets are added to its equations.
When the `fixed:` block pins more variables than the model needs, the system is *tall*: it has more equations than unknowns.
Helix then sets aside the equations that the other equations already determine, and searches the system that remains.
After the search, it checks the equations that were set aside.
If they do not hold, or if a system with as many equations as unknowns cannot be formed, it solves the tall system by least squares.
The [Steady state](/reference/steady-state) page describes both cases, and what to check.

If no steady state is found, the solve stops after the steady-state stage.
The point that the search reached is returned with its diagnostics.
The function `ss_svd` reports which equations remain unsolved, and which unknowns the search cannot determine.
The cause is usually a missing or a redundant equation.

A steady state that was found and saved earlier can be reused, with `use:` in the model file or `use =` in Julia.
Helix checks a saved steady state before it uses it.
It solves the heterogeneous agent problem once at the saved prices, and checks every equation of the model at the saved point.

## The Jacobian

The Jacobian $\bar{J}$ of $\mathcal{F}$ is computed at the ending steady state.
It is assembled by the chain rule from three parts:

- **The direct part.** This is the derivative of the aggregate equations with respect to the aggregate variables, with the heterogeneous agent aggregates held fixed.
- **The backward part.** This is the derivative of the policies of the heterogeneous agent along the transition with respect to the aggregate path.
  Helix computes it by forward-mode automatic differentiation through the backward iteration [@revels2016].
  With `jbi_mode: fd_secant`, Helix uses finite differences instead, with a step the size of a typical shock.
  This option suits models whose steady state lies on a kink of the heterogeneous agent problem.
- **The forward part.** This is the derivative of the aggregate equations with respect to the policies, through the heterogeneous agent aggregates.
  These aggregates are the policies averaged over the distribution.
  Helix computes the derivative of the equations with respect to the aggregates by forward-mode automatic differentiation [@revels2016].
  It computes the derivative of the aggregates with respect to the policies directly, by one backward pass over the evolution of the distribution.
  This pass computes the expectation vectors of @auclert2021.

Both automatic differentiation and the backward pass over the distribution are exact to machine precision.
Neither is a finite-difference approximation.
At the steady state, the model is the same in every period.
As a result, the response of the heterogeneous agent to a change at one date determines its response to a change at every date [@auclert2021].
Helix therefore computes one experiment for the backward part and one for the forward part, and places the results along the diagonals of the full matrix.
The Jacobian then costs a few solves of the heterogeneous agent problem, rather than one for each column.
When a transition matrix depends on aggregate variables, as in the labor-search model, its derivative with respect to those variables is included too.

## Perturbation

The first-order solution requires one linear solve for each shock.
For each exogenous variable whose path moves away from its steady-state value, Helix computes the derivative of the system with respect to that variable, in the direction of its path $d\mathbf{z}$.
This takes one pass of automatic differentiation at the steady state.
Helix then computes the response

$$
d\mathbf{x} \;=\; -\,\bar{J}^{-1}\,\mathcal{F}_{\mathbf{z}}\, d\mathbf{z} \tag{M-2}
$$

The response is therefore exactly linear in the shock.

Helix factorizes $\bar{J}$ once, with partial pivoting, and reuses the factorization for every shock.
By linearity, the joint response to several shocks is the sum of the individual responses.
For a permanent change, where the initial and ending steady states differ, the response includes the first-order effect of the move between them.

The distribution path is then computed from the perturbed aggregate path, by one backward and one forward pass through the heterogeneous agent problem.
As a result, the distribution figures are available under perturbation.
The policies of each period are not stored.
The figures that need them therefore require a perfect-foresight solve.

## Perfect foresight

The perfect-foresight solution solves $\mathcal{F}(\mathbf{x}) = 0$ for the whole path at once.
It treats the path as one stacked system of equations, and solves it with Newton's method [@laffargue1990; @boucekkine1995; @juillard1996].
Each Newton step solves a linear system for the step $\Delta\mathbf{x}$.
It then performs a line search along that step [@armijo1966; @nocedal2006].
The search starts from the first-order path, which is the perturbation solution.
Newton's method then improves on it.
The solve has converged when $\|\mathcal{F}(\mathbf{x}^{(k)})\| < \varepsilon$.

### The linear solvers

The linear system in each Newton step is solved by one of four methods.
The method is chosen with `solver:`.

- **`gmres`** (the default).
  GMRES [@saad1986] solves the Newton system with the Jacobian at the current iterate.
  This Jacobian is computed as Jacobian-vector products, by automatic differentiation.
  The factorization of $\bar{J}$ serves as a preconditioner.
- **`adaptive_richardson`**.
  This is the adaptive Richardson iteration of @boehl2025, preconditioned with $\bar{J}$.
- **`chord`**.
  The factorized $\bar{J}$ is used as the Jacobian in every step.
- **`lm`**.
  This method takes a damped least-squares step with $\bar{J}$.
  It is meant for a Jacobian that is singular or nearly singular.
  The other solvers switch to it automatically when they detect a singular $\bar{J}$.

## Distribution dynamics

The distribution of agents over the discretized state space is a vector $\mu_t$.
It moves forward in time according to

$$
\mu_{t+1} = \Lambda_t\, \mu_t \tag{M-3}
$$

where the transition operator $\Lambda_t$ combines the policies of period $t$ with the exogenous transitions.
An agent whose savings policy falls between two grid points is split between those two points.
The shares are chosen so that their weighted average equals the value of the policy [@young2010].
The stationary distribution at the steady state is found by solving a linear system, rather than an eigenvalue problem.
This approach is numerically stable, and it can be differentiated.

Some dimensions have a transition that loses mass, such as age, where households die at the oldest age.
New agents then enter in each period, and (M-3) has one more term for them.
By default, the mass that enters is equal to the mass that leaves.
The `entry:` section of the agent says where new agents enter; by default, they enter at the bottom of the asset grid.
The page [Population and scaling](/reference/population-and-scaling) describes this step, and the settings for the number of entrants and for population growth.
