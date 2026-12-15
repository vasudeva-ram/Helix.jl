# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2024–2026 Vasudeva Ramaswamy

"""
    Helix

Helix solves DSGE models - representative-agent, RANK, TANK, HANK, OLG - from
one declarative description.

Helix treats models as representations of agents interacting in markets.
Heterogeneity is the starting point rather than an extension. An agent has a
set of possible states and a rule for moving through them; that is what you
declare. Compiling the endogenous grid method from your first-order
conditions, N-dimensional interpolation, branch enumeration for
occasionally-binding household constraints and the distribution dynamics are
Helix's side of the arrangement.

The literature on sequence-space methods is new and moving quickly, and
working in it has so far meant writing a great deal of numerical code. Helix
exists to take that part off the table, so the work can stay on the economics.

A model is written in a YAML file, optionally with a companion Julia file for
the functions it calls (grids, transition matrices, shock paths).

# Quick start
```julia
using Helix
model  = build_model("path/to/model.yaml");
solved = solve_model(model);     # the method set under `solution:` in the YAML
plot_var_irfs(solved)
```

Step by step: `get_steady_state`, `get_jacobian`, `solve_perturbation`,
`solve_transition`. Saving: `save_results`, `save_steady_state`.
"""
module Helix

using LinearAlgebra
using SparseArrays
using DataFrames
using UnPack
using NLsolve
using LeastSquaresOptim
using Interpolations
using ForwardDiff
using Graphs
using IterativeSolvers
using YAML
using RuntimeGeneratedFunctions
using Symbolics
using ModelingToolkit
using JSON3
# Not used here: loaded so that the package image's precompiled code (the
# tutorial workload) is compiled with the methods HTTP's dependencies add to
# Base (BitFlags' `cconvert`, MbedTLS's `write`). Loaded only later, as the
# server and `Helix.serve()` load it, they invalidated that code: a first RBC
# solve compiled about 9 s instead of under 2 (measured 2026-11-05).
import HTTP
using NPZ
import ZipFile                    # a .helixss store is one zip (Results.jl)
using Dates
using Printf

# ── Include order matters: each file may use types defined in earlier files ──
include("Heterogeneity.jl")      # dimension types + construction + regime + validation — before GeneralStructures
include("GeneralStructures.jl")
include("SolveFlow.jl")          # staged solve-pipeline spine — after GeneralStructures
include("MessageRegistry.jl")    # registry-backed messages — needs SolveFlow's FLOW_QUIET
include("HelperFunctions.jl")    # grid generators + invariant_dist — after GeneralStructures
include("VFIAcceleration.jl")    # safeguarded Anderson for the VFI — before SteadyState
include("EquationAnalysis.jl")   # generic AST + graph utilities — before ModelCompilation
include("ModelExpressions.jl")   # what a model file may say + its evaluator — before ModelCompilation
include("EGMSolver.jl")
include("ENGINE.jl")             # multi-D curvilinear interpolation — used by Stage 2
include("ModelCompilation.jl")   # equation + EGM compilation — before ModelParser
include("AgentsSchema.jl")     # agents-in-markets lowering front-end — before ModelParser
include("ModelRecord.jl")      # what the file says about its names (results only) — after AgentsSchema
include("ModelParser.jl")
include("SSAnalyzer.jl")         # SS structural reduction — after ModelParser
include("QuotientReduction.jl")            # transition reduction v2 — pure graph core
include("QuotientReductionIntegration.jl") # ModelSpec orchestrator — after SSAnalyzer
include("ReductionExperiments.jl")  # exploratory reduction-heuristic harness
include("HeterogeneousBlockCompiler.jl")  # MTK-path EGM compiler — after SSAnalyzer
include("PlanCache.jl")                   # on-disk Expr-plan cache — after the compiler
include("ForwardIteration.jl")
include("BackwardIteration.jl")
include("Aggregation.jl")
include("OrderedBackward.jl")    # ordered backward pass over nilpotent dims — before SteadyState
include("SteadyState.jl")
include("SteadyStateJacobian.jl")
include("ResidualEvaluation.jl")
include("NewtonRaphson.jl")
include("PerturbationSolver.jl")
include("PostProcess.jl")       # the SVD diagnostics
include("HelixMain.jl")
include("Display.jl")          # what the REPL prints for a steady state, a steady-state result, a solved model
include("CheckModel.jl")       # check_model: the parser as the check before a solve
include("Visualization.jl")
include("Results.jl")
include("Profiling.jl")           # SS cost-model harness — after SteadyState + HelixMain

# ── Public API ────────────────────────────────────────────────────────────────

# Types
export SequenceModel, ModelSpec, SteadyState, HeterogeneityDimension,
       ComputationalSpec, SteadyStateSpec, Variable, Equation,
       SolvedModel, SSStructure, SequentialStep

# Model construction
export build_model_from_yaml
export lower_model_yaml, is_agents_schema

# Steady state
export get_SteadyStates, find_ss

# Jacobian
export getSteadyStateJacobian

