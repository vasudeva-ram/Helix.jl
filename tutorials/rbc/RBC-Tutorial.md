# The RBC model

**Model File:** [`RBC-Tutorial.yaml`](RBC-Tutorial.yaml) 

**Associated Model:** [Krusell-Smith](../krusell_smith/KrusellSmith-Tutorial.md) — identical model with heterogeneous households.


---

## 1. What this example teaches

The purpose of this document is to introduce the use of Helix in solving DSGE models. 
We start with the Real Business Cycle (RBC) model because it is a very simple model, typically the first DSGE model students encounter in macroeconomics. 
Through this document, we demonstrate:

- how to **write a DSGE model** in Helix,
- how to **find steady states** of the model,
- how to **specify exogenous shocks** to the economy, and
- how to **solve the model** using different methods.

For those who have experience with Dynare: for representative-agent models like the RBC model, Helix will feel very familiar — you write down equations with lags and leads, define your parameters, and provide a steady state for the solver to find the solution. 
The main difference is how the model file is organized. 
Equations are grouped by the agent they are associated with, or with the market they clear. 
Thus there is no list of variables to declare up front. 
The other deviations are small and deliberate, and this tutorial brings them to your attention as they appear.

Beyond the mechanics, this document introduces the model-writing *habits* that Helix is built around:

- **Write the model as agents who interact in markets.** Each agent (in this model, a household and a firm) has a problem to solve, and the equations of the model come from those problems. Markets connect the agents. The model file is organized in the same way: one block per agent, and then one entry per market.
- **Write every equation explicitly, prior to substitution.** First-order conditions with their Lagrange multipliers, envelope conditions, and both sides of every market should all appear as separate equations, without substituting them into each other. This typically produces more equations than, say, the same model written for Dynare — but that is deliberate.
- **Let the Bellman form organize the problem.** Writing each agent's problem in recursive form tells you, mechanically, what the states are, what the controls are, which multiplier belongs to which constraint, and which envelope conditions exist. This inventory sets up the model, and all the equations can be organized based on it.
- **Make both sides of every market explicit.** Always give Helix the supply variable, a demand variable, and a market-clearing condition that produces a price (usually) — avoid substituting them into one another.

None of this costs anything computationally. 
Helix reduces the model before solving it, so the solver never sees the redundant variables. 
The explicit form makes the model clearer, and it is also the form that heterogeneous-agent models *require*: Helix builds the household's solver out of these pieces. 
Writing the representative-agent model this way makes the step from RBC to [Krusell-Smith](../krusell_smith/KrusellSmith-Tutorial.md) a small one.

---

## 2. Model Equations

The RBC model has two agents: a representative household and a representative firm. 
There is no government. 
Households derive utility from consumption $C$, supply $L_S$ hours of labor inelastically at the wage $w$, and save in capital $K$ directly, which they rent out to firms at the rental rate $r_K$ while bearing its depreciation $\delta$. 
The production side seeks to maximize profits, demanding labor $L_D$ and renting capital services $\tilde{K}$ from the households (at rates $w$ and $r_K$) to produce output $Y$. 
There are no nominal prices - no money, no inflation (hence the "Real" in "Real Business Cycles"). 
In this implementation, we study the effects of a sudden increase in productivity in the economy.

### 2.1 The Household Sector

A representative household chooses consumption and capital supply to solve, in recursive (Bellman) form:

$$
V_t(K_{t-1}) \;=\; \max_{C_t,\;K_{t}} \;\; u(C_t) + \beta\, \mathbb{E}_t\big[V_{t+1}(K_{t})\big]
$$

subject to the budget constraint

$$
\begin{equation}
C_t + K_{t} = (1 + r_{K,t} - δ)\,K_{t-1} + w_t \,L_{S,t} \quad(\text{multiplier } \lambda_t) \tag{RBC-1}
\end{equation}
$$

