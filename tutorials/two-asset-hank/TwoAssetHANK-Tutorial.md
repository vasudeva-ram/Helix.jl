# The two-asset HANK model

**Files:** [`TwoAssetHANK-Tutorial.yaml`](TwoAssetHANK-Tutorial.yaml) (fully parameterized), [`TwoAssetHANK-Tutorial-Calibration.yaml`](TwoAssetHANK-Tutorial-Calibration.yaml) (calibrated with `STEADY()`)

**Associated Models:** [Two-asset RANK](../nk2/NK2-Tutorial.md) (the aggregate economy) and the [one-asset HANK](../one-asset-hank/OneAssetHANK-Tutorial.md) (the heterogeneous household in a New Keynesian economy). This document assumes you have read both.

*The baseline model and its calibration follow the two-asset HANK example of the [shade-econ](https://github.com/shade-econ) course materials.*

---

## 1. What this example teaches

The two-asset HANK model is a workhorse model of the HANK literature.
It extends the two-asset RANK model in the same way that the one-asset HANK model extends the NK model: it replaces the representative household with a distribution of heterogeneous households, and supplies $\Sigma(\cdot)$ aggregated variables to the rest of the economy.
With this model, the tutorial sequence has a heterogeneous-household version of both New Keynesian models:

| | Representative household | Heterogeneous households |
|---|---|---|
| **Nominal, sticky prices** | RANK | one-asset HANK |
| **+ capital, equity, sticky wages** | two-asset RANK | **two-asset HANK** |

The heterogeneous household has the same parts as the heterogeneous households of the earlier tutorials: states, policies, constraints, envelope conditions, definitions, and aggregates.
The difference is that it now has *two* endogenous states, because each household saves in two types of assets.
This changes the specifics of the problem in four ways:

- **The two assets pay different returns.** Unlike in the two-asset RANK model, there is no no-arbitrage condition between the household's assets. Households can save in a *liquid* account, which has a lower return but can be adjusted freely, or in an *illiquid* account, which has a higher return but is costly to adjust. The difference between the two returns is the liquidity premium (§2.1 and §2.2).
- **A portfolio adjustment cost.** The cost of moving wealth between the two accounts is described by an adjustment cost function. It is designed to make the model's consumption behavior realistic (§2.1).
- **A financial intermediary.** Households do not hold bonds and equity directly. Instead, they hold accounts with a fund, and the fund invests in bonds and equity (§2.2).
- **A distributional term inside an aggregate first-order condition.** The union's wage Phillips curve needs the average marginal utility of its members, the aggregate $\Lambda = \Sigma(e \cdot c^{-\gamma})$. This is the first time in the tutorials that $\Sigma(\cdot)$ is applied to a *nonlinear function* of a policy (§2.2).

This document covers the model, the YAML file, the calibration, and the solution.

---

## 2. Model Equations

The agents are the same as in the two-asset RANK model: households, sticky-price firms that own capital, unions, a central bank, and a government.
There is one new agent, the financial intermediary.
Only the household and the financial intermediary are different, so we start with the household.
As always, household-level variables are lowercase ($c$, $b$, $a$, $e$), while aggregate variables are uppercase.

### 2.1 The Household Sector

There is a continuum of households.
Each household has an idiosyncratic productivity state $e$, moves between productivity states according to a Markov matrix, and cannot insure against that risk, exactly as in the one-asset HANK model.
What is new is the balance sheet.
Each household now has *two* accounts:

- a **liquid** account $b$, which pays the return $rb_t$. It is similar to a checking account: deposits and withdrawals are free, but the return is low. Households cannot hold balances below $\underline{b} = 0$ in this account.
- an **illiquid** account $a$, which pays the higher return $ra_t$. It is similar to a retirement account or a house: moving wealth into or out of this account costs real resources. This account also cannot go negative.

If the household leaves the illiquid account alone, the balance grows at the account's return: yesterday's balance $a_{t-1}$ becomes $(1+ra_t)\,a_{t-1}$ today.
However, *changing* the account balance costs money.
The household's net deposit is:

$$
\begin{equation}
d_t \;=\; a_t - (1+ra_t)\,a_{t-1} \tag{TAH-A2}
\end{equation}
$$

It is positive when the household moves wealth into the account, and negative when the household takes wealth out.
The net deposit is added to the model as a definition.
The adjustment cost the household has to pay is:

$$
\begin{equation}
\Phi_t \;=\; \frac{\chi_1}{\chi_2}\; \big|\,d_t\,\big|^{\chi_2}\; \Big(\,(1+ra_t)\,a_{t-1} + \chi_0\,\Big)^{1-\chi_2} \tag{TAH-A3}
\end{equation}
$$

This variable is added to the model as a definition.
The three parameters play different roles.
$\chi_2 = 2$ makes the cost quadratic: small rebalancings are nearly free, and large ones are expensive.
$\chi_1$ scales the whole cost, and is the calibration lever we use for *how much* wealth households keep liquid.
The term in the last bracket measures the deposit *relative to the size of the account*, and $\chi_0$ keeps it well-defined when the balance is zero.
Moving 10,000 dollars is a small transaction for a large account, and a large one for a small account.

The budget constraint requires income from both accounts and from wage labor to equal consumption, savings, and the adjustment cost.
Hours are assigned by the union: every member works $N_t$ hours, exactly as in the two-asset RANK model.
A household's earnings are proportional to its productivity $e$, and are taxed at the rate $\tau_t$:

$$
\begin{equation}
c_t + b_t + a_t \;=\; (1+rb_t)\,b_{t-1} + (1+ra_t)\,a_{t-1} - \Phi_t + (1-\tau_t)\,w_t\,N_t\,e \quad(\text{multiplier } \lambda_t) \tag{TAH-1}
\end{equation}
$$

Both accounts also have a lower bound:

$$
\begin{gather}
a_t \ge 0 \quad(\text{multiplier } \mu_{a,t}) \tag{TAH-2} \\
b_t \ge \underline{b} \quad(\text{multiplier } \mu_{b,t}) \tag{TAH-3}
\end{gather}
$$

Each household solves, in recursive form:

$$
V_t(b_{t-1}, a_{t-1}, e) \;=\; \max_{c_t,\;b_t,\;a_t} \;\; \frac{c_t^{1-\gamma}}{1-\gamma} + \beta\, \mathbb{E}_t\big[\,V_{t+1}(b_t, a_t, e') \,\big|\, e\,\big]
$$

subject to TAH-1, TAH-2, and TAH-3.
The disutility of hours is borne by the union sector, as in the two-asset RANK model.
It does not depend on anything the household chooses, so it does not appear in the household's problem.

Before presenting the first-order conditions, we define one more object, because it appears in two of them.
The marginal cost of depositing one more unit into the illiquid account is the derivative of $\Phi_t$ with respect to $a_t$:

$$
\begin{equation}
\Phi_{a,t} \;=\; \frac{\partial \Phi_t}{\partial a_t} \;=\; \chi_1\, \mathrm{sign}(d_t)\, \left(\frac{|d_t|}{(1+ra_t)\,a_{t-1} + \chi_0}\right)^{\chi_2 - 1} \tag{TAH-A4}
\end{equation}
$$

It is zero when the household leaves the account alone, positive when the household deposits, and negative when it withdraws.
In either direction, moving further away from $d_t = 0$ raises the cost.
Like $d_t$ and $\Phi_t$, $\Phi_{a,t}$ is added to the model as a definition.
Helix handles the `abs()` and `sign()` functions directly, so these definitions are entered in the YAML file as they are written here.

The first-order and envelope conditions are:

$$
\begin{align}
\text{FOC w.r.t. } c: &\quad \lambda_t = c_t^{-\gamma} \tag{TAH-4} \\
\text{FOC w.r.t. } b: &\quad \beta\, \mathbb{E}_t\big[V_{b,t+1}\big] + \mu_{b,t} = \lambda_t \tag{TAH-5} \\
\text{FOC w.r.t. } a: &\quad \beta\, \mathbb{E}_t\big[V_{a,t+1}\big] + \mu_{a,t} = \lambda_t\,\big(1 + \Phi_{a,t}\big) \tag{TAH-6} \\
\text{Envelope w.r.t. } b_{t-1}: &\quad V_{b,t} = \lambda_t\,(1 + rb_t) \tag{TAH-7} \\
\text{Envelope w.r.t. } a_{t-1}: &\quad V_{a,t} = \lambda_t\,(1 + ra_t)\left(1 + \Phi_{a,t} + (\chi_2 - 1)\,\frac{\Phi_t}{(1+ra_t)\,a_{t-1} + \chi_0}\right) \tag{TAH-8}
\end{align}
$$

The liquid FOC (TAH-5) is the familiar Euler equation from the one-asset HANK model.
The illiquid FOC (TAH-6) is the same Euler equation with one change: acquiring a marginal unit of $a$ costs $1 + \Phi_{a,t}$ units of consumption rather than one, because of the adjustment cost the household pays when it makes the deposit.

The illiquid envelope condition (TAH-8) needs a short derivation, because $\Phi_t$ depends on $a_{t-1}$.
Differentiating the budget constraint (TAH-1) with respect to $a_{t-1}$ gives:

$$
V_{a,t} \;=\; \lambda_t\left((1 + ra_t) - \frac{\partial \Phi_t}{\partial a_{t-1}}\right)
$$

$\Phi_t$ depends on $a_{t-1}$ in two places: through the deposit $d_t$, and through the size of the account, $(1+ra_t)\,a_{t-1} + \chi_0$.
Differentiating TAH-A3 with respect to $a_{t-1}$, and using TAH-A4, gives:

$$
\frac{\partial \Phi_t}{\partial a_{t-1}} \;=\; -(1+ra_t)\left(\Phi_{a,t} + (\chi_2 - 1)\,\frac{\Phi_t}{(1+ra_t)\,a_{t-1} + \chi_0}\right)
$$

Substituting this into the envelope condition gives TAH-8.
The bracket in TAH-8 has three terms.
The first, $1$, is the value of the account's return.
The second, $\Phi_{a,t}$, reflects that a larger inherited balance changes the deposit the household needs to make to reach $a_t$.
The third reflects that a given deposit is smaller relative to a larger account, and so costs less.

> **Economics aside — notes on the no-arbitrage condition.**
> In the two-asset RANK model, dividing one of the household's asset Euler equations by the other forced the two expected returns to be equal.
> This is the no-arbitrage condition.
> In the two-asset HANK model, this argument does not go through.
> The first-order conditions carry wedges (the multipliers $\mu_{b}$ and $\mu_{a}$, and the marginal cost $\Phi_{a}$), so the household is never exactly indifferent between the two accounts.
> The illiquid return can therefore stay above the liquid return in equilibrium, $ra_t > rb_t$.
> Households knowingly hold the asset with the lower return, because its *liquidity* is worth the difference.
> One consequence is important for the model's results.
> A household that is hit by a bad income shock, and whose wealth is mostly in the illiquid account, behaves almost like a hand-to-mouth household, even though it is wealthy on paper.
> Such households are called the *wealthy hand-to-mouth*.
> They are the main reason that consumption in this model responds strongly to changes in income.

### 2.2 The aggregate economy — revisited

The firm, the union, the central bank, and the government are identical to the two-asset RANK agents: production (TAH-9), labor demand (TAH-10), the price Phillips curve (TAH-11), Tobin's $Q$ and the valuation equation (TAH-12, TAH-13), investment (TAH-14), dividends (TAH-15), the wage-inflation identity (TAH-20), the Taylor rule (TAH-22), the government budget (TAH-23), spending and technology (TAH-24, TAH-25), the Fisher definition (TAH-19), and the price-adjustment cost (TAH-A1).
As in the two-asset RANK and one-asset HANK models, the Fisher definition sits with the central bank, not with the heterogeneous household.
We refer you to [NK2 §2.2–2.4](../nk2/NK2-Tutorial.md#22-the-firm-sector) for their derivations.
Here we go through what is new in this model: the financial intermediary, and one distributional term.

#### The financial intermediary

Households hold accounts, not securities.
The securities, government bonds and equity, are held by a financial intermediary, and the returns on the two accounts depend on the intermediary's portfolio.

The **liquid** account is backed by bonds.
Providing liquidity is costly, because the accounts must be serviced, and the balances must be available for withdrawal at any time.
The intermediary charges for this by paying a return below the bond return:

$$
\begin{equation}
rb_t = r_t - \zeta \tag{TAH-17}
\end{equation}
$$

$\zeta$ is the **liquidity premium**: the return a household gives up to keep its wealth available for immediate use.

The **illiquid** account is backed by a portfolio.
A share $\Theta_p$ of its value is held in equity, and the rest in bonds.
Its return is the *realized* return on that portfolio:

$$
\begin{equation}
1 + ra_t \;=\; \Theta_p\, \frac{D_t + p_{e,t}}{p_{e,t-1}} \;+\; (1-\Theta_p)\,(1 + r_t) \tag{TAH-18}
\end{equation}
$$

The equity term is the ex-post payoff that a share actually delivered: the dividend plus the resale price, divided by the purchase price.
It is not the return that was **expected** when the share was bought.
As in the two-asset RANK tutorial (the aside in its §2.1), when a shock changes the value of equity, the capital gain or loss changes $ra_t$.
Through $ra_t$, it changes the illiquid balances of the households who own the wealth.
In steady state, the no-arbitrage condition below (TAH-16) makes the equity term equal to $1+r$, so $ra = r$.
Along a transition, the two returns can differ.
This difference is one of the ways in which monetary policy redistributes wealth through asset prices.

Equity itself is priced by a no-arbitrage condition, exactly as in the two-asset RANK model:

$$
\begin{equation}
\mathbb{E}_t\big[D_{t+1} + p_{e,t+1}\big] = p_{e,t}\,\mathbb{E}_t\big[1 + r_{t+1}\big] \tag{TAH-16}
\end{equation}
$$

The equation is the same, but it enters the model for a different reason.
In the two-asset RANK model, it followed from the representative household's two Euler equations.
Here, every household's asset conditions carry wedges, so no household's first-order conditions deliver it.
Instead, it enters as the intermediary's pricing rule.
The intermediary can trade bonds and equity freely, so it is the marginal investor, and its indifference between the two assets determines the price of equity.
The accounting table in §3 lists the equation under the intermediary.

#### From household wage-setting to a union: the marginal-utility aggregate

In the two-asset RANK model, each household set the wage for its own type of labor, and in the symmetric equilibrium all households set the same wage.
With heterogeneous households, this no longer works.
Households differ in wealth and productivity, so each would set a *different* wage.
The model would then have to carry a whole distribution of wages, and every household's past wage would become an additional state variable.

The literature avoids this problem with a **union**.
Each type of labor is supplied jointly by all households.
Union $k$ sets one wage for its type of labor on behalf of all its members, and every member works the same hours.
Otherwise, the union's wage-setting problem is the same as the wage-setting problem of the household in the two-asset RANK model: the same labor demand curve, and the same penalty for adjusting wages.
The one difference is in how the union values its members' earnings.

When the union considers a higher wage, it weighs the disutility of its members' hours against the value of their additional earnings.
For the representative household, the value of earnings was $(1-\tau)wN\lambda$.
The union's members, however, are heterogeneous.
A higher wage raises each member's earnings in proportion to their productivity $e$, and each member values a unit of income at their own marginal utility $c^{-\gamma}$.
Summing over all members, the wage Phillips curve needs the **productivity-weighted average marginal utility**:

$$
\begin{equation}
\Lambda_t \;=\; \Sigma\big(e \cdot c_t^{-\gamma}\big) \tag{TAH-29}
\end{equation}
$$

and the wage Phillips curve is:

$$
\begin{equation}
\log(1+\pi_{w,t}) \;=\; \kappa_w\left(\omega\, N_t^{1+\nu} \;-\; \frac{(1-\tau_t)\,w_t\,N_t\,\Lambda_t}{\mu_w}\right) \;+\; \beta\,\mathbb{E}_t\big[\log(1+\pi_{w,t+1})\big] \;+\; \varepsilon_{\mu w,t} \tag{TAH-21}
\end{equation}
$$

This is the two-asset RANK wage Phillips curve, with $\Lambda$ in place of $\lambda$.
$\Lambda$ is the first aggregate in these tutorials that is not simply the sum of a policy or a state, but the sum of a *nonlinear function* of a policy.
The $\Sigma(\cdot)$ operator accepts expressions, and Helix computes the sum over the household distribution.

This change has a large effect on the model.
Poorer households have a higher marginal utility, so they carry more weight in $\Lambda$.
As a result, $\Lambda$ is much larger than the representative household's $\lambda$: $\Lambda \approx 4.40$, against $\lambda = 2.78$ at the same aggregate values.
§5 shows what this means for the calibration.

### 2.3 Aggregation and market clearing

The heterogeneous household supplies five aggregates:

$$
\begin{align}
B_t &= \Sigma(b_t) \tag{TAH-27} \\
A_t &= \Sigma(a_t) \tag{TAH-28} \\
\Lambda_t &= \Sigma(e \cdot c_t^{-\gamma}) \tag{TAH-29} \\
C_t &= \Sigma(c_t) \tag{TAH-30} \\
\bar\Phi_t &= \Sigma(\Phi_t) \tag{TAH-33}
\end{align}
$$

The last one, $\bar\Phi_t$, is total spending on portfolio adjustment: the resources households use up when they move wealth between their accounts.
$\Sigma(\cdot)$ can add up $\Phi$ because $\Phi$ is a named definition of the household.
No equation of the model uses $\bar\Phi_t$.
It is included so that the goods-market condition at the end of this section can be checked on a solved path.

The model has three markets: labor, assets, and goods.
Two of them have a market-clearing equation.
The goods market clears by Walras' law, as in the earlier tutorials.

**Labor.** The labor market is the same as in the two-asset RANK model.
The union sets the wage, and the firm's first-order condition for labor determines labor demand $N_D$.
Households supply the hours that are demanded, so the market clears in labor supply $N_S$:

$$
\begin{equation}
N_{S,t} = N_{D,t} \tag{TAH-32}
\end{equation}
$$

The household budget constraint (TAH-1), the union's wage Phillips curve (TAH-21), and the government budget (TAH-23) use $N_S$.
Production (TAH-9), labor demand (TAH-10), and dividends (TAH-15) use $N_D$.

**Assets.** The asset market clears when total household wealth, the sum of the two accounts, equals the total supply of assets: equity and government bonds, which the intermediary holds on the households' behalf:

$$
\begin{equation}
B_t + A_t = p_{e,t} + \bar{B}_g \tag{TAH-26}
\end{equation}
$$

The two-asset RANK model had two asset markets, one for bonds and one for equity, because the household held both directly.
The two-asset model has one asset market, for total wealth.
The household chooses how *liquid* its wealth is, not which *securities* it holds.
The intermediary's portfolio share $\Theta_p$ is calibrated so that its balance sheet balances: all the equity is held in the illiquid account, so $\Theta_p = p_e/A$.

The accounts and the securities do not match one for one.
In the calibration, liquid wealth ($B = 1.04$) is well below the supply of bonds ($\bar{B}_g = 2.8$), so some bonds must be held in the illiquid account.
Likewise, equity ($p_e = 11.2$) is below illiquid wealth ($A = 12.96$).
A model in which bonds clear against $b$ and equity clears against $a$ would be a *different* model, with different wealth targets.
In this model, the difference between the two accounts is the cost of trading, not the type of asset held.

The asset market clears in output $Y$, for the same reason as in [two-asset RANK](../nk2/NK2-Tutorial.md#24-market-clearing).
Each agent's equations determine that agent's own variables, and the labor market determines $N_S$.
The only variable left is $Y$, so the asset market clears in $Y$.

> **Economics aside — the goods market.**
> The goods market clears by Walras' law, as before.
> However, this model uses up resources in more places than the two-asset RANK model does.
> Combining the household budget constraints (summed over the distribution), the intermediary's flows, dividends, the government budget, and asset-market clearing gives:
> $$Y_t = C_t + I_t + G_t + \psi_{p,t} + \zeta B_{t-1} + \bar\Phi_t$$
> Here $\bar\Phi_t$ is total spending on portfolio adjustment (TAH-33), and $\zeta B_{t-1}$ is the intermediary's cost of servicing the liquid balances it carried into the period.
> Neither cost is zero in steady state.
> Households keep rebalancing their accounts as income shocks hit, so part of output is always spent on moving wealth between the accounts.
> As a result, consumption is below its level in the two-asset RANK model: $C \approx 0.582$, against $0.6$.
> The difference of $0.018$ consists of intermediation costs ($\zeta B \approx 0.005$) and rebalancing costs ($\bar\Phi \approx 0.013$).

### 2.4 The shock

The experiment is the same as in the two-asset RANK model: a 25-basis-point cut in the policy rate, which then decays at the same AR(1) rate (TAH-X1).
The model also carries the other five shocks of the two-asset RANK model ($\varepsilon_G$, $\varepsilon_\mu$, $\varepsilon_Z$, $\varepsilon_i$, $\varepsilon_{\mu w}$), in the same equations.
They are zero in this experiment, and each can be given a path of its own.

---

## 3. Accounting: the model is square

As in every heterogeneous-agent tutorial, we count at two levels.

**Aggregate level.** There are 25 variables (20 aggregate variables and 5 aggregates of the distribution) and 25 equations:

| Agent | Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|---|
|Household|$B$|Distributional aggregate|TAH-27|Aggregation|`aggregates`|
|Household|$A$|Distributional aggregate|TAH-28|Aggregation|`aggregates`|
|Household|$\Lambda$|Distributional aggregate|TAH-29|Aggregation|`aggregates`|
|Household|$C$|Distributional aggregate|TAH-30|Aggregation|`aggregates`|
|Household|$\bar\Phi$|Distributional aggregate|TAH-33|Aggregation|`aggregates`|
|Firm|$N_D$|Choice|TAH-10|FOC|`policies`|
|Firm|$\pi$|Choice + State Env.|TAH-11|FOC + Envelope|`policies`|
|Firm|$K$|Choice + State Env.|TAH-13|FOC + Envelope|`policies`|
|Firm|$mc$|Lagrangian mult.|TAH-9|Constraint|`constraints`|
|Firm|$Q$|Definition|TAH-12|Definition|`definitions`|
|Firm|$I$|Definition|TAH-14|Definition|`definitions`|
|Firm|$D$|Definition|TAH-15|Definition|`definitions`|
|Firm|$\psi_p$|Definition|TAH-A1|Definition|`definitions`|
|Firm|$Z$|Definition|TAH-25|Definition|`definitions`|
|Intermediary|$p_e$|Choice|TAH-16|Decision rule (no-arbitrage)|`policies`|
|Intermediary|$rb$|Definition|TAH-17|Definition (liquid return)|`definitions`|
|Intermediary|$ra$|Definition|TAH-18|Definition (realized portfolio return)|`definitions`|
|Union|$w$|Choice + State Env.|TAH-21|FOC + Envelope (wage Phillips curve)|`policies`|
|Union|$\pi_w$|Definition|TAH-20|Definition|`definitions`|
|Central bank|$i$|Choice|TAH-22|Decision rule|`policies`|
|Central bank|$r$|Definition|TAH-19|Definition (Fisher)|`definitions`|
|Government|$\tau$|Choice|TAH-23|Decision rule (budget balance)|`policies`|
|Government|$G$|Definition|TAH-24|Definition|`definitions`|
|Market|$N_S$|Quantity|TAH-32|Market Clearing (labor)|`markets`|
|Market|$Y$|Quantity (general equilibrium)|TAH-26|Market Clearing (assets)|`markets`|

The goods market has no row, because it clears by Walras' law (§2.3).

The intermediary's rows follow the treatment of the central bank in the NK model.
The intermediary is an agent, but it does not optimize in this model.
It prices equity by no-arbitrage, and this decision rule is its one `policies` entry.
The two returns it pays, the liquid return (which charges $\zeta$ for liquidity) and the illiquid return, are its `definitions`.
The other rows are the same as in the two-asset RANK model: the rows of the firm and the union are unchanged, and the two markets clear in $N_S$ and $Y$, as they do there.
The five aggregation rows are supplied by the heterogeneous household.

**Household level.** Inside the heterogeneous household, for each household state:

| Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|
|$c$|Choice|TAH-4|FOC|`policies`|
|$b$|Choice|TAH-5|FOC|`policies`|
|$a$|Choice|TAH-6|FOC|`policies`|
|$\lambda$|Lagrangian mult.|TAH-1|Constraint|`constraints`|
|$\mu_a$|Lagrangian mult.|TAH-2|Constraint (inequality)|`constraints`|
|$\mu_b$|Lagrangian mult.|TAH-3|Constraint (inequality)|`constraints`|
|$V_b$|State envelope|TAH-7|Envelope|`state_spec`|
|$V_a$|State envelope|TAH-8|Envelope|`state_spec`|
|$d$|Definition|TAH-A2|Definition|`definitions`|
|$\Phi$|Definition|TAH-A3|Definition|`definitions`|
|$\Phi_a$|Definition|TAH-A4|Definition|`definitions`|

The household has two endogenous states, so everything that belongs to a state appears twice: two asset FOCs, two inequality constraints with their multipliers, and two envelope conditions.
The three definitions are the net deposit, the adjustment cost, and the derivative of the adjustment cost.
Otherwise, the table is the same as the household table of the one-asset HANK model.

---

## 4. The YAML: what is new in the model file

Open [`TwoAssetHANK-Tutorial.yaml`](TwoAssetHANK-Tutorial.yaml).
The file is the two-asset RANK file with the following changes:

- the representative household is replaced by a heterogeneous one;
- a new agent, the intermediary, holds the securities on the households' behalf;
- one asset market, for total wealth, replaces the two-asset RANK markets for bonds and equity;
- the union's wage Phillips curve uses $\Lambda$ in place of $\lambda$.

The heterogeneous household has the same parts as the one in the [Krusell-Smith tutorial](../krusell_smith/KrusellSmith-Tutorial.md#4-building-the-model-in-helix): `state_spec` (each endogenous state carries its envelope pair), `policies`, `constraints`, `definitions`, and `aggregates`.
Nothing in its structure is new.
A few details are worth noting:

- **Two endogenous states.** The `state_spec` list declares `b` (50 grid points), `a` (70 points), and `e` (3 productivity states). The household's problem is solved on a $50 \times 70 \times 3$ grid, which is 10,500 household states in every period. The size of this grid is the main reason two-asset models are considered hard to solve. In the YAML file, it takes three list entries.
- **The `double_exponential` grid.** Both asset grids are built with `double_exponential`, written under `grid:`. This grid puts more points near zero, where the borrowing constraints bend the policy functions, and still reaches far into the right tail. The illiquid grid runs to 4000, because illiquid wealth is very unequally distributed, and the grid must include the households who own most of it.
- **Grid accuracy and illiquid wealth.** Of the model's steady-state values, aggregate illiquid wealth is the most sensitive to the number of grid points. Small differences in the savings policies add up to large differences in the stock of illiquid wealth. Output, inflation, and liquid wealth are much less sensitive. If illiquid wealth matters for your question, solve the model on finer asset grids and check that the results do not change.
- **Coarse grids and the paths.** The grids of this tutorial are coarse, to allow for a fast solve, but are still very good approximations of the solution. For example, even on a finer grid of $84 \times 118$ points, the paths of output, consumption, capital, and inflation move by just 1% to 2% of their peaks, and the path of wages by about 5%. In levels, the differences are smaller still: at most 0.005% of the steady-state values of output, consumption, and the wage, and 0.15 basis points of inflation, against a peak response of about 7.5 basis points.
- **`sign` and `abs` in expressions.** The net deposit $d$ (TAH-A2), the adjustment cost $\Phi$ (TAH-A3), and its derivative $\Phi_a$ (TAH-A4) are household definitions, written as in §2.1, with `sign(...)` and `abs(...)`. The budget constraint TAH-1, the first-order condition TAH-6, and the envelope condition TAH-8 refer to them by name. Expressions in Helix are not limited to smooth functions.
- **An expression inside $\Sigma(\cdot)$.** The aggregate `Λ = Σ(e * c^(-γ))` sums a nonlinear function of the consumption policy over the distribution. §2.2 explains why the union needs it.
- **Aggregate variables in the household's problem.** The household budget constraint (TAH-1) uses five aggregate variables: `ra`, `rb`, `τ`, `w`, and `Ns`. In Krusell-Smith it used two, $r$ and $w$.

Like every tutorial model, the model file is pure YAML, with no companion `.jl` file.

---

## 5. Calibration: three searched parameters

[`TwoAssetHANK-Tutorial-Calibration.yaml`](TwoAssetHANK-Tutorial-Calibration.yaml) extends the two-asset RANK calibration (two-asset RANK tutorial, §5) to the two-asset model.
It is the tutorials' fullest example of calibrating by construction.

Three parameters are now searched for, each with its own target:

- **β** delivers total household wealth, $B + A = 14$. Patience determines how much wealth households accumulate.
- **χ1** delivers the liquid part of that wealth, `B: 1.04`. The scale of the adjustment cost determines how costly the illiquid account is to use, and so how households split their wealth between the two accounts.
- **ω** delivers hours, `Ns: 1.0`, through the wage Phillips curve, as in the two-asset RANK model. The file also pins `Nd: 1.0`, which labor-market clearing requires anyway.

The two wealth targets are written as `B: 1.04` and `A: "14.0 - B"`, so that the total, 14, appears in only one place.
The rest of the `fixed:` block is computed from the targets.
It contains the two-asset RANK entries (`mc`, `μp`, `α`, `Z_ss`), the entries the intermediary implies (`p_e: "A + B - Bg"` and `Θp: "p_e / A"`), and the remaining steady-state values (`w`, `τ`, `I`, `D`, `rb`, `ra`).
Each entry has a one-line comment in the file that gives its reason.
Every entry is a target, a policy choice, or a consequence of the other entries, so the three searched parameters are the only values Helix has to find numerically.

The search finds (the parameterized file has the full precision):

$$
\beta = 0.977508\ldots, \qquad \chi_1 = 6.30437\ldots, \qquad \omega = 1.69907\ldots
$$

Two comparisons with the two-asset RANK model are worth making.

First, the **precautionary gap**, which we saw in the two earlier pairs of models: $\beta_{NK2} = 1/1.0125 \approx 0.98765$, against $\beta_{HANK} \approx 0.97751$.
Uninsurable risk and borrowing constraints make households save for precautionary reasons.
To hold the same total wealth at the same interest rate, households must therefore be *less* patient.

Second, the **labor disutility weight**: $\omega_{NK2} \approx 1.073$, against $\omega_{HANK} \approx 1.699$.
This difference has nothing to do with patience.
In the wage Phillips curve, the value of additional earnings is measured by $\Lambda \approx 4.40$, where the two-asset RANK model used $\lambda = 2.78$.
The union's poorer members value additional earnings much more than a representative household would.
To keep hours at the same target, the disutility of hours must be larger by the same proportion.
So a statistic of the distribution, $\Lambda$, raises a calibrated parameter by 58 percent, while hours, the wage, and output are the same as in the two-asset RANK model.

---

## 6. Solving the model

### 6.1 The steps of the solve

The stages are the same as in the earlier tutorials:

- **Model setup.** 25 equations in 25 unknowns, plus the six exogenous variables of the two-asset RANK model. The household block has three dimensions: liquid assets $b$ (50 grid points), illiquid assets $a$ (70 grid points), and productivity (3 states). That makes 10,500 states in all.
- **Initial steady state.** Helix reduces the system before it searches, and the Monitor reports the size of the system that remains. Each evaluation solves the household's problem with two assets, including how much wealth to move between the two accounts.
- **Jacobian.** The same reduction applies: the Jacobian is computed for a system with fewer unknowns per period, and the Monitor reports its size.
- **Transition solve.** One linear solve, since the method is `perturbation`.

This model takes longer to solve than the one-asset HANK model.
Each household problem is larger, because the household holds two assets instead of one, and both the steady state and the Jacobian solve it many times.

### 6.2 The results

The shock is the rate cut of the two-asset RANK model.
In the **Paths** view, output rises by about 0.5% on impact, hours by about 0.75%, and investment by about 1.7%.
The price of equity $p_e$ also rises, so the illiquid return $ra$ jumps on impact (TAH-18), while the liquid return $rb$ falls.
Under **Steady state**, the **Distribution** view draws the distribution of households over either asset: choose `b` or `a` under **Across**.

---

**Next:** [the two-beta HANK model](../two-beta/TwoBeta-Tutorial.md) returns to the one-asset HANK, and adds a permanent patience type. It is the first of four tutorials that show other dimensions of heterogeneity: a household type, two household types with no asset grid, age, and employment status.
