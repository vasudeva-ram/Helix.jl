# The TANK Model

**Files:** [`TANK-Tutorial.yaml`](TANK-Tutorial.yaml) (the model)

**Associated Models:** [the nonlinear RANK model](../nk/NK-Tutorial.md) (the entire aggregate economy) and [the two-beta HANK](../two-beta/TwoBeta-Tutorial.md) (the frozen type dimension). This document assumes you have read both.

---

## 1. What this example teaches

TANK stands for **T**wo-**A**gent **N**ew **K**eynesian.
The model splits the NK household into two types: *Ricardian* savers, who save in bonds and satisfy an Euler equation, and *hand-to-mouth* spenders, who consume their income every period.
In the literature, TANK models were often used as a tractable way to study heterogeneity. 
They sat between RANK models, which were easy to solve but have only one representative household, and HANK models, which had full heterogeneity but (until Helix came along, of course!) were much more complicated to set up.

TANK models are usually written out by hand, with one set of equations per type of agent, and the aggregation written as a separate model equation.
In Helix, however, the TANK model is a special case of the heterogeneous agent.
Specifically, Helix treats a TANK model as a HANK model with a degenerate distribution: all the mass of the household distribution rests at just two points.
Two features appear for the first time in this tutorial:

- **A heterogeneous agent with a gridless endogenous state.** The bond position $b$ is an endogenous state with no grid, and therefore no lottery and no distribution to move forward. The representative households of the RBC and NK models had gridless states too; what is new is a gridless state inside a heterogeneous agent. Within a type, every household is identical, so the "distribution" over $b$ is a single point per type. There is nothing to put a grid on, and Helix does not expect one (§4).
- **A type-dependent constraint set.** What separates the two types is not preferences but market access: spenders cannot hold bonds. The household problem carries that restriction as an ordinary constraint, switched by a type indicator, and every line entered into Helix is then a plain FOC, constraint, or envelope of one unified Bellman problem (§2.1).

Helix compiles this block into exactly the two-agent equation system you would have written by hand, and §4 shows the correspondence. 
§4 also explains why this matters for larger models: with two types, writing the equations by hand is manageable. 
But - for example - with nineteen NAICS sectors and two types per sector, it means 38 copies of every equation. 
With Helix, writing a block like this remains just a few lines.

---

## 2. Model Equations

### 2.1 The Household Sector: savers and spenders

The empirical motivation for the TANK model is a robust fact: a large fraction of households hold roughly zero liquid wealth, and they essentially consume their entire income.
So in this model, a share $1 - \lambda_K = 0.7$ of households are "Ricardian savers", and a share $\lambda_K = 0.3$ are "hand-to-mouth spenders"; households are fixed in their "type" forever.

Each household solves, in recursive form:

$$
V_t(b_{t-1}, is_R) \;=\; \max_{c_t,\;b_t,\;n_t} \;\; u(c_t, n_t) + \beta\, \mathbb{E}_t\big[V_{t+1}(b_t, is_R)\big]
$$

subject to the budget constraint

$$
\begin{align}
c_t + b_t = (1 + r_t)\,b_{t-1} + w_t\, n_t + D_t - Tax_t \quad(\text{multiplier } \lambda_t) \tag{TANK-1}
\end{align}
$$

with the same separable utility as in the NK model.
Dividends and taxes are lump-sum on both types, exactly as in the NK budget (NK-1).
The expectation in the continuation value is over the aggregate economy only, as in the NK model, because nothing about the household itself is random: its type never changes, and within a type there is no idiosyncratic risk.

So far, nothing distinguishes the two types: the same utility, the same $\beta$, the same budget.
The difference is market access.
Ricardian households can buy and save in bonds; hand-to-mouth households cannot.
We do not model why; the literature offers several explanations, such as a tight borrowing limit or no access to financial markets. We take the exclusion as a feature of the environment, and this feature enters the household problem as a *constraint*:

$$
\begin{align}
(1 - is_R)\, b_t = 0 \quad(\text{multiplier } \mu_t) \tag{TANK-2}
\end{align}
$$

For a saver ($is_R = 1$) this reads $0 = 0$, which is no restriction at all.
For a spender ($is_R = 0$) it reads $b_t = 0$: the spender cannot hold bonds, and its budget constraint then says that it consumes its income every period. This is what "hand-to-mouth" means.

The problem is now fully specified, and the rest is ordinary differentiation.
The FOCs for $c_t$ and $n_t$ and the envelope condition are the same as for the household of the NK model, holding type by type; the FOC for $b_t$ picks up one new term, because $b_t$ now appears in two constraints:

