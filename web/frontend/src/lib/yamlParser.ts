// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// yamlParser.ts — reads a Helix model file into ModelFormState: `agents:`,
// `markets:`, `calibration:`, `exogenous_vars:`, `solution:`. One layout and
// one vocabulary, no fallbacks: a file the form cannot hold is refused here,
// with the reason, in the words of Helix's parser where it has them.

import yaml from 'js-yaml'
import { emptyFormState, emptySSSpec, emptyHetEntry } from '../types/model'
import { bareStateName } from './hetValidation'
import { parseCall, builtinFields } from './calls'
import type {
  ModelFormState, ModelParam,
  HetBlock, HetState, HetEntry,
  ExogProcess, SSSpec, SSFixed, SSGuess,
  SolutionMethod, SolverType, SSSolverType,
} from '../types/model'

function uid(): string {
  return crypto.randomUUID()
}

type Dict = Record<string, unknown>

// ── The keys of a model file ─────────────────────────────────────────────────
// The keys that Helix's parser reads in each place of a model file (the
// constants of src/AgentsSchema.jl; tests/data.test.mjs holds the two lists to
// each other). A file with any other key is refused when it opens in the form
// (Vasudeva, 2026-12-05): the form has no field for such a key, so it would
// drop the key and what stands under it without a word, and the parser refuses
// the file in any case (HX-PARSE-SCHEMA-KEY).
const ENTRY = ['description', 'expression']
export const FILE_KEYS = {
  top:         ['name', 'function_file', 'agents', 'markets', 'calibration', 'exogenous_vars', 'solution'],
  agent:       ['agent_name', 'description', 'state_spec', 'policies', 'constraints', 'definitions', 'aggregates', 'entry'],
  state:       ['description', 'state', 'type', 'grid', 'transition', 'process', 'labels', 'equilibrium_distribution', 'envelope_var', 'envelope_condition'],
  entry:       ENTRY,
  market:      ['description', 'clearing_var', 'expression'],
  calibration: ['parameters', 'steady_states'],
  parameter:   ['param', 'value', 'description'],
  ss_section:  ['initial', 'ending'],
  ss_spec:     ['fixed', 'guesses', 'use'],
  shock:       ['description', 'variable', 'path'],
  solution:    ['method', 'solver', 'ss_solver', 'order', 'computational_params', 'ss_reduction', 'transition_reduction', 'vfi_acceleration', 'ordered_backward', 'jbi_mode', 'jbi_fd_h'],
  comp_param:  ['param', 'value', 'description'],
  comp_param_names: ['T', 'ε'],
}
// Each list of an agent, with the field that names its variable.
const AGENT_LISTS: [string, string][] = [
  ['policies', 'policy'], ['constraints', 'multiplier'], ['definitions', 'defined_var'], ['aggregates', 'aggregate_var'],
]
// The settings under `solution:` that the form has no field for. A file that
// has one keeps it: the form holds it as the file gives it and writes it back.
const SOLUTION_CARRIED = ['order', 'jbi_mode', 'vfi_acceleration', 'ordered_backward', 'jbi_fd_h']

const ticks = (keys: string[]) => keys.map(k => `\`${k}\``).join(', ')

function checkKeys(d: unknown, allowed: string[], where: string) {
  if (d == null || typeof d !== 'object' || Array.isArray(d)) return
  const unknown = Object.keys(d).filter(k => !allowed.includes(k)).sort()
  if (unknown.length === 0) return
  throw new Error(`Unknown key${unknown.length > 1 ? 's' : ''} ${ticks(unknown)} in ${where}. The keys that Helix reads here are ${ticks(allowed)}.`)
}

function checkEntryKeys(list: unknown, allowed: string[], where: string) {
  if (!Array.isArray(list)) return
  list.forEach((e, i) => checkKeys(e, allowed, `${where} entry ${i + 1}`))
}

// ── SS guess string parsing ───────────────────────────────────────────────────
// Handles formats: "1.0, (0.0, Inf)"  "0.99, [0.9, 1.0)"  or bare number

function parseSSGuess(raw: number | string): { value: string; bounds: string } {
  if (typeof raw === 'number') return { value: String(raw), bounds: '' }
  const commaIdx = raw.indexOf(',')
  if (commaIdx === -1) return { value: raw.trim(), bounds: '' }
  return {
    value:  raw.slice(0, commaIdx).trim(),
    bounds: raw.slice(commaIdx + 1).trim(),
  }
}

