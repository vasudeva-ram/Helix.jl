# The two-asset RANK model: capital, equity, and sticky wages

**Files:** [`NK2-Tutorial.yaml`](NK2-Tutorial.yaml) (the model, fully parameterized), [`NK2-Tutorial-Calibration.yaml`](NK2-Tutorial-Calibration.yaml) (the calibrated version — §5)

**Associated Models:** [Two-asset HANK](../two-asset-hank/TwoAssetHANK-Tutorial.md), the same model with heterogeneous households and two assets; the [nonlinear RANK tutorial](../nk/NK-Tutorial.md). This document assumes you have read it.

---

## 1. What this example teaches

This is the third representative-agent example.
It extends the New Keynesian model of the [nonlinear RANK tutorial](../nk/NK-Tutorial.md) into the full production economy that provides a good introduction to the two-asset HANK model, which we will cover next.

Everything from the nonlinear RANK tutorial is still here: sticky prices, the Taylor rule, the Fisher definition, and a monetary policy shock.
The main differences from the nonlinear RANK model are the following:

- **Firms own their capital and make the investment decisions.** In the RBC and Krusell-Smith models, households owned the capital and only *rented* it out to the firms each period; the nonlinear RANK model then dropped capital entirely. Here capital returns, under the other ownership convention: firms *own* their capital and are the agents making the investment decisions. 
- **Households own two assets in their portfolio.** As in the nonlinear RANK tutorial, households save in government bonds. But in addition, in this model, households also save in equity (shares) that firms issue. So while in the nonlinear RANK model, dividends were handed over to the households in a lump-sum transfer, here they are the return on an asset (equity shares) that households choose to own.
- **Sticky wages.** Households face costs to changing their wages, so wages respond slowly to economic changes. This produces a *wage* Phillips curve similar to the price Phillips curve, and some changes to the household's labor supply curve.

From Helix's perspective there is still nothing new: the YAML has the same sections, and the equations are written the same way.
What this model adds is a style of calibration: the steady state is specified as a set of aggregate *targets*, and the parameters are computed from them (§5).

### 1.1 The relationship to the two-asset HANK model

The representative-agent version of the two-asset model in this file is where the machinery related to the two-asset structure is easiest to understand.
The two-asset HANK model, this model's heterogeneous counterpart, is a workhorse model of the HANK literature.
Every equation on the production side of the two-asset HANK appears here, unchanged.
The two-asset HANK model changes who holds the assets and at what returns, and adds a financial intermediary between the households and the assets.

---

## 2. Model Equations

The model has a household sector, a firm sector, a government, and a central bank.
(In the model file, wage setting gets an agent of its own, a union; §2.1 explains why.)
Households consume $C$ and hold two assets: government bonds $B$ and equity shares $S$.
Each household also supplies its own variety of labor, and posts the wage for it subject to an adjustment penalty. This is what motivates "wage stickiness".
Firms hire labor $N$, own and accumulate capital $K$, set prices subject to an adjustment cost, and pay their profits out as dividends $D$.
The government levies a labor income tax to pay for its spending and the interest on its debt.
The central bank sets the nominal interest rate.
We study the effects of a sudden cut in the nominal interest rate.

### 2.1 The Household Sector

The household sector carries most of what is new, so we build it in three steps: how the labor of many households becomes one labor service (the labor packer), what the household owns and chooses (the problem), and what its choices imply (the FOCs, no-arbitrage, and the wage Phillips curve).

#### The labor packer

