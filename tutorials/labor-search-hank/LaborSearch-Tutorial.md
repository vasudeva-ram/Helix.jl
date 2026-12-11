# The Labor-Search HANK Model

**Files:** [`LaborSearch-Tutorial.yaml`](LaborSearch-Tutorial.yaml) (the model)

**Associated Models:** [the one-asset HANK](../one-asset-hank/OneAssetHANK-Tutorial.md) (the entire economy). This document assumes you have read it.

---

## 1. What this example teaches

This is the last of the four examples of other dimensions of heterogeneity. It adds to the one-asset HANK model the income risk that most households would name first: **losing a job**.
Households are employed or unemployed; the employed earn wages and risk separation, the unemployed receive benefits and search for work.

The feature this example teaches: **the transition matrix of a heterogeneity dimension may contain model variables**.
The employment dimension's matrix is built from the job-finding rate $f_t$ and the separation rate $s_t$. 
These are endogenous variables, produced by a matching function, and they move with the business cycle. 
Helix re-evaluates the transition matrix in every period along the transition path.

This is also the example that makes precise what "exogenous" means in an exogenous dimension, because here the distinction matters: the dimension's transition is driven by variables that are *endogenous to the model*, and yet the dimension is, correctly, *exogenous to the household*.
Section 2.1 elaborates on this.

---

## 2. Model Equations

### 2.1 The Household Sector: employment risk

In Krusell-Smith and the one-asset HANK models, income risk entered through the productivity state $e$, which was a stand-in for everything that makes individual earnings change over time.
For most workers, the largest single change in earnings is losing a job, which ends the wage entirely.
In this tutorial, we model that event explicitly.

The household's employment status is a state variable: $\Omega = 1$ when employed, $\Omega = 0$ when unemployed.
As always, writing the Bellman equation tells us what Helix needs: once $\Omega$ appears as an argument of $V$, we know we must give Helix a set of states and a transition rule for it, and nothing else:

$$
V_t(b_{t-1}, e, \Omega) \;=\; \max_{c_t,\;b_t,\;n_t} \;\; u(c_t, n_t) + \beta\, \mathbb{E}_t\big[\,V_{t+1}(b_t, e', \Omega') \,\big|\, e, \Omega\,\big]
$$

In the budget constraint, income depends on the employment state: wage income when employed, and an unemployment benefit when not:

$$
\begin{align}
c_t + b_t &= (1 + r_t)\,b_{t-1} + w_t\, e\, n_t\, \Omega + ben\, e\,(1 - \Omega) + D_t\, e - Tax_t\, e \quad(\text{multiplier } \lambda_t) \tag{LS-1}\\
b_t &\ge 0 \qquad\qquad\qquad\qquad\;\;(\text{multiplier } \mu_t) \tag{LS-2}
\end{align}
$$

The first-order and envelope conditions are the same as in the one-asset HANK model, with the employment state in the labor FOC as well:

$$
\begin{align}
\lambda_t &= c_t^{-\gamma} \tag{LS-3}\\
\beta\, \mathbb{E}_t\big[V_{b,t+1}\big] + \mu_t &= \lambda_t \tag{LS-4}\\
V_{b,t} &= \lambda_t\,(1 + r_t) \tag{LS-5}\\
\omega\, n_t^{\nu} &= \lambda_t\, w_t\, e\, \Omega \tag{LS-6}
\end{align}
$$

For the unemployed, the right side of LS-6 is zero, and hours are zero: there is no employer to supply hours to.

**How the household moves between the two states.** From unemployment, a job is found with probability $f_t$; from employment, the job is lost with probability $s_t$.
As a transition matrix over $(\Omega = 0, \Omega = 1)$:

$$
\Pi_t \;=\;
\begin{pmatrix}
1 - f_t & f_t\\
s_t & 1 - s_t
\end{pmatrix}
$$

