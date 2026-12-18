# The OLG HANK model

**Files:** [`OLG-Tutorial.yaml`](OLG-Tutorial.yaml) (the model)

**Associated Models:** [Krusell-Smith](../krusell_smith/KrusellSmith-Tutorial.md) (the entire economy) and [the two-beta HANK](../two-beta/TwoBeta-Tutorial.md) (bundled state vectors). This document assumes you have read both.

---

## 1. What this example teaches

OLG stands for **O**verlapping **G**enerations: at every date, the economy is populated by several generations at once (in this model: the young, the middle-aged, and the retired), and each household moves through those stages over its life.
Age is a heterogeneity dimension, and this model is Krusell-Smith plus one entry in the household's `state_spec` list, and a government that runs a pension system.

Two features of Helix appear for the first time:

- **Three bundled state vectors.** The two-beta tutorial bundled two household characteristics that varied together depending on one household attribute. The age dimension carries three (a productivity profile, hours, and a retirement indicator), all determined by the household's age, and all sharing one transition matrix (§4).
- **A transition matrix that loses mass.** Every transition matrix in the previous tutorials was row-stochastic: every row summed up to $1.0$. That is, whatever state the household is in, it would go *somewhere*. An age transition cannot work that way, because the oldest generation dies. Its matrix is *leaky*. It has no steady-state distribution in the usual sense, and Helix needs one new piece of information to handle it: where households *enter* the population (§4).

This tutorial also lists what Helix does **not** yet support for OLG models (§5).

One note on the length of a period: with three generations, one model period is a *generation* — roughly twenty years.
The structure of the economy is the same as in the Krusell-Smith model, but the parameter values are rescaled to generational frequency: $\beta = 0.65$ (about $0.98$ per year compounded over twenty years), $\delta = 0.8$ (capital mostly depreciates over a generation), and a per-period interest rate that will look large until it is annualized.

---

## 2. Model Equations

### 2.1 The Household Sector: a life cycle

A household's economic life has a shape.
Earnings are low at the start of a career, higher in mid-career, and stop at retirement, while consumption continues to the end of life.
The household must therefore carry resources across the stages of its own life, and saving for retirement becomes the central motive for saving. In Krusell-Smith, the central motive was insurance against productivity risk.

Age is a state variable of the household.
Following the rule we have used since Krusell-Smith (write one Bellman equation, whose arguments are the dimensions of heterogeneity), the household's value function gains a third argument, $j \in \{1, 2, 3\}$: young worker, middle-aged worker, and retired.

$$
V_t(a_{t-1}, e, j) \;=\; \max_{c_t,\;a_t} \;\; u(c_t) + \beta\, \mathbb{E}_t\big[\,V_{t+1}(a_t, e', j') \,\big|\, e, j\,\big]
$$

Age determines three things about the household, and each becomes an *attribute* of the age dimension:

- $\eta_j$, the **lifecycle productivity profile**, $[0.6,\ 1.4,\ 1.0]$: mid-career workers supply more than twice the effective labor of the young. (The value at $j = 3$ does not matter, because retirees do not work; the next attribute handles that.)
- $n_j$, **hours by age**, $[1,\ 1,\ 0]$: households work full time until retirement, then stop. In the Krusell-Smith model, hours were set by the decision rule $n = 1$; in the one-asset HANK model they were a choice with a first-order condition; here they are an attribute of age. The same term of the budget constraint is filled in a third way.
- $ret_j$, the **retirement indicator**, $[0,\ 0,\ 1]$: who receives the pension.

Now the mathematics.
The budget constraint carries after-tax labor income while working and the pension when retired:

$$
\begin{align}
c_t + a_t &= (1 + r_t)\,a_{t-1} + (1 - \tau_w)\, w_t\, e\, \eta_j\, n_j + ret_j\, Pens_t \quad(\text{multiplier } \lambda_t) \tag{OLG-1}\\
a_t &\ge 0 \qquad\qquad\qquad\qquad\;\;(\text{multiplier } \mu_t) \tag{OLG-2}
\end{align}
$$

and the first-order and envelope conditions are the same as in the Krusell-Smith model:

$$
\begin{align}
\lambda_t &= c_t^{-\gamma} \tag{OLG-3}\\
\beta\, \mathbb{E}_t\big[V_{a,t+1}\big] + \mu_t &= \lambda_t \tag{OLG-4}\\
V_{a,t} &= \lambda_t\,(1 + r_t) \tag{OLG-5}
\end{align}
$$

**How the household ages.**
Aging is a transition through the states of the $j$ dimension, and it is deterministic: the young become middle-aged, the middle-aged retire, and the retired die.
Written as a transition matrix, with row $j$ holding the probabilities of moving from age $j$, this is:

$$
Q_j \;=\;
\begin{pmatrix}
0 & 1 & 0\\
0 & 0 & 1\\
0 & 0 & 0
\end{pmatrix}
$$

The first two rows are ordinary: from age 1 you reach age 2 with certainty, from age 2 age 3.
The third row is not ordinary.
It sums to *zero*: from age 3, the household goes nowhere, because it dies.
A matrix with a row summing to less than one is called **sub-stochastic**, or *leaky*: probability mass leaks out of the system through that row.
This is how mortality is written as a transition matrix, and §4 shows what Helix needs from you to work with it.

Note what death does *not* require: any change to the household's equations.
The expected continuation value at age 3 is computed through the third row of $Q_j$,