$$
\begin{align}
\lambda_t &= c_t^{-\gamma} \tag{TANK-3}\\
\beta\, \mathbb{E}_t\big[V_{b,t+1}\big] - \lambda_t - (1 - is_R)\,\mu_t &= 0 \tag{TANK-4}\\
\omega\, n_t^{\nu} &= \lambda_t\, w_t \tag{TANK-5}\\
V_{b,t} &= \lambda_t\,(1 + r_t) \tag{TANK-6}
\end{align}
$$

Evaluate TANK-4 at each value of the indicator. For a saver, the $\mu$-term vanishes, and TANK-4 is the Euler equation $\beta\, \mathbb{E}_t[V_{b,t+1}] = \lambda_t$, the same as NK-3 in the NK model.
For an HTM household, TANK-4 places a *price* on the restriction, $\mu_t = \beta\, \mathbb{E}_t[V_{b,t+1}] - \lambda_t$.

One note on the multiplier $\mu$: like every Lagrange multiplier, it is a shadow price, the value at the margin of relaxing its constraint.
For the HTM household, $\mu_t$ is the gap in its Euler equation: the value of the saving it would like to do but cannot.
In the steady state that gap is zero.
With $\beta(1+r) = 1$, a household with constant consumption is exactly indifferent between consuming today and consuming tomorrow, so at steady-state prices the spender would not trade even if it were allowed to.
The saver's constraint, for its part, never restricts anything, so there is nothing to price: $\mu_t = 0$.

The equation list is now complete: per type, six unknowns ($c$, $b$, $n$, $\lambda$, $\mu$, $V_b$) and six conditions — two constraints, three FOCs, and the envelope.
The YAML enters all six exactly as they appear above; in particular, TANK-2 goes in as written, with $\mu$ declared as its multiplier.

One note on the saver's copy of TANK-2: it reads $0 = 0$, which pins nothing.
Helix detects this when it builds the model, and enters $\mu_t = 0$ in its place: the same $\mu_t = 0$ we arrived at above, supplied by Helix rather than by us.
The accounting stays square either way: the spender's copy of TANK-2 pins $b$, and the saver's copy pins $\mu$.
(Gridded blocks handle the borrowing constraint in a similar way: Helix enforces its Karush-Kuhn-Tucker conditions without requiring any intervention from us.)

Note where the indicator does its work.
It never enters a first-order condition directly. The first-order conditions are derived, and the derivation itself produces the $\mu$-term that separates the types.
The indicator appears in the constraint set, because that is where the two types differ.
Switching a constraint on and off with a type indicator is a standard way to let one household block serve types whose *problems* differ, not just their parameters.

One note on what is still absent: an inequality.
The access restriction is an equality (spenders hold no bonds at all, rather than facing a limit like $b_t \geq 0$), so $\mu$ carries no sign restriction, and there is no complementary slackness to enforce.
No household in this model "faces a borrowing constraint"; the spenders are simply not in the market.

We could also have substituted $\mu$ out: combining TANK-2 and TANK-4 into the single line $is_R\,(\beta\, \mathbb{E}_t[V_{b,t+1}] - \lambda_t) + (1 - is_R)\,b_t = 0$ gives an identical model, and hand-written TANKs often carry exactly that kind of combined equation.
We enter the conditions as the household problem produced them.
Every line in the YAML is then a constraint, an FOC, or an envelope condition: the same objects, entered the same way, as in every HANK model before this one.

### 2.2 The rest of the economy

The firm, the central bank, the government, the markets, and the monetary shock are identical to those of the NK model: TANK-7 … TANK-15 and the shock TANK-X1.
As in the NK model, the bond market's clearing variable is output $Y$, and the goods market clears by Walras' law.
As in the NK and one-asset HANK models, the Fisher definition (TANK-7) sits with the central bank. Here, too, the placement has a practical reason: $r_t$ must be defined once and passed down to both types.

### 2.3 Aggregation

The $\Sigma(\cdot)$ operator now aggregates over exactly two points, so it is a population-weighted sum:

$$
\begin{align}
B_t &= \Sigma(b) &\;(=\; 0.7\, b_{R,t} + 0.3\, b_{K,t}) \tag{TANK-16}\\
C_t &= \Sigma(c) &\;(=\; 0.7\, c_{R,t} + 0.3\, c_{K,t}) \tag{TANK-17}\\
L_{S,t} &= \Sigma(n) &\;(=\; 0.7\, n_{R,t} + 0.3\, n_{K,t}) \tag{TANK-18}
\end{align}
$$

The aggregation lines in the YAML are the usual `B = Σ(b)` form; the weighted sums on the right are what they *compile to* when the distribution is two point masses.
Bond-market clearing, $B_t = \bar{B}_g$ (TANK-15), then has a simple consequence: since $b_K = 0$ (TANK-2), the savers hold all the bonds, $b_R = \bar{B}_g / 0.7 = 8$, and the solved steady state returns exactly that.

---

## 3. Accounting: the model is square