function parseSSGuesses(raw: Dict): SSGuess[] {
  return Object.entries(raw).map(([name, v]) => {
    const { value, bounds } = parseSSGuess(v as number | string)
    return { id: uid(), name, value, bounds }
  })
}

// `use: <location>` or `use: <location>, initial|ending` (ModelParser
// _parse_ss_spec). Anything else after the comma is kept in the location so
// the backend's HX-PARSE-USE-MALFORMED still fires on it.
function parseSSSpec(raw: Dict): SSSpec {
  const spec = emptySSSpec()
  if (raw.use != null) {
    const s = String(raw.use).trim()
    const idx = s.indexOf(',')
    const which = idx === -1 ? '' : s.slice(idx + 1).trim()
    if (which === 'initial' || which === 'ending') {
      spec.use = s.slice(0, idx).trim()
      spec.use_which = which
    } else {
      spec.use = s
    }
    spec.mode = 'provided'
  }
  spec.fixed   = parseSSFixed((raw.fixed ?? {}) as Dict)
  spec.guesses = parseSSGuesses((raw.guesses ?? {}) as Dict)
  return spec
}

function parseSSFixed(raw: Dict): SSFixed[] {
  return Object.entries(raw).map(([name, v]) => ({
    id: uid(), name, value: String(v),
  }))
}

// ── Heterogeneous block ───────────────────────────────────────────────────────

// A vector-valued dim field arrives either as a YAML array ([0.5, 0.5]) or a
// string (function name / bracket string) — normalize to the form's string.
// Whole numbers keep the decimal point the file gives them: [1.0, 0.0, 0.0],
// not [1, 0, 0] (the builder writes them back the same way).
function vectorFieldToString(raw: unknown): string {
  if (raw == null) return ''
  if (Array.isArray(raw)) return `[${raw.map(x => typeof x === 'number' && Number.isInteger(x) ? x.toFixed(1) : String(x)).join(', ')}]`
  return String(raw)
}

// The per-state entry fields moved to the block's `entry:` section
// (composable heterogeneity, stage 2b). Pre-launch there is no
// back-compatibility: a file that still gives one is refused with the words of
// the Julia parser (HX-PARSE-ENTRY, `moved`; src/message_registry.toml).
const MOVED_STATE_KEYS = ['entry_exog', 'entry_endog']

function checkMovedStateKeys(s: Dict) {
  for (const key of MOVED_STATE_KEYS) {
    if (s[key] == null) continue
    const d = String(s.state ?? '?')
    throw new Error(
      `The \`entry:\` section: state '${d}' gives \`${key}\`, which Helix no longer reads. ` +
      `Where entrants start is stated once, in the block's \`entry:\` section, under \`distribution:\`, ` +
      `as a vector of shares by position for each state. ` +
      `For entry at the first state of '${d}', write \`${d}: [1.0, 0.0, 0.0]\` under \`distribution:\`.`)
  }
}

// Keys of a state that Helix no longer reads (decision 13, 2026-12-03). Before
// the launch there is no back-compatibility: a file that still has one is
// refused, with what replaced it.
const RETIRED_STATE_KEYS: Record<string, string> = {
  grid_spec: 'The grid of a state is written under `grid:`, as a vector or as a function call such as `double_exponential(n = 200, grid_min = 0.0, grid_max = 200.0)`.',
  process_spec: 'An exogenous state has either `process:`, a function call such as `rouwenhorst_discretization(n = 7, ρ = 0.966, σ = 0.283)`, or `grid:` and `transition:`.',
  params: 'The arguments of a function are written in its call, as in `double_exponential(n = 200, grid_min = 0.0, grid_max = 200.0)`.',
}

// A vector as the file writes it under `grid:`: text, or a YAML list.
function gridValue(raw: unknown, d: string, key: string): string {
  if (typeof raw === 'string' || Array.isArray(raw)) return vectorFieldToString(raw)
  throw new Error(`State '${d}': \`${key}:\` takes a vector written out, such as \`[0.0, 0.5, 1.0]\`, or a function call (got ${yamlKind(raw)}).`)
}