with CRRA utility $u(C) = \dfrac{C^{1-\gamma}}{1-\gamma}$ (log utility when $\gamma = 1$). 
Note that the household owns the capital stock: it earns the rental rate $r_K$ on the capital it supplies and bears the depreciation $\delta$, so the capital law of motion is folded into the budget constraint, and the effective return on saving is $r_K - \delta$. 
Labor is supplied inelastically; for convenience, we normalize labor supply to `1.0`.

> **Helix note — timing convention for capital.**
> Helix uses the *end-of-period stock* convention (similar to Dynare): $K_{t}$ is the capital stock chosen at the end of period $t$, so the stock that enters as a state variable in the household's problem in period $t$ is $K_{t-1}$.

The first-order and envelope conditions are:
$$
\begin{align}
\text{FOC w.r.t. } C: &\quad \lambda_t = C_t^{-\gamma} \tag{RBC-2} \\
\text{FOC w.r.t. } K: &\quad \beta\, \mathbb{E}_t\big[V_{K,t+1}\big] = \lambda_t \tag{RBC-3}\\
\text{Labor supply } L_S: &\quad L_{S,t} = 1 \tag{RBC-4} \\
\text{Envelope w.r.t. }K_{t-1}: &\quad V_{K,t} = \lambda_t\,(1 + r_{K,t} - \delta) \tag{RBC-5}
\end{align}
$$

> **Economics aside — the familiar Euler equation is in there.**
> Substitute the envelope condition forward one period into the FOC for
> capital: $C_t^{-\gamma} = \beta\,\mathbb{E}_t\big[(1+r_{K,t+1}-\delta)\,C_{t+1}^{-\gamma}\big]$ — the standard consumption Euler equation. 
> We could have written that single equation instead of three, and Helix would've still solved it perfectly without a problem. 
> We deliberately do not here, because we want to introduce the habit of explicitly writing out the model equation. 
> In heterogeneous-agent models, Helix relies on the user specifying the pieces (FOCs, constraints with named multipliers, envelope condition) separately to find the solution efficiently. 
> Even for our simple RBC model, this way costs nothing: Helix performs "model reduction" every time it solves a model, so all the redundant variables are substituted away before the solver starts, and the solver only works with a simplified version of the model.

> **Helix note — why $V_K$ and not $V$?**
> Helix never needs the *level* of the value function, only its derivative with respect to the endogenous state (here the capital stock), because that is what appears in first-order conditions. 
> The naming convention: `Vk` = derivative of the value function with respect to the state $K_{t-1}$, and `Vk(+1)` is the forward-shifted value which appears in the first-order conditions.

> **Helix note — the expectations operator.**
> The household does not know future technology, so its continuation value and its FOC for capital carry the expectation $\mathbb{E}_t$, taken over what is known in period $t$.
> The model file has no symbol for $\mathbb{E}_t$. A lead such as `Vk(+1)` stands for the expected value, $\mathbb{E}_t[V_{K,t+1}]$.
> With `method: perturbation` (§4.7), Helix computes the first-order solution of this model. To first order, uncertainty about the future does not change the household's decisions; only the expected path matters. This property is called *certainty equivalence*.
> With `method: perfect_foresight`, Helix solves for the path of the economy after a one-time shock that nobody expected. Once the shock has happened, the path is known, and the expectation is that path.

### 2.2 The firm

A representative firm rents capital services and hires labor every period in competitive markets, and produces output using Cobb-Douglas technology. 
Note that it does not have an intertemporal problem, so we do not represent this problem in recursive Bellman form. 
It also does not own the capital it uses — it rents capital *services* $\tilde{K}_t$ at the rental rate $r_{K,t}$, and depreciation is borne by the owner (the household, in RBC-1).

The firm maximizes its profits:

$$
\max_{\tilde{K}_t, L_{D,t}} \quad Z_t\, \tilde{K}_t^{\alpha} {L}_{D,t}^{1-\alpha} - w_t\,L_{D,t} - r_{K,t} \,\tilde{K}_t
$$