This matrix is unlike every transition matrix we've seen in the other tutorials so far in one respect: its entries are not numbers but *variables*.
$f_t$ and $s_t$ are endogenous variables of the aggregate model (§2.2 builds them from a matching function and the state of the business cycle), so the matrix itself changes every period.
In a recession, $f_t$ falls and $s_t$ rises, and the matrix moves toward unemployment: the *risk* the household faces moves with the cycle.

And yet the employment dimension is declared `type: "exogenous"`. The two uses of the word "endogenous" refer to different things.
A variable is endogenous *to the model* when the model's equations determine it. This is true of $f_t$ and $s_t$, as it is of the wage and the interest rate.
A dimension is endogenous *to the household* when the household moves through its states by its own choices. This is true of bond holdings $b$, whose "transition" is the household's own savings policy.
That is, a household transitions from having $100 in savings to $105 in savings *because it chose to save $5 more*.

Employment is not like that.
No choice in the household's problem moves $f_t$ or $s_t$: finding a job is pure chance that depends on the rate that the aggregate labor market delivers.
Likewise, losing a job is also pure chance that depends on the aggregate labor market.
The household takes both as given, exactly as it takes $w_t$ and $r_t$ as given.
So "exogenous" in an exogenous dimension means **exogenous to the agent who chooses**, whatever the status of the variables in general equilibrium.
The earlier models had many such objects: $w$, $r$ and $D$ are all endogenous to the model and taken as given by the household. 
$f$ and $s$ are the same kind of object; the only new thing is *where* they appear, inside a transition matrix.

### 2.2 The labor market: where $f$ and $s$ come from

The unemployed and the vacancies that firms post find each other through a **matching function**, the standard device of search-and-matching models.
With $u_t$ unemployed searchers and $V_t$ vacancies, matches form at the constant-returns rate $\chi\, u_t^{\zeta} V_t^{1-\zeta}$, so the probability that one searcher finds a job is

$$
\begin{align}
\theta_t &= V_t / u_t \tag{LS-16}\\
f_t &= \chi\, \theta_t^{\,1-\zeta} \tag{LS-17}
\end{align}
$$

where $\theta_t$, vacancies per searcher, is called **labor-market tightness**: the tighter the market, the easier it is to find work.
Jobs found through period-$t$ matching begin in period $t+1$, which is why $f_t$ pairs with the period-$t$ searcher pool $u_t$ (§2.4 returns to this timing).

Vacancy posting and separations respond to the cycle:

$$
\begin{align}
V_t &= \bar{V}\, (Y_t / Y_{ss})^{\xi_v} \tag{LS-18}\\
s_t &= \bar{s}\, (Y_t / Y_{ss})^{-\xi_s} \tag{LS-19}
\end{align}
$$

Firms post more vacancies when demand is high, and destroy fewer jobs.
One note on these two rules: they are deliberately *reduced-form*. They are behavioral rules in the same spirit as the Taylor rule, and stand in for a full model of vacancy creation.
The complete search-and-matching treatment would derive LS-18 from free entry: a posting cost, the asset value of a filled job, and entry until the cost equals the expected value.
We leave that derivation to labor-economics textbooks. The household side of this model, which is the part that is new here, is the same either way, and replacing LS-18 with a free-entry block would change nothing in the household's block.
The reference level $Y_{ss}$ is steady-state output, so that vacancies and separations equal $\bar{V}$ and $\bar{s}$ at the steady state.
In the model file, $Y_{ss}$ is a parameter whose value Helix takes from the steady state (§5 explains how).

In the model file, these four equations sit in the firm block.
The vacancy and separation rules (LS-18 and LS-19) are two more of its `policies`: decision rules, like the Taylor rule, next to its labor-demand FOC and its Phillips curve.
Tightness and the job-finding rate (LS-16 and LS-17) are two more of its `definitions`.

### 2.3 The rest of the economy

The firm, the central bank, the markets, and the monetary shock are the same as in the one-asset HANK model (LS-7 … LS-15, LS-A1, LS-X1).
As there, the bond market's clearing variable is output $Y$, and the goods market clears by Walras' law.
There is one change: unemployment benefits cost money, so the government budget includes them,