// A matrix as the file writes it: text, a list of rows, or the list with one
// text entry that YAML makes of an unquoted `[1-f f; s 1-s]` (Helix's
// `_matrix_text` reads the same three).
function matrixValue(raw: unknown, d: string): string {
  if (typeof raw === 'string') return raw
  if (Array.isArray(raw)) {
    return raw.length > 0 && raw.every(r => Array.isArray(r))
      ? `[${(raw as unknown[][]).map(r => r.map(String).join(' ')).join('; ')}]`
      : `[${raw.map(String).join('; ')}]`
  }
  throw new Error(`State '${d}': \`transition:\` takes a matrix written out, such as \`[0.9 0.1; 0.2 0.8]\`, or a function call (got ${yamlKind(raw)}).`)
}

function parseHetState(s: Dict): HetState {
  checkMovedStateKeys(s)
  const d = String(s.state ?? '?')
  for (const [key, instead] of Object.entries(RETIRED_STATE_KEYS)) {
    if (key in s) throw new Error(`State '${d}' has \`${key}:\`, which Helix no longer reads. ${instead}`)
  }
  checkKeys(s, FILE_KEYS.state, `state '${d}'`)
  const type = (s.type as 'endogenous' | 'exogenous') ?? 'endogenous'
  const state: HetState = {
    id:          uid(),
    state:       String(s.state ?? ''),
    description: String(s.description ?? ''),
    type,
    spec:        type === 'endogenous' ? 'gridless' : 'manual_entry',
  }

  if (type === 'endogenous') {
    state.envelope_var = String(s.envelope_var ?? '')
    state.envelope_condition = String(s.envelope_condition ?? '')
    for (const key of ['transition', 'process', 'equilibrium_distribution']) {
      if (s[key] != null) throw new Error(`State '${d}': an endogenous state takes \`grid:\` only, the vector of its grid points. \`${key}:\` belongs to an exogenous state.`)
    }
    if (s.grid == null) return state
    if (typeof s.grid === 'object' && !Array.isArray(s.grid)) {
      throw new Error(`State '${d}': the grid of an endogenous state is one vector. The state's own name stands for its values in the equations.`)
    }
    const text = gridValue(s.grid, d, 'grid')
    const call = parseCall(text)
    if (call?.fn === 'double_exponential') {
      const f = builtinFields(call, ['n', 'grid_min', 'grid_max'], `State '${d}'`)
      return { ...state, spec: 'double_exponential', n: f.n, grid_min: f.grid_min, grid_max: f.grid_max }
    }
    return { ...state, spec: 'manual_entry', grids: [{ id: uid(), name: '', value: text }] }
  }

  // An exogenous state: `process:` alone, or the fields written out.
  if (s.process != null) {
    for (const key of ['grid', 'transition', 'equilibrium_distribution']) {
      if (s[key] != null) throw new Error(`State '${d}': \`process:\` gives the whole state from one function call, so \`${key}:\` cannot be written beside it. A state has either \`process:\` alone, or \`grid:\` and \`transition:\` (and \`equilibrium_distribution:\` when the matrix is the identity).`)
    }
    if (typeof s.process !== 'string') {
      throw new Error(`State '${d}': \`process:\` takes a function call, such as \`rouwenhorst_discretization(n = 7, ρ = 0.966, σ = 0.283)\` (got ${yamlKind(s.process)}).`)
    }
    const call = parseCall(s.process)
    if (call?.fn === 'rouwenhorst_discretization') {
      const f = builtinFields(call, ['n', 'ρ', 'σ'], `State '${d}'`)
      state.spec = 'rouwenhorst_discretization'
      state.n = f.n; state.rho = f['ρ']; state.sigma = f['σ']
    } else {
      state.spec = 'process_fn'
      state.process_call = s.process.trim()
    }
  } else {
    const g = s.grid
    if (g != null && typeof g === 'object' && !Array.isArray(g)) {
      state.grids = Object.entries(g as Dict).map(([name, v]) => ({ id: uid(), name, value: gridValue(v, d, `grid: ${name}`) }))
    } else {
      state.grids = g != null ? [{ id: uid(), name: '', value: gridValue(g, d, 'grid') }] : []
    }
    state.transition_matrix = s.transition != null ? matrixValue(s.transition, d) : ''
  }
  if (Array.isArray(s.labels)) state.labels = (s.labels as unknown[]).join(', ')
  if (s.equilibrium_distribution != null) state.equilibrium_distribution = vectorFieldToString(s.equilibrium_distribution)
  return state
}

