// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// model.ts — TypeScript types mirroring the Helix Julia structs and YAML format
//
// The model file has one layout (Vasudeva, 2026-12-02: the earlier layout, the
// parser's internal form, is closed to users): `name:` and `function_file:`,
// `agents:` (each with `agent_name:`, `state_spec:`, `entry:`, `policies:`,
// `constraints:`, `definitions:`, `aggregates:`), `markets:`, `calibration:`
// (`parameters:` and `steady_states:`), `exogenous_vars:` and `solution:`. No
// variable is declared up front: a variable is introduced where it is
// determined. Only the exogenous variables are listed, with their paths.

export type SolutionMethod = 'perturbation' | 'perfect_foresight'
export type SolverType = 'gmres' | 'adaptive_richardson' | 'chord' | 'lm'
export type SSSolverType = 'newton' | 'broyden' | 'lm' | 'anderson'
// 'constant': the path is held at one level for every period (YAML `path: 0.0`)
export type ProcessType = 'AR1' | 'custom' | 'constant'

// ── Exogenous variable ────────────────────────────────────────────────────────

export interface Variable {
  id: string          // UUID for React key
  name: string
  description: string
}

// ── Parameters ────────────────────────────────────────────────────────────────

export interface ModelParam {
  id: string
  name: string
  // Accepts: number, "STEADY()", "STEADY(var)", "HETERO(expr)", or numeric expression
  value: number | string
  description: string
}

export interface CompParams {
  T: number
  epsilon: string   // kept as string to allow "1e-8", "1e-12", etc.
  // The descriptions an uploaded file gave them, so the file round-trips as
  // written; a model built here gets the standard ones.
  descriptions?: { T?: string; epsilon?: string }
}

// ── Heterogeneous block ───────────────────────────────────────────────────────

// What the form shows for a state, and the keys it writes (decision 13,
// 2026-12-03: a state has `grid:`, `transition:` and `process:`):
//   endogenous
//     'double_exponential'         — `grid: "double_exponential(n = …, grid_min = …, grid_max = …)"`
//     'manual_entry'               — `grid:` with the text of the field: a vector
//                                    written out, or a call to a function of the
//                                    function file that returns one
//     'gridless'                   — no `grid:` (a TANK-style agent)
//   exogenous
//     'rouwenhorst_discretization' — `process: "rouwenhorst_discretization(n = …, ρ = …, σ = …)"`
//     'process_fn'                 — `process:` with a call to a function of the
//                                    function file that returns the whole state
//     'manual_entry'               — the fields written out: `grid:` (one vector,
//                                    or several named ones), `transition:`, and
//                                    `equilibrium_distribution:` and `labels:`
//                                    when they are given
export type HetStateSpec =
  | 'double_exponential'
  | 'rouwenhorst_discretization'
  | 'process_fn'
  | 'manual_entry'
  | 'gridless'

// One grid vector of a state that is written out. A single vector has no name:
// the state's own name stands for its values. Several vectors are attributes
// that share one index, and each has the name the equations use ("β", "is_P").
// `value` is a vector written out or a call to a function of the function file.
// An endogenous state has exactly one.
export interface HetGridVector {
  id: string
  name: string
  value: string
}

export interface HetState {
  id: string
  state: string        // e.g. "a(-1)" or "e"  — YAML key `state:`
  description: string
  type: 'endogenous' | 'exogenous'
  spec: HetStateSpec
  // The arguments of a built-in function, each as the text of its field: a
  // number, or an expression in parameters (`grid_max = a_max`). An empty
  // field is left out of the call, and Helix then says which one is missing.
  n?: string
  grid_min?: string
  grid_max?: string
  rho?: string
  sigma?: string
  // process_fn: the call, e.g. "my_tauchen(n = 7, ρ = 0.9)"
  process_call?: string
  // manual_entry
  grids?: HetGridVector[]
  transition_matrix?: string     // e.g. "[1-f f; s 1-s]" — may reference model variables
  labels?: string                // comma-separated per-index labels, e.g. "R, K"
  // Where entrants start is not a field of the state: it is the block's
  // `entry:` section (HetEntry below).
  equilibrium_distribution?: string  // required when the transition is the identity
  // The envelope pair — every endogenous state carries exactly one:
  // `envelope_var:` names ∂V/∂state, `envelope_condition:` reads
  // "<envelope_var> = <expression>".
  envelope_var?: string
  envelope_condition?: string
}