$$
\begin{align}
Tax_t \;=\; r_t\, \bar{B}_g \;+\; ben \cdot Ub_t \tag{LS-13}
\end{align}
$$

where $Ub_t$ is the base of the benefit bill: the productivity-weighted mass of the unemployed, computed by aggregation below.
If benefits were not funded, the economy's accounts would not add up, and Walras' law would fail in the solved output. The term in the government budget keeps the accounts consistent.

### 2.4 Aggregation

$$
\begin{align}
B_t &= \Sigma(b) \tag{LS-20}\\
C_t &= \Sigma(c) \tag{LS-22}\\
L_{S,t} &= \Sigma(n \cdot e \cdot \Omega) \tag{LS-14s}\\
u_t &= \Sigma(1 - \Omega) \tag{LS-21}\\
Ub_t &= \Sigma(e \cdot (1 - \Omega)) \tag{LS-13b}
\end{align}
$$

Only the employed supply labor, so the labor-supply line (LS-14s, the supply side of the labor market LS-14) includes $\Omega$. The benefit base (LS-13b) is the aggregate that enters the government budget LS-13.
Note LS-21: the **unemployment rate is an aggregate** of the distribution, not a separate object. It is the sum of the unemployment indicator over all households.
This is the same indicator pattern as $B_P$ in the two-beta model and $Mret$ in the OLG model, now applied to a share of the population that *moves* over time.

> **Economics aside — the unemployment law of motion.**
> Textbook treatments write unemployment dynamics as a law of motion, $u_{t+1} = (1 - f_t)\,u_t + s_t\,(1 - u_t)$: tomorrow's unemployed are today's unemployed who did not find work, plus today's employed who lost it.
> We do not enter this equation anywhere. It still holds on the solved path (exactly under perfect foresight, and to first order under perturbation), because it follows from the update of the distribution that Helix performs with $\Pi_t$.
> Checking it in the solved output is a simple test of the solution. It also confirms the timing convention: the matrix built from period-$t$ variables governs the transition *into* period $t+1$, so a job found through period-$t$ matching starts at $t+1$.
> At the steady state the law of motion collapses to $u = s/(s+f)$, the familiar flow-balance formula, and the solved steady state reproduces it exactly.

---

## 3. Accounting: the model is square

**Aggregate level.** Nineteen variables and nineteen equations: the table of the one-asset HANK model, plus the labor-market equations and the two new aggregates:

| Agent | Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|---|
|Household|$B$|Distributional aggregate|LS-20|Aggregation|`aggregates`|
|Household|$C$|Distributional aggregate|LS-22|Aggregation|`aggregates`|
|Household|$L_S$|Distributional aggregate|LS-14s|Aggregation|`aggregates`|
|Household|$u$|Distributional aggregate|LS-21|Aggregation|`aggregates`|
|Household|$Ub$|Distributional aggregate|LS-13b|Aggregation|`aggregates`|
|Firm|$L_D$|Choice|LS-8|FOC|`policies`|
|Firm|$\pi$|Choice + State Env.|LS-9|FOC + Envelope|`policies`|
|Firm|$V$|Choice|LS-18|Decision rule|`policies`|
|Firm|$s$|Choice|LS-19|Decision rule|`policies`|
|Firm|$mc$|Lagrangian mult.|LS-7|Constraint|`constraints`|
|Firm|$D$|Definition|LS-10|Definition|`definitions`|
|Firm|$\Psi$|Definition|LS-A1|Definition|`definitions`|
|Firm|$\theta$|Definition|LS-16|Definition|`definitions`|
|Firm|$f$|Definition|LS-17|Definition (matching function)|`definitions`|
|Central bank|$i$|Choice|LS-11|Decision rule|`policies`|
|Central bank|$r$|Definition|LS-12|Definition (Fisher)|`definitions`|
|Government|$Tax$|Choice|LS-13|Decision rule|`policies`|
|Market|$w$|Price|LS-14|Market Clearing|`markets`|
|Market|$Y$|Quantity (general equilibrium)|LS-15|Market Clearing|`markets`|

