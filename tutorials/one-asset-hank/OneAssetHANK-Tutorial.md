# The one-asset HANK model

**Files:** [`OneAssetHANK-Tutorial.yaml`](OneAssetHANK-Tutorial.yaml) (fully parameterized), [`OneAssetHANK-Tutorial-Calibration.yaml`](OneAssetHANK-Tutorial-Calibration.yaml) (calibrated with `STEADY()`)

**Associated Models:** [the nonlinear RANK model](../nk/NK-Tutorial.md) (the aggregate economy) and [Krusell-Smith](../krusell_smith/KrusellSmith-Tutorial.md) (the heterogeneous household). This document assumes you are familiar with both.

*The baseline model and its calibration follow the one-asset HANK example of the [shade-econ](https://github.com/shade-econ) course materials.*

---

## 1. What this example teaches

HANK stands for **H**eterogeneous-**A**gent **N**ew **K**eynesian.
As the name suggests, this is the New Keynesian model with the household sector populated with heterogeneous agents. 
In other words, this example is an extension of the NK model in exactly the same way that Krusell-Smith is an extension of the RBC model: it replaces the representative household with a distribution of heterogeneous households.
So this is the first model in the tutorials that has both nominal prices and a heterogeneous household sector:

| | Representative household | Heterogeneous households |
|---|---|---|
| **Real, capital** | RBC | Krusell-Smith |
| **Nominal, sticky prices** | RANK | **one-asset HANK** |

If you have worked through the other three models, there is **no new Helix machinery in this model**.
The firm, the central bank, and the government are the NK agents, and the heterogeneous household has the same structure as the Krusell-Smith household.
What this example adds is economics:

- **labor as a household choice**: the Krusell-Smith assumption that every household supplies `n = 1` units of labor is replaced by a first-order condition (§2.1);
- **incidence rules**: we have to model explicitly *how* dividends are distributed among households, and *how* taxes are collected from them. These are modeling choices (§2.1);
- **calibration without closed forms**: the calibration targets and the `STEADY()` pattern are the same as in the NK model, but the parameters can now only be found numerically (§5).

---

## 2. Model Equations

The agents are the same as in the NK model: households, sticky-price firms, a central bank, and a government.
Only the household sector changes, so we start there.
As before, household-level variables are lowercase ($c$, $b$, $n$), and aggregate variables are uppercase.

### 2.1 The Household Sector

There is a continuum of households, exactly as in Krusell-Smith: each carries an asset position $b_{t-1}$ and an idiosyncratic productivity state $e$, moves through productivity states by a Markov matrix, cannot insure against that risk, and cannot borrow.
One important difference from Krusell-Smith is that households now save in a **government bond**, not in physical capital.
This changes nothing in the household's problem: the household receives a return on its asset in either case.

Each household solves, in recursive form:

$$
V_t(b_{t-1}, e) \;=\; \max_{c_t,\;b_t,\;n_t} \;\; u(c_t, n_t) + \beta\, \mathbb{E}_t\big[\,V_{t+1}(b_t, e') \,\big|\, e\,\big]
$$

subject to the budget constraint

$$
\begin{align}
c_t + b_t = (1 + r_t)\,b_{t-1} + w_t\, e\, n_t + D_t\, e - Tax_t\, e \quad(\text{multiplier } \lambda_t) \tag{OAH-1}
\end{align}
$$

and the borrowing constraint

$$
\begin{align}
b_t \ge 0 \qquad\qquad\qquad\qquad\;\;(\text{multiplier } \mu_t) \tag{OAH-2}
\end{align}
$$

with utility separable in consumption and hours, as in the NK model:

$$
u(c, n) = \frac{c^{1-\gamma}}{1-\gamma} - \omega\,\frac{n^{1+\nu}}{1+\nu}.
$$

A few things to note:

**Realized return.** As in the NK model, the bond is a nominal asset, and $r_t$ is its *realized real return*: $1+r_t = (1+i_{t-1})/(1+\pi_t)$ (OAH-12).
Because $i$ and $\pi$ on the right-hand side of this equation are both *aggregate* variables, every household in the distribution, regardless of how much they save, faces the same *rate* of return $r_t$.

**Labor income.** The term $w_t\, e\, n_t$ is the same effective-labor-based income as in Krusell-Smith: productivity $e$ times hours $n_t$, valued at the wage.
But hours are no longer fixed by assumption.
The household now *chooses* $n_t$, because working reduces utility directly, while the income it earns raises utility through consumption.
This optimal choice is characterized by the FOC:

$$
\begin{align}
\text{FOC w.r.t. } n: \quad \omega\, n_t^{\nu} = \lambda_t\, w_t\, e \tag{OAH-6}
\end{align}
$$

The interpretation is standard: households work until the marginal disutility of an hour equals its marginal value, which is given by the household's *effective wage* $w_t e$ in terms of utility, $\lambda_t$.
Compare this with the representative household's labor FOC (NK-4): it is the same condition, with two differences, both of which reflect household heterogeneity.
First, the wage is scaled by the household's specific $e$, and second, $\lambda_t$ is the household's specific marginal utility — so a poor household and a productive household will, in general, choose different hours.

**Incidence rules on dividends and taxes.** We choose a simple rule for how dividends and taxes are distributed among households. 
In this model, we scale both by the household's productivity $e$, as $D_t\,e$ and $Tax_t\,e$: a household with twice the productivity receives twice the dividend and pays twice the tax.
This is a *modeling choice*, and a more complex rule could be used instead.
The point here is to keep things simple.

> **Economics aside — why incidence matters in HANK.**
> In the representative-agent NK model, the question of who receives $D$ and who pays $Tax$ does not arise, because there is only one household.
> With a distribution of households, it becomes an important choice: an extra unit of income given to a constrained household is spent, while the same unit given to a wealthy household is probably saved.
> The aggregate effect of a shock therefore depends on *whose* income is affected, and by how much. This is central to how shocks are transmitted in HANK models.
> Distributing $D$ and $Tax$ in proportion to $e$ (the convention here) keeps them roughly proportional to labor earnings, and avoids giving constrained, low-income households a large lump-sum income.
> In Helix, the incidence rule is whatever you write in the budget constraint: equal lump-sum incidence would be `+ D - Tax`.

> **Helix note — incidence rules as functions of your own.**
> An incidence rule can also be written as a Julia function, in a function file that the model names (see [Custom functions](/reference/user-functions)).
> For example, a progressive tax, in which a household with twice the productivity pays more than twice the tax, could be written as:
>
> ```julia
> # OneAssetHANK.jl: each household's share of the tax bill
> tax_share(scope, e) = e^2 / scope.params.e2_mean
> ```
>
> The model file then names the function file with `function_file: "OneAssetHANK.jl"`, and its budget constraint ends in `- Tax*tax_share(e)` instead of `- Tax*e`.
> Helix supplies the first argument, `scope`, itself; through it, the function reads the model's parameters.
> Here `e2_mean` is a parameter equal to the average of $e^2$ across households. (Adding the aggregate `E2 = Σ(e^2)` to the model reports its value.)
> Whatever the rule, the shares must average to one across households. Otherwise, households would pay more or less tax in total than the government collects, and the economy's accounts would no longer add up.
> One practical limit: the hosted site does not run Julia code that you wrote, so a model with a function file runs on your own computer.

The remaining conditions are exactly the same as in the Krusell-Smith model:

$$
\begin{align}
\text{FOC w.r.t. } c: &\quad \lambda_t = c_t^{-\gamma} \tag{OAH-3} \\
\text{FOC w.r.t. } b: &\quad \beta\, \mathbb{E}_t\big[V_{b,t+1}\big] + \mu_t = \lambda_t \tag{OAH-4}\\
\text{Envelope w.r.t. } b_{t-1}: &\quad V_{b,t} = \lambda_t\,(1 + r_t) \tag{OAH-5}
\end{align}
$$

The borrowing constraint is handled as before.
Helix checks, for each household state, whether the constraint binds ($\mu > 0$) or not ($\mu = 0$), and chooses the policies that satisfy the Karush-Kuhn-Tucker conditions.

### 2.2 The firm, the central bank, the government — revisited

The firm (two layers, marginal cost, price-setting FOC, dividends), the central bank, and the government are identical to those of the NK model; only the equation tags are renamed:

$$
\begin{align}
\text{Production function (the constraint):} &\quad Y_t = Z_t\, L_{D,t} \tag{OAH-7}\\
\text{Labor FOC:} &\quad w_t = mc_t\, Z_t \tag{OAH-8}\\
\text{Price-setting FOC (NKPC):} &\quad \log(1+\pi_t) = \kappa\left(mc_t - \tfrac{1}{\mu_P}\right) + \mathbb{E}_t\left[\tfrac{Y_{t+1}}{Y_t}\,\tfrac{\log(1+\pi_{t+1})}{1 + r_{t+1}}\right] \tag{OAH-9}\\
\text{Dividends:} &\quad D_t = Y_t - w_t L_{D,t} - \Psi_t \tag{OAH-10}\\
\text{Price-adjustment cost:} &\quad \Psi_t = \tfrac{\mu_P}{\mu_P-1}\,\tfrac{1}{2\kappa}\,[\log(1+\pi_t)]^2\, Y_t \tag{OAH-A1}\\
\text{Taylor rule:} &\quad i_t = r_{ss} + \phi\,\pi_t + \varepsilon_{m,t} \tag{OAH-11}\\
\text{Fisher definition:} &\quad 1 + r_t = \tfrac{1 + i_{t-1}}{1 + \pi_t} \tag{OAH-12}\\
\text{Government budget:} &\quad Tax_t = r_t\, \bar{B}_g \tag{OAH-13}
\end{align}
$$

The derivations, including the firm's problem in Bellman form, are in the [nonlinear RANK tutorial, §2.2–2.3](../nk/NK-Tutorial.md), and we do not repeat them here.

One note on the Fisher definition.
As in the NK model, the Fisher definition sits with the central bank.
In the NK model, this placement was a way of telling the model's story.
Here there is also a practical reason, the same one that put the net interest rate with the firm in the Krusell-Smith model.
A heterogeneous household's definitions are household-level objects, computed at every point of its state space.
The Fisher equation relates aggregate variables only, and the real rate $r_t$ is the same for every household.
So it belongs with an agent that has no state space, and the central bank, which sets the nominal rate, is the natural choice.

### 2.3 Aggregation and market clearing

The market-clearing equations are the same as in the NK model:

$$
\begin{align}
L_{D,t} &= L_{S,t} \tag{OAH-14}\\
B_t &= \bar{B}_g \tag{OAH-15}
\end{align}
$$

As in the NK model, the labor market clears in the wage $w$, and the bond market's clearing variable is output $Y$, the only variable left once the agents' equations and the labor market have done their work (see [nonlinear RANK tutorial, §2.4](../nk/NK-Tutorial.md#24-market-clearing)).
The goods market clears by Walras' law, as before.

What changed is how the household's side of each market is constructed:

$$
\begin{align}
B_t &= \Sigma(b) \tag{OAH-16}\\
C_t &= \Sigma(c) \tag{OAH-17}\\
L_{S,t} &= \Sigma(n \cdot e) \tag{OAH-18}
\end{align}
$$

OAH-18 is the same equation as KS-14.
There, because hours supplied were always `n = 1`, the `n` inside $\Sigma(n \cdot e)$ was always equal to 1.
Here, hours are a policy with a first-order condition: every household's $n$ responds to the wage and to its own marginal utility, and $\Sigma(n \cdot e)$ changes over the transition.
The equation is the same, but what it adds up is different.

One more note on bond-market clearing (OAH-15): the government's bond supply is fixed, so the demand for savings of the *whole distribution* must add up to exactly $\bar{B}_g$.
In equilibrium, prices and quantities adjust so that the **total** savings of the household sector equal $\bar{B}_g$.

### 2.4 The shock

The shock is identical to the shock in the NK model: a one-time 25-basis-point cut to the Taylor rule, which decays at the rate $\rho_m = 0.61$ (OAH-X1).

---

## 3. Accounting: the model is square

**Aggregate level.** Thirteen variables, thirteen equations:

| Agent | Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|---|
|Household|$B$|Distributional aggregate|OAH-16|Aggregation|`aggregates`|
|Household|$C$|Distributional aggregate|OAH-17|Aggregation|`aggregates`|
|Household|$L_S$|Distributional aggregate|OAH-18|Aggregation|`aggregates`|
|Firm|$L_D$|Choice|OAH-8|FOC|`policies`|
|Firm|$\pi$|Choice + State Env.|OAH-9|FOC + Envelope|`policies`|
|Firm|$mc$|Lagrangian mult.|OAH-7|Constraint|`constraints`|
|Firm|$D$|Definition|OAH-10|Definition|`definitions`|
|Firm|$\Psi$|Definition|OAH-A1|Definition|`definitions`|
|Central bank|$i$|Choice|OAH-11|Decision rule|`policies`|
|Central bank|$r$|Definition|OAH-12|Definition (Fisher)|`definitions`|
|Government|$Tax$|Choice|OAH-13|Decision rule|`policies`|
|Market|$w$|Price|OAH-14|Market Clearing|`markets`|
|Market|$Y$|Quantity (general equilibrium)|OAH-15|Market Clearing|`markets`|

The conventions from the [table of the nonlinear RANK tutorial](../nk/NK-Tutorial.md#3-accounting-the-model-is-square) carry over unchanged: marginal cost as the multiplier on the firm's production constraint, the decision rules of the central bank and the government, the Fisher definition with the central bank, and $Y$ as the bond market's clearing variable.

**Household level.** At each grid point $(b_{t-1}, e)$: six unknowns, six conditions:

| Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|
|$n$|Choice|OAH-6|FOC|`policies`|
|$c$|Choice|OAH-3|FOC|`policies`|
|$b$|Choice|OAH-4|FOC|`policies`|
|$\lambda$|Lagrangian mult.|OAH-1|Constraint|`constraints`|
|$\mu$|Lagrangian mult.|OAH-2|Constraint (inequality)|`constraints`|
|$V_b$|State envelope|OAH-5|Envelope|`state_spec`|

The household table is identical to the one in the Krusell-Smith model, except for the first row: the equation for $n$ is now the FOC OAH-6, instead of the decision rule KS-6.
That one row is the only structural difference between the two household blocks.

---

## 4. The YAML: what changes in the household's block

The other three agents — the firm, the central bank, and the government — are the same as in the NK model file.
The household's anatomy — `state_spec` (each endogenous state carrying its envelope pair), `policies`, `constraints`, `definitions`, and `aggregates` — is covered in [Krusell-Smith §4](../krusell_smith/KrusellSmith-Tutorial.md#4-building-the-model-in-helix), and all of it stays unchanged.
The state grids are the same construction, too: `double_exponential` asset grid (here 500 points on $[0, 150]$), `rouwenhorst_discretization` for productivity (7 states, $\rho = 0.966$, $\sigma = 0.5$).

Only one thing *changes*.
In the Krusell-Smith model, hours were a policy with a decision rule:

```yaml
    policies:
      # …
      - description: "Labor hours supplied (KS-6)"
        policy: "n"
        expression: "n = 1"
```

Here, the same entry carries the FOC instead:

```yaml
    policies:
      # …
      - description: "Labor hours (OAH-6)"
        policy: "n"
        expression: "λ * w * e = ω * (n^ν)"
```

The entry stays in the same place, and only its equation changes.

Note that the `aggregates:` line `Ls = Σ(n*e)` is unchanged; but what $n$ represents is different.
That is the whole difference between the two blocks.


> **Helix note — parameters computed from the household's grids: `HETERO(...)`.**
> Occasionally a *parameter* needs to be derived from the heterogeneous household itself — a grid size, or the largest point of a grid.
> For this, a parameter's value may be declared `"HETERO(expr)"`. The expression is evaluated when the model is built, with the household's dimensions available by name. Each dimension has `.n` (the number of points) and `.grid` (the grid vector). The expression must give one number, so a grid is reduced with `sum`, `maximum`, `minimum`, `length`, `first`, or `last`.
> For example, `value: "HETERO(b.n)"` sets the parameter to the number of asset grid points.
> This model does not need any such parameter; the feature is here for models that do.

---

## 5. Calibration with `STEADY()`

[`OneAssetHANK-Tutorial-Calibration.yaml`](OneAssetHANK-Tutorial-Calibration.yaml) uses the calibration setup of the [nonlinear RANK tutorial, §5](../nk/NK-Tutorial.md#5-calibration-with-steady):

- `β: STEADY()` targeting `r: "r_ss"`: the Taylor-rule intercept is also the target, so the steady-state real rate is written in one place only,
- `ω: STEADY()` targeting `Y: 1.0`,
- and the policy pin `π: 0.0`, which makes the steady-state system tall. As in the NK model, Helix sets one equation aside and says which one (HX-SS-TALL-DROP). After the search, it checks that this equation holds.

In the NK model this machinery recovered values you could compute by hand: $\beta = 1/1.005$, $\omega = 1/1.2$.
Here the same two targets have **no closed forms at all**.
The interest rate that clears the bond market depends on the entire wealth distribution, which depends on β through every household's precautionary saving problem; aggregate labor depends on the whole distribution of marginal utilities through OAH-6.
In the NK model the search was a convenience; here it is necessary. The YAML that requests it is the same.
The calibration finds:

$$
\beta = 0.982242\ldots, \qquad \omega = 0.786440\ldots
$$

(The fully parameterized file carries both at full precision, and reproduces $r = 0.005$, $Y = 1$ exactly.)

> **Economics aside — the precautionary gap, again.**
> Compare the four models of the two-by-two table, which all target (or imply) the same $r = 0.005$:
> - $\beta_{RBC} = \beta_{NK} = 1/1.005 \approx 0.99502$. With complete markets, the discount factor follows from the interest rate by hand.
> - $\beta_{KS} \approx 0.99304$. Uninsurable risk and a borrowing constraint create precautionary saving, so clearing the same $r$ requires less patient households.
> - $\beta_{HANK} \approx 0.98224$. The same force is stronger here. This calibration has more idiosyncratic risk than our Krusell-Smith setup ($\sigma = 0.5$ against $0.283$), and more risk means more precautionary saving. The two calibrations also differ in other ways ($\gamma = 2$ here against $1$, and a fixed supply of bonds instead of capital), so the comparison is only indicative.
>
> The distance from $1/(1+r)$ summarizes, in one number, how strong the precautionary saving motive is.
> The *aggregate* steady state ($Y$, $w$, $D$, $Tax$) is identical to that of the representative-agent NK model, because the targets are the same. Heterogeneity changes who holds the bonds and who supplies the hours, not the aggregate totals.

One practical remark carried over from the tutorials before: give the steady-state search guesses that are consistent with each other through the model's own equations (`w: 0.83` implies `D: 0.17` and `Tax: 0.028` at the targets; we guess exactly those).
In heterogeneous-agent models the steady-state solve is more expensive per iteration, so starting the search inside the model's own logic is worth more than it was in the NK model.

---

## 6. Solving the model

### 6.1 The steps of the solve

The stages are the same as in the NK model, and the household block adds work to three of them, as in the Krusell-Smith model:

- **Model setup.** 13 equations in 13 unknowns, plus the shock $\varepsilon_m$. The household block has two dimensions: bond holdings, on a grid of 500 points, and productivity, with 7 states. That makes 3,500 states in all.
- **Initial steady state.** Helix reduces the system before it searches, and the Monitor reports the size of the system that remains. Each evaluation solves the household's problem on the grid, now with a choice of hours.
- **Jacobian.** The same reduction applies: the Jacobian is computed for a system with fewer unknowns per period, and the Monitor reports its size.

This model takes longer to solve than the NK model because of the household block. It also takes longer than Krusell-Smith, because its grid is larger, its horizon is longer ($T = 300$ against 150), and hours are chosen.

### 6.2 The results

The shock is the same rate cut as in the NK model.
In the **Paths** view, output rises by about 0.19% on impact, a little more than the 0.16% of the NK model.
Inflation rises, the real rate falls, and every path dies out with the shock, as in the NK model.
Under **Steady state**, the **Distribution** view draws the distribution of households over bond holdings. Choose `e` under **Split by** to draw one distribution for each productivity state.

---

**Next:** the next two tutorials have a richer asset structure: [two-asset RANK](../nk2/NK2-Tutorial.md) (capital, equity priced by the household's own portfolio choice, and sticky wages) and the [two-asset HANK](../two-asset-hank/TwoAssetHANK-Tutorial.md).
The four tutorials after them show other dimensions of heterogeneity: [two-beta](../two-beta/TwoBeta-Tutorial.md) (patience as a permanent type), [TANK](../tank/TANK-Tutorial.md) (two types, no asset grid), [OLG HANK](../olg/OLG-Tutorial.md) (age as a state, with mortality in the transition matrix), and [labor search](../labor-search-hank/LaborSearch-Tutorial.md) (transition matrices built from model variables).