export interface HetDefinition {
  id: string
  defined_var: string  // variable the definition mints, e.g. "n" — YAML `defined_var:`
  description: string
  expression: string   // e.g. "n = 1"
}

export interface HetPolicy {
  id: string
  variable: string     // emitted as policy: in YAML
  foc: string          // emitted as expression: in YAML
  description: string
}

export interface HetConstraint {
  id: string
  description: string
  expression: string
  multiplier: string   // YAML `multiplier:`
}

export interface HetAggregate {
  id: string
  aggregate_var: string  // the variable the sum determines, e.g. "B" — YAML `aggregate_var:`
  description: string
  expression: string     // e.g. "B = Σ(b)"
}

// The block's `entry:` section (composable heterogeneity, stage 2b; the Build
// form's Entry section, Docs/entry_form_spec.md): where agent mass re-enters
// the distribution when agents leave it. Every value is the form's string.
//   by_state — under `distribution:`, the shares of the entrants by grid
//              position along one state (a list, a vector expression in
//              parameters, or a function name), keyed by the state's id so
//              that renaming the state keeps its value;
//   unknown  — names under `distribution:` in a loaded file that are not
//              states of the block (kept, so that the check can name them);
//   joint    — `distribution: "<fn>"`, a function that returns the joint
//              array (one axis per state, in the order of declaration);
//   mass, growth — `mass:` and `growth:`.
export interface HetEntryUnknown {
  id: string
  name: string
  value: string
}

export interface HetEntry {
  by_state: Record<string, string>
  unknown?: HetEntryUnknown[]
  joint: string
  mass: string
  growth: string
}

export function emptyHetEntry(): HetEntry {
  return { by_state: {}, joint: '', mass: '', growth: '' }
}

export interface HetBlock {
  id?: string           // a section row is keyed on it
  agent_name: string
  description?: string  // the agent's own `description:`; the form has no field for it and writes it back
  state_spec: HetState[]
  entry?: HetEntry      // the block's `entry:` section; absent when the file has none
  definitions: HetDefinition[]
  policies: HetPolicy[]
  constraints: HetConstraint[]
  aggregates: HetAggregate[]
}

export function emptyHetBlock(): HetBlock {
  return {
    id: crypto.randomUUID(),
    agent_name: 'Household',
    state_spec: [],
    definitions: [],
    policies: [],
    constraints: [],
    aggregates: [],
  }
}

// ── Exogenous processes ───────────────────────────────────────────────────────

// The `path:` of an exogenous variable (decision 13, rule 8): a number, or one
// function call.
export interface ExogProcess {
  variable_name: string
  process_type: ProcessType
  // AR1: `path: "ar1_path(z_0 = …, z_1 = …, σ_e = …)"`. Each argument is the
  // text of its field. An empty z0 takes the variable's `fixed:` value.
  z0?: string
  rho?: string             // written as z_1
  sigma?: string           // written as σ_e (impact size; sign allowed)
  // Custom: the call to a path function of the function file, as it is
  // written in the file: "tau_path(level = 0.2)"
  call?: string
  // Constant: the level the path is held at (a shock kept at its steady-state value)
  level?: number
}

// ── Steady state ──────────────────────────────────────────────────────────────

export interface SSFixed {
  id: string
  name: string
  value: string   // kept as string for easy form editing
}

export interface SSGuess {
  id: string
  name: string
  value: string   // numeric string, e.g. "1.0"
  bounds: string  // bracket expression, e.g. "(0.0, Inf)" or "[0.9, 1.0)" or ""
}

