# The Krusell-Smith model

**Model Files:** [`KrusellSmith-Tutorial.yaml`](KrusellSmith-Tutorial.yaml) (fully parameterized) · [`KrusellSmith-Tutorial-Calibration.yaml`](KrusellSmith-Tutorial-Calibration.yaml) (calibrated with `STEADY()`)

**Associated Model:** [the RBC model](../rbc/RBC-Tutorial.md). Representative agent version of this model (read the RBC model tutorial first).

*The baseline model and its calibration follow the Krusell-Smith example of the [shade-econ](https://github.com/shade-econ) course materials.*

---

## 1. What this example teaches

Krusell-Smith (1998) is the RBC model with one change: instead of a single representative household, there is a *distribution* of households, each facing uninsurable idiosyncratic labor-income risk and a borrowing constraint.

This example teaches the central construct in Helix: the **heterogeneous agent**. 
It is an agent whose state variables are grids, so that Helix tracks a whole distribution of such agents rather than a single one. 
A heterogeneous agent is built from _dimensions_ of heterogeneity.
In this model, households differ in two dimensions: their productivity and their assets.
For each dimension, you give Helix a few elements, and Helix derives the rest (§4.1).
Helix then combines the dimensions and solves the model.
A household with more dimensions is described in the same way, with one more state for each dimension.
The later tutorials add dimensions in this way: age in the OLG HANK model, employment status in the labor-search model, and a second asset in the two-asset HANK model.
It also teaches the second part of the steady-state machinery: **calibration with `STEADY()`** (§5). The RBC tutorial did not need it, because there the calibration can be done by hand.

The main idea of this tutorial is that the *aggregate* economy (the firm, the market-clearing conditions, the shock, and the solution settings) is essentially identical to the RBC economy. 
In the RBC model, aggregates like $C$ and $K$ were modeled based on the assumption that one representative agent's choices capture the behavior of those aggregates. 
In this heterogeneous-agent version, the aggregation is done explicitly: the same $C$ and $K$ now come from adding up millions of individual savings and consumption decisions, $K = \Sigma(a)$, $C = \Sigma(c)$. 
So the aggregate equations stay the same, and Helix solves the model the same way. The only difference is _where_ those aggregate variables come from.

---

## 2. Model Equations

The agents are the same as in the RBC model: households consume, supply labor inelastically, and save; firms rent capital services and labor to produce; and markets clear. 
What changes is the household sector, so we start there. 
From now on, household-level variables are **lowercase** ($c$, $a$), and aggregate variables are uppercase.

### 2.1 The Household Sector

There is a continuum of households. 
Households differ from each other by their level of productivity $e$.
While in principle, a household can have *any* level of productivity $e>0$, in practice we assume that they occupy a discrete number of _states_. 
For instance we could say households belong to one of three categories – high, medium, or low – and assign productivity levels to each category. 
The current productivity level of the household is a _state_ variable for the household.

Households are not stuck in their productivity state.
Low productivity households are not condemned to being low productivity their entire lives.
They are able to move from one state to another from one period to the next, in either direction, with some probability.
We capture these transition probabilities in a Markov matrix $\Pi(e' \mid e)$.

> **Helix note — $e$ and $\Pi$:**
> For now, we don't need to worry about how the values for the productivity levels and the transition probabilities are obtained.
> What is important here is the following: Helix describes a dimension of heterogeneity by three things - the _states_ the agent can occupy, a _transition matrix_ describing how the agent moves through those states, and the _equilibrium distribution_ of agents over the states.
> For productivity, you provide the states and the matrix, and Helix derives the distribution. §4.1 shows this in detail.
> The transition matrix of this model must be a valid Markov matrix: square, with non-negative entries, and rows that sum to one. The [Agent blocks](/reference/agent-blocks) reference page lists the other conditions Helix checks. 
> In this model we use a productivity grid whose average is normalized to exactly 1. That is a choice we make for convenience, not something Helix requires; in §4.1, we explain how we obtain the grid and what the normalization does.

Because a household in one productivity state may find itself in a different one next period, there is a _risk_ to their income. 
Households cannot buy insurance contracts to secure themselves against a bad outcome next period (i.e., markets are *incomplete*), and importantly, __they cannot borrow__ if they suddenly find themselves short on money.
The key insight of the Krusell-Smith model is that households try to protect themselves from adverse future income shocks by saving in a *precautionary* way in the only asset they possess – capital.

Now the mathematics.
Each household solves, in recursive (Bellman) form:

$$
V_t(a_{t-1}, e) \;=\; \max_{c_t,\;a_t} \;\; u(c_t) + \beta\, \mathbb{E}_t\big[\,V_{t+1}(a_t, e') \,\big|\, e\,\big]
$$

subject to the budget constraint

$$
\begin{align}
c_t + a_t = (1 + r_t)\,a_{t-1} + w_t\, e\, n_t \quad(\text{multiplier } \lambda_t) \tag{KS-1}
\end{align}
$$

with the same CRRA utility as in the RBC model.
An additional important constraint for households in heterogeneous agent models is their borrowing constraint.
We impose that households cannot borrow (own negative assets / liabilities). Note that this is an _inequality_ constraint:

$$
\begin{align}
a_t \ge 0 \qquad\qquad\qquad\qquad\;\;(\text{multiplier } \mu_t) \tag{KS-2}
\end{align}
$$

Let us look at the labor income term $w_t\, e\, n_t$ carefully, because each piece means something different.
$e$ is the household's *productivity* — how much effective labor one hour of its work provides.
$n_t$ is the *hours* the household supplies.
Their product $e\, n_t$ is the household's *effective labor*, and multiplying by the wage gives labor income.
As in the RBC model, households in Krusell-Smith do not choose their hours; every household simply works full time:

$$
\begin{align}
n_t = 1 \tag{KS-6}
\end{align}
$$

KS-6 is not a first-order condition: hours appear nowhere in the utility function, and there is nothing to optimize.
Nevertheless, it is the decision rule by which the household supplies labor, so we include it under the household's policies, as the RBC model did with RBC-4.
It could also be included under the household block's **definitions**, and it wouldn't change anything.
In the one-asset HANK model, $n_t$ becomes a choice with its own first-order condition, and nothing else about labor in the model needs to change.

Two differences of note w.r.t. RBC-1:

- **Labor income is $w_t e n_t$**: the household supplies its productivity endowment $e$ inelastically, so income differs across households and moves around as $e$ does. This is the uninsurable risk.
- **The return on saving is the net interest rate $r_t = r_{K,t} - \delta$**, the definition we introduced as RBC-10. Households hold claims on the capital stock and earn the rental rate net of depreciation. The budget constraint uses $r$, and the firm defines $r$ from $r_K$ (§2.4).

The first-order and envelope conditions are:

$$
\begin{align}
\text{FOC w.r.t. } c: &\quad \lambda_t = c_t^{-\gamma} \tag{KS-3} \\
\text{FOC w.r.t. } a: &\quad \beta\, \mathbb{E}_t\big[V_{a,t+1}\big] + \mu_t = \lambda_t \tag{KS-4}\\
\text{Envelope w.r.t. } a_{t-1}: &\quad V_{a,t} = \lambda_t\,(1 + r_t) \tag{KS-5}
\end{align}
$$

These conditions are the same as those of the RBC household, with two differences:

1. **Variables are functions of the individual state.** $c_t$, $a_t$, $\lambda_t$, $\mu_t$, $V_{a,t}$ are all *functions* over $(a_{t-1}, e)$ — policy functions on a grid — not single scalar values.
2. **The borrowing constraint is enforced.** The constraint in KS-2 is enforced for all households, but it binds mainly for the poor households who can only spend their income on consumption. For them, KS-2 binds as an equality ($a = 0$), which means the lagrangian multiplier is positive ($\mu > 0$). The rich households, on the other hand, can save freely (so $a>0$) which means the constraint is slack ($\mu = 0$). Helix checks these cases itself; you will never have to write the case-by-case (Karush-Kuhn-Tucker) conditions.

> **Economics aside — RBC vs. KS.**
> With complete markets, there is no risk, and all the heterogeneity can be aggregated away: this is the RBC model. Incomplete markets (no insurance against $e$) plus an occasionally-binding borrowing constraint break that aggregation result. Households accumulate precautionary savings to insure themselves, the consumption function becomes concave, and the wealth distribution matters for the aggregates. Most of what is different about heterogeneous-agent models comes from these two ingredients.

> **Helix note — the $V_a$ / `Va(+1)` timing convention, and the treatment of the expectation term.**
> As in the RBC model, Helix works with the envelope derivative, not the value function's level: `Va` is defined as $\partial V_t / \partial a_{t-1}$, and represents this period's marginal value of wealth. So in the Euler equation, `Va(+1)` evaluated at grid point $(a, e)$ means $\sum_{e'} \Pi(e, e')\, V_{a,t+1}(a, e')$, the expectation over next period's productivity. (The expectation over the aggregate economy works as in the RBC model; see the Helix note on the expectations operator there.) But all *you* have to do is write the Euler equation exactly as it appears on paper (see section 4 below), and Helix will take the conditional expectation over $e'$ for you.

### 2.2 The firm — revisited

The firm's problem is **identical to the firm's problem in the RBC model**. It rents capital services $\tilde{K}_t$ and labor $L_{D,t}$ in competitive markets each period:

$$
\begin{align}
\text{FOC w.r.t. } \tilde{K}: &\quad r_{K,t} = \alpha Z_t \tilde{K}_t^{\alpha-1} L_{D,t}^{1-\alpha} \tag{KS-7} \\
\text{FOC w.r.t. } L_D: &\quad w_t = (1-\alpha) Z_t \tilde{K}_t^{\alpha} L_{D,t}^{-\alpha} \tag{KS-8}
\end{align}
$$

The firm's problem does not depend on who owns the capital it rents: a distribution of households, or one representative household. Only prices enter it.

### 2.3 Aggregation and market clearing — same equations, different construction

The market-clearing equations of the KS model are **identical to those of the RBC model**:

$$
\begin{align}
L_{D,t} &= L_{S,t} \tag{KS-9}\\
\tilde{K}_t &= K_{t-1} \tag{KS-10}
\end{align}
$$

What changed is how the *supply side* of each is built:

**Capital supply.** In RBC, $K$ was the representative household's choice variable — one number per period, straight out of one Euler equation. Here, $K$ is *aggregated from the distribution*: Helix tracks the distribution $D_t(a_{t-1}, e)$ of households over the individual states, and

$$
K_{t} = \Sigma(a) \equiv \int a_t \, dD_t \tag{KS-12}
$$

That is, every household's savings policy, evaluated at its own state, added up. 
The $\Sigma(\cdot)$ operator connects the household-level variables (lowercase) to the aggregate variables (uppercase). 
Solving every household's problem, moving the distribution forward, and adding up over the distribution are all done by Helix. 
You only provide the equation KS-12.

We aggregate consumption in exactly the same way:

$$
C_{t} = \Sigma(c) \tag{KS-13}
$$

$C$ does not enter any market-clearing condition, but it lets us see how aggregate consumption responds to shocks. 
It also lets us check the solution: by Walras' law, the goods market clears, so $Y = C + I$ should hold in the solved output (exactly under perfect foresight, and to first order under perturbation).

**Labor supply.** Built the same way: each household supplies $e\, n_t$ units of effective labor (productivity times hours, from §2.1), and aggregate labor supply adds this up across the distribution:

$$
L_{S,t} = \Sigma(n \cdot e) \tag{KS-14}
$$

What value does this take? 
Hours are always 1 (KS-6), and the productivity grid is normalized so that $\mathbb{E}[e] = 1$ under its stationary distribution. 
Households do not choose $e$, so the distribution of households across productivity states stays at that stationary distribution along any transition. 
As a result, $L_{S,t}$ stays exactly 1 in every period, and Helix's solved output shows this. 
The sum is still computed; its value just happens to be constant in this model.

Writing labor supply this way helps in the one-asset HANK model, where hours $n$ become a household choice with its own first-order condition. 
There, the equation $L_S = \Sigma(n \cdot e)$ carries over unchanged. 
Only KS-6 is replaced, and the market-clearing equations do not change.

The goods market is handled exactly as in the RBC model. 
The firm's definition of the goods price,
$$
\begin{gather}
P_t = 1 \tag{KS-15}
\end{gather}
$$
sets the numeraire, and Walras' law takes care of the goods market.

To summarize: **the RBC model assumed that one representative household's choices are equal to the aggregates; Krusell-Smith aggregates the individual choices explicitly.** 
$K = \Sigma(a)$ replaces the representative household's choice of $K$, and the market-clearing equations stay the same.

### 2.4 Some definitions

These are the same definitions as in the RBC model, in the same notation:

$$
\begin{align*}
  \text{Output: } \quad &Y_t = Z_t\, \tilde{K}_t^{\alpha} ({L}_{D,t})^{1-\alpha} \tag{KS-A1} \\
  \text{Investment: } \quad &I_t = K_{t} - (1 - \delta)K_{t-1} \tag{KS-A2}\\
  \text{Net interest rate: } \quad &r_t = r_{K,t} - \delta \tag{KS-11}
\end{align*}
$$

The net rate $r$ now plays two roles: it is the return in every household's budget constraint (KS-1), and it is the *calibration target* in §5.

One definition changes agents. 
In the RBC model, the net interest rate sat with the household. 
Here it sits with the firm, next to the rental rate it is computed from. 
The reason is practical. 
A heterogeneous household's definitions are household-level objects: Helix computes them at every point of the household's state space (see the Helix note in §4.2). 
The net interest rate is the same for every household, so it is an aggregate object, and it belongs with an agent that has no state space. 
Output, investment, and the price level stay with the firm, as before.

### 2.5 The shock

The shock is identical to the shock in the RBC model: a one-time 1% TFP impulse that decays at the rate $\rho_Z = 0.9$ (as in RBC-X1).

---

## 3. Accounting: the model is square

As in the RBC tutorial, we count variables and equations, but now at two levels.

**Aggregate level.** Eleven variables, eleven equations. 
As in the RBC tutorial, the rows are grouped by agent, and the last column names the part of the form where each equation goes:

| Agent | Variable | Variable Type | Equation | Equation Type | In the form |
|---|---|---|---|---|---|
|Household|$K$|Distributional aggregate|KS-12|Aggregation|Aggregates|
|Household|$C$|Distributional aggregate|KS-13|Aggregation|Aggregates|
|Household|$L_S$|Distributional aggregate|KS-14|Aggregation|Aggregates|
|Firm|$\tilde{K}$|Choice|KS-7|FOC|Policies|
|Firm|$L_D$|Choice|KS-8|FOC|Policies|
|Firm|$r$|Definition|KS-11|Definition|Definitions|
|Firm|$Y$|Definition|KS-A1|Definition|Definitions|
|Firm|$I$|Definition|KS-A2|Definition|Definitions|
|Firm|$P$|Definition|KS-15|Definition|Definitions|
|Market|$w$|Price|KS-9|Market Clearing|Markets|
|Market|$r_K$|Price|KS-10|Market Clearing|Markets|

Compare this table with the RBC table. 
The market rows are the same, and the firm now also holds the net interest rate $r$ (§2.4). 
The household's rows have changed. 
Its choices, multipliers, and envelope condition have moved down to the household level, and in their place the household contributes three aggregates.

**Household level.** At *each grid point* $(a_{t-1}, e)$: six unknowns, six conditions:

| Variable | Variable Type | Equation | Equation Type | In the form |
|---|---|---|---|---|
|$n$|Choice|KS-6|Decision rule|Policies|
|$c$|Choice|KS-3|FOC|Policies|
|$a$|Choice|KS-4|FOC|Policies|
|$\lambda$|Lagrangian mult.|KS-1|Constraint|Constraints|
|$\mu$|Lagrangian mult.|KS-2|Constraint (inequality)|Constraints|
|$V_a$|State envelope|KS-5|Envelope|States (with the asset state)|

The system is square at both levels. 
The general rule for heterogeneous agents is one FOC or decision rule per policy, one multiplier per constraint, and one envelope condition per endogenous state. 
Helix checks this counting when it parses the agent equations: a constraint without a multiplier, or an endogenous state without an envelope condition, is an error, reported before any solving starts.

---

## 4. Building the model in Helix

This section goes through the model as it appears in the form, in the order of the form.
Most of it needs no walkthrough.
The firm, the markets, the exogenous variable, the parameters, the steady state, and the solution settings are entered as in the RBC model (see [RBC tutorial §4](../rbc/RBC-Tutorial.md#4-the-yaml)), with small changes: the firm now also holds the net interest rate (§2.4), and the value of β and the steady-state guesses are different.

The new object is the household.
In the **Agents** section of the form, the household is heterogeneous, with two states, while the firm is representative:

<!-- helix:opens agents -->

The household has four parts: its states, its policies, its constraints, and its aggregates.
The household in the RBC model had the first three; the aggregates are new.
We go through them in order, following the Bellman problem of §2.1.

### 4.1 States: the dimensions of heterogeneity

A household in this model differs from other households in two ways: in its productivity $e$, and in its assets $a$.
Each of these is a _dimension_ of heterogeneity, and each is a state of the household.

Helix describes each dimension by three things:

1. a vector of the possible **states**, such as the levels of productivity;
2. a **transition matrix**, which gives the probability of moving from each state to each other state from one period to the next;
3. an **equilibrium distribution**, which gives the share of households in each state in the steady state.

You do not provide all three.
For each dimension, you provide what Helix cannot work out by itself, and Helix derives the rest.
The two figures below show the split for the two dimensions of this model.
What you provide is drawn in black; what Helix derives is drawn in gray, with a dashed outline.

**Productivity.**
$e$ is an _exogenous_ state: the household does not control it.
Households move between the levels of productivity by chance.
You provide the levels and the transition matrix:

![Productivity e. You provide the 7 states and the 7 by 7 transition matrix, which the built-in Rouwenhorst discretization returns. Helix derives the equilibrium distribution, 7 by 1, from the matrix.](figures/ks-dimension-productivity.svg)

There are 7 levels of productivity, $e_1, \dots, e_7$.
The entry $\pi_{ij}$ of the $7 \times 7$ matrix $\Pi$ is the probability that a household with productivity $e_i$ this period has productivity $e_j$ next period.
In this model, a built-in function returns both the levels and the matrix; we describe it below.

Helix derives the distribution $D^e$ itself.
It can do so because $\Pi$ is _ergodic_: a household can eventually reach every level of productivity from every other level, and households do not cycle through the levels in a fixed pattern.
Such a matrix leaves exactly one distribution unchanged from one period to the next, and Helix computes it.
It also checks that the matrix is ergodic, and reports an error before solving if it is not.
The [Grids and distributions](/reference/grids-and-distributions#ergodic) page gives the details.

**Assets.**
$a$ is an _endogenous_ state: households move between the asset levels by their own choices.
You provide only the asset grid, the 200 levels of assets that a household can hold:

![Assets a. You provide the 200 grid points, which the built-in grid returns. Helix derives, in every period t, the 200 by 200 transition matrix for each level of productivity, from the savings policy, and the 200 by 7 joint distribution.](figures/ks-dimension-assets.svg)

Helix derives both the transition matrix and the distribution.
It has to derive the matrix, because the matrix depends on the savings decisions of the households, and those decisions are what Helix solves for.
A household whose savings fall between two grid points is placed on those two points, with probabilities that keep its expected assets equal to its savings.
This is the lottery method of [Young (2010)](/reference/the-literature#young2010), and the [Grids and distributions](/reference/grids-and-distributions#the-lottery) page describes it.
As the figure shows, each row of the matrix has at most two non-zero entries, next to each other.

The matrix and the distribution for assets carry the subscript $t$, because they change over time.
$\Pi$ and $D^e$ are the same in every period; $\Lambda^e_t$ and $D_t$ are not.
When prices change along a transition, households change their savings, and the matrix $\Lambda^e_t$ changes with them.
The distribution of the next period, $D_{t+1}$, then follows from $D_t$ and the matrices of period $t$.
At the steady state, prices and savings are the same in every period, and so are $\Lambda^e_t$ and $D_t$.

Helix combines the two dimensions into one transition matrix over all $200 \times 7 = 1{,}400$ positions $(a_i, e_k)$: assets move by the lottery, and productivity moves by $\Pi$.
$D_t$ is the distribution of households over these positions.
Adding up $D_t$ over the asset levels gives $D^e$ in every period.

A household with more dimensions is described in the same way.
Each new dimension is one more state, for which you provide what Helix cannot derive.
Helix combines all the dimensions into one set of positions, and derives the rest.

> **Helix note — when you provide the distribution.**
> If households never change state, as with permanent household types, the transition matrix is the identity matrix.
> The identity matrix leaves every distribution unchanged, so Helix cannot derive the distribution from it.
> You then provide the distribution yourself, as the share of households of each type.
> The [two-beta](../two-beta/TwoBeta-Tutorial.md) and [TANK](../tank/TANK-Tutorial.md) tutorials do this.
> The [Agent blocks](/reference/agent-blocks#kinds-of-transition) reference page lists what you provide for each kind of transition matrix.

**In the form.**
The household's **States** list has one row for each dimension.
Opening the row of `e` shows its type and the function that builds it:

<!-- helix:opens agents/Household/states/e -->

The type is **Exogenous**.
Under **State set-up**, the built-in Rouwenhorst discretization takes an AR(1) process for log productivity,

$$
\log e' = \rho \log e + \sigma \sqrt{1-\rho^2}\, \varepsilon, \qquad \varepsilon \sim N(0, 1),
$$

and returns 7 levels of productivity and a $7 \times 7$ transition matrix.
Here $\rho$ is the persistence of productivity, and $\sigma$ is the standard deviation of log productivity across households.
You give it the three numbers, and it gives Helix the levels and the matrix.
The [Grids and distributions](/reference/grids-and-distributions#rouwenhorst) page describes the method.
Three things are useful to know about this step:

1. **The normalization.** The function scales the levels of productivity so that the average of $e$ under the distribution $D^e$ is exactly 1 ($\mathbb{E}[e] = 1$). This is a *convenience*, not a Helix requirement: it makes aggregate effective labor supply, $L_S = \Sigma(n \cdot e)$ (KS-14), equal to exactly 1, as in the RBC model. Without the normalization, the model still works, and $L_S$ simply equals the average of $e$.
2. **You can enter the values yourself.** If you already have the levels and the matrix, from your own estimation or from a paper you are replicating, choose **Enter manually** under **State set-up** and write them in. The [TANK tutorial](../tank/TANK-Tutorial.md) does this.
3. **You can use your own discretization function.** Under **Enter manually**, each field may also be a call to a Julia function of yours, from the model's function file, such as `tauchen_grid(n = 7, ρ = 0.966)` for the levels and `tauchen_matrix(n = 7, ρ = 0.966)` for the matrix. So if you prefer Tauchen's method, or a method of your own, you can use it. The [Custom functions](/reference/user-functions#states) reference page explains how.

Opening the row of `a(-1)` shows the asset grid:

<!-- helix:opens agents/Household/states/a(-1) -->

The type is **Endogenous**.
The name `a(-1)` says that the position of a household in the asset dimension today is its choice of `a` yesterday.
Under **Grid**, the built-in double-exponential grid places 200 points between 0 and 200, with more points near zero ([Grids and distributions](/reference/grids-and-distributions#double-exponential) gives the formula).
That is where the borrowing constraint makes the policy functions bend the most, and where accuracy matters most.
You can also write the grid points yourself, or build them with a function of your own, under **Vector or function**.
The fields at the top of the row are the envelope condition; we come back to them in §4.4.

> **Economics aside — grid choices are part of your model.**
> Asset grids that are too coarse near the constraint distort the mass of constrained households; if the largest grid point is too small, the right tail of the wealth distribution gets truncated. The practical check is similar to the one for `T`: increase the number of points and the largest grid point, and confirm that the steady state and impulse responses are unchanged.

<details><summary>See how the YAML code would look</summary>

```yaml
  - agent_name: "Household"
    state_spec:
      - description: "Household assets"
        state: "a(-1)"
        type: "endogenous"
        grid: "double_exponential(n = 200, grid_min = 0.0, grid_max = 200.0)"
        envelope_var: "Va"
        envelope_condition: "Va = λ * (1 + r)"   # W.r.t. assets (KS-5)
      - description: "Labor productivity"
        state: "e"
        type: "exogenous"
        process: "rouwenhorst_discretization(n = 7, ρ = 0.966, σ = 0.283)"
```

</details>

### 4.2 Policies — with one equation each

<!-- helix:opens agents/Household/policies -->

These are the decisions of the household, each with the equation that determines it: the first-order conditions KS-3 and KS-4, and the decision rule KS-6, exactly as written in §2.1.
Hours sit in the same list as consumption and assets, because they are a decision of the household too, even though no optimization is involved.
The equations of the household can use aggregate variables, as the budget constraint below uses `r` and `w`.
This is how aggregate variables enter the decisions of the household.
The opposite direction, from households to aggregates, is `Σ(·)` (§4.5).

In the Euler equation, `Va(+1)` is the marginal value of wealth next period, and Helix takes its expectation over next period's productivity (see the Helix note in §2.1).

> **Helix note — definitions in a heterogeneous household.**
> A heterogeneous household may also have **Definitions**, as the household in the RBC model did; they are added with the button **+ Definitions**, under the tables of the agent.
> Each definition names a quantity of the household problem, together with the one equation that pins it down.
> Larger models use definitions often: labor earnings, tax schedules, composite returns, or any other expression you would rather name once than repeat everywhere.
> Definitions are solved on the grid alongside the policies, and you can use them anywhere in the household, including inside `Σ(·)`.
> The household in this model needs none; the household of the [two-asset HANK model](../two-asset-hank/TwoAssetHANK-Tutorial.md) uses three.
> One difference from the RBC model is important.
> In the RBC model there is only one representative household, so its definitions are aggregate objects.
> The definitions of a heterogeneous household are household-level objects: they take a (potentially) different value at every point of the state space.
> This is why the net interest rate, which is the same for every household, sits with the firm in this model (§2.4).

<details><summary>See how the YAML code would look</summary>

```yaml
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
```

</details>

### 4.3 Constraints — with one multiplier each

<!-- helix:opens agents/Household/constraints -->

Each constraint declares the Lagrange multiplier attached to it.
The **Multiplier** column is how Helix knows that the `λ` appearing in your FOCs is the shadow price of the budget constraint, and `μ` that of the borrowing constraint.

In the RBC tutorial, writing the multipliers out explicitly may have seemed unnecessary, because the model would have solved without them.
Here, Helix needs them.
To solve the household problem, Helix compiles the household into a solver based on the endogenous grid method of [Carroll (2006)](/reference/the-literature#carroll2006) (see [Solution method](/reference/the-method#the-heterogeneous-agent-problem)), and it builds that solver from the pairing of each constraint with its multiplier.
The budget constraint (with `λ`) tells the solver how consumption and saving trade off at every position of the state space, and the borrowing constraint (with `μ`) tells it when that trade-off can no longer be exercised.
This is why the RBC tutorial wrote the multipliers explicitly.

Note also the difference between the two kinds of constraints.
Equality constraints hold with `=`.
Inequality constraints (written with `>=`) generate the case-checking logic automatically: at every position of the state space, either the constraint binds or its multiplier is zero.
You never have to worry about the cases yourself, so you never need to write any Karush-Kuhn-Tucker conditions in §2.1.

<details><summary>See how the YAML code would look</summary>

```yaml
    constraints:
      - description: "Budget-constraint multiplier (KS-1)"
        multiplier: "λ"
        expression: "c + a = (1 + r)*a(-1) + (w*e*n)"
      - description: "Borrowing-constraint multiplier (KS-2)"
        multiplier: "μ"
        expression: "a >= 0"
```

</details>

### 4.4 The envelope condition

There is no envelope condition without a state variable, so the two are entered together.
Every *endogenous* state has an envelope variable and the envelope condition that defines it.
They are the fields at the top of the row of `a(-1)` (§4.1): the variable `Va`, and the condition `Va = λ * (1 + r)`, which is KS-5 as written in §2.1.
Exogenous states have neither, because the household does not choose them.
This is the same arrangement as in the RBC model, where the capital stock carried `Vk`.

<!-- helix:opens agents/Household/states/a(-1) | its envelope condition -->

<details><summary>See how the YAML code would look</summary>

```yaml
      - description: "Household assets"
        state: "a(-1)"
        # … the grid, as in §4.1 …
        envelope_var: "Va"
        envelope_condition: "Va = λ * (1 + r)"   # KS-5, verbatim
```

</details>

### 4.5 Aggregates — the $\Sigma(\cdot)$ bridge

The last part of the household is new.
Each aggregate adds up one household-level expression over the distribution, and names the aggregate variable it determines:

<!-- helix:opens agents/Household/aggregates -->

Each of `K`, `C`, and `Ls` is an ordinary variable of the model.
The **Aggregate** column introduces it, in the same way that the **Policy** column introduces a policy, and there is no separate declaration.
The only difference is that a distribution, not an equation of an agent's problem, supplies its value.

`Σ(n*e)` combines a policy (`n`) and an exogenous state (`e`). It could include definitions too.
Whatever household-level expression you write, Helix evaluates it at every point of the state space and adds it up over the distribution $D$ of §4.1.

Aggregates enter the equation system exactly like other variables.
The capital market's entry, `K̃ = K(-1)` (KS-10), is the same as in the RBC model.
It does not depend on *how* `K` is computed.

<details><summary>See how the YAML code would look</summary>

```yaml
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
```

</details>

---

## 5. Calibration with `STEADY()`

The RBC tutorial presented a fully parameterized model and noted that `β = 1/1.005` delivers a steady-state interest rate of exactly 0.5% — the Euler equation forces $\beta(1+r) = 1$ at the non-stochastic steady state, so parameter and target are interchangeable by hand.

In the Krusell-Smith model, this is no longer possible.
There is **no closed-form expression linking β and r**: the steady-state interest rate clears the capital market against the *entire wealth distribution*, which depends on β through every household's precautionary saving problem.
If you want a steady state with $r = 0.005$, the β that delivers it has to be found numerically.

In Helix, we do this with `STEADY()`.
We provide both versions of the model as separate files.
[`KrusellSmith-Tutorial.yaml`](KrusellSmith-Tutorial.yaml) is fully parameterized: every parameter is a number, and β is set to the calibrated value.
[`KrusellSmith-Tutorial-Calibration.yaml`](KrusellSmith-Tutorial-Calibration.yaml) is calibrated: Helix finds β itself.
In the form, the two files differ in two places.

In **Parameters**, the value of β is `STEADY()` instead of a number:

<!-- helix:opens file=KrusellSmith-Tutorial-Calibration.yaml parameters/β -->

In **Steady state**, the target $r = 0.005$ is one of the pinned values, and β is one of the searched values, with a guess of 0.99 and bounds $[0.9, 1.0)$:

<!-- helix:opens file=KrusellSmith-Tutorial-Calibration.yaml steady-state/guesses/β -->

Nothing else in the model changes.

<details><summary>See how the YAML code would look</summary>

The fully parameterized file:

```yaml
calibration:
  parameters:
    - param: "β"
      value: 0.9930354021996971
    # …
  steady_states:
    initial:
      fixed:
        Z: 1.0
      # … guesses
```

The calibrated file:

```yaml
calibration:
  parameters:
    - param: "β"
      value: "STEADY()"
    # …
  steady_states:
    initial:
      fixed:
        Z: 1.0
        r: 0.005          # the calibration target: net interest rate of 0.5%
      guesses:
        # … the same guesses for w and K̃, and:
        β: 0.99, [0.9, 1.0)
```

</details>

The steady-state system stays square: each `STEADY()` parameter adds one unknown, and each additional pinned value adds one equation.
One freed parameter paired with one imposed target keeps the model square.
Several such pairs at once are fine; the one-asset HANK model calibrates two parameters against two targets.

> **Economics aside — why $\beta_{KS} < \beta_{RBC}$.**
> Both models target the same $r = 0.005$. 
> The RBC household needs $\beta = 1/1.005 \approx 0.99502$, while the Krusell-Smith calibration finds $\beta \approx 0.99304$. 
> The reason is that, with uninsurable risk and a borrowing constraint, households save *more* than in the complete-markets benchmark at any given interest rate. 
> They save for precautionary reasons, and households close to the constraint save to move away from it. 
> The supply of assets is larger, so clearing the capital market at the *same* interest rate requires *less patient* households. Figures IIa and IIb of [Aiyagari (1994)](/reference/the-literature#aiyagari1994) illustrate this. 
> The gap $0.99502 - 0.99304$ measures the precautionary saving motive in units of patience. 
> The firm's side of the steady state ($K$, $w$, $Y$) is identical in the two models, because the same $r$ implies the same demand for capital. Heterogeneity only changes who holds that capital and the β that supports it.

---

## 6. Solving the model

### 6.1 The steps of the solve

The solve goes through the same stages as in the RBC model.
The household block adds some work behind the scenes to three of these stages:

- **Model setup.** The aggregate block has 11 equations in 11 unknowns, plus the exogenous $Z$. The household block has two dimensions: assets, on a grid of 200 points, and productivity, with 7 states. A household can therefore be in one of 1,400 states. Helix compiles the household's problem in this stage.
- **Initial steady state.** Helix reduces the system before it searches, and the Monitor reports the size of the system that remains. Each time Helix evaluates the equations of this system, it solves the household's problem on the grid and finds the distribution of households over the 1,400 states. The aggregates $K$, $C$, and $L_S$ are then added up from that distribution, as in §4.5.
- **Jacobian.** Helix differentiates the household block along with the aggregate equations. It finds how the households' choices - and therefore the distribution - respond to a change in prices in any period. The same reduction applies here, so the Jacobian is computed for a system with fewer unknowns per period.

The ending steady state is again the same as the initial one, and the transition is again one linear solve.
This model takes longer to solve than the RBC model, because the steady state and the Jacobian both work through the household block.

### 6.2 The results

The **Paths** view looks much like the one for the RBC model.
Output rises by 1% on impact, investment by a little more than 2%, and consumption and capital build up over several periods.

<!-- helix:opens solve -->

One view is new with a heterogeneous household.
Under **Steady state**, the **Distribution** view draws the distribution of households over assets.
Choose `e` under **Split by** to draw one distribution for each productivity state.
The **Policies** view draws the household's policies, $c$ and $a$.

---

**Next:** [the nonlinear RANK model](../nk/NK-Tutorial.md) returns to a representative household, and adds nominal prices, a central bank, and a government. 
The [one-asset HANK](../one-asset-hank/OneAssetHANK-Tutorial.md) model after it makes the same change to the New Keynesian economy that Krusell-Smith makes to the RBC economy, and adds a labor choice inside the household's block. 
The two tutorials after that (two-asset RANK and two-asset HANK) add a second asset, and the last four (two-beta, TANK, OLG, labor search) build other dimensions of heterogeneity from the same parts: a permanent patience type, two household types with no asset grid, age, and employment status.