$$
\mathbb{E}_t\big[V_{t+1} \,\big|\, j = 3\big] \;=\; \sum_{j'} Q_j[3, j']\; V_{t+1}(\cdot, j') \;=\; 0,
$$

zero, automatically, because the row is zero.
The Euler equation OLG-4 at the terminal age then reads $\mu_t = \lambda_t > 0$: the borrowing constraint binds, the household chooses $a_t = 0$, and consumes everything it has.
Death is encoded in the transition matrix, not in the equations: there is no terminal condition to write, and no special case in the Bellman equation.

One note on survival probabilities: nothing here requires death to be certain or terminal.
A middle row summing to $0.9$ would mean a $10\%$ chance of dying at that age, and the same mechanics apply: the expected continuation value is multiplied by the survival probability, because that is what a row summing to $0.9$ does to an expectation.
The deterministic Leslie matrix above is just the cleanest case.

> **Helix note — the note about terminal payoffs.**
> When Helix detects a leaky dimension, it writes a note to the log file about terminal payoffs. Some OLG models have a *bequest motive*, a payoff from assets left at death, which is written as a term in the Bellman equation that is switched on by an age indicator.
> Our model has no bequest motive: a zero continuation value at the terminal age is exactly the economics we want, and the note can be ignored.

### 2.2 The pension system

The government levies a payroll tax at rate $\tau_w$ on labor income and pays the proceeds out as a flat benefit $Pens_t$ to each retiree:

$$
\begin{align}
Pens_t \cdot Mret_t \;=\; \tau_w\, w_t\, L_{S,t} \tag{OLG-11}
\end{align}
$$

where $Mret_t$ is the mass of retirees (an aggregation, §2.4).
The government is a new agent in this model, and OLG-11 is the decision rule it follows: in the model file it will show up as the government's `policies` entry, and it determines the benefit $Pens_t$.
The pension is standard in OLG models, and it also has a technical role.
The household problem must be well defined at *every* point of the state space, including the grid cell with zero assets at retirement age.
Without a pension, a retiree with no assets would have no income at all, consumption at that cell would be zero, and marginal utility would be infinite; the household problem would break down at that corner even if no household ever reaches it in equilibrium.
The pension provides a floor to retiree income, and therefore the corner is well-behaved.

### 2.3 The firm and the markets

The firm's factor demands, the market-clearing conditions, the interest-rate definition, the output and investment definitions, and the price-level definition are identical to those of the Krusell-Smith model (OLG-6 … OLG-10, OLG-A1/A2, and $P_t = 1$ as OLG-16), and the shock is the same one-time 1% TFP impulse (OLG-X1).
As in Krusell-Smith, the labor market clears in the wage, the capital market in the rental rate, and the goods market clears by Walras' law.

### 2.4 Aggregation

$$
\begin{align}
K_t &= \Sigma(a) \tag{OLG-12}\\
C_t &= \Sigma(c) \tag{OLG-13}\\
L_{S,t} &= \Sigma(e \cdot \eta_j \cdot n) \tag{OLG-14}\\
Mret_t &= \Sigma(ret) \tag{OLG-15}\\
C_{W,t} &= \Sigma(n \cdot c) \tag{OLG-17}\\
C_{R,t} &= \Sigma(ret \cdot c) \tag{OLG-18}
\end{align}
$$

The labor-supply line now multiplies three objects (idiosyncratic productivity, the age profile, and hours), and OLG-15 aggregates an attribute by itself: the sum of the retirement indicator over the distribution *is* the mass of retirees.
With the uniform age distribution this equals $1/3$, and the solved output confirms it exactly.
The last two lines use the same device as the two-beta model: hours $n$ equal 1 for a worker and 0 for a retiree, so $n$ is the indicator of the workers, and $ret$ is the indicator of the retirees. OLG-17 and OLG-18 are therefore the consumption of the workers and the consumption of the retirees.

---

## 3. Accounting: the model is square

**Aggregate level.** Fifteen variables, fifteen equations:

| Agent | Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|---|
|Household|$K$|Distributional aggregate|OLG-12|Aggregation|`aggregates`|
|Household|$C$|Distributional aggregate|OLG-13|Aggregation|`aggregates`|
|Household|$L_S$|Distributional aggregate|OLG-14|Aggregation|`aggregates`|
|Household|$Mret$|Distributional aggregate|OLG-15|Aggregation|`aggregates`|
|Household|$C_W$|Distributional aggregate|OLG-17|Aggregation|`aggregates`|
|Household|$C_R$|Distributional aggregate|OLG-18|Aggregation|`aggregates`|
|Firm|$\tilde{K}$|Choice|OLG-6|FOC|`policies`|
|Firm|$L_D$|Choice|OLG-7|FOC|`policies`|
|Firm|$r$|Definition|OLG-10|Definition|`definitions`|
|Firm|$Y$|Definition|OLG-A1|Definition|`definitions`|
|Firm|$I$|Definition|OLG-A2|Definition|`definitions`|
|Firm|$P$|Definition|OLG-16|Definition|`definitions`|
|Government|$Pens$|Choice|OLG-11|Decision rule|`policies`|
|Market|$w$|Price|OLG-8|Market Clearing|`markets`|
|Market|$r_K$|Price|OLG-9|Market Clearing|`markets`|

**Household level.** At each grid point, now a triple $(a_{t-1}, e, j)$, there are five unknowns and five conditions: $c$, $a$, $\lambda$, $\mu$, $V_a$, against OLG-3, OLG-4, OLG-1, OLG-2, OLG-5.
Compared with the household table of the Krusell-Smith model, the row for $n$ is gone, because hours are no longer determined on the grid: they come with the age state.

---

## 4. The YAML: the age dimension

The household's block in [`OLG-Tutorial.yaml`](OLG-Tutorial.yaml) is the same as in the Krusell-Smith model, plus one entry in `state_spec:` and a short `entry:` section:

```yaml
      - description: "Age"   # 1 = young worker, 2 = middle-aged worker, 3 = retired
        state: "j"
        type: "exogenous"
        grid:
          ηj: [0.6, 1.4, 1.0]   # lifecycle productivity profile (hump-shaped)
          n: [1.0, 1.0, 0.0]   # hours by age: work full time, then retire
          ret: [0.0, 0.0, 1.0]   # retirement indicator (pension receipt)
        transition: "[0.0 1.0 0.0; 0.0 0.0 1.0; 0.0 0.0 0.0]"
    entry:
      distribution:
        j: [1.0, 0.0, 0.0]    # all newborns enter at age 1
```

Three parts, in turn.

**The bundled attributes.** This is the same as in the [two-beta model](../two-beta/TwoBeta-Tutorial.md), with three vectors instead of two. 
`ηj`, `n`, and `ret` are all functions of age, so they share one index and one transition matrix. 
That is, as the household goes from young-age to middle-age or middle-age to retirement, their productivity, hours worked, and pension indicator all change in lock-step.
The equations use only the attributes, and the index `j` never appears.
Bundling is the right structure here, not only a convenience.
The alternative, declaring the productivity profile, hours, and retirement as three separate exogenous dimensions, would take the Cartesian product of their grids: $3 \times 3 \times 3 = 27$ combined states, of which 24 are impossible (there is no "young worker with retiree hours").
The household solver works at *every* cell of the state space, possible or not, so the impossible cells would cost real computation, and the perfect correlation between the attributes would still have to be imposed somehow.
Bundling builds the correlation into the structure: one dimension of size 3, whose states each have three properties.

**The leaky transition matrix.** The matrix is entered like any other, and Helix treats it correctly based on its structure; you do not have to inform Helix in any way about it.
- Rows that sum to one, and not the identity: an ordinary ergodic dimension (productivity `e`). Helix also checks that such a matrix is irreducible and aperiodic, and rejects it otherwise.
- The identity: a frozen dimension, for which you must supply `equilibrium_distribution` (the two-beta type).
- Rows summing to *less* than one: a leaky dimension.

Helix classifies the dimension from the matrix alone.
If something Helix needs is missing from your model file, Helix will inform you and ask for it.

**The `entry:` section, the one new piece of information.** A leaky matrix loses mass: if you apply it repeatedly, all the mass eventually leaves through the death row. 
So it has no steady-state distribution in the usual sense, and the method Helix uses for ergodic dimensions cannot be applied as it is.
In the real world, though, the population is not just disappearing: every period, a new generation is born.
The matrix cannot say where the newborn mass appears, because births are not a transition *from* anywhere, so you have to supply it.
The household's `entry:` section does this.
Under `distribution:`, a state is given a vector of shares, one for each of its values.
`j: [1.0, 0.0, 0.0]` places all newborn mass at age 1.
Age must be named here, because households leave the population along it.
If it is missing, Helix stops and asks for it.

The other states are left out, and each takes a default. 
Newborn *assets* start at the bottom of the asset grid (the no-bequest case: newborns inherit nothing).
A vector of shares under `a:`, one for each point of the asset grid, would place them elsewhere.
The newborn's *productivity* $e$ is drawn from the productivity process's own long-run distribution: newborns draw their luck from the population, and do not inherit their parent's luck.
A vector under `e:` would set other shares; `e: [1.0, 0.0, 0.0, 0.0, 0.0]`, for example, starts every newborn at the lowest productivity.

The section takes two more keys, `mass` and `growth`, which this model leaves out.
Left out, newborns replace exactly the households who died, so the population keeps a total mass of 1, and the population does not grow.

In brief, Helix uses these pieces as follows.
The transition matrix has two jobs, which for ordinary (ergodic) dimensions coincide.
For *expectations* (the $\mathbb{E}[V']$ inside the Bellman equation), Helix uses the leaky matrix exactly as written: a dying household's continuation value is zero, and newborn households are other people, not part of anyone's expectation.
For the *cross-section* (tracking the mass of households), Helix augments the matrix: the mass that leaks out through the death row is put back at the entry cells. 
The resulting operator preserves mass, and it has an ordinary steady-state distribution (here, uniform across the three ages, which the solved output confirms as $Mret = 1/3$).
The same matrix has two roles, and the entry distribution is what makes the second role possible.
The [Agent blocks](/reference/agent-blocks) reference page describes the construction in more detail.

---

## 5. What Helix supports for OLG models, and what it does not

Life-cycle models come in many shapes. This section lists which of them this version of Helix handles.
Supported, and used in this example or in Helix's own research models:

- **Any static leaky transition.** Deterministic aging is the cleanest case; interior survival probabilities (a row summing to 0.9), early death risk at any age, and any number of age bins all work identically. 
- **Any number of leaky dimensions**, combined with any number of ordinary ergodic dimensions (such as productivity `e` in this model) and frozen ones (such as the type in the two-beta model). Every leaky dimension is named in the `entry:` section. Newborns of a frozen type arrive with the type's population shares.
- **Where newborns start, along every state.** Each state named under `distribution:` takes a vector of shares. The vector may be an expression in parameters, such as `"[1 - m, m, 0]"`, or the name of a function in the function file. One function can also give the whole joint distribution of newborns, as an array with one axis per state, in the order in which the states are declared.
- **A transition matrix that reads model variables next to a leaky one**, such as a job-finding rate in an OLG model. Newborns can be placed along such a state in the `entry:` section, like along any other. If the state is left out, newborns are drawn from the matrix's stationary distribution at the steady state, and these shares are held fixed along the path. In a model with two steady states, each steady state uses its own shares, and the path uses those of the ending steady state.
- **Births that do not replace deaths, and steady population growth.** `mass` sets the mass of newborns each period. `growth` sets the factor by which the population grows each period, $1 + n$ for a growth rate $n$. With `growth`, the leaky matrix is written as it is, with no deflation by $1/(1+n)$, and the distribution is measured in units of a population that grows at that rate. The aggregate equations must then be written in the same units.

Not supported in this version:

- **Time-varying demographics.** A transition matrix that is both leaky *and* references model variables, or an `entry:` section that reads model variables (a fertility shock, a mortality path, a pandemic experiment), is rejected at parse time. Demographic *shocks* are planned for a later version, and so are newborn shares that move with the model variables along the path (for example, with the job-finding rate).
- **Endogenous bequests.** Newborn assets are given as fixed shares on the asset grid. Newborns who inherit the assets that the dying generation leaves, at an equilibrium bequest level, are planned for a later version.
- **Dynastic inheritance.** Newborns draw their exogenous states from given shares; they cannot inherit a parent's productivity state (or any other exogenous state).

We plan to extend Helix in these directions in a later version.

---

## 6. The steady state: a life cycle in numbers

The solved steady state shows the lifecycle mechanics working:

- **The young hold nothing.** Mean assets at the start of age 1 are exactly zero (newborns, no bequests), and the young save almost nothing: mean asset holdings for the cohort entering age 2 are just 0.0055. This is the borrowing constraint at work: young households face a *rising* income profile ($\eta_1 = 0.6$ against $\eta_2 = 1.4$), would prefer to borrow against their future earnings, and cannot. The constraint OLG-2 binds on nearly the whole young generation.
- **The middle-aged do the economy's saving.** Mean assets entering age 3 are 0.108, twenty times the young's saving. They are accumulated in the one period that combines peak earnings with the certainty that earnings stop next period.
- **The retired consume everything.** Their chosen $a$ is zero at every point of the state space, exactly as the zero continuation value dictates.

Wealth rises over the working life and is consumed in retirement (the lifecycle hump), and the *entire* capital stock of this economy, $K = 0.038$, is retirement saving held mostly by the middle-aged.
The per-generation interest rate that clears this market is $r = 1.458$. Annualized over a twenty-year period, this is $(1 + r)^{1/20} - 1 = 4.6\%$ per year, with a capital-output ratio of about 2.9 in annual terms.

One more property of the solved transition is worth noting.
Along the TFP-shock transition, $Mret_t$ stays at $1/3$ (it moves by less than $10^{-7}$). The age *distribution* does not move, because the aging matrix is static: aging does not respond to productivity.
What moves is the wealth *within* each age group.
For the distribution across a dimension to move over the cycle, the dimension's transition matrix must depend on the state of the economy. 
The labor-search model is an example.

---

## 7. Solving the model

### 7.1 The steps of the solve

The stages are the same as in the Krusell-Smith model:

- **Model setup.** 15 equations in 15 unknowns, plus the exogenous $Z$. The household block has three dimensions: assets (100 grid points), productivity (5 states), and age (3 states). That makes 1,500 states in all.
- **Initial steady state.** Helix reduces the system before it searches, and the Monitor reports the size of the system that remains.
- **Jacobian.** The same reduction applies: the Jacobian is computed for a system with fewer unknowns per period, and the Monitor reports its size.

### 7.2 The results

The shock is a 1% rise in technology, as in Krusell-Smith.
In the **Paths** view, output rises by 1% on impact, and by a little more in the next period, once the extra saving has become capital.
$Mret$ does not move, as §6 explains.
The paths of $C_W$ and $C_R$ show the response of the consumption of workers and of retirees.
Under **Steady state**, in the **Distribution** view, choose `j` under **Split by** to draw the asset distribution of each age group separately.

---

**Next:** [the labor-search model](../labor-search-hank/LaborSearch-Tutorial.md) adds an employment dimension to the one-asset HANK whose transition matrix is built from *model variables*: the job-finding and separation rates. It is the example that makes precise what "exogenous" means in an exogenous dimension.