**Aggregate level.** The NK table with the household rows replaced by the three distributional aggregates:

| Agent | Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|---|
|Household|$B$|Distributional aggregate|TANK-16|Aggregation|`aggregates`|
|Household|$C$|Distributional aggregate|TANK-17|Aggregation|`aggregates`|
|Household|$L_S$|Distributional aggregate|TANK-18|Aggregation|`aggregates`|
|Firm|$L_D$|Choice|TANK-9|FOC|`policies`|
|Firm|$\pi$|Choice + State Env.|TANK-10|FOC + Envelope|`policies`|
|Firm|$mc$|Lagrangian mult.|TANK-8|Constraint|`constraints`|
|Firm|$D$|Definition|TANK-11|Definition|`definitions`|
|Firm|$\Psi$|Definition|TANK-A1|Definition|`definitions`|
|Central bank|$i$|Choice|TANK-12|Decision rule|`policies`|
|Central bank|$r$|Definition|TANK-7|Definition (Fisher)|`definitions`|
|Government|$Tax$|Choice|TANK-13|Decision rule|`policies`|
|Market|$w$|Price|TANK-14|Market Clearing|`markets`|
|Market|$Y$|Quantity (general equilibrium)|TANK-15|Market Clearing|`markets`|

**Household level.** For each type, there are six unknowns and six conditions:

| Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|
|$c$|Choice|TANK-3|FOC|`policies`|
|$b$|Choice|TANK-4|FOC|`policies`|
|$n$|Choice|TANK-5|FOC|`policies`|
|$\lambda$|Lagrangian mult.|TANK-1|Constraint|`constraints`|
|$\mu$|Lagrangian mult.|TANK-2|Constraint|`constraints`|
|$V_b$|State envelope|TANK-6|Envelope|`state_spec`|

Two types make twelve household-level unknowns in total, and because there is no grid, all twelve appear *by name* in the compiled system (§4).

---

## 4. The YAML: a block with no grid

The household's block in [`TANK-Tutorial.yaml`](TANK-Tutorial.yaml) has the same parts as every heterogeneous household (`state_spec`, `policies`, `constraints`, `aggregates`), and two entries in `state_spec:`:

```yaml
    state_spec:
      - description: "Bond holdings"
        state: "b(-1)"
        type: "endogenous"
        envelope_var: "Vb"
        envelope_condition: "Vb = λ * (1 + r)"   # W.r.t. bond holdings (TANK-6)
      - description: "Household type"   # is_R = 1: Ricardian saver, is_R = 0: hand-to-mouth spender
        state: "is_R"
        type: "exogenous"
        grid: "[1.0, 0.0]"
        transition: "[1.0 0.0; 0.0 1.0]"
        labels: ["R", "K"]
        equilibrium_distribution: [0.7, 0.3]   # [share savers, share spenders]
```

The type dimension is the two-beta pattern: a state entered by hand, identity transition, split supplied by `equilibrium_distribution` (the two-beta tutorial explains why the identity transition makes that field mandatory).
Its single state vector is the indicator $is_R$ itself, and `labels:` gives the two type-states display names, `R` and `K`, which Helix uses when it names the per-type variables below.

The entry to look at closely is `b(-1)`.
It has nothing but its envelope pair: it has no `grid:`.
The representative households of the RBC and NK models had states like this one, while the heterogeneous households of the earlier tutorials had a grid on every endogenous state.
A grid exists to represent a *distribution*: households of the same exogenous type holding different asset positions, because their histories of luck differ.
Here there is no luck. Within a type, every household has the same history, makes the same choice, and holds the same $b$.
The distribution over $b$ is a single point per type, so Helix does not ask for a grid.
Without a grid, there is also no lottery and no distribution to move forward.
This is not an approximation of a model with a full distribution: it is exactly what "two representative agents" means.

What does Helix compile instead?
It expands the block into **per-type copies of its equations**, placed directly into the aggregate system.
The build report shows the result:

```
  Aggregate block:    26 variables, 25 equations
      Endogenous vars: 25
      Exogenous vars: 1 (ε_m)
  Representative Agent block:  (no heterogeneity)
```

The household has disappeared into the aggregate system, which now holds 25 endogenous variables:

- the variables of the firm, the central bank and the government, as in the NK model: `Ld`, `π`, `mc`, `D`, `Ψ`, `i`, `r`, `Tax`;
- the two market variables `w` and `Y`;
- the savers' copies `Vb__R`, `b__R`, `c__R`, `n__R`, `λ__R`, `μ__R`;
- the spenders' copies `Vb__K`, `b__K`, `c__K`, `n__K`, `λ__K`, `μ__K`;
- and the three aggregates `B`, `C`, `Ls`.

