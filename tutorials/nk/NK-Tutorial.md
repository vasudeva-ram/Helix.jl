# The Nonlinear RANK Model

**Files:** [`NK-Tutorial.yaml`](NK-Tutorial.yaml) (fully parameterized), [`NK-Tutorial-Calibration.yaml`](NK-Tutorial-Calibration.yaml) (calibrated)

**Associated Model:** [One-asset HANK](../one-asset-hank/OneAssetHANK-Tutorial.md), the same model with heterogeneous households.

---

## 1. What this example teaches

This is the second representative-agent example.
It presents a nonlinear New Keynesian (NK) economy: sticky prices, a central bank, and a monetary policy shock.

While the economics of a New Keynesian model are very different from that of the RBC model, from *Helix's* perspective, there is almost nothing new in this model file.
The YAML has the same sections as the [RBC tutorial](../rbc/RBC-Tutorial.md), the equations are written the same way, and the solution settings are similar.
There are two more agents, a central bank and a government, and they are written in the same way as the household and the firm.
So if you've worked through the RBC tutorial, this file should be very straightforward to read.

This is a good place, therefore, to introduce a steady-state feature that NK models happen to need: **tall steady-state systems** (i.e., more equations than unknowns in the steady state).
You may pin more steady-state values than strictly necessary, as long as the pinned values agree with the model.
This is detailed in §5.

### 1.1 From real to nominal

Before deriving equations, it is worth being clear about what makes the New Keynesian model different from the RBC model.

In the RBC model there was no money.
Every price — the wage $w$, the rental rate $r_K$ — was measured in units of goods.
Only *relative* prices mattered, which is why that class of models is called "Real" Business Cycles.

The New Keynesian model introduces **nominal prices**: prices quoted in money.
On its own, that changes nothing.
If firms could costlessly adjust their prices at every instant, the price *level* would be a veil: doubling all nominal prices and wages would leave every real quantity unchanged.
Economists call this the classical dichotomy.

The New Keynesian assumption is that adjusting prices is costly, so firms change them gradually.
Prices are *sticky*.
Stickiness breaks the dichotomy, and suddenly the economy behaves quite differently from what an RBC model would predict.
Two nominal objects are of particular interest to a New Keynesian economy:

- **inflation** $\pi_t$, the rate at which the price level grows, and
- the **nominal interest rate** $i_t$, which the central bank sets.

Because prices adjust slowly, when the central bank moves the nominal rate, the *real* interest rate $r_t$ moves with it for a while.
This gives monetary policy real (if temporary) effects, which is why the New Keynesian model is a good tool to investigate the role of monetary policy in macroeconomic stabilization. 
Accordingly, the "shock" to the economy in this example is a monetary one rather than a technology one.

The cast of the model changes to accommodate these new elements.
There is no capital: households save in government bonds $B$.
Firms are monopolistic competitors. They must have some price-setting power; otherwise, "firms change prices slowly" would not be a meaningful statement.
Price-setting power means profits, and profits have to go _somewhere_: in this version of the NK model, they are just paid back to the representative household as a lump-sum dividend $D$.
(A later tutorial pair will instead let households own the firms through equity; but here, dividends are simply handed over.)
Finally, two policy institutions appear: a government that supplies bonds for households to save in, and a central bank that sets monetary policy.

---

## 2. Model Equations

The model has a household sector, a firm sector, a government, and a central bank.
Households consume $C$, supply labor $L_S$ (this time as a choice, not as a normalization), and save in bonds $B$.
Firms hire labor $L_D$ to produce output $Y$, set prices subject to an adjustment cost, and pay their profits out as dividends $D$.
The government keeps the bond supply fixed and levies taxes to pay the interest on it.
The central bank sets the nominal interest rate.
We study the effects of a sudden cut in the nominal interest rate.

### 2.1 The Household Sector

We introduced the New Keynesian model in Section 1.1 saying that it takes nominal prices seriously.
And so we present the Household's problem in nominal terms initially.
The household saves in government bonds, a *nominal* asset: the household buys $\tilde{B}_t$ dollars worth of bonds in period $t$, and those dollars pay the nominal interest rate $i_t$ (the rate set at time $t$) in period $t+1$.
Written in dollars, the budget constraint reads:

$$
P_t\, C_t + \tilde{B}_t = (1+i_{t-1})\,\tilde{B}_{t-1} + \tilde w_t\, L_{S,t} + \tilde D_t - \tilde{Tax}_t
$$

The household buys consumption at the price level $P_t$; earns wage income, receives the dividend from the firms (more on this below, when we tackle the production side), and pays a lump-sum tax; and carries its bonds between periods at the nominal rate.