// What a YAML value is, in the words of an error message.
function yamlKind(v: unknown): string {
  if (v === null) return 'nothing'
  if (Array.isArray(v)) return 'a list'
  if (typeof v === 'object') return 'a map'
  return `${typeof v === 'string' ? 'the string' : 'the value'} ${JSON.stringify(v)}`
}

const ENTRY_KEYS = ['mass', 'growth', 'distribution']

// The block's `entry:` section. The section's shape is checked here, with the
// words of the Julia parser (HX-PARSE-ENTRY), because the form cannot hold a
// section of another shape; the values themselves are checked by
// lib/hetValidation.ts and, at the solve, by Helix.
function parseEntry(raw: unknown, states: HetState[]): HetEntry {
  if (raw == null || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error(`The \`entry:\` section: it must be a map with the keys \`mass\`, \`growth\` and \`distribution\` (got ${yamlKind(raw)}).`)
  }
  const r = raw as Dict
  const unknownKeys = Object.keys(r).filter(k => !ENTRY_KEYS.includes(k)).sort()
  if (unknownKeys.length) {
    throw new Error(`The \`entry:\` section: unknown key(s) ${unknownKeys.map(k => `\`${k}\``).join(', ')}. The section takes \`mass\`, \`growth\` and \`distribution\`.`)
  }
  const entry = emptyHetEntry()
  if (r.mass != null)   entry.mass   = String(r.mass)
  if (r.growth != null) entry.growth = String(r.growth)
  const dist = r.distribution
  if (typeof dist === 'string') {
    entry.joint = dist
  } else if (dist != null && typeof dist === 'object' && !Array.isArray(dist)) {
    for (const [name, v] of Object.entries(dist as Dict)) {
      const value = vectorFieldToString(v)
      const st = states.find(x => bareStateName(x.state) === name)
      if (st) entry.by_state[st.id] = value
      else (entry.unknown ??= []).push({ id: uid(), name, value })
    }
  } else if (dist != null) {
    throw new Error(`The \`entry:\` section: \`distribution\` must be a map from state names to vectors (\`j: [1.0, 0.0, 0.0]\`), or a call to a function of the function file that returns the joint array, such as \`newborn_dist()\` (got ${yamlKind(dist)}).`)
  }
  return entry
}

function parseHetBlock(raw: Dict): HetBlock {
  const arr = (key: string) => (Array.isArray(raw[key]) ? raw[key] : []) as Dict[]

  const lhsOf = (e: string) => e.split('=')[0].trim()
  const where = `agent '${String(raw.agent_name ?? '?')}'`
  checkKeys(raw, FILE_KEYS.agent, where)
  for (const [list, field] of AGENT_LISTS) checkEntryKeys(raw[list], [field, ...FILE_KEYS.entry], `${where}, \`${list}:\``)
  const states = arr('state_spec').map(parseHetState)
  return {
    id: uid(),
    agent_name: String(raw.agent_name ?? 'Household'),
    ...(raw.description != null ? { description: String(raw.description) } : {}),
    state_spec: states,
    ...('entry' in raw ? { entry: parseEntry(raw.entry, states) } : {}),
    definitions: arr('definitions').map(d => ({
      id:          uid(),
      defined_var: String(d.defined_var ?? ''),
      description: String(d.description ?? ''),
      expression:  String(d.expression ?? ''),
    })),
    policies: arr('policies').map(p => ({
      id:          uid(),
      variable:    String(p.policy ?? ''),
      foc:         String(p.expression ?? ''),
      description: String(p.description ?? ''),
    })),
    constraints: arr('constraints').map(c => ({
      id:          uid(),
      description: String(c.description ?? ''),
      expression:  String(c.expression ?? ''),
      multiplier:  String(c.multiplier ?? ''),
    })),
    aggregates: arr('aggregates').map(a => ({
      id:            uid(),
      aggregate_var: String(a.aggregate_var ?? lhsOf(String(a.expression ?? ''))),
      description:   String(a.description ?? ''),
      expression:    String(a.expression ?? ''),
    })),
  }
}

// ── Exogenous processes ───────────────────────────────────────────────────────