Profit maximization gives the two factor demands:
$$
\begin{align}
\text{FOC w.r.t. } \tilde{K}: &\quad r_{K,t} = \alpha Z_t \tilde{K}_t^{\alpha-1} L_{D,t}^{1-\alpha} \tag{RBC-6} \\
\text{FOC w.r.t. } L_D: &\quad w_t = (1-\alpha) Z_t \tilde{K}_t^{\alpha} L_{D,t}^{-\alpha} \tag{RBC-7}
\end{align}
$$

Notice that the firm's problem is entirely contemporaneous — every variable in RBC-6 and RBC-7 is dated $t$. This is because the capital services the firm rents *this* period come from the stock the *household* saved last period.

### 2.3 Market Clearing

Helix examples always write markets explicitly: a **supply** variable, a
**demand** variable, and a **market-clearing** equation. 
Nothing is substituted out. 
We encourage you to follow the same convention while writing your models. 
It is more clarifying in representative agent models; for heterogeneous-agent models it may be required. 

Every market has three members: a demand side, a supply side, and a price. 
The agents' problems determine some of these members. 
The market-clearing condition determines one variable that is not determined by any agent. 
In most markets, that variable is the market's price.

There are three markets in this simple RBC model. 

First, the labor market: labor supply should equal labor demand $\forall t$. 
The firm determines labor demand (RBC-7), and the household determines labor supply (RBC-4). 
No agent sets the wage, so the market clears in the wage $w$. 
$$\begin{gather} 
L_{D,t} = L_{S,t} \tag{RBC-8} 
\end{gather}
$$
Second, the capital market: the capital services rented by firms in period $t$ must equal the capital stock that households saved by the end of period $t-1$ — the stock that exists and is available for production today. 
The firm determines the demand (RBC-6), and the household's past saving determines the supply. 
The rate that clears this market is the rental rate $r_K$.
$$\begin{gather} 
\tilde{K}_t = K_{t-1} \tag{RBC-9}
\end{gather}
$$
Note the timing: the supply side of this market is *predetermined* — the stock available at $t$ was fixed by last period's saving decision, so within period $t$ the supply curve is vertical, and the rental rate $r_{K,t}$ does all the adjusting. (This is also why, when the productivity shock hits in period 1, $r_K$ jumps on impact, while the capital in use, $\tilde{K}$, only begins to change in period 2.)

Finally, the goods market: all output produced must be used either for consumption or for investment. 
$$\begin{gather*} 
Y_t = C_t + \underbrace{K_{t} - (1-\delta)K_{t-1}}_{I_t}
\end{gather*}
$$
The household's choices determine the demand side, $C_t + I_t$. 
The firm's production determines the supply side, $Y_t$. 
The price of goods, in our "real" economy, is assumed by convention to be the numeraire. 
We write this assumption down as a definition, and keep it with the firm, which sells the goods:
$$\begin{gather} 
P_t = 1 \tag{RBC-11}
\end{gather}
$$
We do not write a clearing condition for the goods market, for the reason given in the aside below.

> **Economics aside — Walras' law.**
> With both factor markets clearing, by Walras' law, the goods market clears automatically: $Y_t = C_t + I_t$ with $I_t = K_{t} - (1-\delta)K_{t-1}$. 
> We therefore do *not* add a goods-market equation. 
> Note also that combining the two market clearing conditions above with the household's budget constraint will automatically produce the goods market clearing condition. 
> Adding it to our system of equations would generate a linear dependency, making the system overdetermined.

Writing out all three parts may seem unnecessary in a representative-agent model: $L_D = L_S$ with $L_S = 1$ could obviously be deleted, along with all references to $L_D$. 
However, it becomes essential in heterogeneous-agent models, where supply variables like $L_S$ for example are produced by *aggregating over a distribution of individual household decisions* (through $L_S = Σ(\ell)$ and similar equations), and the market-clearing equations connect the distribution to the aggregate economy.

