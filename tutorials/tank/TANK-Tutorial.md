# The TANK model

**Files:** [`TANK-Tutorial.yaml`](TANK-Tutorial.yaml) (the model)

**Associated Models:** [the two-asset RANK model](../nk2/NK2-Tutorial.md) (the names, the parameter values, and the equity market) and [the two-beta HANK](../two-beta/TwoBeta-Tutorial.md) (the frozen type dimension). This document assumes you have read both.

---

## 1. What this example teaches

TANK stands for **T**wo-**A**gent **N**ew **K**eynesian.
The model splits the household of the New Keynesian model into two types: *savers*, who trade in bonds and in the shares of firms, and *hand-to-mouth* households, who hold no assets and consume their income every period.
The model in this tutorial is the limited-asset-market-participation model of [Bilbiie (2008)](/reference/the-literature#bilbiie2008), with the names and parameter values of the two-asset RANK model.

In the literature, TANK models were often used as a tractable way to study heterogeneity.
They sat between RANK models, which are easy to solve but have only one representative household, and HANK models, which have full heterogeneity but are much more complicated to set up.

TANK models are usually written out by hand, with one set of equations for each type of agent, and the aggregation written as separate model equations.
In Helix, however, the TANK model is a special case of the heterogeneous agent.
Helix treats it as a HANK model with a degenerate distribution: all the mass of the household distribution rests at just two points.
Two features appear for the first time in this tutorial:

- **A heterogeneous agent with endogenous states that have no grid.** The bond position $b$ and the equity position $s$ are endogenous states with no grid, and therefore no lottery and no distribution to move forward. The representative households of the RBC and NK models had states without a grid too; what is new is such a state inside a heterogeneous agent. Within a type, every household is identical, so the "distribution" over $b$ and $s$ is a single point for each type. There is nothing to put a grid on, and Helix does not expect one (§4).
- **A constraint set that depends on the type.** What separates the two types is not preferences but market access: hand-to-mouth households cannot hold bonds or shares. The household problem carries that restriction as two ordinary constraints, switched by a type indicator. Every line entered into Helix is then a plain first-order condition, constraint, or envelope condition of one Bellman problem (§2.1).

Helix compiles this block into exactly the two-agent equation system that would otherwise be written by hand, and §4 shows the correspondence.
§4 also explains why this matters for larger models.
With two types, writing the equations by hand is manageable.
With nineteen production sectors and two types per sector, it means 38 copies of every equation.
With Helix, writing a block like this remains just a few lines.

---

## 2. Model Equations

### 2.1 The Household Sector: savers and hand-to-mouth households

The empirical motivation for the TANK model is a robust fact: a large fraction of households hold roughly zero liquid wealth, and they consume essentially their entire income.
In this model, a share $1 - s_H = 0.7$ of households are savers, and a share $s_H = 0.3$ are hand-to-mouth households.
Households never change type.
Bilbiie (2008) writes this share as $\lambda$; we write $s_H$, because $\lambda$ is the multiplier on the budget constraint in every Helix tutorial.
In the model file, the share is the parameter `sH`.

Each household enters the period with bonds $b_{t-1}$, which pay the real return $r_t$, and equity shares $s_{t-1}$, which were bought at yesterday's price $p_{e,t-1}$.
As in the two-asset RANK model, a share pays the dividend $D_t$ and can be sold at today's price $p_{e,t}$.
The budget constraint is:

$$
\begin{align}
c_t + b_t + p_{e,t}\,s_t = (1 + r_t)\,b_{t-1} + (D_t + p_{e,t})\,s_{t-1} + w_t\, n_t \quad(\text{multiplier } \lambda_t) \tag{TANK-1}
\end{align}
$$

Wages are flexible in this model, so each household chooses its hours $n_t$ at the real wage $w_t$.
There is no government, so there are no taxes.

So far, nothing distinguishes the two types: they have the same utility, the same $\beta$, and the same budget.
The difference is market access.
Savers can trade bonds and shares; hand-to-mouth households cannot.
We do not model why; the literature offers several explanations, such as a tight borrowing limit or no access to financial markets.
We take the exclusion as a feature of the environment, and it enters the household problem as two *constraints*:

$$
\begin{align}
(1 - is_S)\, b_t &= 0 \quad(\text{multiplier } \mu_{b,t}) \tag{TANK-2}\\
(1 - is_S)\, s_t &= 0 \quad(\text{multiplier } \mu_{s,t}) \tag{TANK-3}
\end{align}
$$

For a saver ($is_S = 1$) both read $0 = 0$, which is no restriction at all.
For a hand-to-mouth household ($is_S = 0$) they read $b_t = 0$ and $s_t = 0$: the household holds no assets, and its budget constraint then says that it consumes its labor income every period, $c_t = w_t n_t$.
This is what "hand-to-mouth" means.

Each household solves, in recursive form:

$$
V_t(b_{t-1}, s_{t-1}, is_S) \;=\; \max_{c_t,\;b_t,\;s_t,\;n_t} \;\; \frac{c_t^{1-\gamma}}{1-\gamma} - \omega\,\frac{n_t^{1+\nu}}{1+\nu} + \beta\, \mathbb{E}_t\big[V_{t+1}(b_t, s_t, is_S)\big]
$$

subject to TANK-1, TANK-2, and TANK-3.
The expectation is over the aggregate economy only, because nothing about the household itself is random: its type never changes, and within a type there is no idiosyncratic risk.

The rest is ordinary differentiation.
The first-order conditions for $c_t$, $b_t$, $s_t$, and $n_t$, and the two envelope conditions, are:

$$
\begin{align}
\lambda_t &= c_t^{-\gamma} \tag{TANK-4}\\
\beta\, \mathbb{E}_t\big[V_{b,t+1}\big] - \lambda_t - (1 - is_S)\,\mu_{b,t} &= 0 \tag{TANK-5}\\
\beta\, \mathbb{E}_t\big[V_{s,t+1}\big] - \lambda_t\, p_{e,t} - (1 - is_S)\,\mu_{s,t} &= 0 \tag{TANK-6}\\
\omega\, n_t^{\nu} &= \lambda_t\, w_t \tag{TANK-7}\\
V_{b,t} &= \lambda_t\,(1 + r_t) \tag{TANK-8}\\
V_{s,t} &= \lambda_t\,(D_t + p_{e,t}) \tag{TANK-9}
\end{align}
$$

Evaluate TANK-5 and TANK-6 at each value of the indicator.
For a saver, the $\mu$-terms vanish, and the two conditions are the two Euler equations of the two-asset RANK model (NK2-3 and NK2-4).
Together they give the no-arbitrage condition that prices a share, as in the two-asset RANK tutorial.
For a hand-to-mouth household, TANK-5 and TANK-6 place a *price* on each restriction: $\mu_{b,t} = \beta\, \mathbb{E}_t[V_{b,t+1}] - \lambda_t$, and similarly for $\mu_{s,t}$.

One note on the multipliers $\mu_b$ and $\mu_s$: like every Lagrange multiplier, each is a shadow price, the value at the margin of relaxing its constraint.
For the hand-to-mouth household, $\mu_{b,t}$ is the gap in its Euler equation: the value of the saving it would like to do but cannot.
In the steady state that gap is zero.
With $\beta(1+r) = 1$, a household with constant consumption is exactly indifferent between consuming today and consuming tomorrow.
For the saver, the constraints never restrict anything, so there is nothing to price: $\mu_{b,t} = \mu_{s,t} = 0$.

The equation list is now complete.
For each type there are nine unknowns ($c$, $b$, $s$, $n$, $\lambda$, $\mu_b$, $\mu_s$, $V_b$, $V_s$) and nine conditions: three constraints, four first-order conditions, and two envelope conditions.
The YAML enters all nine exactly as they appear above.
In particular, TANK-2 and TANK-3 go in as written, with $\mu_b$ and $\mu_s$ declared as their multipliers.

One note on the saver's copies of TANK-2 and TANK-3: they read $0 = 0$, which pins nothing.
Helix detects this when it builds the model, and enters $\mu_{b,t} = 0$ and $\mu_{s,t} = 0$ in their place.
The accounting stays square: the hand-to-mouth household's copies pin $b$ and $s$, and the saver's copies pin $\mu_b$ and $\mu_s$.

The indicator never enters a first-order condition directly.
The first-order conditions are derived, and the derivation itself produces the $\mu$-terms that separate the types.
The indicator appears in the constraint set, because that is where the two types differ.
Switching a constraint on and off with a type indicator is a standard way to let one household block serve types whose *problems* differ, not just their parameters.

The access restrictions are equalities, not limits like $b_t \geq 0$.
So $\mu_b$ and $\mu_s$ carry no sign restriction, and there is no complementary slackness to enforce.
No household in this model faces a borrowing constraint; the hand-to-mouth households are simply not in the markets.

One note on the hours of the hand-to-mouth household.
With log utility ($\gamma = 1$), as in Bilbiie (2008), TANK-7 and $c_t = w_t n_t$ give constant hours: a higher wage raises consumption by exactly enough to offset the incentive to work more.
With $\gamma = 2$, as in this file, the income effect is stronger, and the hours of the hand-to-mouth household fall a little when the wage rises.
Appendix A of Bilbiie (2008) covers this case.

### 2.2 The Firm Sector

The firm is the firm of the two-asset RANK model without capital.
Output is produced from labor alone, with a fixed cost $F$:

$$
\begin{align}
Y_t = Z\, N_{d,t} - F \quad(\text{multiplier } mc_t) \tag{TANK-11}
\end{align}
$$

The multiplier $mc_t$ is real marginal cost, and the first-order condition for labor gives labor demand:

$$
\begin{align}
w_t = mc_t\, Z \tag{TANK-12}
\end{align}
$$

Prices are sticky in the Rotemberg form of the NK and two-asset RANK models, so the price Phillips curve, the dividend, and the price-adjustment cost are the same as there:

$$
\begin{align}
\log(1 + \pi_t) &= \kappa_p\left(mc_t - \frac{1}{\mu_p}\right) + \frac{Y_{t+1}}{Y_t}\,\frac{\log(1 + \pi_{t+1})}{1 + r_{t+1}} \tag{TANK-13}\\
D_t &= Y_t - w_t N_{d,t} - \psi_{p,t} \tag{TANK-14}\\
\psi_{p,t} &= \frac{\mu_p}{\mu_p - 1}\,\frac{1}{2\kappa_p}\,\log(1 + \pi_t)^2\, Y_t \tag{TANK-A1}
\end{align}
$$

Bilbiie (2008) uses Calvo pricing.
To first order, the two give the same Phillips curve, as the [NK tutorial](../nk/NK-Tutorial.md) explains.

One note on the fixed cost $F$.
Following Bilbiie (2008), $F$ equals the net markup times steady-state output, $F = (\mu_p - 1)\,Y$.
In the steady state, real marginal cost and the wage are $1/\mu_p$, and the hours hired are $N_d = Y + F = \mu_p Y$, so the wage bill is $w N_d = Y$.
Profits are then zero: $D = Y - w N_d = 0$.
Without the fixed cost, the savers would receive dividend income in the steady state, and they would consume more and work less than the hand-to-mouth households.
With it, both types have the same consumption and the same hours in the steady state, and the analysis of Bilbiie (2008) applies.

### 2.3 Monetary policy

The central bank sets the nominal interest rate by the Taylor rule of the two-asset RANK model:

$$
\begin{align}
i_t &= r_{ss} + \phi\, \pi_t + \varepsilon_{m,t} \tag{TANK-15}\\
1 + r_t &= \frac{1 + i_{t-1}}{1 + \pi_t} \tag{TANK-10}
\end{align}
$$

As in the NK models, the Fisher definition (TANK-10) sits with the central bank.
Here, too, the placement has a practical reason: $r_t$ must be defined once and passed to both types.
There is no government in this model.

### 2.4 Market Clearing

Three markets clear.
Labor demand equals the hours households supply, and the real wage clears this market:

$$
\begin{align}
N_{d,t} = N_{s,t} \tag{TANK-16}
\end{align}
$$

Bonds are in zero net supply: every bond a saver holds is owed by another saver.
As in the NK models, the bond market's clearing variable is output $Y$:

$$
\begin{align}
B_t = 0 \tag{TANK-17}
\end{align}
$$

There is one share of the firm, and its price $p_e$ clears the equity market, as in the two-asset RANK model:

$$
\begin{align}
S_t = 1 \tag{TANK-18}
\end{align}
$$

The goods market clears by Walras' law and is not written.

### 2.5 Aggregation

The $\Sigma(\cdot)$ operator now aggregates over exactly two points, so it is a population-weighted sum:

$$
\begin{align}
B_t &= \Sigma(b) &\;(=\; 0.7\, b_{S,t} + 0.3\, b_{H,t}) \tag{TANK-19}\\
S_t &= \Sigma(s) &\;(=\; 0.7\, s_{S,t} + 0.3\, s_{H,t}) \tag{TANK-20}\\
C_t &= \Sigma(c) &\;(=\; 0.7\, c_{S,t} + 0.3\, c_{H,t}) \tag{TANK-21}\\
N_{s,t} &= \Sigma(n) &\;(=\; 0.7\, n_{S,t} + 0.3\, n_{H,t}) \tag{TANK-22}
\end{align}
$$

The aggregation lines in the YAML are the usual `B = Σ(b)` form; the weighted sums on the right are what they *compile to* when the distribution is two point masses.
Equity-market clearing, $S_t = 1$ (TANK-18), then has a simple consequence.
Since $s_H = 0$ (TANK-3), the savers hold all the shares, $s_S = 1/0.7 = 1.4286$, and the solved steady state returns exactly that.
In Bilbiie (2008), this holding is written $\Omega = 1/(1 - \lambda)$.
In Helix it is not entered anywhere: it follows from the market-clearing condition and the access constraint.

---

## 3. Accounting: the model is square

**Aggregate level.** For each agent, its variables and equations:

| Agent | Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|---|
|Household|$B$|Distributional aggregate|TANK-19|Aggregation|`aggregates`|
|Household|$S$|Distributional aggregate|TANK-20|Aggregation|`aggregates`|
|Household|$C$|Distributional aggregate|TANK-21|Aggregation|`aggregates`|
|Household|$N_s$|Distributional aggregate|TANK-22|Aggregation|`aggregates`|
|Firm|$N_d$|Choice|TANK-12|FOC|`policies`|
|Firm|$\pi$|Choice + State Env.|TANK-13|FOC + Envelope|`policies`|
|Firm|$mc$|Lagrangian mult.|TANK-11|Constraint|`constraints`|
|Firm|$D$|Definition|TANK-14|Definition|`definitions`|
|Firm|$\psi_p$|Definition|TANK-A1|Definition|`definitions`|
|Central bank|$i$|Choice|TANK-15|Decision rule|`policies`|
|Central bank|$r$|Definition|TANK-10|Definition (Fisher)|`definitions`|
|Market|$w$|Price|TANK-16|Market Clearing|`markets`|
|Market|$Y$|Quantity (general equilibrium)|TANK-17|Market Clearing|`markets`|
|Market|$p_e$|Price|TANK-18|Market Clearing|`markets`|

**Household level.** For each type, there are nine unknowns and nine conditions:

| Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|
|$c$|Choice|TANK-4|FOC|`policies`|
|$b$|Choice|TANK-5|FOC|`policies`|
|$s$|Choice|TANK-6|FOC|`policies`|
|$n$|Choice|TANK-7|FOC|`policies`|
|$\lambda$|Lagrangian mult.|TANK-1|Constraint|`constraints`|
|$\mu_b$|Lagrangian mult.|TANK-2|Constraint|`constraints`|
|$\mu_s$|Lagrangian mult.|TANK-3|Constraint|`constraints`|
|$V_b$|State envelope|TANK-8|Envelope|`state_spec`|
|$V_s$|State envelope|TANK-9|Envelope|`state_spec`|

Two types make eighteen household-level unknowns in total.
Because there is no grid, all eighteen appear *by name* in the compiled system (§4).

---

## 4. The YAML: a block with no grid

The household's block in [`TANK-Tutorial.yaml`](TANK-Tutorial.yaml) has the same parts as every heterogeneous household (`state_spec`, `policies`, `constraints`, and `aggregates`), and three entries in `state_spec:`:

```yaml
    state_spec:
      - description: "Bond holdings"
        state: "b(-1)"
        type: "endogenous"
        envelope_var: "Vb"
        envelope_condition: "Vb = λ * (1 + r)"   # W.r.t. bond holdings (TANK-8)
      - description: "Equity shares held"
        state: "s(-1)"
        type: "endogenous"
        envelope_var: "Vs"
        envelope_condition: "Vs = λ * (D + p_e)"   # W.r.t. equity shares (TANK-9)
      - description: "Household type"   # is_S = 1: saver, is_S = 0: hand-to-mouth household
        state: "is_S"
        type: "exogenous"
        grid: "[1.0, 0.0]"
        transition: "[1.0 0.0; 0.0 1.0]"
        labels: ["S", "H"]
        equilibrium_distribution: "[1 - sH, sH]"   # [share of savers, share of hand-to-mouth households]
```

The type dimension follows the two-beta pattern: a state entered by hand, the identity transition, and the shares supplied by `equilibrium_distribution`.
The shares are written with the parameter `sH`, so the share of hand-to-mouth households is set in one place, under `parameters:`.
An entry of `equilibrium_distribution` may use a parameter that has a value in the model file, but not one that the steady state calibrates ([Agent blocks](/reference/agent-blocks#writing-values)).
The two-beta tutorial explains why the identity transition makes that field mandatory.
The grid of this dimension is the indicator $is_S$ itself.
`labels:` gives the two types display names, `S` and `H`, which Helix uses when it names the variables of each type below.

The entries to look at closely are `b(-1)` and `s(-1)`.
Each has nothing but its envelope pair: neither has a `grid:`.
The representative households of the RBC and NK models had states like these, while the heterogeneous households of the earlier tutorials had a grid on every endogenous state.
A grid exists to represent a *distribution*: households of the same exogenous type holding different asset positions, because their histories of luck differ.
Here there is no luck.
Within a type, every household has the same history, makes the same choices, and holds the same $b$ and $s$.
The distribution is a single point for each type, so Helix does not ask for a grid.
Without a grid, there is also no lottery and no distribution to move forward.
This is not an approximation of a model with a full distribution: it is exactly what "two representative agents" means.

What does Helix compile instead?
It expands the block into **one copy of its equations for each type**, placed directly into the aggregate system.
The build report shows the result:

```
  Aggregate block:    33 variables, 32 equations
      Endogenous vars: 32
      Exogenous vars: 1 (ε_m)
  Representative Agent block:  (no heterogeneity)
```

The household has disappeared into the aggregate system, which now holds 32 endogenous variables:

- the variables of the firm and the central bank: `Nd`, `π`, `mc`, `D`, `ψp`, `i`, and `r`;
- the three market variables `w`, `Y`, and `p_e`;
- the savers' copies `Vb__S`, `Vs__S`, `b__S`, `s__S`, `c__S`, `n__S`, `λ__S`, `μb__S`, and `μs__S`;
- the hand-to-mouth households' copies `Vb__H`, `Vs__H`, `b__H`, `s__H`, `c__H`, `n__H`, `λ__H`, `μb__H`, and `μs__H`;
- and the four aggregates `B`, `S`, `C`, and `Ns`.

Each household variable became two aggregate variables, with the type label as a suffix: `c__S` and `c__H`, `s__S` and `s__H`, and so on.
Each household equation became two aggregate equations, with the value of the indicator substituted in.
So the compiled bond first-order condition (TANK-5) is the saver's Euler equation in the S copy, because the indicator was substituted before the copy was made.
The access constraints (TANK-2 and TANK-3) compile to `b__H = 0` and `s__H = 0` in the H copy.
In the S copy they are vacuous, and Helix enters `μb__S = 0` and `μs__S = 0` in their place, as §2.1 described.
The `Σ(·)` aggregates became the weighted sums of §2.5.

**The compiled system is the two-agent model that would otherwise be written by hand.**
It has eighteen household equations in eighteen household unknowns, next to the firm, the central bank, and the markets.
Writing `c_S`, `c_H`, and their sixteen companions as ordinary aggregate variables, with eighteen ordinary equations, gives the identical model.
Writing it as a block has three advantages.
The household problem is written *once*.
The number of types and the population shares are in *one place*: the type's entry in `state_spec`.
And the same file is one edit away from three types, or ten.

That last point is the practical case for this way of writing TANK models.
Two types is the textbook case, and by hand it is eighteen equations, which is manageable.
Now suppose the model has nineteen production sectors and two worker types per sector, each pair with its own wage and its own hours.
By hand, that is thirty-eight copies of every household equation, which would have to be kept consistent through every revision.
As a heterogeneous agent, it is the same few lines with a longer state vector, and Helix does the expansion, the naming, and the aggregation.

---

## 5. What hand-to-mouth households do to monetary policy

The model is fully parameterized, and its parameters are those of the two-asset RANK model and the share $s_H = 0.3$ of hand-to-mouth households.
These include $\beta = 1/1.0125$, which pins the steady-state real rate through the *saver's* Euler equation at $r = 0.0125$, and the markup $\mu_p = 1/0.985$.
The fixed cost is $F = \mu_p - 1 = 0.0152$, and the labor disutility weight $\omega = 0.985^2$ makes steady-state output equal to $Y = 1$.

In the steady state, the two types are alike, as §2.2 explained.
Both consume $c = 1$ and work $n = 1/0.985 = 1.0152$ hours at the wage $w = 0.985$.
Dividends are zero, so a share pays nothing in the steady state, and its price is zero too.
Both types hold no bonds, since bonds are in zero net supply.
The only difference is in the portfolio: the savers hold all the shares, $s_S = 1.4286$.

The economics of the model appears in the response to the monetary shock.
A cut of 25 basis points in the nominal rate raises output by **0.226%** on impact.
In the same economy with no hand-to-mouth households (`equilibrium_distribution: [1.0, 0.0]`), the same cut raises output by 0.173%.
So a 30% share of hand-to-mouth households makes the response of output **1.30** times larger.

The mechanism runs through the labor market.
A rate cut raises the savers' demand through their Euler equation.
Firms must produce more, so they hire more hours, and the real wage rises by 0.67%.
The hand-to-mouth households consume their labor income, so their consumption rises by 0.45%, which raises demand again.
The representative-agent model has only the first link of this chain.

The higher wage also lowers profits.
Dividends fall below zero on impact ($D = -0.0067$), and the share price falls with them ($p_e = -0.0102$).
Since profits are zero in the steady state, any fall in profits makes them negative, and nothing in the model rules this out.
The savers own all the shares, so the fall in dividends lowers their income.
They respond by working more (their hours rise by 0.41%) and by raising their consumption by less (0.13%).
This *income effect* on the savers works against the amplification.

The balance between the two effects depends on the share of hand-to-mouth households.
With log utility, Bilbiie (2008) shows that the amplification holds as long as the share is below the threshold

$$
s_H^* = \frac{1}{1 + \nu/\mu_p},
$$

which is 0.504 with the values in this file.
With $\gamma = 2$, the threshold is 0.503 (Appendix A of the paper).
Below the threshold, a higher share makes monetary policy more powerful.

The shadow price $\mu_{b,H}$ makes the market-access constraint visible in the solution itself.
It is zero in the steady state, rises to 0.0025 on impact, and then decays with the shock.
The hand-to-mouth household would like to save part of its extra income, and the restriction stops it.
The shadow price of the equity constraint, $\mu_{s,H}$, stays at zero to first order.
A share is worth nothing in the steady state, so at the margin both types value it in the same way.

### What happens when more than half of the households are hand-to-mouth

Above the threshold, the results of Bilbiie (2008) are inverted.
The income effect on the savers outweighs the demand of the hand-to-mouth households, and a cut in the interest rate *lowers* output.
The IS curve slopes up, and the Taylor principle is inverted: with a rule on expected inflation, the model has a unique solution only if the central bank responds to inflation by less than one for one.

This can be seen with the file.
Set the shares to `equilibrium_distribution: [0.4, 0.6]`.
Change the rule to respond to expected inflation, `i = r_ss + φ*π(+1) + ε_m`, as in Proposition 1 of the paper, and set `φ` to 0.8.
The same cut of 25 basis points then lowers output by 0.52% on impact.
The consumption of the hand-to-mouth households falls by 1.04%, while the consumption of the savers rises by 0.25%.

One note on the rule.
With the rule on current inflation, TANK-15, and the share at 0.6, the model has many solutions for most values of $\phi$.
Appendix B of Bilbiie (2008) gives the conditions.
Such a model is called *indeterminate*, and its impulse responses are not determined by the model.
Helix stops such a solve with the message that the response is not determined (HX-TR-PERT-SINGULAR), and returns no impulse responses.
For this reason the experiment above uses the rule on expected inflation, with $\phi$ below one.

---

## 6. Solving the model

### 6.1 The steps of the solve

The **Model setup** stage reports 32 equations in 32 unknowns, and no heterogeneous block at all.
This is what §4 described.
A household block without a grid is written into the aggregate system, with one copy of each household equation for each type.
Its variables arrive in the system as `c__S`, `c__H`, and so on.
From then on, Helix solves the model as it would solve a representative-agent model:

- **Initial steady state.** Helix reduces the system before it searches, and the Monitor reports the size of the system that remains: 4 equations in 4 unknowns. The copies of the household's variables, such as `n__S` and `n__H`, are ordinary unknowns of this system.
- **Jacobian.** The same reduction applies: the Jacobian is computed for 6 unknowns in each period, and the Monitor reports its size.
- **Transition solve.** One linear solve, since the method is `perturbation`.

With no grid and no distribution to compute, this model solves about as quickly as the NK model.

### 6.2 The results

In the **Paths** view, the rate cut raises output by about 0.23% on impact, as §5 discussed.
The variables of each type of household are in the variable list too, under "Variables of each type of agent".
Each one is shown with its type label as a subscript, so `c__H` is shown as $c_H$.
The consumption of the hand-to-mouth households, $c_H$, rises by about 0.45% on impact, and the consumption of the savers, $c_S$, by about 0.13%.
Since this agent has no grid, its distribution is one point for each type, and the views under **Steady state** draw each type as a point.
For equity, the savers are at $s = 1.4286$ and the hand-to-mouth households at $s = 0$.
For bonds, both types are at $b = 0$.

### 6.3 Perturbation and perfect foresight

The file solves the model by perturbation, the first-order solution.
The same file solves the model by perfect foresight, the full nonlinear solution, with one change: `method: "perfect_foresight"`.
For this model and this shock, the two methods give noticeably different answers.
Under perfect foresight, output rises by 0.37% on impact, against 0.23% under perturbation.

The difference comes from the price-adjustment cost $\psi_p$ (TANK-A1).
With $\mu_p = 1/0.985$, the elasticity of substitution between goods, $\mu_p/(\mu_p - 1)$, is about 67, so the cost is $\psi_p \approx 333\,\pi_t^2\, Y_t$.
The cost uses up goods, so output must cover both consumption and $\psi_p$.
On impact $\psi_p = 0.0013$, which accounts for most of the difference in output.
Perturbation leaves this cost out, because it is of second order around zero inflation.
For a smaller shock the two methods agree more closely: with a cut of 2.5 basis points, the largest difference is about 5% of the response of output.
The two-asset RANK model has the same cost, but its inflation moves much less, and there the two methods are close.

---

**Next:** [the OLG HANK model](../olg/OLG-Tutorial.md) puts three bundled state vectors, all determined by age, on one dimension. It also introduces a new kind of transition matrix: one that *loses mass*, because its states are ages and its households die.