// Which label of a two-steady-state store `use:` reads. '' = the store's
// same-label entry (initial ← initial, ending ← ending); 'initial' / 'ending'
// select explicitly (the permanent-shock chaining case: run B starts where
// run A ended).
export type SSUseWhich = '' | 'initial' | 'ending'

// A steady-state block is ONE of two things, never both: either Helix
// SEARCHES for the point from `fixed:` pins and `guesses:` ('search'), or the
// user PROVIDES a pre-computed point with `use:` ('provided'). The builder
// emits `use:` alone in provided mode — the parser rejects `use:` alongside
// `fixed:`/`guesses:` loudly (HX-PARSE-USE-EXCLUSIVE), and the form never
// produces that YAML. The fixed/guess rows are kept in state (not emitted) so
// switching back to search restores them.
export type SSMode = 'search' | 'provided'

export interface SSSpec {
  mode: SSMode
  fixed: SSFixed[]
  guesses: SSGuess[]
  use: string             // store location (a `.helixss` store or a `.helix` results dir)
  use_which: SSUseWhich   // optional `, initial|ending` selector
}

export function emptySSSpec(): SSSpec {
  return { mode: 'search', fixed: [], guesses: [], use: '', use_which: '' }
}

// True when the form provides (rather than searches for) at least one of the
// model's steady states. Steady-state variables and parameters JOINTLY
// satisfy F_ss(x; θ) = 0, and parameter values always come from the YAML —
// so a provided point is only good at the calibration it was computed under.
// Nothing is locked for it (2026-10-29): the solve verifies the point, and a
// changed parameter that moves the steady state stops it, named.
export function ssProvided(s: Pick<ModelFormState, 'ss_initial' | 'ss_ending' | 'ss_same'>): boolean {
  return s.ss_initial.mode === 'provided' || (!s.ss_same && s.ss_ending.mode === 'provided')
}

// ── Solution settings ─────────────────────────────────────────────────────────

export interface SolutionSettings {
  method: SolutionMethod
  solver: SolverType
  ss_solver: SSSolverType
  // Opt-outs of the two reductions (YAML `solution.ss_reduction` /
  // `solution.transition_reduction`, both default true). Turned off to check
  // whether the reduction, not the model, is the problem.
  ss_reduction: boolean
  transition_reduction: boolean
  // Whether the uploaded file spelled these keys out (Helix defaults them to
  // gmres and newton). A model built here writes `solver:` only under perfect
  // foresight and `ss_solver:` only when it is not the default.
  solver_in_file?: boolean
  ss_solver_in_file?: boolean
  // Settings of the file that the form has no field for (`order`, `jbi_mode`,
  // `vfi_acceleration`, `ordered_backward`, `jbi_fd_h`): held as the file
  // gives them, and written back unchanged.
  carried?: Record<string, unknown>
}

// ── Markets ───────────────────────────────────────────────────────────────────
// A market clears in exactly one variable, the member of its triad no agent
// has spoken for.
export interface Market {
  id: string
  description: string
  clearing_var: string
  expression: string
}

// ── Full form state ───────────────────────────────────────────────────────────

export interface ModelFormState {
  model_name: string
  function_file: string
  agents: HetBlock[]        // every agent, heterogeneous or not
  markets: Market[]
  variables: Variable[]     // the exogenous variables
  model_params: ModelParam[]
  computational: CompParams
  exog_processes: ExogProcess[]
  solution: SolutionSettings
  ss_initial: SSSpec
  ss_ending: SSSpec
  ss_same: boolean          // ending SS = initial SS (transitory shock)
}

export function emptyFormState(): ModelFormState {
  return {
    model_name: '',
    function_file: '',
    agents: [],
    markets: [],
    variables: [],
    model_params: [],
    computational: { T: 300, epsilon: '1e-8' },
    exog_processes: [],
    solution: { method: 'perturbation', solver: 'gmres', ss_solver: 'newton', ss_reduction: true, transition_reduction: true },
    ss_initial: emptySSSpec(),
    ss_ending: emptySSSpec(),
    ss_same: true,
  }
}