**Household level.** At each grid point, a triple $(b_{t-1}, e, \Omega)$, there are the six unknowns and six conditions of the one-asset HANK: $c$, $b$, $n$, $\lambda$, $\mu$, $V_b$, against LS-3, LS-4, LS-6, LS-1, LS-2, LS-5.
Adding the employment dimension doubled the grid; it changed nothing in the counting.

---

## 4. The YAML: a transition matrix with variables in it

The household's block is the same as in the one-asset HANK model, plus one entry in `state_spec:`:

```yaml
      - description: "Employment status"   # 0 = unemployed, 1 = employed
        state: "Ω"
        type: "exogenous"
        grid: "[0, 1]"
        transition: "[1-f f; s 1-s]"
```

The matrix string references `f` and `s` **by name**, and any aggregate variable of the model may appear this way.
Helix compiles the string into a function of the model's variables, and re-evaluates it wherever the matrix is needed: at every step of the steady-state search, and in every period of the transition path.
When it computes the Jacobian, Helix also differentiates the matrix with respect to the variables in it.
Nothing else about the declaration changes: the same `grid:` and `transition:`, and rows that sum to one, as for a matrix of constants.

Two practical notes:

> **Helix note — build-time values.**
> When Helix first builds the model, no steady state exists yet, but it must already evaluate the matrix once: to classify the dimension (ergodic here, because the rows sum to one), and to set up the solver.
> For that one evaluation it uses the values in your `fixed:` and `guesses:` blocks, so the variables appearing in a transition matrix should carry steady-state guesses (ours do: `f: 0.4`, `s: 0.1`).
> Every later evaluation uses solved values.

> **Helix note — the moving matrix and the Jacobian.**
> Along a transition, each period's matrix is rebuilt from that period's variables, so the solved path reflects the moving risk.
> The sequence-space Jacobian also includes the derivative of the matrix with respect to $f$ and $s$. This matters most for the `perturbation` method, whose solution is computed entirely from the Jacobian: through this derivative, the first-order solution captures how the changing job-finding and separation rates move households between employment states.

---

## 5. Unemployment risk and monetary policy

The model is parameterized as the one-asset HANK, with the labor-market block calibrated to standard magnitudes: a steady-state separation rate of $10\%$ per quarter, a job-finding rate near $40\%$, and therefore an unemployment rate near $u = s/(s+f) = 20\%$. This rate is high, because this simple two-state calibration counts all non-employment as unemployment; the numbers are for illustration only.