Dollars are not a convenient unit to solve a model in.
Divide the constraint through by $P_t$ and define: $B_t = \tilde{B}_t / P_t$ as real bond holdings; $w_t = \tilde{w}_t/P_t$ as the real wage rate; $D_t = \tilde{D}_t/P_t$ for real dividends; $Tax_t = \tilde{Tax}_t/P_t$ as the real tax bill; and use $1 + \pi_t = P_t / P_{t-1}$.
The budget constraint now reads:

$$
C_t + B_t = \underbrace{\frac{1+i_{t-1}}{1+\pi_t}}_{\;=\;1+r_t}\,B_{t-1} + w_t\, L_{S,t} + D_t - Tax_t
$$

The object multiplying $B_{t-1}$ is the *real return* the household's savings end up earning, which we will define as $1+r_t$:

$$
\begin{equation}
1 + r_t = \frac{1 + i_{t-1}}{1 + \pi_t} \tag{NK-6}
\end{equation}
$$

This, by the way, is the **Fisher equation**, and it defines the *real* return on a nominal bond.
Note the timing inside it: the dollars were carried out of period $t-1$ at the nominal rate $i_{t-1}$ set at that time, and what those dollars are worth today depends on how much prices rose in the meantime — hence $i_{t-1}$ and $\pi_t$ in the same equation.

We derived the Fisher equation from the household's budget constraint, but in the model file we place it with the central bank (§2.3).
This placement is a way of telling the model's story, not a requirement.
Helix does not mind which agent holds a definition, because definitions are shared by the whole model.
The Fisher equation is the link between the nominal rate that the central bank sets and the real rate that households earn, so we keep it next to the central bank's interest-rate rule.

With $r_t$ defined, the budget constraint is back in units of goods:

$$
\begin{equation}
C_t + B_{t} = (1 + r_t)\,B_{t-1} + w_t \,L_{S,t} + D_t - Tax_t \quad(\text{multiplier } \lambda_t) \tag{NK-1}
\end{equation}
$$

From here on, the model never uses the price level $P_t$ — changes in the prices are tracked directly as inflation.

The household chooses consumption, labor, and bond holdings to solve, in recursive (Bellman) form:

$$
V_t(B_{t-1}) \;=\; \max_{C_t,\;B_t,\;L_{S,t}} \;\; u(C_t, L_{S,t}) + \beta\, \mathbb{E}_t\big[V_{t+1}(B_{t})\big]
$$

subject to the budget constraint NK-1, with utility separable in consumption and labor:

$$
u(C, L_S) = \frac{C^{1-\gamma}}{1-\gamma} - \omega\,\frac{L_S^{1+\nu}}{1+\nu}.
$$

Compared to the RBC household, the asset changed (bonds instead of capital) and labor became a genuine choice with a disutility term.
The structure of the problem — one constraint, one multiplier, one envelope condition — is unchanged.

The first-order and envelope conditions are:

$$
\begin{align}
\text{FOC w.r.t. } C: &\quad \lambda_t = C_t^{-\gamma} \tag{NK-2} \\
\text{FOC w.r.t. } B: &\quad \beta\, \mathbb{E}_t\big[V_{B,t+1}\big] = \lambda_t \tag{NK-3}\\
\text{FOC w.r.t. } L_S: &\quad \omega\, L_{S,t}^{\nu} = \lambda_t\, w_t \tag{NK-4} \\
\text{Envelope w.r.t. }B_{t-1}: &\quad V_{B,t} = \lambda_t\,(1 + r_t) \tag{NK-5}
\end{align}
$$

The labor FOC (NK-4) says: supply hours until the marginal disutility of one more hour equals its marginal value, the wage converted into utility by $\lambda_t$.
In the RBC tutorial this equation was occupied by the normalization $L_S = 1$; later, when we cast this NK model in a heterogeneous agent framework, the same replacement will happen *inside the household block*.

### 2.2 The Firm Sector

This is where the model differs most visibly from RBC, so we will proceed slowly.

The RBC firm was a price taker.
A New Keynesian firm sets its own price, and for that it needs some market power: a price *taker* who raises its price sells nothing.
The standard construction gives the firm sector two layers:

- a continuum of **intermediate firms**, indexed by $j$, each the only producer of its own *variety* of the good, and
- one competitive **final-good firm**, which bundles the varieties into the single good that households actually consume.

Each intermediate firm has a monopoly on its variety, which is the source of its price-setting power.
The final-good firm is a bookkeeping device: it is an elegant way to describe how a continuum of varieties produces one output $Y$, one price level $P$, with one demand curve per variety.
We outline the two layers in turn.

#### The final-good firm

The final-good firm buys quantities $y_{jt}$ of every variety at prices $P_{jt}$ and bundles them with a CES technology:

$$
Y_t = \left(\int_0^1 y_{jt}^{\frac{\varepsilon-1}{\varepsilon}}\, dj\right)^{\frac{\varepsilon}{\varepsilon-1}},
$$

where $\varepsilon > 1$ is the elasticity of substitution between varieties.
It behaves competitively, choosing the $y_{jt}$ to maximize its profit:

$$
\max_{y_{jt}} \quad P_t\, Y_t - \int_0^1 P_{jt}\, y_{jt}\, dj.
$$

The first-order condition for each variety gives the **demand curve** that intermediate firm $j$ faces:

$$
y_{jt} = \left(\frac{P_{jt}}{P_t}\right)^{-\varepsilon} Y_t,
$$

and zero profits pin down the price level as $P_t = \left(\int_0^1 P_{jt}^{1-\varepsilon}\,dj\right)^{\frac{1}{1-\varepsilon}}$.

What the above equations tell us is that each intermediate firm faces a downward-sloping demand curve with elasticity $\varepsilon$: if a firm raises its price above the price level, it sells *less*, but not *nothing* (as in the RBC price-taker's case).

#### The intermediate firm

This is where most of the New Keynesian action takes place.
The key New Keynesian friction is that changing a price costs real resources. 
This is embodied through a quadratic adjustment cost, the Rotemberg cost function, that firms have to pay when the price they set in period $t$ differs from the price set in period $t-1$.
This makes the firm's problem dynamic: the price it posts today determines the adjustment cost it will face tomorrow.

Accordingly, we write the problem in recursive (Bellman) form, as we do for every dynamic problem in these tutorials, because the form helps us clearly identify the states, choices, and envelope conditions facing the agent.
The $j^{th}$ firm's problem can be defined as:

$$
J_t(P_{j,t-1}) \;=\; \max_{P_{jt},\;\ell_{jt}} \;\; d_{jt} \;+\; \mathbb{E}_t\left[\frac{J_{t+1}(P_{jt})}{1+r_{t+1}}\right]
$$

where $d_{jt}$ are the firm's dividends, defined as

$$
d_{jt} \;=\; \frac{P_{jt}}{P_t}\, y_{jt} \;-\; w_t\, \ell_{jt} \;-\; \underbrace{\frac{\mu_P}{\mu_P-1}\,\frac{1}{2\kappa}\,\left[\log\!\left(\frac{P_{jt}}{P_{j,t-1}}\right)\right]^2 Y_t}_{\Psi_{jt}\;\text{(the Rotemberg cost)}}
$$


where $y_{jt} \;=\; \left(\frac{P_{jt}}{P_t}\right)^{-\varepsilon} Y_t$ is given by the firm's demand curve. Maximization is subject to the constraint of the production function, which we assume is linear in the firm's labor $\ell_{jt}$:

$$
y_{jt} \;=\; Z_t\, \ell_{jt} \qquad (\text{multiplier } mc_{jt}).
$$

We will also assume that productivity is constant at $Z = 1$ (the shock in this model will be monetary, not technological).
There is no capital in the production function, so there is no rental market and no $\tilde{K}$.


The firm's state is its own past price $P_{j,t-1}$.
Its controls are today's price $P_{jt}$ and its labor input $\ell_{jt}$.
Its flow payoff is the dividend $d_{jt}$, and future payoffs are discounted at the real interest rate.

One note on the adjustment cost $\Psi_{jt}$: the adjustment cost is defined in terms of final output $Y_t$ so that it stays in proportion as the economy grows; additionally, we've chosen its coefficient such that the Phillips-curve slope (which we will derive later) will come out to be exactly $\kappa$.

We name the production constraint's multiplier $mc_{jt}$ deliberately.
It is the shadow cost to the firm of one more unit of demanded output — its real **marginal cost** — playing the same role for the firm that $\lambda_t$, the shadow value of income, plays for the household.

The first-order and envelope conditions follow, written for firm $j$ exactly as the maximization produces them.
(To keep the expressions compact we use $\varepsilon = \mu_P/(\mu_P-1)$ for the coefficient the adjustment-cost derivatives carry.)

$$
\begin{align*}
\text{FOC w.r.t. } \ell_{j}: &\quad w_t = mc_{jt}\, Z_t \\
\text{FOC w.r.t. } P_{j}: &\quad (1-\varepsilon)\left(\frac{P_{jt}}{P_t}\right)^{-\varepsilon}\frac{Y_t}{P_t} \;+\; \varepsilon\, mc_{jt}\left(\frac{P_{jt}}{P_t}\right)^{-\varepsilon-1}\frac{Y_t}{P_t} \;-\; \frac{\varepsilon}{\kappa}\,\log\!\left(\frac{P_{jt}}{P_{j,t-1}}\right)\frac{Y_t}{P_{jt}} \;+\; \mathbb{E}_t\left[\frac{J_{P,t+1}}{1+r_{t+1}}\right] \;=\; 0 \\
\text{Envelope w.r.t. } P_{j,t-1}: &\quad J_{P,t} \;=\; \frac{\varepsilon}{\kappa}\,\log\!\left(\frac{P_{jt}}{P_{j,t-1}}\right)\frac{Y_t}{P_{j,t-1}}
\end{align*}
$$

$J_P$ is the derivative of the firm's value function with respect to its own lagged price — the same envelope-derivative convention as the household's $V_B$.

These conditions hold for every firm $j$.
We now evaluate them at the **symmetric equilibrium**.
Every $j^{th}$ firm faces the same problem — the same technology, the same wage, the same demand curve, and the same inherited price — so every firm makes the same choices, and the index $j$ stops carrying any information:

- every firm sets the same price, $P_{jt} = P_t$;
- every firm chooses the same level of labor, $\ell_{jt} = L_{D,t}$, and so has the same marginal cost, $mc_{jt} = mc_t$;
- and the growth of every firm's price is the growth of the price level — which is inflation: $\log(P_{jt}/P_{j,t-1}) = \log(P_t/P_{t-1}) = \log(1+\pi_t)$.

At the symmetric point the demand-curve ratios $P_{jt}/P_t$ all equal 1.
The FOC and envelope condition w.r.t. $P$ then become:

$$
\begin{align*}
\text{FOC w.r.t. } P: &\quad \varepsilon\left(mc_t - \frac{1}{\mu_P}\right) \;-\; \frac{\varepsilon}{\kappa}\,\log(1+\pi_t) \;+\; \frac{P_t}{Y_t}\,\mathbb{E}_t\left[\frac{J_{P,t+1}}{1+r_{t+1}}\right] \;=\; 0 \\
\text{Envelope:} &\quad J_{P,t} \;=\; \frac{\varepsilon}{\kappa}\,\log(1+\pi_t)\,\frac{Y_t}{P_{t-1}}
\end{align*}
$$

Shifting the envelope condition one period forward, $J_{P,t+1} = \frac{\varepsilon}{\kappa}\,\log(1+\pi_{t+1})\,\frac{Y_{t+1}}{P_t}$, substituting it into the price FOC, and multiplying through by $\kappa/\varepsilon$, we get the **New Keynesian Phillips curve**:

$$
\begin{equation}
\log(1+\pi_t) \;=\; \kappa\left(mc_t - \frac{1}{\mu_P}\right) \;+\; \mathbb{E}_t\left[\frac{Y_{t+1}}{Y_t}\,\frac{\log(1+\pi_{t+1})}{1 + r_{t+1}}\right] \tag{NK-9}
\end{equation}
$$

The NKPC tells us that inflation today is high when marginal cost is above its flexible-price level $1/\mu_P$, and when firms expect inflation tomorrow (adjusting a little now saves adjustment cost later).
The parameter $\kappa$ controls how strongly marginal-cost pressure passes into inflation — the slope of the Phillips curve.


> **Helix note — the FOCs, or the combined equation?**
> For the household we entered the FOCs and the envelope condition as separate equations and let Helix do the combining.
> In general, that is always acceptable.
> In this particular model, though, the price FOC and the envelope condition involve the price *level* $P_t$.
> The price level is not a stationary variable which "returns to its steady state", and so its beginning and ending values would have to be pinned down by a different mechanism in the model.
> To avoid _choosing_ a price level for the future, the convention in New Keynesian macroeconomics is to deal only with _inflation_ — the _change_ in the price level — rather than the price level itself.
> So for the firm we perform the one substitution ourselves and enter the Phillips curve (NK-9) as a single equation containing the inflation variable.
> It is the same motivation as in the household's deflation step in §2.1: the price level $P_t$ never enters the model's equation list; only inflation does.

> **Economics aside — Rotemberg and Calvo pricing.**
> There are two standard ways to make prices sticky.
> In the [Rotemberg (1982)](/reference/the-literature#rotemberg1982) model, which we use here, every firm may change its price in every period, but it pays a quadratic adjustment cost when it does.
> In the [Calvo (1983)](/reference/the-literature#calvo1983) model, there is no adjustment cost. Instead, in each period, a firm may reset its price only with a fixed probability, and the other firms keep the price they set before.
> Around a steady state with zero inflation, the two models produce the same Phillips curve to first order: for every Calvo reset probability, there is a Rotemberg adjustment cost that gives the same slope $\kappa$.
> Away from that steady state, the two models differ.
> Under Calvo pricing, firms that last reset their prices at different dates charge different prices, so the model must keep track of the distribution of prices across firms.
> Under Rotemberg pricing, every firm sets the same price, and the firm sector reduces to the few aggregate equations below.
> A heterogeneous-agent model already carries a distribution of households, and a distribution of prices on top of it adds considerable complexity. This is why much of the heterogeneous-agent literature uses Rotemberg pricing.
> It is also why we use it here: the [one-asset HANK](../one-asset-hank/OneAssetHANK-Tutorial.md) model replaces the household of this model with a distribution of households, and keeps this firm unchanged.
> Solution methods that rely on first-order approximations around the zero-inflation steady state will deliver identical results for the two models.
> However, Helix also offers full nonlinear solutions, and there the two are different models.


#### The firm equations of the model

In symmetric equilibrium the index $j$ disappears — every firm produces the same quantity at the same price, as explained above — and the firm sector reduces to five **aggregate** statements.
We write each as its own equation, with its own variable:

$$
\begin{align}
\text{Production function (the constraint):} &\quad Y_t = Z_t\, L_{D,t} \tag{NK-7} \\
\text{Labor FOC:} &\quad w_t = mc_t\, Z_t \tag{NK-8} \\
\text{Price-setting FOC (NKPC):} &\quad \text{NK-9 above} \nonumber \\
\text{Dividends:} &\quad D_t = Y_t - w_t L_{D,t} - \Psi_t \tag{NK-10} \\
\text{Price-adjustment cost:} &\quad \Psi_t = \frac{\mu_P}{\mu_P-1}\,\frac{1}{2\kappa}\,\left[\log(1+\pi_t)\right]^2 Y_t \tag{NK-A1}
\end{align}
$$

Dividends are what remains of revenue after the wage bill and the resources spent on price adjustment; as described in §2.1, they are paid to the household as a lump-sum (NK-1).

### 2.3 Monetary and fiscal policy

The central bank sets the nominal interest rate as a function of inflation — a **Taylor rule**:

$$
\begin{equation}
i_t = r_{ss} + \phi\,\pi_t + \varepsilon_{m,t} \tag{NK-11}
\end{equation}
$$

The intercept $r_{ss}$ is the steady-state real rate (more on it in §5), $\phi > 1$ is the strength of the response — inflation above target is met with a more-than-one-for-one rate increase (the Taylor principle) — and $\varepsilon_{m,t}$ is the monetary policy shock.

The nominal rate is what the central bank controls, but the real rate $r_t$ is what households respond to.
The two are linked by the Fisher definition from §2.1 (NK-6), and the one-period lag inside it is the transmission channel of monetary policy: a rate cut at $t=1$ lowers the real return households earn at $t=2$, and consumption demand responds today through the Euler equation.

The government keeps the real bond supply fixed at $\bar{B}_g$ and levies a lump-sum tax each period to pay the interest:

$$
\begin{equation}
Tax_t = r_t\, \bar{B}_g \tag{NK-12}
\end{equation}
$$

### 2.4 Market Clearing

As always in these tutorials, each market gets a supply variable, a demand variable, and a clearing equation.

The labor market clears through the wage $w$:

$$
\begin{gather}
L_{D,t} = L_{S,t} \tag{NK-13}
\end{gather}
$$

The bond market: household bond demand must absorb the government's fixed supply.

$$
\begin{gather}
B_t = \bar{B}_g \tag{NK-14}
\end{gather}
$$

The clearing variable of the bond market is output, $Y$, and this is a matter of simple bookkeeping.
Each agent's equations determine that agent's own variables (§3 lists them all).
What remains are the two market-clearing conditions, NK-13 and NK-14, and two variables that no agent's equation determines: the wage $w$ and output $Y$.
The wage is the labor market's price, so it clears the labor market.
The only variable left is $Y$, so $Y$ is the bond market's clearing variable.

> **Economics aside — Walras' law, again.**
> The goods market is not given its own equation, for the same reason as in the RBC model: combining the household budget constraint (NK-1) with the dividend equation (NK-10), the government budget (NK-12), and the two clearing conditions yields $Y_t = C_t + \Psi_t$ automatically — output is consumed, except for the resources spent on price adjustment.
> Adding it as a separate equation would over-determine the system.

### 2.5 The shock

The monetary shock follows an AR(1) around zero:

$$
\varepsilon_{m,t} = \rho_m\, \varepsilon_{m,t-1} + \epsilon_t, \qquad \rho_m = 0.61 \tag{NK-X1}
$$

We study a one-time impulse of $-0.0025$ at $t=1$: the central bank cuts the nominal rate by 25 basis points below what the rule prescribes, and the deviation decays at rate $0.61$.
This is an *expansionary* monetary policy shock: output, inflation, and the wage all rise on impact, and the economy returns to steady state as the shock dies out.

---

## 3. Accounting: the model is square

The counting discipline from the RBC tutorial carries over unchanged.
There are 15 endogenous variables and 15 equations.
As in the RBC tutorial, the rows are grouped by agent, and the last column names the part of the model file where each equation goes:

| Agent | Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|---|
|Household|$C$|Choice|NK-2|FOC|`policies`|
|Household|$B$|Choice|NK-3|FOC|`policies`|
|Household|$L_S$|Choice|NK-4|FOC|`policies`|
|Household|$\lambda$|Lagrangian mult.|NK-1|Constraint|`constraints`|
|Household|$V_B$|State envelope|NK-5|Envelope|`state_spec`|
|Firm|$L_D$|Choice|NK-8|FOC|`policies`|
|Firm|$\pi$|Choice + State Env.|NK-9|FOC + Envelope|`policies`|
|Firm|$mc$|Lagrangian mult.|NK-7|Constraint|`constraints`|
|Firm|$D$|Definition|NK-10|Definition|`definitions`|
|Firm|$\Psi$|Definition|NK-A1|Definition|`definitions`|
|Central bank|$i$|Choice|NK-11|Decision rule|`policies`|
|Central bank|$r$|Definition|NK-6|Definition (Fisher)|`definitions`|
|Government|$Tax$|Choice|NK-12|Decision rule|`policies`|
|Market|$w$|Price|NK-13|Market Clearing|`markets`|
|Market|$Y$|Quantity (general equilibrium)|NK-14|Market Clearing|`markets`|

The goods market has no row: Walras' law takes care of it (§2.4).

A few rows deserve a comment; together, they clarify how the bookkeeping works.

First, compare with the RBC table: the household's labor row was a decision rule there, and is an FOC here.

Second, the firm's rows follow its problem in §2.2.
Labor demand $L_D$ comes with its first-order condition (NK-8), and marginal cost $mc$ is the multiplier on the production constraint (NK-7), in the same way that $\lambda$ is the multiplier on the household's budget constraint.
Inflation $\pi$ comes with the Phillips curve, which combines the FOC and the envelope condition for the firm's price (see the Helix note in §2.2).

Third, the Taylor rule and Tax rows.
The central bank and the fiscal authority (the government) are agents.
They do not optimize (in this model), but they follow stated rules of behavior.
These are decision rules, like labor supply in the RBC model (RBC-4) and hours in the Krusell-Smith model (KS-6): the agent does not optimize, but the rule is its policy nonetheless, and it plays the role that an FOC plays for an agent who optimizes.
The rules belong to the instrument the agent controls: $i$ for the central bank's Taylor rule, and $Tax$ for the fiscal authority's budget-balancing rule.
In the model file, each of them has its own agent block, and its rule sits under `policies`, the same list that holds the household's first-order conditions.
(In models where these agents *do* optimize, these rows become first-order conditions, and nothing else in the framework changes.)

Fourth, the $Y$ row.
Typically, we associate market clearing conditions with a *price variable*, not a quantity like $Y$.
By that logic, the real interest rate $r$ should have been the bond market's clearing variable, as the price that clears both sides of the market.
However, in the NK model, the real interest rate $r$ is a definition determined by the two nominal variables: inflation $\pi$ and the nominal interest rate $i$.
And each of these is the behavior of *other* agents (namely firms and the central bank respectively).
So, as §2.4 showed, once the agents' equations and the labor market have done their work, the only variable left is $Y$, and it pairs with the bond market.

The counting guarantees that equations match up one-for-one; *which* variable you pair with *which* equation, however, is a convention rather than a theorem.
As the model builder, you are free to pair them and organize them in any way that helps tell the story of your model better.
This is what economists mean when they say a variable is "determined in general equilibrium".
The table's job is bookkeeping, not causality: 15 variables, 15 equations, each used once.
It also provides a clean way to think about the model — with a well-written Bellman equation, it is easy to link your equations to variables and identify gaps in your system of equations.

---

## 4. The YAML

The RBC tutorial's [§4](../rbc/RBC-Tutorial.md#4-the-yaml) walks through every section of a Helix model file, and all of it applies here unchanged.
Open [`NK-Tutorial.yaml`](NK-Tutorial.yaml) and you will find the same anatomy: `agents`, `markets`, `calibration`, `exogenous_vars`, `solution`.
There are four agents this time — the household, the firm, the central bank and the government — and two markets, labor and bonds.
The central bank and the government have no states and no constraints, so each of their blocks holds a single entry under `policies`, and the central bank's block also holds the Fisher definition (§2.1).

A few small things are still worth pointing at:

- **The shock enters an equation.** In the RBC model the exogenous path *was* a model quantity ($Z_t$, technology). Here the exogenous path $\varepsilon_{m,t}$ is a disturbance term inside the Taylor rule (NK-11). To Helix these are the same thing: an exogenous variable with a `path`, referenced by name in the equations.
- **The parameter `r_ss`.** The Taylor rule's intercept is the steady-state real interest rate, and we supply it as the parameter `r_ss`, with the value 0.005. But β is *also* a number in this file, and the Euler equation ties the two together: in steady state, $\beta(1+r) = 1$. So `r_ss` and `β` are really one fact written in two places, and the two numbers must agree. Keep this fragility in mind for one section — §5 shows how to resolve it in Helix in a clean way.
- **Bounded guesses for rates.** The guesses for `π` and `i` carry bounds like `(-0.5, 0.5)` — rates are naturally bounded quantities, and telling the solver so keeps it out of nonsense regions (e.g. $\pi \le -1$, where $\log(1+\pi)$ is undefined).

The steady state of the parameterized file has closed forms, so you can verify Helix against your own algebra: $\pi = 0$, $\Psi = 0$, $r = i = 1/\beta - 1 = 0.005$, $mc = 1/\mu_P$, $w = Z/\mu_P = 1/1.2$, $Y = C = L_S = 1$, $D = 1/6$, $B = \bar{B}_g = 5.6$.
Helix reproduces all of them to machine precision.

---

## 5. Calibration with `STEADY()`

The [Krusell-Smith tutorial](../krusell_smith/KrusellSmith-Tutorial.md#5-calibration-with-steady) introduced the mechanism: declare a parameter `STEADY()`, move its target into `fixed:`, give the parameter a guess, and Helix searches for the parameter value that delivers the target.
[`NK-Tutorial-Calibration.yaml`](NK-Tutorial-Calibration.yaml) applies it twice, and adds one new element.

### 5.1 Two parameters, two targets

We calibrate:

- **β** so that the steady-state real rate equals the Taylor-rule intercept: $r = r_{ss} = 0.005$, and
- **ω** (the labor disutility weight) so that steady-state output is $Y = 1$.

```yaml
calibration:
  parameters:
    - param: "β"
      value: "STEADY()"
    - param: "ω"
      value: "STEADY()"
    # …
  steady_states:
    initial:
      fixed:
        # …
        r: "r_ss"         # target, delivered by β
        Y: 1.0            # target, delivered by ω
      guesses:
        β: 0.99, [0.9, 1.0)
        ω: 0.8, (0.0, 2.0)
```

Note the first target.
A `fixed:` entry does not have to be a literal number; it may reference a parameter.
Writing `r: "r_ss"` fixes the steady-state real rate to the same parameter the Taylor rule uses as its intercept (NK-11).
This resolves the fragility flagged in §4: the desired steady-state real rate is now written in exactly one place, the parameter `r_ss`, and β adjusts to agree with it.

Several `STEADY()` parameters at once are fine.
It is natural to think of them as pairs — β *for* the interest rate, ω *for* output — and the pairing is good intuition for choosing targets.
But be aware that Helix does not solve them pairwise; it searches for all `STEADY()` parameters *jointly* against the whole `fixed:` set, because in general every parameter moves every target.
In this model the calibration recovers exactly the closed forms you would derive by hand: $\beta = 1/1.005$ and $\omega = 1/1.2$ (the run reproduces both to about twelve decimal places).
In the one-asset HANK, the same two targets have no closed forms at all — the same YAML pattern will carry over, and the value of this machinery will become clear.

### 5.2 Tall steady-state systems: you may over-pin, if you are consistent

The `fixed:` block of this file contains one more line, and this introduces a new element:

```yaml
      fixed:
        ε_m: 0.0
        r: "r_ss"         # calibration target: the real rate equals the Taylor-rule intercept (delivered by β)
        Y: 1.0            # calibration target: output normalized to 1 (delivered by ω)
        π: 0.0            # POLICY CHOICE: the central bank's steady-state inflation rate.
```

Let us count the available degrees of freedom.
The model has 15 equations.
Pinning $r$, $Y$, and $\pi$ removes three unknowns; marking β and ω as `STEADY()` adds two unknowns back.
That leaves 14 unknowns facing 15 equations: the steady-state system is **tall**, with more equations than unknowns.

However, this is not a problem for Helix, nor does it imply incorrect economics.
Steady-state inflation is a *policy choice* of the central bank, and fixing it as a steady state value is the correct modeling choice.
And it is safe, because the pin is *consistent* with the model: with $r$ pinned to the Taylor rule's own intercept `r_ss`, the Taylor rule and the Fisher equation force $\pi = 0$ anyway.
Our extra pin adds no new information, which means that one equation in the tall system is now redundant.

Helix handles this by setting one equation aside.
It chooses the equation from the numbers at its starting point: it keeps the equations that add the most to the others, and it sets aside the one that adds the least.
It tells you which equation it set aside:

```
┌ Info: Equations set aside from the reduction (over-pinned fixed:)
│ Over-pinned `fixed:` — 1 equation(s) [11] set aside before the reduction (14 equations vs 14
│ unknowns). The steady state must still satisfy them: Helix checks them at the point the search
│ finds, and if they do not hold, it searches again with every equation.
└ info code: HX-SS-TALL-DROP
```

Here Helix set aside equation 11 in its list, the Taylor rule.
With $\pi$ pinned and $r$ fixed to the rule's own intercept, the Taylor rule carries no independent information.
(Setting aside the Fisher equation instead would have been equally valid.)
Helix then solves the remaining square system normally.
At the point it finds, it checks the equation it set aside.
Here the Taylor rule holds, so this point is the steady state.

One note on the check.
If a set-aside equation does not hold at that point, or if the first search does not converge, Helix searches again with every equation.
This second search uses least squares (Levenberg–Marquardt), starts from where the first search stopped, and is announced with a message (HX-SS-TALL-RESOLVE).
If your pins are consistent with the model, the second search finds the steady state, and the answer is exact.
If they are not consistent, no steady state exists, and Helix reports that it was not found (§5.3).

The lesson is:

> The *model* (§3) must be square: that is a requirement of the economics.
> The *steady-state specification* may be "tall" (more equations than unknowns), as long as every pinned known value is mathematically consistent with the rest of the model.
> Helix sets the extra equations aside, solves the square system that remains, and checks the set-aside equations at the solution.
> If they do not hold, Helix searches again with every equation; if your pins contradict the model, no steady state exists, and Helix reports that it was not found.

### 5.3 What over-pinning does *not* mean

A tall system is over-*determined*, not under-determined.
The extra pin does not "free up" an equation you can spend on another target.

Suppose you reason: "π is pinned, so one equation is redundant anyway — surely I can keep the pin `r: "r_ss"` while making β a *number*, say `0.99`, instead of `STEADY()`."
Now the pins contradict the model: the Euler equation implies $r = 1/0.99 - 1 \approx 0.0101$, but the `fixed:` block imposes $r = r_{ss} = 0.005$.
No steady state satisfies both.
Helix cannot repair this, because it is not a numerical difficulty — the steady state your specification requires does not exist.
Here is what happens if you try.
This time Helix sets aside two equations, the envelope condition (NK-5) and the Taylor rule, and the search on the remaining system converges.
The check then finds that the envelope condition does not hold, so Helix searches again with every equation:

```
┌ Info: Searching again with every equation (over-pinned fixed:)
│ The equation(s) set aside from the initial reduction do not hold at the point the search
│ found: eq5 Vb = λ * (1 + r) (residual 5.1e-3). Searching again with every equation, by least
│ squares, from that point.
└ info code: HX-SS-TALL-RESOLVE
```

The second search cannot succeed either, and Helix stops with a warning:

```
┌ Warning: Initial steady state not found
│ ‖F‖ = 5.1e-3 after 1 iterations (tolerance 1.0e-8). The returned state is the best point the
│ search reached and is for diagnosis only — it does not represent a steady state.
│ warning code: HX-SS-NOCONV
└ full trace: …/NK-Tutorial-Calibration.helix.log
```

The economics explains why.
In a steady state, the Euler equation and the envelope condition (NK-3 and NK-5) together imply $\lambda\,\big(\beta(1+r) - 1\big) = 0$.
With $\beta(1+r) \neq 1$, the only way to satisfy this is $\lambda = 0$: a marginal utility of zero, which needs unlimited consumption.
So no point satisfies every equation.
The residual that remains, 5.1e-3, is about the gap between the two interest rates above, $0.0101 - 0.005$.
A second message then names the unknowns of the search (HX-SS-NOCONV-UNKNOWNS), and a third says that the solve has stopped (HX-SS-SOLVE-STOPPED).
Helix does not work further with the false steady state: the result is flagged as not converged, and the warning says that the returned point is for diagnosis only.

The rule of thumb:

- **Pin values the model is consistent with** (policy choices, normalizations, targets with a `STEADY()` parameter to deliver them) — tall is fine.
- **Never use a pin to overrule an equation.** If a pinned value and a parameter fight over the same equation, the fix is to free the parameter (`STEADY()`), not to add pins.

---

## 6. Solving the model

### 6.1 The steps of the solve

The stages on the **Monitor** are the ones described in the RBC tutorial.
For the fully parameterized file, `NK-Tutorial.yaml`:

- **Model setup.** 15 equations in 15 unknowns, and one exogenous variable, the monetary shock $\varepsilon_m$.
- **Initial steady state.** Helix reduces the system before it searches, and the Monitor reports the size of the system that remains.
- **Ending steady state.** The shock is temporary, so this is the initial steady state again.
- **Jacobian.** The same reduction applies: the Jacobian is computed for a system with fewer unknowns per period, and the Monitor reports its size.
- **Transition solve.** One linear solve, since the method is `perturbation`.

### 6.2 The results

The shock is the 25-basis-point cut described in §2.5.
In the **Paths** view, output, consumption, and hours rise on impact, by about 0.16%.
Inflation and the real wage rise too, while the real interest rate and dividends fall.
Every response is largest on impact and dies out with the shock.
These are the responses that §2.5 anticipated.

---

**Next:** the [one-asset HANK](../one-asset-hank/OneAssetHANK-Tutorial.md), the same economy with the representative household replaced by a distribution of heterogeneous households facing idiosyncratic income risk and a borrowing constraint.
The firm, the policy rules, the market-clearing conditions, the shock, and the calibration setup carry over with small changes. What changes is where $B$, $C$, and $L_S$ come from.