There is a continuum of households, indexed by $i$, and each supplies its own *variety* of labor at its own posted nominal wage $W_{it}$.
A competitive **labor packer** buys hours $n_{it}$ of every variety and bundles them into the single labor service $N_t$ that firms hire, with a CES technology with elasticity $\varepsilon_w$.
This is the same construction as the final-good firm of [nonlinear RANK tutorial, §2.2](../nk/NK-Tutorial.md#22-the-firm-sector), applied to labor: cost minimization by the packer gives each household a downward-sloping **demand curve for its hours**,

$$
n_{it} = \left(\frac{W_{it}}{W_t}\right)^{-\varepsilon_w} N_t,
$$

where $W_t$ is the wage index, and zero profits pin $W_t = \left(\int_0^1 W_{it}^{1-\varepsilon_w}\,di\right)^{\frac{1}{1-\varepsilon_w}}$.
Just as each firm has price-setting power over its variety of the good, each household has wage-setting power over its variety of labor, and wage stickiness arises from the cost the households face when they change their posted wage.

#### The household's problem

Household $i$ enters the period with three things it chose in the past: bonds $B_{t-1}$, which pay the real return $r_t$; equity shares $S_{t-1}$, which were bought at yesterday's price $p_{e,t-1}$, and its own posted wage $W_{i,t-1}$, which it will find costly to change.
(The bond return $r_t$ is the Fisher-deflated nominal rate, exactly as in the [nonlinear RANK tutorial, §2.1](../nk/NK-Tutorial.md#21-the-household-sector); we do not repeat the deflation here. As in the NK model, the model file keeps the Fisher definition, NK2-7, with the central bank.)
Labor income is taxed at the rate $\tau_t$, and the household works the hours its posted wage attracts: $n_{it}$, from the demand curve above.
Writing $w_{it} = W_{it}/P_t$ for the household's real wage, the budget constraint in units of goods reads:

$$
C_t + B_t + p_{e,t}\,S_t = (1 + r_t)\,B_{t-1} + (D_t + p_{e,t})\,S_{t-1} + (1 - \tau_t)\,w_{it}\,n_{it} \quad(\text{multiplier } \lambda_t)
$$

Note that the return on the household's shares is defined by the dividends $D_t$ that the firm pays on each share, plus any appreciation in the price of each share (capital gains).
This is because the share was purchased at price $p_{e,t-1}$ but is now worth $p_{e,t}$.
The difference is the capital gain (or loss).

The household chooses consumption, both asset positions, and its posted wage.
Working is unpleasant, and *changing the posted wage* carries a penalty, quadratic in nominal wage growth and measured directly in utility terms.
This is the sticky-wage assumption, and it reflects the fact that renegotiation is a hassle for the household, and explains why they may be reluctant to change their demanded wage frequently.
In recursive (Bellman) form:

$$
V_t(B_{t-1},\, S_{t-1},\, W_{i,t-1}) \;=\; \max_{C_t,\;B_t,\;S_t,\;W_{it}} \;\; \frac{C_t^{1-\gamma}}{1-\gamma} \;-\; \omega\,\frac{n_{it}^{1+\nu}}{1+\nu} \;-\; \frac{1}{2\hat\kappa_w}\left[\log\!\left(\frac{W_{it}}{W_{i,t-1}}\right)\right]^2 \;+\; \beta\, \mathbb{E}_t\big[V_{t+1}(B_t,\, S_t,\, W_{it})\big]
$$

subject to the budget constraint (NK2-1 below is its symmetric form) and the demand curve for $n_{it}$.
Hours carry no FOC of their own: the household does not choose $n_{it}$ directly, it chooses the *wage*, and the demand curve indicates how many hours it will work.

#### The asset FOCs, and no-arbitrage

The first-order and envelope conditions for consumption and the two assets are:

$$
\begin{align}
\text{FOC w.r.t. } C: &\quad \lambda_t = C_t^{-\gamma} \tag{NK2-2} \\
\text{FOC w.r.t. } B: &\quad \beta\, \mathbb{E}_t\big[V_{B,t+1}\big] = \lambda_t \tag{NK2-3} \\
\text{FOC w.r.t. } S: &\quad \beta\, \mathbb{E}_t\big[V_{S,t+1}\big] = \lambda_t\, p_{e,t} \tag{NK2-4} \\
\text{Envelope w.r.t. } B_{t-1}: &\quad V_{B,t} = \lambda_t\,(1 + r_t) \tag{NK2-5} \\
\text{Envelope w.r.t. } S_{t-1}: &\quad V_{S,t} = \lambda_t\,(D_t + p_{e,t}) \tag{NK2-6}
\end{align}
$$

There are two assets, two FOCs, and two envelope conditions, and all of these lines enter the YAML just as they appear here: we write what the maximization produces, and let Helix do the combining.
(The budget constraint enters in its symmetric form, with $w_t N_t$ as labor income, because, as we will see below, every household posts the same wage in equilibrium.)

$$
\begin{equation}
C_t + B_t + p_{e,t}\,S_t = (1 + r_t)\,B_{t-1} + (D_t + p_{e,t})\,S_{t-1} + (1 - \tau_t)\,w_t\,N_t \quad(\text{multiplier } \lambda_t) \tag{NK2-1}
\end{equation}
$$

It is still worth seeing what the combining produces.
Substitute each envelope condition into its FOC:

$$
\beta\,\mathbb{E}_t\big[\lambda_{t+1}\,(1 + r_{t+1})\big] = \lambda_t
\qquad\text{and}\qquad
\beta\,\mathbb{E}_t\big[\lambda_{t+1}\,(D_{t+1} + p_{e,t+1})\big] = \lambda_t\, p_{e,t}
$$

and divide the second by the first.
Without aggregate risk, for example along the path that follows a one-time shock, the division is exact.
With aggregate risk, it holds to first order, by the certainty equivalence described in the [RBC tutorial](../rbc/RBC-Tutorial.md#21-the-household-sector).
The result is:

$$
\mathbb{E}_t\big[D_{t+1} + p_{e,t+1}\big] = p_{e,t}\,\mathbb{E}_t\big[1 + r_{t+1}\big]
$$

This is a **no-arbitrage condition**: a household free to trade both assets must be indifferent between them, so equity must be priced to earn the bond return *going forward*.
It is the equation that determines $p_{e,t}$: the price of the firm today is the discounted value of what holding it delivers tomorrow. In this model it is not an assumption; it *emerges* from the household's two Euler equations.

For reporting, we also define the household's total assets:

$$
\begin{equation}
A_t = B_t + p_{e,t}\,S_t \tag{NK2-23}
\end{equation}
$$

> **Economics aside — anticipated returns versus realized returns.**
> No-arbitrage equalizes the returns the household *anticipates* from today onward.
> It says nothing about the period in which a surprise arrives.
> When the monetary shock hits, the equity price jumps, and the return that equity *realized* over the surprise period, $(D_t + p_{e,t})/p_{e,t-1}$, differs from the bond return $r_t$ that was fixed before the news.

> **Economics aside — a note on the no-arbitrage condition.**
> The indifference between assets holds because the household can trade both freely and costlessly.
> This is specific to the representative household version of this model.
> The two-asset HANK, on the other hand, breaks this indifference.
> There, moving wealth into and out of the illiquid account carries a cost (and, in addition, many households are at a borrowing constraint), so the indifference fails, the two Euler equations stay separate, and the two returns differ in equilibrium.
> The composition of wealth, which does not matter here, is central to that model.

#### Setting the wage: the wage Phillips curve

Now the wage choice.
The first-order and envelope conditions with respect to the posted wage, written for household $i$ exactly as the maximization produces them (the demand curve is substituted in, so raising $W_{it}$ both raises earnings per hour and lowers hours):

$$
\begin{align*}
\text{FOC w.r.t. } W_i: &\quad (1-\varepsilon_w)\,\lambda_t(1-\tau_t)\frac{n_{it}}{P_t} \;+\; \varepsilon_w\,\omega\, n_{it}^{\nu}\,\frac{n_{it}}{W_{it}} \;-\; \frac{1}{\hat\kappa_w}\,\frac{\log(W_{it}/W_{i,t-1})}{W_{it}} \;+\; \beta\, \mathbb{E}_t\big[V_{W,t+1}\big] \;=\; 0 \\
\text{Envelope w.r.t. } W_{i,t-1}: &\quad V_{W,t} \;=\; \frac{1}{\hat\kappa_w}\,\frac{\log(W_{it}/W_{i,t-1})}{W_{i,t-1}}
\end{align*}
$$

We evaluate at the **symmetric equilibrium**: every household faces the same problem, so every household posts the same wage, $W_{it} = W_t$, and works the same hours, $n_{it} = N_t$.
Every household's wage growth is then the economy-wide **wage inflation** which we define as:

$$
\begin{equation}
1 + \pi_{w,t} = \frac{W_t}{W_{t-1}} = (1+\pi_t)\,\frac{w_t}{w_{t-1}} \tag{NK2-15}
\end{equation}
$$

(The second equality just converts the nominal wage into the price level times the real wage, $W = P\,w$.)
Multiply the FOC through by $W_t$, substitute the forward-shifted envelope condition, and use $\varepsilon_w = \mu_w/(\mu_w - 1)$, the same elasticity-markup mapping as on the price side.
Choosing the penalty coefficient so that the slope comes out to exactly $\kappa_w$ (the same convention as for $\kappa_p$), the result is the **wage Phillips curve**:

$$
\begin{equation}
\log(1+\pi_{w,t}) \;=\; \kappa_w\left(\omega\, N_t^{1+\nu} \;-\; \frac{(1-\tau_t)\,w_t\,N_t\,\lambda_t}{\mu_w}\right) \;+\; \beta\,\mathbb{E}_t\big[\log(1+\pi_{w,t+1})\big] \;+\; \varepsilon_{\mu w,t} \tag{NK2-16}
\end{equation}
$$

The bracket compares two terms, both scaled by hours: $\omega N^{1+\nu}$ is what the marginal hours *cost* the household in disutility, and $(1-\tau)wN\lambda/\mu_w$ is what those hours *earn* it in utility, reduced by the wage markup.
When earnings exceed the disutility by more than the desired markup, households raise their wages — wage inflation.
In steady state the bracket is zero, which is the sticky-wage analogue of the labor FOC in the NK model: it pins down $\omega$ in calibration exactly as the labor FOC did there.

> **Helix note — the wage FOC, or the combined equation?**
> The wage FOC and its envelope condition involve the nominal wage *level* $W_t$, which, like the price level in the firm section of the nonlinear RANK tutorial, is not a stationary variable that returns to a steady state.
> So we do for the wage exactly what we did for the price: perform the one substitution ourselves and enter the combined wage Phillips curve (NK2-16) as a single equation, together with the wage-inflation identity (NK2-15).
> The nominal wage level, like the price level, never enters the model's equation list; only its growth rate does.

> **Economics aside — where should the wage-adjustment cost be entered?**
> We placed the penalty in utility: renegotiation is a hassle, not a monetary cost.
> There is a second convention in the literature, in which the cost is lost *income*: a term like $\frac{\phi_W}{2}\left[(1+\pi_t)\frac{w_{it}}{w_{i,t-1}} - 1\right]^2 w_t N_t$ subtracted inside the budget constraint.
> The steady state is identical under the two conventions: at $\pi_w = 0$ the cost and its derivative both vanish, so nothing in the steady state — or in the calibration built on it — changes.
> Away from the steady state the two conventions differ in three places: the income version discounts the future term by the household's discount factor times the growth of the wage bill, rather than by $\beta$ alone; its Phillips curve consists of a $\pi_w(1+\pi_w)$ term rather than $\log(1+\pi_w)$; and the foregone income is real resources, which then appear in the goods market the way $\psi_p$ does.
> Every one of these differences is second-order in $\pi_w$.
> This means that solution methods that rely on first-order approximations around the zero-inflation steady state will deliver identical results for both conventions.
> However, Helix also offers full nonlinear solutions, and there the two conventions are different models: the paths they produce will differ, if only slightly.
> We use the utility convention throughout, for comparability with the shade-econ baseline that this pair of models follows, and so that the model's equations stay identical to those of its two-asset HANK counterpart.

This is the third labor-market arrangement in the tutorial sequence. 
In the RBC model, hours were set by a decision rule ($L_S = 1$); in the NK model, they were a household choice with an FOC; here, the household chooses its *wage*, and the wage Phillips curve replaces the labor FOC.
In the two-asset HANK model, the same wage-setting construction carries over, organized around a union, for a distributional reason explained there.

The model file already uses that organization.
The wage Phillips curve (NK2-16) and the wage-inflation identity (NK2-15) sit with their own agent, the union, which sets the wage on the households' behalf.
With a representative household it makes no difference whether we say that households set their wages or that a union sets them for the households: the equations are the same.
Using the union here makes this file easy to compare, line by line, with its two-asset HANK counterpart.

### 2.2 The Firm Sector

The firm sector keeps the two-layer structure of the nonlinear RANK tutorial: a competitive final-good firm bundling a continuum of varieties, and intermediate firms with price-setting power facing the demand curve $y_{jt} = (P_{jt}/P_t)^{-\varepsilon} Y_t$.
The final-good layer is unchanged, so we refer you to [nonlinear RANK tutorial, §2.2](../nk/NK-Tutorial.md#22-the-firm-sector) for its construction and move straight to what is new: the intermediate firm now owns capital.

#### The intermediate firm

Firm $j$ produces with capital and labor:

$$
y_{jt} = Z_t\, K_{j,t-1}^{\alpha}\, N_{jt}^{1-\alpha} \qquad (\text{multiplier } mc_{jt})
$$

Capital is a *state*: the stock that produces today, $K_{j,t-1}$, was chosen yesterday.
Today the firm chooses tomorrow's stock $K_{jt}$, and paying for that choice is where the second new ingredient enters.
Changing the capital stock quickly is expensive (new machines must be installed, and production reorganized), and we capture this with an adjustment cost on top of the usual replacement and expansion spending.
The firm's investment bill is:

$$
\begin{equation}
I_{jt} \;=\; \underbrace{K_{jt} - (1-\delta)K_{j,t-1}}_{\text{replacement + net additions}} \;+\; \underbrace{\frac{K_{j,t-1}}{2\,\delta\, e_I}\left(\frac{K_{jt}}{K_{j,t-1}} - 1\right)^{2}}_{\text{adjustment cost}} \tag{NK2-13}
\end{equation}
$$

The adjustment cost is quadratic in the *growth rate* of capital: keeping the stock constant is free, and the parameter $e_I$ controls how expensive fast adjustment is.

One derivative of the investment bill will matter repeatedly, so we give it a name now.
The cost of one more unit of *tomorrow's* capital is:

$$
\begin{equation}
Q_{jt} \;\equiv\; \frac{\partial I_{jt}}{\partial K_{jt}} \;=\; 1 + \frac{1}{\delta\, e_I}\left(\frac{K_{jt}}{K_{j,t-1}} - 1\right) \tag{NK2-11}
\end{equation}
$$

A unit of capital costs one unit of goods, plus the marginal adjustment cost of installing it.
This object, by the way, is **Tobin's $Q$**: the value of installed capital relative to its replacement cost.
When the firm is expanding, $Q > 1$: installed capital is worth more than uninstalled goods, precisely because installation is costly.

The firm's problem now has *two* states, its own past price and its own past capital, and we write it in recursive form as always:

$$
J_t(P_{j,t-1},\, K_{j,t-1}) \;=\; \max_{P_{jt},\;N_{jt},\;K_{jt}} \;\; d_{jt} \;+\; \mathbb{E}_t\left[\frac{J_{t+1}(P_{jt},\, K_{jt})}{1+r_{t+1}}\right]
$$

with dividends

$$
d_{jt} \;=\; \frac{P_{jt}}{P_t}\, y_{jt} \;-\; w_t\, N_{jt} \;-\; I_{jt} \;-\; \psi_{p,jt}
$$

where $\psi_{p,jt}$ is the same Rotemberg price-adjustment cost as in the nonlinear RANK tutorial, $y_{jt}$ is given by the firm's demand curve, and maximization is subject to the production constraint above (multiplier $mc_{jt}$).
Future profits are discounted at the real interest rate, which is the equity holders' required return by the no-arbitrage result of §2.1.

The first-order and envelope conditions, written for firm $j$:

$$
\begin{align*}
\text{FOC w.r.t. } N_j: &\quad w_t = mc_{jt}\,(1-\alpha)\,\frac{y_{jt}}{N_{jt}} \\
\text{FOC w.r.t. } P_j: &\quad (1-\varepsilon)\left(\frac{P_{jt}}{P_t}\right)^{-\varepsilon}\frac{Y_t}{P_t} \;+\; \varepsilon\, mc_{jt}\left(\frac{P_{jt}}{P_t}\right)^{-\varepsilon-1}\frac{Y_t}{P_t} \;-\; \frac{\varepsilon}{\kappa_p}\,\log\!\left(\frac{P_{jt}}{P_{j,t-1}}\right)\frac{Y_t}{P_{jt}} \;+\; \mathbb{E}_t\left[\frac{J_{P,t+1}}{1+r_{t+1}}\right] \;=\; 0 \\
\text{FOC w.r.t. } K_j: &\quad Q_{jt} \;=\; \mathbb{E}_t\left[\frac{J_{K,t+1}}{1+r_{t+1}}\right] \\
\text{Envelope w.r.t. } P_{j,t-1}: &\quad J_{P,t} \;=\; \frac{\varepsilon}{\kappa_p}\,\log\!\left(\frac{P_{jt}}{P_{j,t-1}}\right)\frac{Y_t}{P_{j,t-1}} \\
\text{Envelope w.r.t. } K_{j,t-1}: &\quad J_{K,t} \;=\; mc_{jt}\,\alpha\,\frac{y_{jt}}{K_{j,t-1}} \;+\; (1-\delta) \;-\; \frac{\partial}{\partial K_{j,t-1}}\!\left[\text{adjustment cost}\right]
\end{align*}
$$

The FOC with respect to $P_j$ and the envelope condition with respect to $P_{j,t-1}$ are identical to those of the firm in the [nonlinear RANK model](../nk/NK-Tutorial.md#the-intermediate-firm), with $\kappa_p$ in place of $\kappa$.
Capital does not enter them directly; it affects the price decision only through marginal cost $mc_{jt}$.
The two conditions for capital are new.
The capital FOC reads exactly like the household's asset FOCs: the marginal cost of acquiring the asset today ($Q$) equals the discounted marginal value of holding it tomorrow ($J_K$).
The envelope condition says what that value is: tomorrow, a unit of installed capital earns its marginal revenue product (valued at marginal cost $mc$, because production is demand-constrained), survives depreciation as $(1-\delta)$ units, and slightly reduces tomorrow's adjustment bill.

We now evaluate at the **symmetric equilibrium**, exactly as in the nonlinear RANK tutorial: every firm faces the same problem, so every firm sets the same price, hires the same labor $N_t$, and holds the same capital $K_{t-1}$; price ratios equal 1, and every firm's price growth is inflation.
The price-setting steps (FOC, envelope condition, forward shift, substitution) are the same as those worked through in [nonlinear RANK tutorial, §2.2](../nk/NK-Tutorial.md#the-intermediate-firm), so we import its result, the New Keynesian Phillips curve (now carrying the markup-shock slot $\varepsilon_{\mu,t}$):

$$
\begin{equation}
\log(1+\pi_t) \;=\; \kappa_p\left(mc_t - \frac{1}{\mu_P}\right) \;+\; \mathbb{E}_t\left[\frac{Y_{t+1}}{Y_t}\,\frac{\log(1+\pi_{t+1})}{1 + r_{t+1}}\right] \;+\; \varepsilon_{\mu,t} \tag{NK2-10}
\end{equation}
$$

The capital chain we do work out, because it is new.
Shift the capital envelope one period forward and substitute it into the capital FOC.
Writing $g_{t+1} = K_{t+1}/K_t$ for the growth of the stock and using $Y_{t+1}/K_t = Z_{t+1}(N_{t+1}/K_t)^{1-\alpha}$:

$$
\begin{equation}
\mathbb{E}_t\Bigg[\underbrace{\alpha\, Z_{t+1} \left(\frac{N_{t+1}}{K_t}\right)^{1-\alpha} mc_{t+1}}_{\text{marginal revenue product}} \;-\; \underbrace{\left(g_{t+1} - (1-\delta) + \frac{(g_{t+1}-1)^2}{2\,\delta\, e_I}\right)}_{\text{tomorrow's per-unit investment bill}} \;+\; \underbrace{g_{t+1}\, Q_{t+1}}_{\text{continuation value}}\Bigg] \;=\; \mathbb{E}_t\big[1 + r_{t+1} + \varepsilon_{i,t}\big]\, Q_t \tag{NK2-12}
\end{equation}
$$

This is the model's **valuation equation**: today's marginal cost of installed capital, grown at the required return, must be covered by what the capital delivers tomorrow.
(As with the no-arbitrage condition in §2.1, moving the return $1 + r_{t+1}$ out of the expectation is exact to first order.)
(The exogenous wedge $\varepsilon_{i,t}$ is an investment shock that changes the required return; it is zero in our experiment.)

#### The firm equations of the model

In symmetric equilibrium, the firm sector contributes eight aggregate equations:

$$
\begin{align}
\text{Production function (the constraint):} &\quad Y_t = Z_t\, K_{t-1}^{\alpha}\, N_t^{1-\alpha} \tag{NK2-8} \\
\text{Labor FOC:} &\quad w_t = mc_t\,(1-\alpha)\,\frac{Y_t}{N_t} \tag{NK2-9} \\
\text{Price-setting FOC (NKPC):} &\quad \text{NK2-10 above} \nonumber \\
\text{Tobin's } Q\text{:} &\quad \text{NK2-11 above} \nonumber \\
\text{Valuation (capital FOC):} &\quad \text{NK2-12 above} \nonumber \\
\text{Investment expenditure:} &\quad \text{NK2-13 above} \nonumber \\
\text{Dividends:} &\quad D_t = Y_t - w_t N_t - I_t - \psi_{p,t} \tag{NK2-14} \\
\text{Price-adjustment cost:} &\quad \psi_{p,t} = \frac{\mu_P}{\mu_P-1}\,\frac{1}{2\kappa_p}\,\left[\log(1+\pi_t)\right]^2 Y_t \tag{NK2-A1}
\end{align}
$$

Dividends are what remains of revenue after the wage bill, the investment bill, and the resources spent on price adjustment. By the household's portfolio FOCs, the equity price is the value of these dividends.

### 2.3 Monetary and fiscal policy

The central bank runs the same Taylor rule as in the NK model, responding to price inflation:

$$
\begin{equation}
i_t = r_{ss} + \phi\,\pi_t + \varepsilon_{m,t} \tag{NK2-17}
\end{equation}
$$

As in the NK model, the central bank's block in the model file also holds the Fisher definition (NK2-7).

The government is a little bigger than before.
It spends $G_t$ on goods, keeps the real bond supply fixed at $\bar{B}_g$, and finances both the spending and the interest on the debt with the labor income tax:

$$
\begin{equation}
\tau_t\, w_t\, N_t = r_t\, \bar{B}_g + G_t \tag{NK2-18}
\end{equation}
$$

Note the change from the nonlinear RANK tutorial: the fiscal instrument is now a tax *rate* $\tau_t$ on labor earnings, not a lump-sum level.
With a representative household, the distinction is minor. In the two-asset HANK model it matters, because a proportional tax falls more heavily on high earners than a lump-sum tax does, and in that model the distribution of earnings matters.
Government spending and technology follow their exogenous drivers:

$$
\begin{align}
G_t &= G_{ss} + \varepsilon_{G,t} \tag{NK2-19} \\
Z_t &= Z_{ss} + \varepsilon_{Z,t} \tag{NK2-20}
\end{align}
$$

### 2.4 Market Clearing

The model has four markets: goods, labor, bonds, and equity.
Three of them have a market-clearing equation, and the goods market clears by Walras' law, as before.

**Equity.** The firms' equity — one share outstanding — must be held by the household:

$$
\begin{gather}
S_t = 1 \tag{NK2-22}
\end{gather}
$$

The household determines its share demand (NK2-4), the supply is the one share, and no agent sets the equity price.
So the equity market clears in its own price, $p_{e,t}$, which is the usual case.

**Labor.** Until now we have written a single $N_t$ for hours.
In the model file, the two sides of the labor market get their own names.
Household-side objects use labor *supply* $N_{S,t}$: the budget constraint (NK2-1), the union's wage Phillips curve (NK2-16), and the government budget (NK2-18), which taxes the household's labor income.
Firm-side objects use labor *demand* $N_{D,t}$: the production function (NK2-8), the labor FOC (NK2-9), the valuation equation (NK2-12), and dividends (NK2-14).
The market then reads

$$
\begin{gather}
N_{S,t} = N_{D,t} \tag{NK2-26}
\end{gather}
$$

The firm's labor FOC determines $N_D$, and the union's wage Phillips curve determines the wage.
The free variable is the quantity households supply: they work whatever hours are demanded at the wage that has been set.
So the labor market clears in $N_S$.
(In the nonlinear RANK tutorial, the labor market cleared in the wage. Here the union sets the wage, so the labor market has to clear in a quantity instead.)

**Bonds.** The government's bonds must be absorbed by the household's bond demand:

$$
\begin{gather}
B_t = \bar{B}_g \tag{NK2-21}
\end{gather}
$$

The bond market's clearing variable is output $Y$, for the same bookkeeping reason as in the [nonlinear RANK tutorial](../nk/NK-Tutorial.md#24-market-clearing).
Each agent's equations determine that agent's own variables, the equity market determines $p_e$, and the labor market determines $N_S$.
The only variable left is $Y$, so $Y$ is the bond market's clearing variable.

> **Economics aside — the goods market.**
> Combining the household budget (NK2-1), dividends (NK2-14), the government budget (NK2-18), and the three clearing conditions gives the goods-market condition:
> $$Y_t = C_t + I_t + G_t + \psi_{p,t}$$
> Output is consumed, invested, purchased by the government, or used up in price adjustment.
> Because the budget constraint carries each asset at its realized return, this identity holds at *every* date, including the shock period, when equity is revalued.
> It is a good check to run on Helix's solution output. It holds exactly under perfect foresight, and to first order under perturbation.

### 2.5 The shock

The monetary shock follows the same AR(1) as in the nonlinear RANK tutorial:

$$
\varepsilon_{m,t} = \rho_m\, \varepsilon_{m,t-1} + \epsilon_t, \qquad \rho_m = 0.61 \tag{NK2-X1}
$$

We study a one-time impulse of $-0.0025$ at $t=1$: a 25-basis-point cut, decaying at rate $0.61$.

The YAML also declares five more exogenous variables: $\varepsilon_G$ (government spending), $\varepsilon_\mu$ (price markup), $\varepsilon_Z$ (technology), $\varepsilon_i$ (investment wedge), and $\varepsilon_{\mu w}$ (wage markup). Each appears in the equation where it belongs, and each has a path of zeros in this experiment.
With them, the same file can be used for other experiments: give any of them a path, and nothing else needs to change.
These are the shocks commonly studied in the two-asset HANK literature, and the two-asset HANK model has the same six.

---

## 3. Accounting: the model is square

There are 25 endogenous variables and 25 equations.
As in the earlier tutorials, the rows are grouped by agent, and the last column names the part of the model file where each equation goes:

| Agent | Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|---|
|Household|$C$|Choice|NK2-2|FOC|`policies`|
|Household|$B$|Choice|NK2-3|FOC|`policies`|
|Household|$S$|Choice|NK2-4|FOC|`policies`|
|Household|$\lambda$|Lagrangian mult.|NK2-1|Constraint|`constraints`|
|Household|$V_B$|State envelope|NK2-5|Envelope|`state_spec`|
|Household|$V_S$|State envelope|NK2-6|Envelope|`state_spec`|
|Household|$A$|Definition|NK2-23|Definition|`definitions`|
|Firm|$N_D$|Choice|NK2-9|FOC|`policies`|
|Firm|$\pi$|Choice + State Env.|NK2-10|FOC + Envelope|`policies`|
|Firm|$K$|Choice + State Env.|NK2-12|FOC + Envelope|`policies`|
|Firm|$mc$|Lagrangian mult.|NK2-8|Constraint|`constraints`|
|Firm|$Q$|Definition|NK2-11|Definition|`definitions`|
|Firm|$I$|Definition|NK2-13|Definition|`definitions`|
|Firm|$D$|Definition|NK2-14|Definition|`definitions`|
|Firm|$\psi_p$|Definition|NK2-A1|Definition|`definitions`|
|Firm|$Z$|Definition|NK2-20|Definition|`definitions`|
|Union|$w$|Choice + State Env.|NK2-16|FOC + Envelope (wage Phillips curve)|`policies`|
|Union|$\pi_w$|Definition|NK2-15|Definition|`definitions`|
|Central bank|$i$|Choice|NK2-17|Decision rule|`policies`|
|Central bank|$r$|Definition|NK2-7|Definition (Fisher)|`definitions`|
|Government|$\tau$|Choice|NK2-18|Decision rule (budget balance)|`policies`|
|Government|$G$|Definition|NK2-19|Definition|`definitions`|
|Market|$p_e$|Price|NK2-22|Market Clearing (equity)|`markets`|
|Market|$N_S$|Quantity|NK2-26|Market Clearing (labor)|`markets`|
|Market|$Y$|Quantity (general equilibrium)|NK2-21|Market Clearing (bonds)|`markets`|

The goods market has no row: Walras' law takes care of it (§2.4).

A few rows deserve a comment.

First, the household block is much wider than before (two assets mean two choice rows and two envelope rows), but every pairing follows the same bookkeeping as always: choices with their FOCs, the multiplier with its constraint, and envelope variables with their envelope conditions.

Second, the firm has two Choice + Envelope rows, $\pi$ and $K$, one for each state.
Each pairs with the combined FOC-plus-envelope equation of its own state, exactly as the $\pi$ row did in the nonlinear RANK tutorial.
$Q$, $I$, and $D$ are definitions that the two dynamic conditions use, each with its own defining equation, in the same way as $\psi_p$.

Third, the wage pair, which belongs to the union.
The union's wage Phillips curve (NK2-16) is the combined FOC and envelope condition of the posted wage, and the model file pairs it with the real wage $w$, the variable the union sets.
The identity NK2-15 then defines wage inflation $\pi_w$.
(Either pairing of these two equations is square; the file uses the one that reads "the union sets the wage".)
In the nonlinear RANK tutorial $w$ was the labor market's clearing price; here the union sets it, so the labor market clears in the quantity households supply (§2.4).
The same split applies to hours: $N_D$'s equation is the firm's labor demand FOC (hours are whatever firms ask for), and $N_S$ is the labor market's clearing variable.

Fourth, the markets, which this time pair up naturally.
After the agents' rows, three equations remain (the three written market-clearing conditions), and three variables: $p_e$, $N_S$, and $Y$.
The equity price pairs with the equity market's own clearing condition, following the usual convention of pairing a market with its own price.
$N_S$ pairs with the labor market, and $Y$, the only variable left, with the bond market, as in the nonlinear RANK tutorial.

The table's job is bookkeeping, not causality: 25 variables and 25 equations, each used once.
With the Bellman problems written out, every row above was straightforward to fill in, which is the reason for writing them out.

---

## 4. The YAML

The RBC tutorial's [§4](../rbc/RBC-Tutorial.md#4-the-yaml) walks through the anatomy of a Helix model file, and all of it applies here unchanged.
[`NK2-Tutorial.yaml`](NK2-Tutorial.yaml) is a larger example of the same structure, with five agents (the household, the firm, the union, the central bank, and the government) and three markets.

A few small things are worth pointing at:

- **Expression-valued parameters.** Several parameters are supplied as arithmetic expressions rather than plain numbers: β is `"1 / 1.0125"`, μp is `"1 / 0.985"`, α is `"0.325 / 0.985"`, and `Z_ss` is `"10.0 ^ (-0.325 / 0.985)"`. The expressions record *where the number comes from* (each is the closed form that §5 derives), and Helix evaluates them when it builds the model.
- **The asset FOCs enter raw; the wage FOC enters combined.** The budget, the consumption FOC, both asset FOCs, and both envelope conditions of §2.1 are in the file as written; the no-arbitrage condition that prices equity is nowhere in the equation list, because it is a *consequence* of them. The wage side instead enters as the combined Phillips curve (NK2-16), for the nominal-level reason the Helix note in §2.1 explained.
- **Six shocks, one active.** All six exogenous variables are declared with paths, and five of the paths are zero. Changing the experiment means editing one `path:` line.
- **Bounded guesses for rates.** As in the nonlinear RANK tutorial, the guesses for `π`, `πw`, and `i` carry bounds like `(-0.5, 0.5)`, and quantities carry positivity bounds. The bounds keep the solver away from values that make no sense.

The steady state of the parameterized file has closed forms — §5 derives them — so you can verify Helix against your own algebra:
$\pi = \pi_w = 0$, $\psi_p = 0$, $Q = 1$, $r = i = 0.0125$, $Y = N_S = N_D = 1$, $K = 10$, $I = \delta K = 0.2$, $mc = 0.985$, $w = 0.66$, $D = 0.14$, $p_e = D/r = 11.2$, $B = \bar{B}_g = 2.8$, $S = 1$, $A = p_e + \bar{B}_g = 14$, $G = 0.2$, $C = Y - I - G = 0.6$, $\tau = 0.235/0.66 \approx 0.356$.
Helix reproduces all of them.

---

## 5. Calibration by construction

[Section 5 of the nonlinear RANK tutorial](../nk/NK-Tutorial.md#5-calibration-with-steady) taught `STEADY()` calibration with two searched parameters and two targets.
[`NK2-Tutorial-Calibration.yaml`](NK2-Tutorial-Calibration.yaml) scales the idea up, and in doing so introduces a second *kind* of `STEADY()` parameter.
The calibration style it teaches (choose the aggregate steady state you want, and let the parameters be whatever delivers it) is how its two-asset HANK counterpart is calibrated. It is easiest to understand here, where every step has a closed form.

### 5.1 Targets

The `fixed:` block states the steady state we want:

```yaml
r: "r_ss"         # the real rate equals the Taylor-rule intercept (delivered by β)
Ns: 1.0           # hours normalized to 1 (delivered by ω)
Y: 1.0            # output normalized to 1 (delivered by Z_ss below)
K: 10.0           # capital target (delivered by α below)
p_e: 11.2         # equity-price target (delivered by μp below)
```

plus the policy pins (`π: 0`, and its consequences `πw: 0`, `i: "r"`, `Q: 1.0`), and the spending level `G: "G_ss"`. The pins make the system tall, as in §5.2 of the nonlinear RANK tutorial.

There are five targets, so five parameters must adjust.
Two of them — β and ω — are *searched*, exactly as before: declared `STEADY()`, given a guess, found by the solver.
The other three are *computed*.

### 5.2 Computed parameters: expression pins

Given the targets, the parameters $\mu_P$, $\alpha$, and $Z_{ss}$ are not free to be searched: the targets determine them, and we can derive what they must be.
The steps are:

- **Dividends must support the equity price.** At the steady state, no-arbitrage says $D = r\,p_e$. Dividends are $D = Y - wN_D - I - \psi_p = 1 - mc(1-\alpha) - \delta K$ (using the labor FOC $wN_D = mc(1-\alpha)Y$). The valuation equation (NK2-12) at $Q=1$ says capital earns its user cost, $\alpha\, mc\, Y = (r+\delta)K$. Substituting both: $D = 1 - mc + rK$. Setting $D = r\,p_e$ and solving:

$$
mc = 1 - r\,(p_e - K)
$$

- **The NKPC then forces the markup.** At $\pi = 0$, NK2-10 says $mc = 1/\mu_P$, so $\mu_P = 1/mc$.
- **The capital target forces the share.** From the user-cost condition: $\alpha = (r+\delta)\,K / (mc\,Y) = (r+\delta)\,K/mc$.
- **The output target forces technology.** From the production function at $Y = N_D = 1$: $Z_{ss} = K^{-\alpha}$.

The calibration file writes this chain *directly into the YAML*, as expression pins:

```yaml
mc: "1 - r_ss*(p_e - K)"      # dividends must support the equity price: D = r·p
μp: "1 / mc"                # the NKPC at π = 0 then forces this markup
α: "(r_ss + δ) * (K / mc)"  # the capital FOC at Q = 1 forces this share
Z_ss: "K^(-α)"              # Y = 1 at K = 10, Ns = Nd = 1 forces this level
```

A `fixed:` entry may be an expression over parameters and *other fixed entries* (`r: "r_ss"` in the nonlinear RANK tutorial was the first example), and a `STEADY()` parameter with no guess may be assigned this way.
So `μp`, `α`, and `Z_ss` are `STEADY()` parameters that are never searched: the solver evaluates the chain and moves on.
Searched parameters answer "what value hits my target?"; computed parameters answer "my targets left this no freedom — write down what it must be, and say why in the comment."

With the numbers in: $mc = 1 - 0.0125 \times 1.2 = 0.985$, $\mu_P = 1/0.985 \approx 1.0152$, $\alpha = 0.325/0.985 \approx 0.3299$, $Z_{ss} = 10^{-\alpha} \approx 0.4678$.
And the two searched parameters land on their own closed forms: $\beta = 1/1.0125$ from the Euler equation, and $\omega = (1-\tau)w\lambda/\mu_w = 0.425/0.396 \approx 1.0732$ from the wage Phillips curve's steady-state bracket.
The run recovers all of them to within the solver's tolerance, and the parameterized file hard-codes exactly these expressions.

### 5.3 The tall system, at scale

Count the pins: eleven variables are fixed, but only two parameters are searched, so the steady-state system is tall.
This is the situation of §5.2 in the nonlinear RANK tutorial, on a larger scale.
Helix sets three equations aside before it reduces the system, and names them:

```
┌ Info: Equations set aside from the reduction (over-pinned fixed:)
│ Over-pinned `fixed:`. Equations 3, 10, and 11 are set aside before the reduction, which leaves
│ 16 equations for 16 unknowns. The steady state must still satisfy them: Helix checks them at
│ the point the search finds, and if they do not hold, it searches again with every equation.
└ info code: HX-SS-TALL-DROP
```

The three equations are the household's first-order condition for equity shares (NK2-4), the firm's first-order condition for capital (NK2-12), and the production function (NK2-8).
Each of them holds at the steady state we asked for, because the computed parameters of §5.2 were chosen to make them hold: $mc$ makes dividends support the equity price, $\alpha$ makes firms demand $K = 10$, and $Z_{ss}$ makes output equal 1.
Helix solves the remaining square system, checks the three equations at the result, and finds that they hold.
The conclusion is the same as in the nonlinear RANK tutorial:

> The *model* must be square: that is a requirement of the economics.
> The *steady-state specification* may be "tall" (more equations than unknowns), as long as every pinned known value is mathematically consistent with the rest of the model.
> Helix sets the extra equations aside, solves the square system that remains, and checks the set-aside equations at the solution.
> If they do not hold, Helix searches again with every equation; if your pins contradict the model, no steady state exists, and Helix reports that it was not found.

What over-pinning does *not* imply also carries over (NK §5.3): a pinned variable can never overrule an equation.
If you pin a target and also hard-code the parameter that was supposed to deliver it, no steady state exists.

---

## 6. Solving the model

### 6.1 The steps of the solve

The stages are the same as in the NK model.
For the fully parameterized file, `NK2-Tutorial.yaml`:

- **Model setup.** 25 equations in 25 unknowns, plus six exogenous variables: the monetary shock, and the five shocks that are switched off in this experiment (§2.5).
- **Initial steady state.** Helix reduces the system before it searches, and the Monitor reports the size of the system that remains.
- **Ending steady state.** The shock is temporary, so this is the initial steady state again.
- **Jacobian.** The same reduction applies: the Jacobian is computed for a system with fewer unknowns per period, and the Monitor reports its size.
- **Transition solve.** One linear solve, since the method is `perturbation`.

### 6.2 The results

The shock is the 25-basis-point cut of §2.5.
In the **Paths** view, output rises by about 0.7% on impact, and hours by about 1%.
Investment rises by more, about 2.4%, and the capital stock builds up for about eight periods.
The equity price $p_e$ rises too, by about 0.65%.
The two-asset HANK tutorial solves this same economy with heterogeneous households.

---

**Next:** the [two-asset HANK](../two-asset-hank/TwoAssetHANK-Tutorial.md), the same economy with the representative household replaced by a distribution of households who divide their wealth between a liquid and an illiquid account.
The firm, the wage-setting construction, the policy rules, the shocks, and the calibration style all carry over. What no longer holds is the no-arbitrage step of §2.1.