We calibrate $\beta$ with `STEADY()`, in the same way as the [one-asset HANK calibration file](../one-asset-hank/OneAssetHANK-Tutorial.md#5-calibration-with-steady): $\beta$ is declared `"STEADY()"`, and the steady-state real rate is fixed at the Taylor-rule intercept.

```yaml
calibration:
  parameters:
    - param: "β"
      value: "STEADY()"
    # …
  steady_states:
    initial:
      fixed:
        ε_m: 0.0
        r: "r_ss"         # the target, delivered by β
      guesses:
        β: 0.977, (0.95, 0.99)
        # …
```

The search finds $\beta = 0.977264\ldots$, below $\beta = 0.98224$ in the one-asset HANK model.
The reason is unemployment risk.
It is *additional* uninsurable risk, and households hold more precautionary savings against it.
With the $\beta$ of the one-asset HANK model, the real rate that clears the same bond supply would fall to almost zero.
Clearing it at $r = 0.005$ requires less patient households.
The discount factors of the tutorials, side by side, show the precautionary saving motive in one parameter:

$$
\beta_{RBC/NK} = 0.99502 \;>\; \beta_{KS} = 0.99304 \;>\; \beta_{HANK} = 0.98224 \;>\; \beta_{LS} = 0.97726
$$

Each step down adds uninsurable risk (first some risk, then more of it, then unemployment), and in equilibrium, less patience offsets it.

The vacancy and separation rules (LS-18 and LS-19) are centered on steady-state output, $Y_{ss}$.
$Y_{ss}$ is a parameter, but its value is not known in advance: it is the steady-state value of $Y$, which depends on $\beta$, which the search is still looking for.
Helix handles this with a second form of `STEADY`:

```yaml
    - param: "Y_ss"
      value: "STEADY(Y)"
```

A parameter declared `"STEADY(Y)"` takes the value of the variable $Y$ throughout the steady-state search, so the rules end up centered on the steady state that the search finds.
After the search, the parameter is held at the steady-state value of $Y$, in the ending steady state and along the transition path.
Unlike `STEADY()`, it adds no unknown to the search and needs no guess: it only copies a value that the search finds anyway.
Any variable can be referenced this way; the [Parameters](/reference/parameters#steadyvar-steady-state-values-of-variables) reference page has the details.

The experiment is the same 25-basis-point monetary loosening as in the one-asset HANK. The labor market now responds: output rises, vacancies rise with it, tightness and the finding rate go up, separations fall, and unemployment falls below its steady state before recovering as the shock decays.
At the household level, this is the characteristic mechanism of HANK models with search: when $f$ rises and $s$ falls, the *risk* every employed household faces has fallen, because the transition matrix itself has moved. Households need less precautionary saving, and this adds to the rise in consumption.
This is the difference from the OLG model, whose age distribution never moves because its transition matrix is static. Here, the share of households in each employment state moves with the business cycle.

---

## 6. Solving the model

### 6.1 The steps of the solve

The stages are the same as in the one-asset HANK model:

- **Model setup.** 19 equations in 19 unknowns, plus the shock $\varepsilon_m$. The household block has three dimensions: bond holdings (500 grid points), productivity (7 states), and employment status $\Omega$ (2 states). That makes 7,000 states in all.
- **Initial steady state.** Helix reduces the system before it searches, and the Monitor reports the size of the system that remains. The calibrated $\beta$ is one of its unknowns. The employment transition matrix depends on $f$ and $s$, so Helix rebuilds it every time it evaluates these equations (§4).
- **Jacobian.** The same reduction applies: the Jacobian is computed for a system with fewer unknowns per period, and the Monitor reports its size.
- **Transition solve.** One linear solve, since the method is `perturbation`.

This model takes longer to solve than the one-asset HANK.
Its household block has twice as many states, and a transition matrix that moves with the economy.

### 6.2 The results

In the **Paths** view, the rate cut raises output, and the labor market responds with it: vacancies, tightness, and the job-finding rate rise, and the separation rate falls.
Unemployment falls from the second period, once the higher finding rate has moved households into work, and recovers as the shock dies out.
Under **Steady state**, the **Distribution** view draws the distribution of households over bond holdings.
Choose `Ω` under **Split by** to draw employed and unemployed households separately.

---

## 7. What the four models have in common

The four models use one construct.
A dimension of heterogeneity is a set of states, a rule for moving between them, and, where the rule cannot determine it, a distribution.
That description fits a fixed type of household that never changes (two-beta), a two-point type with no grid (TANK), an age that advances every period and loses mass at the end (OLG), and an employment status whose transition probabilities are endogenous model variables (labor search).
None of the four required new equations of motion, new solvers, or special cases. 
Each was its base model plus a few lines in `state_spec:`, because the Bellman equation showed what the states were, and the states showed what to declare.
That is the method these tutorials recommend: write the Bellman equation first, and the model file follows from it.

---

**Next:** the last two tutorials introduce a richer asset structure. [Two-asset RANK](../nk2/NK2-Tutorial.md) returns to a representative household, and adds capital, equity priced by the household's own portfolio choice, and sticky wages. The [two-asset HANK](../two-asset-hank/TwoAssetHANK-Tutorial.md) then replaces that household with a distribution of households holding two assets.