### 2.4 Some definitions

For convenience, and because we'll want to see how they evolve over time in response to a shock, let us define the following aggregates:
$$
\begin{align*}
  \text{Output: } \quad &Y_t = Z_t\, \tilde{K}_t^{\alpha} ({L}_{D,t})^{1-\alpha} \tag{RBC-A1} \\
  \text{Investment: } \quad &I_t = K_{t} - (1 - \delta)K_{t-1} \tag{RBC-A2}
\end{align*}
$$

We add one more definition to the model, the **net interest rate**:

$$
\begin{gather}
r_t = r_{K,t} - \delta \tag{RBC-10}
\end{gather}
$$

It is the return a saver earns, net of depreciation. 
This is what macroeconomists usually mean by "the interest rate". 
It is the rate in the Euler equation: at the steady state, RBC-2, RBC-3, and RBC-5 give $\beta(1+r) = 1$. 
It is also the rate that carries over to the later models, in which households save in bonds instead of capital. 
We keep $r_K$, a rental *price* determined in the capital market, separate from $r$, a net *return* defined from it, because the distinction makes the later models easier to follow.

In the model file, every definition sits inside one of the agents. 
Helix does not mind which one, because definitions are shared by the whole model. 
We keep each definition with the agent it most naturally belongs to: output, investment, and the price level with the firm, and the net interest rate with the household, whose saving earns it.

### 2.5 The shock

TFP follows an AR(1) in levels around $Z = 1$:

$$
Z_t = 1 + \rho_Z (Z_{t-1} - 1) + \varepsilon_t,
\qquad \rho_Z = 0.9 \tag{RBC-X1}
$$

We study a one-time ("MIT") shock: $\varepsilon_1 = 0.01$ (a 1% TFP
impulse), zero afterward, with the economy returning to steady state.

---

## 3. Accounting: the model is square

To be solvable, DSGE models need to have as many equations as they have endogenous variables. 
In general, the mapping between variables and equations is as follows:
- Variables which are choices (controls) in an agent's problem are associated with first-order conditions. When an agent does not optimize a choice, and follows a fixed rule instead, the choice is associated with that *decision rule* (RBC-4 below).
- Choice (control) variables which are also _state_ variables are associated with an envelope condition
- Constraints in an agent's problem are associated with lagrangian multipliers
- Market clearing conditions generate a price (usually)
- Definitions, usually for convenience, define single variables in terms of other variables

Helix solves square systems — the number of endogenous variables must equal the number of equations. 
Making this count explicit is the single best habit for debugging models later.

As an example, here is an explicit mapping of equations to variables in our RBC model. 
There are 13 endogenous equations and 13 variables. 
The rows are grouped by the agent whose problem produces them, followed by the markets. 
The last column names the part of the model file where each equation goes (§4 walks through these).

| Agent | Variable | Variable Type | Equation | Equation Type | In the YAML |
|---|---|---|---|---|---|
|Household|$C$|Choice|RBC-2|FOC|`policies`|
|Household|$K$|Choice|RBC-3|FOC|`policies`|
|Household|$L_S$|Choice|RBC-4|Decision rule|`policies`|
|Household|$\lambda$|Lagrangian mult.|RBC-1|Constraint|`constraints`|
|Household|$V_K$|State envelope|RBC-5|Envelope|`state_spec`|
|Household|$r$|Definition|RBC-10|Definition|`definitions`|
|Firm|$\tilde{K}$|Choice|RBC-6|FOC|`policies`|
|Firm|$L_D$|Choice|RBC-7|FOC|`policies`|
|Firm|$Y$|Definition|RBC-A1|Definition|`definitions`|
|Firm|$I$|Definition|RBC-A2|Definition|`definitions`|
|Firm|$P$|Definition|RBC-11|Definition|`definitions`|
|Market|$w$|Price|RBC-8|Market Clearing|`markets`|
|Market|$r_K$|Price|RBC-9|Market Clearing|`markets`|