Each household variable became two aggregate variables, suffixed by the type labels: `c__R` and `c__K`, `b__R` and `b__K`, and so on.
Each household equation became two aggregate equations, with the type's state-vector values substituted in — so the compiled bond FOC (TANK-4) is the saver's Euler equation in the R copy, because the indicator was substituted before the copy was made.
The market-access constraint (TANK-2) compiles to `b__K = 0` in the K copy; in the R copy it is vacuous, and Helix enters `μ__R = 0` in its place, as §2.1 described.
The `Σ(·)` aggregates became the weighted sums of §2.3.

**The compiled system is the two-agent model you would have written by hand.**
It has twelve household equations in twelve household unknowns, next to the firm and the policy rules. If you had written `c_R`, `c_K`, and their ten companions as ordinary aggregate variables, with twelve ordinary equations, you would have built the identical model.
Writing it as a block has three advantages: you write the household problem *once*; the number of types and the population shares are in *one place* (the type's `state_spec` entry); and the same file is one edit away from three types, or ten.

That last point is the practical case for this way of writing TANK models.
Two types is the textbook case, and by hand it is twelve equations — manageable.
Now suppose the model has nineteen production sectors and two worker types per sector, each pair with its own wage and its own hours.
By hand, that is thirty-eight copies of every household equation, which you would have to keep consistent through every revision.
As a heterogeneous agent, it is the same few lines, with a longer state vector, and Helix does the expansion, the naming, and the aggregation.

---

## 5. What hand-to-mouth households do to monetary policy

The model is fully parameterized, and its parameters are those of the NK model — including $\beta = 1/1.005$, which pins the steady-state real rate through the *saver's* Euler equation at $r = 0.005$, exactly as in the NK model.
The steady state is, to a close approximation, the NK steady state: $Y \approx 1$, $\pi = 0$, and the same $w$, $D$, $Tax$.
Heterogeneity shows up in the composition underneath. Savers consume more than spenders ($c_R = 1.007$ against $c_K = 0.985$), because they have asset income, and they work less ($n_R = 0.993$ against $n_K = 1.015$), for the same reason. The bond supply is held entirely by the savers, $b_R = 8$.

The economics of the model appears in the response to the monetary shock.
The same 25-basis-point rate cut that raises output by 0.16% in the NK model raises it by **0.38%** here: a 30% share of spenders multiplies the response by about **2.3**.
The mechanism is the spenders' defining property.
A rate cut raises the savers' demand through their Euler equation. Higher demand raises labor income, and the spenders, who consume all of their income, turn that income into more demand.
The representative-agent model has only the first link of this chain.
This feedback through the spenders' income is the TANK amplification mechanism, and it is why a 30% share of spenders more than doubles the response of output.

The shadow price $\mu_K$ makes the constraint visible in the solution itself.
It is zero in the steady state, jumps to $0.021$ on impact, and then decays with the shock. The spender would like to save part of the extra income, and the market-access restriction stops it.

One practical remark to close, as in the two-beta tutorial.
Setting `equilibrium_distribution: [1.0, 0.0]` (no spenders) must reproduce the NK model exactly, and it does: the steady state matches to machine precision, and the transition path to solver precision.
The extension contains its parent as a special case, and confirming that it does is a cheap check of the model file.

---

## 6. Solving the model

### 6.1 The steps of the solve

The **Model setup** stage reports 25 equations in 25 unknowns, and no heterogeneous block at all.
This is what §4 described.
A household block without a grid is written into the aggregate system, with one copy of each household equation for each type.
Its variables arrive in the system as `c__R`, `c__K`, and so on.
From then on, Helix solves the model as it would solve a representative-agent model:

- **Initial steady state.** Helix reduces the system before it searches, and the Monitor reports the size of the system that remains. The copies of the household's variables, such as `c__R` and `n__K`, are ordinary unknowns of this system.
- **Jacobian.** The same reduction applies: the Jacobian is computed for a system with fewer unknowns per period, and the Monitor reports its size.
- **Transition solve.** One linear solve, since the method is `perturbation`.

With no grid and no distribution to compute, this model solves about as quickly as the NK model.

### 6.2 The results

In the **Paths** view, the rate cut raises output by about 0.38% on impact, more than twice the response in the NK model, as §5 discussed.
The variables of each type of household are in the variable list too, under "Variables of each type of agent".
Each one is shown with its type label as a subscript, so `c__K` is shown as $c_K$.
The spenders' consumption, $c_K$, rises by about 1.1% on impact, and the savers' consumption, $c_R$, by less than 0.1%.
Since this agent has no grid, its distribution is one point for each type, and the views under **Steady state** draw each type as a point.

---

**Next:** [the OLG HANK model](../olg/OLG-Tutorial.md) puts three bundled state vectors, all determined by age, on one dimension. It also introduces a new kind of transition matrix: one that *loses mass*, because its states are ages and its households die.