function parseExogProcess(varName: string, raw: Dict): ExogProcess | null {
  if ('path_params' in raw) {
    throw new Error(`The path of '${varName}' has \`path_params:\`, which Helix no longer reads. The arguments of a path function are written in its call, as in \`path: "ar1_path(z_0 = 1.0, z_1 = 0.9, σ_e = 0.01)"\`.`)
  }
  checkKeys(raw, FILE_KEYS.shock, `the exogenous variable '${varName}'`)
  // A numeric path is a CONSTANT path (`path: 0.0` — the shock held at its
  // steady-state level). It must be tested for null, not truthiness: 0 is
  // falsy, and the old `!path` check silently dropped every such shock on
  // upload (2026-08-28 live pass, two-asset model: five of them).
  if (raw.path == null) return null
  if (typeof raw.path === 'number') {
    return { variable_name: varName, process_type: 'constant', level: raw.path }
  }
  // A path written out as a YAML list (Vasudeva, 2026-12-05) is kept as the
  // vector as Julia writes it, in the field of a path function; Helix reads both.
  if (Array.isArray(raw.path)) {
    return { variable_name: varName, process_type: 'custom', call: `[${raw.path.map(x => String(x).trim()).join(', ')}]` }
  }
  const path = String(raw.path).trim()
  if (!path) return null

  // The built-in AR(1) path; any other text is kept as it is written, as the
  // call to a path function of the function file.
  const call = parseCall(path)
  if (call?.fn === 'ar1_path') {
    const f = builtinFields(call, ['z_0', 'z_1', 'σ_e'], `The path of '${varName}'`)
    return { variable_name: varName, process_type: 'AR1', z0: f.z_0 ?? '', rho: f.z_1 ?? '', sigma: f['σ_e'] ?? '' }
  }
  return { variable_name: varName, process_type: 'custom', call: path }
}

// ── Main parser ───────────────────────────────────────────────────────────────

