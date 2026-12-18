# The two-beta HANK model

**Files:** [`TwoBeta-Tutorial.yaml`](TwoBeta-Tutorial.yaml) (fully parameterized model)

**Associated Models:** [the one-asset HANK](../one-asset-hank/OneAssetHANK-Tutorial.md) (the entire economy) and [Krusell-Smith](../krusell_smith/KrusellSmith-Tutorial.md) (the parts of the heterogeneous household). This document assumes you have read both.

---

## 1. What this example teaches

This is the first of four examples that show other dimensions of heterogeneity.
So far, every heterogeneous agent has had the same shape: one or two asset grids, plus an idiosyncratic productivity process.
However, the construct is more general than that.
A dimension of heterogeneity in Helix is a set of states and a rule for moving between them, and that description fits many things that do not look like an asset grid at all: a household *type*, an *age*, or an *employment status*.
Each of the four examples applies the same construct to a new case, and each requires only a few new lines of YAML.

In this example, households differ in **patience**.
Some households discount the future at $\beta_P$ (the patient type), others at $\beta_I < \beta_P$ (the impatient type), and a household keeps its type for life.
Thus, $\beta$ leaves the `parameters:` list and becomes the *grid* of a new heterogeneity dimension (§4). The Euler equation's text does not change.

We introduce two new features of Helix for the first time in this tutorial:
  - **Several state vectors can ride on one transition matrix.** The type dimension carries two bundled vectors, the discount factor $\beta$ and a type indicator $is_P$. 
  With this indicator, a per-type aggregate like "wealth held by the patient type" can be obtained through the aggregation operator `Σ(·)` (§2.3).
  - **General representation of equilibrium distributions.** When it is not possible for the equilibrium distribution to be calculated directly from the transition matrix, Helix allows you to specify the distribution explicitly.

Everything else (the firm, the central bank, the government, the market-clearing conditions, and the shock) is identical to the one-asset HANK model.
In the model file, the changes are one new entry in the household's `state_spec` list, one new aggregate, and the removal of β from the parameters.
The bounds on the guess for `r` are also tighter, because the savings of the patient type stay finite only at a low interest rate.

---

## 2. Model Equations

### 2.1 The Household Sector

Households in the one-asset HANK already are heterogeneous across two dimensions: their bond holdings $b_{t-1}$ and their productivity $e$.
Both of those change over a household's life — one by choice, one by chance.
The new dimension is different in kind: a household is born patient or impatient and *stays that way forever*.
There is nothing random about it and nothing to decide; it is simply a fixed characteristic of the household, like a name.

Permanent differences in patience are a standard device in heterogeneous-agent macro, because they help the model reproduce the concentration of wealth we observe in the data: patient households accumulate, impatient households do not, and the wealth distribution stretches accordingly (§5 puts numbers on this).

Now the mathematics.
Let $h$ index the household's type, and let $\beta_h$ be the type's discount factor.
Each household solves, in recursive form:

$$
V_t(b_{t-1}, e, h) \;=\; \max_{c_t,\;b_t,\;n_t} \;\; u(c_t, n_t) + \beta_h\, \mathbb{E}_t\big[\,V_{t+1}(b_t, e', h) \,\big|\, e\,\big]
$$

The type $h$ appears as an argument of $V$, and by the design of Helix *the arguments of $V$ are the heterogeneity dimensions*. 
That makes $h$ a dimension of the model.
Note where $h$ appears on the right-hand side: inside $\beta_h$, and unchanged inside the continuation value.
The household expects to be the same type tomorrow, because it will be.

The budget constraint, the borrowing constraint, the first-order conditions, and the envelope condition are the same as in the one-asset HANK model, with $\beta_h$ in place of $\beta$ in the Euler equation:

$$
\begin{align}
c_t + b_t &= (1 + r_t)\,b_{t-1} + w_t\, e\, n_t + D_t\, e - Tax_t\, e \quad(\text{multiplier } \lambda_t) \tag{TB-1}\\
b_t &\ge 0 \qquad\qquad\qquad\qquad\;\;(\text{multiplier } \mu_t) \tag{TB-2}\\
\lambda_t &= c_t^{-\gamma} \tag{TB-3}\\
\beta_h\, \mathbb{E}_t\big[V_{b,t+1}\big] + \mu_t &= \lambda_t \tag{TB-4}\\
V_{b,t} &= \lambda_t\,(1 + r_t) \tag{TB-5}\\
\omega\, n_t^{\nu} &= \lambda_t\, w_t\, e \tag{TB-6}
\end{align}
$$

Compare TB-4 with the Euler equation of the one-asset HANK model (OAH-4): the only difference is the subscript on $\beta$.
In the YAML, even the subscript disappears — the equation is entered as `β * Vb(+1) + μ = λ`, exactly as before, and $\beta$ now refers to a per-type state value instead of a scalar parameter.
Helix uses the correct value of β for each household state, in the same way that it uses the correct value of the productivity state $e$.

### 2.2 The rest of the economy

The firm, the central bank, the government, the markets, and the monetary shock are identical to those of the one-asset HANK model: TB-7 … TB-15 and the shock TB-X1.
As there, the bond market's clearing variable is output $Y$, and the goods market clears by Walras' law.
The derivations are in the [nonlinear RANK](../nk/NK-Tutorial.md) and [one-asset HANK](../one-asset-hank/OneAssetHANK-Tutorial.md) tutorials.

### 2.3 Aggregation

The three aggregation lines carry over unchanged:

$$
\begin{align}
B_t &= \Sigma(b) \tag{TB-16}\\
C_t &= \Sigma(c) \tag{TB-17}\\
L_{S,t} &= \Sigma(n \cdot e) \tag{TB-18}
\end{align}
$$

Three lines are new.
The type dimension carries a second state vector, the **patient-type indicator** $is_P$: it equals 1 for patient households and 0 for impatient ones.
Multiplying by an indicator before aggregating picks out one group's total, so

$$
\begin{align}
B_{P,t} &= \Sigma(is_P \cdot b) \tag{TB-19}\\
C_{P,t} &= \Sigma(is_P \cdot c) \tag{TB-20}\\
C_{I,t} &= \Sigma((1 - is_P) \cdot c) \tag{TB-21}
\end{align}
$$

are the bond holdings and the consumption of the patient type alone, and the consumption of the impatient type alone ($1 - is_P$ is the indicator of the impatient type).
This is a general and useful pattern: whatever expression you can write at the household level, you can aggregate, and indicator vectors turn `Σ(·)` into a within-group total.
Wealth held by each type, consumption of the unemployed, assets of retirees — all of them are one line of this form, with no post-processing of the distribution required.

---

## 3. Accounting: the model is square

**Aggregate level.** The thirteen rows of the one-asset HANK table, plus three:

| Agent | Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|---|
|Household|$B$|Distributional aggregate|TB-16|Aggregation|`aggregates`|
|Household|$C$|Distributional aggregate|TB-17|Aggregation|`aggregates`|
|Household|$L_S$|Distributional aggregate|TB-18|Aggregation|`aggregates`|
|Household|$B_P$|Distributional aggregate|TB-19|Aggregation|`aggregates`|
|Household|$C_P$|Distributional aggregate|TB-20|Aggregation|`aggregates`|
|Household|$C_I$|Distributional aggregate|TB-21|Aggregation|`aggregates`|
|Firm|$L_D$|Choice|TB-8|FOC|`policies`|
|Firm|$\pi$|Choice + State Env.|TB-9|FOC + Envelope|`policies`|
|Firm|$mc$|Lagrangian mult.|TB-7|Constraint|`constraints`|
|Firm|$D$|Definition|TB-10|Definition|`definitions`|
|Firm|$\Psi$|Definition|TB-A1|Definition|`definitions`|
|Central bank|$i$|Choice|TB-11|Decision rule|`policies`|
|Central bank|$r$|Definition|TB-12|Definition (Fisher)|`definitions`|
|Government|$Tax$|Choice|TB-13|Decision rule|`policies`|
|Market|$w$|Price|TB-14|Market Clearing|`markets`|
|Market|$Y$|Quantity (general equilibrium)|TB-15|Market Clearing|`markets`|

**Household level.** At each grid point — now a triple $(b_{t-1}, e, h)$ — the six unknowns and six conditions are exactly those of the one-asset HANK model: $c$, $b$, $n$, $\lambda$, $\mu$, $V_b$ against TB-3, TB-4, TB-6, TB-1, TB-2, TB-5.
Adding a dimension multiplied the number of grid points by two; it added no new unknowns and no new equations at any of them.

---

## 4. The YAML: the type dimension

The household's block in [`TwoBeta-Tutorial.yaml`](TwoBeta-Tutorial.yaml) is the same as in the one-asset HANK model — the same `policies:`, the same `constraints:`, the same envelope pair on the asset state — plus one new entry in `state_spec:`:

```yaml
      - description: "Household type"   # 1 = impatient, 2 = patient
        state: "h"
        type: "exogenous"
        grid:
          β: [0.9666, 0.9866]   # discount factor by type
          is_P: [0.0, 1.0]   # patient-type indicator
        transition: "[1.0 0.0; 0.0 1.0]"
        equilibrium_distribution: [0.5, 0.5]   # [share impatient, share patient]
```

and, correspondingly, `β` is *removed* from the `parameters:` list under `calibration:`.
Three things in this entry are new.

**Bundled state vectors.** A state can be entered by hand, with a single vector under `grid:`, a list of values that is both the dimension's grid and the symbol the equations use.
Here `grid:` instead carries two named vectors, `β` and `is_P`, that share one transition matrix.
Each name becomes a symbol the household equations can use, and the two move together by construction: a household in the second type-state always has $\beta = 0.9866$ *and* $is_P = 1$.
The index `h` itself never appears in any equation; only its attributes do.
(One vector is the special case: a lone `grid:` is just a dimension whose only attribute is itself.)

**The identity transition.** The transition matrix is the 2×2 identity matrix: from each type, the probability of being the same type next period is 1.
The Reference calls a state with this matrix *frozen* ([Agent blocks](/reference/agent-blocks#kinds-of-transition)).
This is the matrix representation of our modeling assumption that "patient households stay patient, and impatient households stay impatient, for life". 
It is still a valid expectations operator: $\mathbb{E}[V'(h')\,|\,h] = V'(h)$, because the household correctly expects to keep its type.

**`equilibrium_distribution` — the one field the transition cannot supply.** For the productivity dimension `e`, Helix computes the long-run population split across states from the transition matrix itself by finding the left eigenvector associated with eigenvalue 1.
The requirements for that stationary distribution associated with the transition to be unique are not satisfied by the identity matrix.
Under the identity transition, *every* distribution is self-perpetuating: start with 30% patient and it stays 30% forever; start with 70% and it stays 70%.
The matrix preserves whatever split it starts with, so Helix cannot obtain the "correct" split directly from the transition matrix. 
And so you, as the modeler, would have to provide it via the  `equilibrium_distribution:` field.
Here, we just assume that half of all households are patient and the other half impatient.

> **Helix note — when is `equilibrium_distribution` required?**
> Exactly when the dimension is *frozen* (its transition is the identity), and only then.
> For an ordinary ergodic dimension like `e`, the transition matrix determines the long-run split by itself. Helix derives it, and if you supply one anyway, Helix stops with an error (HX-PARSE-REGIME-CONFLICT). (A supplied distribution that disagrees with the transition matrix would describe an economy that is inconsistent with itself.)
> For a transition matrix written in model variables, as in the [labor-search tutorial](../labor-search-hank/LaborSearch-Tutorial.md), supplying the field is an error.
> Helix itself classifies each dimension based on the matrix provided, so you won't ever have to declare which case you are in.

The last new piece is in `aggregates:`, where the indicator is put to use:

```yaml
    aggregates:
      # … B, C, and Ls, as in the one-asset HANK …
      - description: "Patient-type bond holdings (TB-19)"
        aggregate_var: "Bp"
        expression: "Bp = Σ(is_P*b)"
      - description: "Patient-type consumption (TB-20)"
        aggregate_var: "Cp"
        expression: "Cp = Σ(is_P*c)"
      - description: "Impatient-type consumption (TB-21)"
        aggregate_var: "Ci"
        expression: "Ci = Σ((1 - is_P)*c)"
```

`Bp`, `Cp`, and `Ci` are each introduced by an `aggregate_var` entry, like any other aggregate, and can be plotted, referenced in equations, or targeted in calibration like any other variable.
The paths of `Cp` and `Ci` show how the consumption of each type responds to the shock.

---

## 5. Patience and the wealth distribution

The one-asset HANK calibrated $\beta$ with `STEADY()`: free the parameter, target $r = 0.005$, let Helix search.
That tool is not available here.
$\beta$ is no longer a parameter but a grid, two numbers with a gap between them, and `STEADY()` frees parameters, not grids.

The calibration question is also different.
There are now three degrees of freedom: the *level* of the pair, the *gap* between the two values, and the *population shares*.
The level plays the old role: it disciplines the equilibrium interest rate.
The gap and the shares are new instruments, and the data they can be matched to is the *wealth distribution* — how concentrated wealth is at the top.
For this tutorial we fix the gap at two percentage points and the shares at half-and-half, and we chose the level by hand so that the equilibrium real rate is close to $r = 0.005$: the pair $[0.9666,\ 0.9866]$.
With this pair the real rate is $0.00503$ rather than exactly $0.005$, and steady-state inflation is very slightly above zero ($6.7 \times 10^{-5}$).

> **Economics aside — what two points of patience do.**
> At the steady state, the patient half of the population holds about 91% of all bonds — mean holdings of roughly 10.2 against the impatient type's 1.0.
> A two-percentage-point gap in $\beta$ produces a tenfold gap in wealth.
> The mechanism is the following. At any interest rate below $1/\beta_I - 1$, impatient households run their savings down toward the borrowing constraint and hold little. Patient households, who are much closer to indifference between saving and consuming, hold nearly the entire bond supply.
> This is also why the *level* of the pair had to fall relative to $\beta = 0.9822$ in the one-asset HANK model: the patient type saves so much that clearing the same bond supply $B_g = 5.6$ at the same $r$ requires a less patient population overall.
> With the pair $[0.97, 0.99]$ instead, the equilibrium real rate would have fallen to $0.16\%$: the same economy and the same bond supply, but households that want to hold more wealth.

One practical remark.
Setting the two grid values equal, for example `β = [0.98, 0.98]`, makes the type dimension carry no heterogeneity at all.
The model must then reproduce the one-asset HANK model with $\beta = 0.98$ *exactly*.
It does, to solver precision.
A check of this kind is worth doing whenever you extend a model. Every extension should contain its parent as a special case, and checking that it does catches most mistakes in how the extension is written.

---

## 6. Solving the model

### 6.1 The steps of the solve

The stages are the same as in the one-asset HANK model:

- **Model setup.** 16 equations in 16 unknowns, plus the shock $\varepsilon_m$. The household block now has three dimensions: bond holdings (500 grid points), productivity (7 states), and the type $h$ (2 states). That makes 7,000 states in all.
- **Initial steady state.** Helix reduces the system before it searches, and the Monitor reports the size of the system that remains.
- **Jacobian.** The same reduction applies: the Jacobian is computed for a system with fewer unknowns per period, and the Monitor reports its size.

The type dimension doubles the number of household states, so this model takes longer to solve than the one-asset HANK.

### 6.2 The results

In the **Paths** view, the rate cut raises output by about 0.29% on impact, more than the 0.19% of the one-asset HANK.
The other paths move in the same directions as before.
Under **Steady state**, in the **Distribution** view, choose `h` under **Split by** to draw the two types' distributions separately.

---

**Next:** [the TANK model](../tank/TANK-Tutorial.md) keeps the idea of permanent household types and takes it to its minimum: two types, and no asset grid at all.