The goods market has no row: Walras' law takes care of it (§2.3).

The model file is organized in the same way as this table. 
Every entry in the file names the one variable its equation determines, so the file always has one equation for each variable. 
Helix checks that no variable is named twice, and it points out any symbol that the equations use but no entry determines. 
Helix does not check the economics: whether the wage really belongs to the labor market, for example. 
That part is up to you, and a table like this one is the easiest way to get it right.

---

## 4. The YAML

We now build the model file itself. Open [`RBC-Tutorial.yaml`](RBC-Tutorial.yaml) alongside this section — every subsection below walks through one block of the file, in order. 
The file starts with the `name` of the model, and then has five blocks: `agents`, `markets`, `calibration`, `exogenous_vars`, and `solution`. 
Three conventions to keep in mind throughout:

- **Names.** Subscripts flatten into the variable name: $L_S$ becomes `Ls`, $V_K$ becomes `Vk`, and $r_K$ becomes `rk`. An accent stays on its letter: $\tilde{K}$ is written `K̃`, typed in the workspace as `\tilde{K}` followed by Tab. Uppercase names are aggregate quantities; lowercase names are prices, net rates, and parameters.
- **One entry, one variable.** Every equation in the file is an entry with three parts: a `description`, the variable the equation determines, and the `expression`. The key that names the variable also says what kind of equation it is: `policy` for a first-order condition or a decision rule, `multiplier` for a constraint, `defined_var` for a definition, and `clearing_var` for a market. There is no separate list of variables. Each variable is introduced by the one entry that determines it.
- **Descriptions and tags.** A `description` describes the *variable*, not the equation: "Consumption", not "FOC for consumption". Helix uses it to label that variable in plots and in messages, so keep it short: a few words that name the variable. In this file, descriptions end with the equation's tag (`(RBC-1)` … `(RBC-11)`), matching the derivations in §2 and the accounting table in §3. Searching for a tag finds the same equation in both documents.

### 4.1 `agents` → the household

```yaml
agents:

  - agent_name: "Household"
    state_spec:
      - description: "Capital stock"
        state: "K(-1)"
        type: "endogenous"
        envelope_var: "Vk"
        envelope_condition: "Vk = λ * (1 + rk - δ)"   # W.r.t. the capital stock (RBC-5)
    policies:
      - description: "Consumption (RBC-2)"
        policy: "C"
        expression: "λ = C^(-γ)"
      - description: "Capital stock (RBC-3)"
        policy: "K"
        expression: "β * Vk(+1) = λ"
      - description: "Labor supply (RBC-4)"
        policy: "Ls"
        expression: "Ls = 1"
    constraints:
      - description: "Budget-constraint multiplier (RBC-1)"
        multiplier: "λ"
        expression: "C + K = (1 + rk - δ)*K(-1) + w*Ls"
    definitions:
      - description: "Net interest rate (RBC-10)"
        defined_var: "r"
        expression: "r = rk - δ"
```

The household's block follows its Bellman problem in §2.1, piece by piece:

- **`state_spec`** lists the agent's states. The household has one: the capital stock it brings into the period, `K(-1)`. It is `endogenous` because the household chose it, in the previous period. The state's entry also carries the envelope condition (RBC-5). An envelope condition is the derivative of the value function with respect to one state, so it belongs with that state: `envelope_var` names the derivative, `Vk`, and `envelope_condition` gives its equation.
- **`policies`** holds one equation per choice: the first-order conditions for `C` (RBC-2) and `K` (RBC-3), and the decision rule for `Ls` (RBC-4). Labor supply is fixed at one, so it has no first-order condition. It is still the household's decision, so its rule sits in the same list.
- **`constraints`** holds the budget constraint (RBC-1), and names its multiplier `λ`.
- **`definitions`** holds the net interest rate (RBC-10).