# Newton-Raphson solver
export NewtonRaphsonHANK

# Exogenous paths
export generate_exog_paths

# Model introspection
export vars_of_type, var_names, n_total, is_rank, policy_var_names

# EGM utilities
export NaNInValueFunction, Σ, parse_heterogeneous_block
export compile_het_block, EGMStageReduction, EGMBranch

# SVD diagnostics
export ss_svd, transition_jacobian_svd, fd_jacobian, svd_null_report, SSDiagnostics

# High-level API
export build_model, solve_model, check_model
# Step-by-step API
export get_steady_state, get_jacobian, solve_transition, solve_perturbation, SteadyStateResult

# Pipeline building blocks (exported for advanced users and testing)
export BackwardIteration, ForwardIteration, Residuals, assemble_full_xMat
export SingleRun

# Linear algebra utilities
export JVP

# Grid construction (used by YAML model files)
export double_exponential, rouwenhorst_discretization

# Visualization
export plot_var_irfs, plot_dist_irfs, distribution_path
export plot_ss_distribution, ss_distribution, ss_policy_jacobian, plot_ss_policy_jacobian
export steady_state_values, ss_policies, plot_ss_policies, ss_lorenz, plot_ss_lorenz
export gini_path, plot_gini
export compare_steady_states

# Results persistence + comparison
export save_results, load_results, diff_results, LoadedResults, ResultsDiff, FieldDiff
export save_steady_state

# Reduction experiments (exploratory, diagnostic only)
export build_transition_reduction_exp, compare_reductions, inspect_reduction_detail,
       build_reduction_inputs

# Performance profiling. Never runs a model to
# convergence — safe on models that do not solve.
export CostModel, profile_ss_costmodel, save_baseline, load_baseline, compare_baselines
export profile_sweep, reset_sweep_timings!

# Bound the wall-clock time of any single Symbolics solve during compilation.
# Default Inf (unbounded) so that the compiled model does not depend on
# Threads.nthreads().
export set_symbolic_solve_timeout!

# Safeguarded Anderson acceleration of the household VFI (VFIAcceleration.jl).
# `set_vfi_accel!(true/false)` forces it on/off for the session (nothing
# clears the override); `set_vfi_accel_params!` tunes the safeguards
# (diagnostics only — not a YAML knob).
export set_vfi_accel!, set_vfi_accel_params!, VFIAccelParams
export set_ordered_backward!, detect_ordered_plan, OrderedPlan

# Seed the session override from the environment at load time (module-body
# ENV reads would bake the build machine's setting into the precompile image).
# Precedence: an explicit set_vfi_accel!() call later always wins.
function __init__()
    _load_registry!()
    # Julia's compile-time counter, read at stage boundaries for the solve
    # summary's compile figure (SolveFlow.jl, `_run_times_add!`).
    Base.cumulative_compile_timing(true)
    v = lowercase(get(ENV, "HELIX_VFI_ACCEL", ""))
    v in ("1", "true", "on")  && set_vfi_accel!(true)
    v in ("0", "false", "off") && set_vfi_accel!(false)
    # Background warm-up at `using Helix`: only
    # in an interactive session with threads, not opted out via HELIX_PREWARM=0
    # (`_auto_prewarm_wanted`). It says so first (HX-JAC-PREWARM), since it is
    # work on the user's machine that they did not ask for.
    if _auto_prewarm_wanted()
        helix_info(:HX_JAC_PREWARM)
        prewarm(background = true)
    end
    return nothing
end

# Warm-up: compiles the shared solver code ahead of the first solve.
export prewarm
export solve_log_path

# Message registry: rendered messages + emitters; the registry table for
# the Errors-page generator and the coverage test.
export helix_msg, helix_warn, helix_error, helix_info, helix_print,
       MESSAGE_REGISTRY, registry_entry

# Compile the 2^M EGM branches concurrently. Off by default; 1.24x on
# two-asset at nthreads=4. Forces the MTK + Symbolics locks on when enabled —
# without them a concurrent branch compile silently loses closed forms, which no
# residual check can detect.
export set_parallel_branch_compile!

# Surface symbolic-solve failures that `_try_symbolic_solve` would otherwise
# swallow into a silent "no closed form exists".
export set_symbolic_debug!

# Search-cost trace: per-attempt wall/outcome
# for every symbolic search during a build, and the aggregation report. Off by
# default; enable, build, then report:
#   set_search_log!(true); build_model("model.yaml"); search_report()
export set_search_log!, search_report

# Where an installed copy finds the built website and the saved steady states.
include("ReleaseArtifacts.jl")

# The web server (`Helix.Server`): what `Helix.serve()` runs on the user's own
# computer and what our servers run.
include(joinpath("server", "Server.jl"))
include("Serve.jl")              # `Helix.serve()`: the server in a second process (not exported)

# Solve chosen tutorials while Helix precompiles, so their compiled code is
# saved in the package image (the preference `precompile_tutorials`; see
# PrecompileWorkload.jl).
include("PrecompileWorkload.jl")

end # module Helix