export function parseYaml(content: string): Partial<ModelFormState> {
  let doc: Dict
  try {
    // NFC, as Julia reads a name (Vasudeva, 2026-12-07): the form's checks
    // then compare the names that Helix compares.
    doc = yaml.load(content.normalize('NFC')) as Dict
  } catch {
    throw new Error('Invalid YAML: could not parse file.')
  }

  if (!doc || typeof doc !== 'object') throw new Error('YAML is empty or not an object.')

  const state = emptyFormState()

  // ── header ──────────────────────────────────────────────────────────────
  state.model_name    = String(doc.name ?? '')
  state.function_file = String(doc.function_file ?? '')

  // ── the layout ─────────────────────────────────────────────────────────
  // A model file has `agents:` (HX-PARSE-NO-AGENTS, in the parser's words).
  // Parameters and steady states sit under `calibration:`, and the exogenous
  // variables at the top level.
  if (!Array.isArray(doc.agents)) {
    throw new Error('This file has no `agents:` section. A Helix model file declares its agents under `agents:`, its markets under `markets:`, its exogenous variables under `exogenous_vars:`, and its parameters and steady states under `calibration:`.')
  }
  checkKeys(doc, FILE_KEYS.top, 'the top level of the file')
  const cal = (doc.calibration ?? {}) as Dict
  checkKeys(cal, FILE_KEYS.calibration, '`calibration:`')
  checkEntryKeys(cal.parameters, FILE_KEYS.parameter, '`parameters:`')
  checkEntryKeys(doc.markets, FILE_KEYS.market, '`markets:`')
  checkKeys(cal.steady_states, FILE_KEYS.ss_section, '`steady_states:`')
  for (const which of FILE_KEYS.ss_section) {
    checkKeys((cal.steady_states as Dict | undefined)?.[which], FILE_KEYS.ss_spec, `\`${which}:\` under \`steady_states:\``)
  }

  // ── parameters: a flat list ─────────────────────────────────────────────
  const paramList = (Array.isArray(cal.parameters) ? cal.parameters : []) as Dict[]
  state.model_params = paramList.map(p => ({
    id:          uid(),
    name:        String(p.param ?? ''),
    value:       (typeof p.value === 'number' ? p.value : String(p.value ?? '')),
    description: String(p.description ?? ''),
  })) satisfies ModelParam[]

  // ── agents and markets ──────────────────────────────────────────────────
  state.agents = (doc.agents as Dict[]).filter(a => a && typeof a === 'object').map(parseHetBlock)
  state.markets = ((Array.isArray(doc.markets) ? doc.markets : []) as Dict[]).map(m => ({
    id: uid(),
    description:  String(m.description ?? ''),
    clearing_var: String(m.clearing_var ?? ''),
    expression:   String(m.expression ?? ''),
  }))

  // ── exogenous variables and their paths ─────────────────────────────────
  const exogRaw = (Array.isArray(doc.exogenous_vars) ? doc.exogenous_vars : []) as Dict[]
  state.variables = exogRaw.map(v => ({
    id: uid(), name: String(v.variable ?? ''), description: String(v.description ?? ''),
  }))
  const procs: ExogProcess[] = []
  for (const v of exogRaw) {
    const proc = parseExogProcess(String(v.variable ?? ''), v)
    if (proc) procs.push(proc)
  }
  state.exog_processes = procs

  // ── steady_states ───────────────────────────────────────────────────────
  const ss = cal.steady_states as Dict | undefined
  if (ss) {
    const initial = ss.initial as Dict | undefined
    if (initial) {
      state.ss_initial = parseSSSpec(initial)
    }

    const ending = ss.ending as Dict | undefined
    if (ending) {
      state.ss_ending = parseSSSpec(ending)
      state.ss_same = false
    } else {
      state.ss_same = true
    }
  }

  // ── solution ────────────────────────────────────────────────────────────
  const sol = doc.solution as Dict | undefined
  if (sol) {
    checkKeys(sol, FILE_KEYS.solution, '`solution:`')
    checkEntryKeys(sol.computational_params, FILE_KEYS.comp_param, '`computational_params:`')
    const method = String(sol.method ?? 'perturbation')
    const solver = String(sol.solver ?? 'gmres')
    const ssSolver = String(sol.ss_solver ?? 'newton')
    // A value that Helix does not know is refused, in the words of its parser
    // (HX-PARSE-SOLUTION-UNKNOWN). Before, the form replaced it with the
    // default without a word.
    const known = (what: string, got: string, options: string[]) => {
      if (!options.includes(got)) throw new Error(`Unknown ${what} "${got}". Valid options: ${options.map(o => `"${o}"`).join(', ')}.`)
    }
    known('solution method', method, ['perfect_foresight', 'perturbation'])
    known('solver', solver, ['gmres', 'adaptive_richardson', 'chord', 'lm'])
    known('ss_solver', ssSolver, ['broyden', 'lm', 'newton', 'anderson'])
    const carried: Dict = {}
    for (const key of SOLUTION_CARRIED) if (sol[key] != null) carried[key] = sol[key]
    state.solution = {
      method: method as SolutionMethod,
      solver: solver as SolverType,
      ss_solver: ssSolver as SSSolverType,
      ss_reduction:         sol.ss_reduction         !== false,
      transition_reduction: sol.transition_reduction !== false,
      ...(sol.solver    != null ? { solver_in_file: true }    : {}),
      ...(sol.ss_solver != null ? { ss_solver_in_file: true } : {}),
      ...(Object.keys(carried).length ? { carried } : {}),
    }

    const compRaw = (Array.isArray(sol.computational_params) ? sol.computational_params : []) as Dict[]
    const descriptions: NonNullable<typeof state.computational.descriptions> = {}
    for (const cp of compRaw) {
      const name = String(cp.param ?? '')
      const desc = cp.description == null ? undefined : String(cp.description)
      if (name === 'T')                       { state.computational.T       = Number(cp.value ?? 300);          if (desc) descriptions.T = desc }
      if (name === 'ε')                       { state.computational.epsilon = String(cp.value ?? '1e-8');       if (desc) descriptions.epsilon = desc }
      if (name === 'dx') throw new Error('`computational_params:` has `dx`, which Helix no longer reads. Remove the entry.')
      if (!FILE_KEYS.comp_param_names.includes(name)) {
        throw new Error(`\`computational_params:\` has an entry for \`${name}\`. The parameters that Helix reads there are ${ticks(FILE_KEYS.comp_param_names)}.`)
      }
    }
    if (Object.keys(descriptions).length) state.computational.descriptions = descriptions
  }

  return state
}
