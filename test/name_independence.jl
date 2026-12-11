# name_independence.jl — what a model's household variables are called must not
# change how Helix builds or solves it (2026-09-25; Docs/name_independence_plan.md).
#
# The bug this pins: a household `definitions:` entry was left to
# ModelingToolkit's structural analysis, which eliminated it in whichever
# direction its name-sorted variable order broke the tie. For
# `OM = w*h*e*l` that could be `l = OM/(w*h*e)` — 0/0 for the households that
# cannot work (h = 0), as for retirees (eage = 0). A life-cycle model with λ/μ/Ω
# stopped solving; ASCII names solved by alphabetical luck. The fix resolves
# every definition for its own declared `defined_var` before MTK sees it.
#
# Vehicle: a small Krusell–Smith economy with endogenous labor, a definition
# that enters the labor FOC squared (like the Ω of that model), and a work-ability state
# h ∈ {1, 0} with a benefit b0 for h = 0. Built under three namings of the
# household's own variables — ASCII (`Omega/lambda/mu`), Greek (`Ω/λ/μ`), and
# ASCII that sorts like the Greek (`zzOm/zzlam/zzmu`) — the steady state must
# converge and be BITWISE identical. On the pre-fix code this model does not
# solve under any of the three (the ASCII order is unlucky here too).

const _NAME_INDEP_BASE = raw"""
name: "name-permutation test model"

parameters:
  - param: "β"
    value: 0.98
  - param: "γ"
    value: 2.0
  - param: "α"
    value: 0.33
  - param: "δ"
    value: 0.08
  - param: "φ"
    value: 1.0
  - param: "ν"
    value: 2.0
  - param: "τ"
    value: 0.1
  - param: "ξ"
    value: 0.18
  - param: "b0"
    value: 0.1

aggregate_block:
  endogenous_vars:
    - variable: "Ktil"
    - variable: "Ld"
    - variable: "w"
    - variable: "rk"
    - variable: "r"
    - variable: "K"
    - variable: "C"
    - variable: "Ls"
    - variable: "Bn"
  exogenous_vars:
    - variable: "Z"
      path: "ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)"
  equations:
    - expression: "rk = α * Z * Ktil^(α-1) * Ld^(1-α)"
    - expression: "w = (1-α) * Z * Ktil^α * Ld^(-α)"
    - expression: "Ld = Ls"
    - expression: "Ktil = K(-1)"
    - expression: "r = rk - δ"

heterogeneous_blocks:
  - agent_name: "Household"
    state_spec:
      - state: "a(-1)"
        type: "endogenous"
        grid: "double_exponential(n = 25, grid_min = 0.0, grid_max = 80.0)"
        envelope_var: "Va"
        envelope_condition: "Va = LAM * (1 + r)"
      - state: "e"
        type: "exogenous"
        process: "rouwenhorst_discretization(n = 2, ρ = 0.9, σ = 0.2)"
      - state: "h"
        type: "exogenous"
        grid: "[1.0, 0.0]"
        transition: "[0.9 0.1; 0.3 0.7]"
    definitions:
      - defined_var: "OM"
        expression: "OM = w*h*e*l"
    policies:
      - policy: "c"
        expression: "LAM = c^(-γ)"
      - policy: "a"
        expression: "β * Va(+1) + MU = LAM"
      - policy: "l"
        expression: "φ*l^ν = LAM*w*h*e*(1 - τ*(OM^2 + 1e-40)^(ξ/2))"
    constraints:
      - multiplier: "LAM"
        expression: "c + a = (1 + r)*a(-1) + OM - τ*(OM^2 + 1e-40)^((1 + ξ)/2)/(1 + ξ) + b0*(1 - h)"
      - multiplier: "MU"
        expression: "a >= 0"
    aggregates:
      - aggregate_var: "K"
        expression: "K = Σ(a)"
      - aggregate_var: "C"
        expression: "C = Σ(c)"
      - aggregate_var: "Ls"
        expression: "Ls = Σ(h*e*l)"
      - aggregate_var: "Bn"
        expression: "Bn = Σ(b0*(1 - h))"

steady_states:
  initial:
    fixed:
      Z: 1.0
    guesses:
      w: 1.2, (0.0, Inf)
      Ktil: 4.0, (0.0, Inf)
      rk: 0.1, (0.0, 1.0)

solution:
  method: "perturbation"
  solver: "gmres"
  computational_params:
    - param: "T"
      value: 30
    - param: "ε"
      value: 1.0e-8
"""

function _name_indep_yaml(renames)
    s = _NAME_INDEP_BASE
    for (from, to) in renames
        s = replace(s, Regex("\\b" * from * "\\b") => to)
    end
    return s
end

@testset "name independence — household definitions (Ω/λ/μ)" begin
    namings = [
        "ascii" => ["OM" => "Omega", "LAM" => "lambda", "MU" => "mu"],
        "greek" => ["OM" => "Ω",     "LAM" => "λ",      "MU" => "μ"],
        "zz"    => ["OM" => "zzOm",  "LAM" => "zzlam",  "MU" => "zzmu"],
    ]
    dir = mktempdir()
    results = Dict{String, Any}()
    for (tag, renames) in namings
        path = joinpath(dir, "name_indep_$(tag).yaml")
        write(path, _name_indep_yaml(renames))
        ss = get_steady_state(build_model(path))
        @test ss.diagnostics.initial.converged
        results[tag] = ss.ss_initial.vars
    end
    for tag in ("greek", "zz"), k in keys(results["ascii"])
        @test getfield(results[tag], k) === getfield(results["ascii"], k)
    end
end

# Step 1b — the grid evaluability check. A stage where ModelingToolkit, left to
# itself, substitutes l = OM/(w*h): singular for the cells with h = 0. With the
# reference grid in scope, Helix flags that step and solves the equation for OM
# instead, so l stays a genuine unknown. Without it, the old (singular) plan.
@testset "grid check turns a singular substitution around" begin
    idn(ast, _e, _v) = ast
    eqs    = ["OM = w*h*l", "φ*l^2 = w*h*(1 - τ*(OM^2 + 1e-40)^0.09) + b0"]
    unk    = [:l, :OM]
    knowns = Set{Symbol}([:w, :h, :φ, :τ, :b0])
    x_syms = Dict(u => i for (i, u) in enumerate(unk))
    θ      = Dict(k => k for k in knowns)
    env    = (scalars = Dict(:w => 1.2, :φ => 1.0, :τ => 0.1, :b0 => 0.1),
              cells = Dict(:h => [1.0, 0.0]), L = 2, digest = "test")
    derive(e) = Base.ScopedValues.@with Helix._STAGE_REF_ENV => e Helix._EGM_LOG_SINK => String[] Helix._derive_stage_plan(
        :stage1, eqs, unk, knowns, x_syms, θ, Symbol[], Symbol[]; normalizer = idn)

    old = derive(nothing)
    @test [s.var for s in old.seq_steps] == [:l]          # l = OM/(h*w) — singular at h = 0
    new = derive(env)
    @test [s.var for s in new.seq_steps] == [:OM]         # OM = w*h*l — finite everywhere
    @test new.genuine_vars == [:l]
end