// ── API types ─────────────────────────────────────────────────────────────────

export type SolveEventType =
  | 'status'
  | 'stage'
  | 'stage_resume'
  | 'stage_done'
  | 'message'
  | 'ss_values'
  | 'ss_iterate'
  | 'nr_iterate'
  | 'converged'
  | 'results'
  | 'error'
  | 'done'
  | 'log'

// One row of the Monitor's stage list (canvas 13a): the SolveFlow stage enum,
// served by GET /api/stages, filled in by stage / stage_done events.
export interface StageState {
  stage: string      // enum key, e.g. "ss_initial"
  title: string      // display title, e.g. "Initial steady state"
  // 'failed': the stage the solve stopped at — it stays marked, and stages
  // after it stay pending/hollow ("nothing after it ran", canvas 17c).
  // 'cancelled': the same, when the user stopped the solve there.
  status: 'pending' | 'running' | 'done' | 'skipped' | 'failed' | 'cancelled'
  seconds?: number
  startedAt?: number // client clock (ms) when the stage event arrived — the
                     // running row's live elapsed ticks off this
}

// One curated Monitor-feed line (canvas 13a): emitted server-side by the
// flow/registry emitters exactly where the REPL screen prints (the W1
// registry's `surface` field curates both). `class: 'stage'` rows are
// client-synthesized separators from stage events. `class: 'banner'` is the
// REPL's model-name banner, which the Monitor leaves out (the page header
// names the model).
export interface MonitorMessage {
  class: 'print' | 'progress' | 'info' | 'warning' | 'error' | 'stage' | 'banner'
  text: string
  sub?: string | null
  id?: string | null   // HX-… registry id, where one exists
  indent?: number
  level?: number       // 0 = a header (time-stamped); 1 = a sub-line of the
                       // header above it (2026-11-21; decided where Helix prints)
  stage?: string       // a separator's stage key (client-synthesized rows)
  t: number            // seconds since the job started
  pre?: boolean        // open pre-line ("…ing X..."): retired by the next
                       // preline_clear so the ✓ line replaces it (TTY parity)
}

// A search's live state (2026-11-21), from Helix's `search` events: the line
// under its rows that names what is running and keeps its clock. An
// iterating search shows `iter k` (and the step while its line search has
// halved it); a search that reports timed checks shows `searching`. The REPL
// draws the same line.
export interface LiveSearch {
  mode: 'iter' | 'check'
  iter: number         // the iteration under way (mode 'iter'); 0 = none yet
  alpha: number        // the line search's step (1 = full)
  since: number        // client clock (ms) the running unit started
}

// One rail entry of the Results viewer (canvas 14a): declaration order,
// distributional=true puts it under DISTRIBUTIONAL AGGREGATES.
export interface ResultVariable {
  name: string
  description: string
  distributional: boolean
}

export interface SolveResults {
  session_id: string
  sequences: Record<string, number[]>
  variables?: ResultVariable[]
  model_name?: string
  method?: string
  distributions_available: boolean
  converged: boolean
  // Method-shaped: the Newton-Raphson loop (perfect foresight) reports both;
  // perturbation is a direct linear solve — n_iterations is null and
  // final_residual carries the joint residual norm (or null).
  n_iterations: number | null
  final_residual: number | null
}

// ── What an agent holds ───────────────────────────────────────────────────────

export function agentHasContent(a: HetBlock): boolean {
  return a.state_spec.length > 0 || a.policies.length > 0 || a.constraints.length > 0
      || a.definitions.length > 0 || a.aggregates.length > 0
}

/** Heterogeneous or representative, read off the states as the parser does
    (src/AgentsSchema.jl): an exogenous state or a state with a grid makes a
    distribution to track. An endogenous state without a grid writes no `grid:`. */
export function agentKind(a: HetBlock): 'heterogeneous' | 'representative' {
  return a.state_spec.some(s => s.type === 'exogenous' || s.spec !== 'gridless') ? 'heterogeneous' : 'representative'
}