> **Helix note — a state without a grid.**
> A representative agent's state has no grid. 
> We list it so that the envelope condition has a state to belong to. 
> In the [Krusell-Smith tutorial](../krusell_smith/KrusellSmith-Tutorial.md), this same entry gains a grid, and a second state (the household's idiosyncratic productivity) is added. 
> An agent with a grid or with an exogenous state is heterogeneous. 
> Helix reads whether an agent is representative or heterogeneous from its states, so you never declare it.

A few syntax rules apply to every expression in the file:

- One equation per entry, written naturally with `=` (Helix moves everything to one side internally).
- **Lags and leads:** `K(-1)`, `Vk(+1)` — same meaning as in Dynare, and the same timing we derived in §2: the household's state is `K(-1)`, and the Euler equation looks at `Vk(+1)`.
- Parameters and variables are referenced by name; standard operators and functions (`^`, `exp`, `log`, …) work.

### 4.2 `agents` → the firm

```yaml
  - agent_name: "Firm"
    policies:
      - description: "Capital services demanded (RBC-6)"
        policy: "K̃"
        expression: "rk = α * Z * K̃^(α-1) * Ld^(1-α)"
      - description: "Labor demand (RBC-7)"
        policy: "Ld"
        expression: "w = (1-α) * Z * K̃^α * Ld^(-α)"
    definitions:
      - description: "Aggregate output (RBC-A1)"
        defined_var: "Y"
        expression: "Y = Z * K̃^α * Ld^(1-α)"
      - description: "Gross investment (RBC-A2)"
        defined_var: "I"
        expression: "I = K - (1-δ) * K(-1)"
      - description: "Price level (RBC-11)"
        defined_var: "P"
        expression: "P = 1"
```

The firm has no intertemporal problem (§2.2). 
It has no states and no envelope condition, so its block has no `state_spec`. 
It holds the firm's two factor demands (RBC-6 and RBC-7) and three definitions (§2.3 and §2.4).

Each factor demand is written the way its first-order condition reads: the rental rate equals the marginal product of capital. 
The expression does not need to be solved for the variable the entry determines (`K̃`). 
Helix only needs to know which variable each entry is responsible for.

Definitional variables like `Y`, `I`, and `P` are ordinary variables. 
Helix's model reduction recognizes them and substitutes them away before solving, so there is no separate "reporting variable" category to learn.

### 4.3 `markets`

```yaml
markets:
  - description: "Real wage (RBC-8)"
    clearing_var: "w"
    expression: "Ld = Ls"
  - description: "Rental rate of capital (RBC-9)"
    clearing_var: "rk"
    expression: "K̃ = K(-1)"
```

Markets belong to no agent. 
They are where the agents meet: the labor market reads `Ld` from the firm and `Ls` from the household. 
Each market that is written gets one entry, and its `clearing_var` names the variable that the clearing condition determines. 
In both markets here, that variable is the market's price. 
The goods market is not in the list: Walras' law takes care of it (§2.3).

### 4.4 `calibration` → `parameters`

```yaml
calibration:
  parameters:
    - param: "β"
      description: "Household discount factor (chosen so that the steady-state net interest rate is r = 0.005; note the expression value)"
      value: "1 / 1.005"
    - param: "γ"
      description: "Coefficient of relative risk aversion"
      value: 1.0
    # … α and δ follow in the same form
```

The `calibration` block holds everything that pins down numbers: the parameters, and the steady states (§4.5).

Each parameter has a name, a description, and a value. Values can be numbers or *expressions* — here `β = 1/1.005`, which (as the Euler equation at steady state forces $\beta(1+r) = 1$) delivers a steady-state net interest rate of exactly $r = 0.005$. Unicode names (`β`, `γ`, `α`, `δ`) are fine and encouraged; they keep the YAML readable next to the paper's equations.

This model is **fully parameterized**: every parameter is a number we supply, and the steady state is whatever those numbers imply. Helix can also work the other way around — fix a steady-state *target* and search for the parameter that delivers it — and the [Krusell-Smith tutorial](../krusell_smith/KrusellSmith-Tutorial.md) teaches that mechanism (`STEADY()`), in a model where no closed form like $\beta = 1/(1+r)$ exists.

### 4.5 `calibration` → `steady_states`

A solution in Helix is a **transition path**: the economy starts at one steady state, a shock or a policy change plays out, and over $T$ periods the economy travels to its ending steady state — by period $T$ it should be back epsilon-close to it. The two anchoring steady states are therefore part of the model specification, and this section is where you describe them. For a *permanent* change (say, a policy reform), the initial and ending steady states differ and you specify both. For a *transitory* shock like ours, the economy returns to where it started, so only the `initial:` block is needed and it serves as both anchors.

```yaml
  steady_states:
    initial:
      fixed:
        Z: 1.0
      guesses:
        K: 7.5, (0.0, Inf)
        K̃: 7.5, (0.0, Inf)
        C: 1.3, (0.0, Inf)
        w: 1.3, (0.0, Inf)
        rk: 0.085, (0.0, 1.0)
```

There are two kinds of entries here:

- **`fixed`**: values you *impose*. Here, only the exogenous `Z = 1`.
- **`guesses`**: starting points for the steady-state search, in the form `value, (lower, upper)`. The two numbers in brackets are bounds that the search stays within; `(0.0, Inf)` keeps a variable positive.

Helix reduces the steady-state system before it searches (§5.1), and only the variables that remain after the reduction are searched over. 
The Monitor reports how many variables remain. 
A remaining variable without a guess starts at 1.0. 
Because you cannot always tell in advance which variables will remain, it is good practice to give guesses for the economically important variables, and to keep them *consistent with each other* through the model's own equations. 
Here, a rental-rate guess of `rk = 0.085` implies capital near 7.5 and a wage near 1.3 (through RBC-6 and RBC-7), so those are the values we guess. 
Consistent guesses start the search close to the solution.

A third kind of entry, `use:`, reads a steady state that was solved and saved earlier, instead of searching for it. 
See the [Steady state](/reference/steady-state) reference page for more details.

Dynare users: this section replaces `initval`/`steady_state_model`. If you have closed-form steady-state expressions for some (or all) variables, they can be entered as expression for `fixed` variables. Helix resolves all expressions, and then solves the steady state numerically from your guesses.
Model reduction usually leaves only a few equations to be solved simultaneously.

An `ending:` block with the same structure as `initial:` is how you specify a different ending steady state for permanent changes.

> **Helix note — steady states and the horizon `T`.**
> The ending steady state plays an important role as the *terminal condition* of the solution: Helix solves for the path $\{x_t\}_{t=1}^{T}$ under the requirement that the economy has settled at the (ending) steady state by period $T$. 
> That is why `T` (set in the `solution` section below) must be comfortably larger than the time the economy takes to return. 
> If `T` is too small, the economy is forced home too early, and the path is distorted. 
> A larger `T` costs more computation. 
> The practical check: increase `T` (say from 150 to 300) and confirm that your impulse responses do not change.

### 4.6 `exogenous_vars`

```yaml
exogenous_vars:
  - variable: "Z"
    description: "Aggregate technology"
    path: "ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)"
```

Technology `Z` appears in the firm's equations, but it is not set by any equation in the model. 
It is *exogenous*, and is declared in this block.

This block is where Helix differs most from Dynare. 
In Dynare, you declare `varexo e;` and set its variance, and the solver "generates" a shock in period 1. 
In Helix, an exogenous variable *is a path*: a full time series $\{Z_t\}_{t=1}^{T}$ that you specify. 
`ar1_path` is a built-in path generator that implements RBC-X1: the starting value `z_0`, a one-time impulse of size `σ_e` at $t=1$, and decay at the rate `z_1` back to `z_0`.
However, any arbitrary path can be provided either explicitly (as a vector) or via a custom defined function included in the model-associated `.jl` file.

### 4.7 `solution`

```yaml
solution:
  method: "perturbation"
  solver: "gmres"
  ss_solver: "newton"
  computational_params:
    - param: "T"
      value: 150
    - param: "ε"
      value: 1.0e-8
```

- **`method`**: how the transition path is solved. `perturbation` is the standard first-order solution around the steady state. It is what `stoch_simul(order=1)` gives you in Dynare, and the right default for everyday impulse-response analysis. `perfect_foresight` solves the same transition without linearizing (similar to Dynare's `perfect_foresight_solver`). It is useful when a shock is large enough for nonlinearities to matter. Switching between the two methods takes this one line; nothing else in the file changes.
- **`solver`**: the linear solver used in each Newton step of a `perfect_foresight` solve (`gmres`, `adaptive_richardson`, `chord`, or `lm`). A `perturbation` solve does not use it, because its path comes from a single direct linear solve.
- **`ss_solver`**: the nonlinear solver for the steady state: `newton` (the default), `lm` (Levenberg–Marquardt), `broyden`, or `anderson`. If `newton` stops making progress or fails, Helix continues with `lm` on its own.
- **`T`**: the truncation horizon, the number of periods the transition is given to return to the steady state (see the note in §4.5).
- **`ε`**: the convergence tolerance.

---

## 5. Solving the model

### 5.1 The steps of the solve

Once the model is written, solving it takes one click on **Solve**, at the top of the workspace.
Optionally, you can first click **Check model**, beside **Solve**.
Helix then checks the file for common mistakes, before any solving starts.
**Solve** runs the same check first.
All the checks pass for this model.

When you click **Solve**, the workspace switches to the **Monitor** tab.
On the left, the Monitor lists the stages of the solve.
On the right, it reports what Helix does in each stage.
For this model, the stages are the following:

- **Model setup.** Helix reads the file and compiles the equations. The model has 13 equations in 13 unknowns, and one exogenous variable, $Z$.
- **Initial steady state.** Before the search starts, Helix reduces the steady-state system. This is the model reduction mentioned in §2.1. Most unknowns follow one after another once a few others are known, so the search is over a small system only. The Monitor reports its size, in a line that starts with "Reduced system".
- **Ending steady state.** The shock is temporary, so the economy returns to where it started, and Helix reuses the initial steady state (§4.5).
- **Jacobian.** Helix differentiates the model's equations along the transition path. The same reduction applies here, so only a few of the 13 unknowns in each period remain.
- **Transition solve.** With `method: perturbation`, the transition path comes from a single linear solve with this Jacobian.
- **Results.** Helix prepares the paths and the steady states for the **Results** tab.

When the solution is found, Helix prints "Model solved" along with the total time of the solve, and how much of it was compile time.
**Show the full log** opens the complete record of the solve.

### 5.2 The results

When the solve is done, open the **Results** tab.
The **Paths** view draws the path of each variable after the shock, as a percentage deviation from its steady state.
A variable whose steady state is zero, or that the model writes as one plus a rate, such as the rental rate in $1 + r^k - \delta$, is drawn in percentage points instead.
You can choose which variables to display by selecting from the list on the right.

Technology rises by 1% in period 1, and then decays back to its steady state.
Output rises by the same 1% on impact, because capital was chosen in the previous period and hours are fixed.
Investment rises by more, about 2.4%.
The capital stock builds up for about ten periods, and then slowly returns.
Consumption rises by less than output, and keeps rising for several periods before it returns too.
These are the familiar responses of the RBC model to a technology shock.

---

**Next:** [Krusell-Smith](../krusell_smith/KrusellSmith-Tutorial.md), the same economy with the representative household replaced by a distribution of heterogeneous households. The firm, the markets, the shock, and the solution settings carry over with small changes. What changes is where the capital stock $K$ comes from.
