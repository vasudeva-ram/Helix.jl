// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// yamlBuilder.ts — converts ModelFormState to a Helix model file: `name:`,
// `function_file:`, `agents:`, `markets:`, `calibration:` (parameters and
// steady states), `exogenous_vars:`, `solution:`. No variable is declared up
// front: a variable is introduced where it is determined.

import yaml from 'js-yaml'
import type { ModelFormState, SSSpec, ModelParam, HetState, HetBlock } from '../types/model'
import { bareStateName } from './hetValidation'
import { writeCall } from './calls'

// ── Parameter value serialization ─────────────────────────────────────────────
// Rules (matching Julia ModelParser expectations):
//   - Pure number          → emit as YAML number
//   - STEADY() / STEADY(var) / HETERO(expr) / expressions like "1 / 1.005"
//                          → emit as quoted string

function serializeParamValue(val: number | string): number | string {
  if (typeof val === 'number') return val
  const trimmed = val.trim()
  const n = Number(trimmed)
  if (trimmed !== '' && !isNaN(n)) return n
  return trimmed
}

function buildParam(p: ModelParam): Record<string, unknown> {
  const entry: Record<string, unknown> = { param: p.name }
  if (p.description) entry.description = p.description
  entry.value = serializeParamValue(p.value)
  return entry
}

// ── An agent: it writes only the lists it has.
function buildAgent(hb: HetBlock): Record<string, unknown> {
  const block: Record<string, unknown> = { agent_name: hb.agent_name || 'Household' }
  if (hb.description?.trim()) block.description = hb.description
  if (hb.state_spec.length > 0) block.state_spec = hb.state_spec.map(buildState)
  // The entry: section sits after the states and before the policies, where
  // the OLG tutorial has it.
  const entry = buildEntry(hb)
  if (entry) block.entry = entry

  // A row with nothing in its variable and nothing in its equation is left
  // out. A row with one of the two is written as it stands, and Helix's parser
  // refuses it by name (HX-PARSE-ENTRY-HALF; Vasudeva, 2026-12-05): before, the
  // form left such a definition or aggregate out without a word.
  const policies = hb.policies.filter(p => p.variable.trim() || p.foc.trim()).map(p => ({
    ...(p.description ? { description: p.description } : {}),
    policy: p.variable,
    expression: p.foc,
  }))
  if (policies.length > 0) block.policies = policies

  const constraints = hb.constraints.filter(c => c.multiplier.trim() || c.expression.trim()).map(c => ({
    ...(c.description ? { description: c.description } : {}),
    ...(c.multiplier ? { multiplier: c.multiplier } : {}),
    expression: c.expression,
  }))
  if (constraints.length > 0) block.constraints = constraints

  const definitions = hb.definitions.filter(d => d.defined_var.trim() || d.expression.trim())
  if (definitions.length > 0) {
    block.definitions = definitions.map(d => ({
      ...(d.description ? { description: d.description } : {}),
      defined_var: d.defined_var,
      expression: d.expression,
    }))
  }

  const aggregates = hb.aggregates.filter(a => a.aggregate_var.trim() || a.expression.trim())
  if (aggregates.length > 0) {
    block.aggregates = aggregates.map(a => ({
      ...(a.description ? { description: a.description } : {}),
      aggregate_var: a.aggregate_var.trim() || a.expression.split('=')[0].trim(),
      expression: a.expression,
    }))
  }
  return block
}

/** The value a variable is fixed at in the steady state its path ends at
    (the ending one, or the only one), as the form holds it; '' when none. */
export function fixedValueOf(state: Pick<ModelFormState, 'ss_initial' | 'ss_ending' | 'ss_same'>, name: string): string {
  const spec = state.ss_same ? state.ss_initial : state.ss_ending
  return spec.fixed.find(f => f.name.trim() === name)?.value.trim() ?? ''
}

function buildExogVars(state: ModelFormState): Record<string, unknown>[] {
  const fixedAt = (name: string) => fixedValueOf(state, name)
  return state.variables
    .map(v => {
      const proc = state.exog_processes.find(p => p.variable_name === v.name)
      const entry: Record<string, unknown> = {
        variable: v.name,
        ...(v.description ? { description: v.description } : {}),
      }
      if (proc) {
        if (proc.process_type === 'AR1') {
          // An empty z₀ takes the value the variable is fixed at in the
          // steady state the path ends at.
          const z0 = (proc.z0 ?? '').trim() || fixedAt(v.name)
          entry.path = writeCall('ar1_path', [['z_0', z0], ['z_1', proc.rho], ['σ_e', proc.sigma]])
        } else if (proc.process_type === 'custom' && proc.call?.trim()) {
          entry.path = proc.call.trim()
        } else if (proc.process_type === 'constant') {
          entry.path = proc.level ?? 0.0   // numeric path = constant path
        }
      }
      return entry
    })
}

// ── Het-block states ──────────────────────────────────────────────────────────

// A bracketed numeric list like "[0.5, 0.5]" becomes a YAML array; anything
// else (a function name) stays a string.
function serializeVectorField(raw: string): unknown {
  const inner = raw.trim().replace(/^\[/, '').replace(/\]$/, '')
  const parts = inner.split(',').map(s => s.trim()).filter(Boolean)
  const nums = parts.map(Number)
  if (parts.length > 0 && nums.every(v => !isNaN(v))) return nums
  return raw.trim()
}

// The envelope pair rides on the endogenous state entry.
function withEnvelope(entry: Record<string, unknown>, s: HetState): Record<string, unknown> {
  if (s.type === 'endogenous') {
    entry.envelope_var = s.envelope_var ?? ''
    entry.envelope_condition = s.envelope_condition ?? ''
  }
  return entry
}

function buildState(s: HetState): Record<string, unknown> {
  const entry: Record<string, unknown> = { state: s.state }
  if (s.description) entry.description = s.description
  entry.type = s.type

  if (s.type === 'endogenous') {
    // An endogenous state takes `grid:` only; without one it has no grid.
    if (s.spec === 'double_exponential') {
      entry.grid = writeCall('double_exponential', [['n', s.n], ['grid_min', s.grid_min], ['grid_max', s.grid_max]])
    } else if (s.spec === 'manual_entry') {
      const v = (s.grids ?? []).find(x => x.value.trim())
      if (v) entry.grid = v.value.trim()
    }
    return withEnvelope(entry, s)
  }

  // An exogenous state has either `process:` alone, or the fields written out.
  const labels = () => {
    if (s.labels?.trim()) entry.labels = s.labels.split(',').map(l => l.trim()).filter(Boolean)
  }
  if (s.spec === 'rouwenhorst_discretization') {
    entry.process = writeCall('rouwenhorst_discretization', [['n', s.n], ['ρ', s.rho], ['σ', s.sigma]])
    labels()
  } else if (s.spec === 'process_fn') {
    if (s.process_call?.trim()) entry.process = s.process_call.trim()
    labels()
  } else {
    const vectors = (s.grids ?? []).filter(v => v.value.trim())
    if (vectors.length === 1) {
      // One vector has no name: the state's own name stands for its values.
      entry.grid = vectors[0].value.trim()
    } else if (vectors.length > 1) {
      entry.grid = Object.fromEntries(vectors.map((v, i) => [v.name.trim() || `vector_${i + 1}`, serializeVectorField(v.value)]))
    }
    if (s.transition_matrix?.trim()) entry.transition = s.transition_matrix.trim()
    labels()
    // Written only beside the fields that are entered by hand: `process:`
    // gives the whole state, the distribution included.
    if (s.equilibrium_distribution?.trim()) {
      entry.equilibrium_distribution = serializeVectorField(s.equilibrium_distribution)
    }
  }
  return entry
}

// ── The block's entry: section ────────────────────────────────────────────────

// `distribution:` (the function for the joint array when one is given, else
// one vector per state in the order of declaration), then `mass:` and
// `growth:`. Nothing is written when every field is empty. When the function
// has a value, the values in the fields for single states are discarded
// (Vasudeva, 2026-11-28): the function is written, and the form shows the
// per-state fields as disabled.
function buildEntry(hb: HetBlock): Record<string, unknown> | null {
  const e = hb.entry
  if (!e) return null
  const out: Record<string, unknown> = {}
  const joint = e.joint.trim()
  if (joint) {
    out.distribution = joint
  } else {
    const dist: Record<string, unknown> = {}
    for (const s of hb.state_spec) {
      const name = bareStateName(s.state)
      const v = e.by_state[s.id]?.trim()
      if (name && v) dist[name] = serializeVectorField(v)
    }
    for (const u of e.unknown ?? []) {
      if (u.name.trim() && u.value.trim()) dist[u.name.trim()] = serializeVectorField(u.value)
    }
    if (Object.keys(dist).length > 0) out.distribution = dist
  }
  if (e.mass.trim())   out.mass   = serializeParamValue(e.mass)
  if (e.growth.trim()) out.growth = serializeParamValue(e.growth)
  return Object.keys(out).length > 0 ? out : null
}

// ── Steady state ──────────────────────────────────────────────────────────────

function ssSpecToYaml(spec: SSSpec): Record<string, unknown> {
  const out: Record<string, unknown> = {}

  // Provided point: `use:` ALONE. The fixed/guess rows the form still holds
  // are deliberately not emitted — `use:` ⊕ `fixed:`/`guesses:` is a parse
  // error, and a provided point is the FULL point (nothing is reconstructed
  // from pins or guesses). An empty location is emitted as `use: ""` so the
  // parser stops loudly (HX-PARSE-USE-MALFORMED) instead of silently
  // searching with no guesses.
  if (spec.mode === 'provided') {
    const loc = spec.use.trim()
    out.use = spec.use_which && loc ? `${loc}, ${spec.use_which}` : loc
    return out
  }

  if (spec.fixed.length > 0) {
    const fixed: Record<string, unknown> = {}
    for (const f of spec.fixed) {
      // An empty value is not a value: `Number('')` is 0, and a variable held
      // at 0 without anyone having said so is what HX-PARSE-EXOG-NOVALUE is for.
      if (!f.name || !String(f.value).trim()) continue
      const n = Number(f.value)
      fixed[f.name] = isNaN(n) ? f.value : n
    }
    if (Object.keys(fixed).length > 0) out.fixed = fixed
  }

  if (spec.guesses.length > 0) {
    const guesses: Record<string, unknown> = {}
    for (const g of spec.guesses) {
      // A guess without a value is left out, as a fixed value is: `Number('')`
      // is 0, and nobody typed a guess of 0.
      if (!g.name || !String(g.value).trim()) continue
      if (g.bounds && g.bounds.trim()) {
        guesses[g.name] = `${g.value}, ${g.bounds.trim()}`
      } else {
        const n = Number(g.value)
        guesses[g.name] = isNaN(n) ? g.value : n
      }
    }
    if (Object.keys(guesses).length > 0) out.guesses = guesses
  }

  return out
}

// ── Main builder ──────────────────────────────────────────────────────────────

export function buildYaml(state: ModelFormState): string {
  const doc: Record<string, unknown> = {}
  doc.name = state.model_name || 'Untitled Model'
  if (state.function_file) doc.function_file = state.function_file
  doc.agents = state.agents.map(buildAgent)
  doc.markets = state.markets.filter(m => m.clearing_var.trim() || m.expression.trim()).map(m => ({
    ...(m.description ? { description: m.description } : {}),
    clearing_var: m.clearing_var,
    expression: m.expression,
  }))
  const ssBlock: Record<string, unknown> = { initial: ssSpecToYaml(state.ss_initial) }
  if (!state.ss_same) ssBlock.ending = ssSpecToYaml(state.ss_ending)
  doc.calibration = {
    parameters: state.model_params.map(buildParam),
    steady_states: ssBlock,
  }
  doc.exogenous_vars = buildExogVars(state)
  // The linear solver only comes into play on the nonlinear perfect-foresight
  // path; under perturbation the Jacobian is used directly. The reduction
  // opt-outs are written only when turned off: both default to true.
  doc.solution = buildSolution(state)
  return dumpYaml(doc)
}

function buildSolution(state: ModelFormState): Record<string, unknown> {
  return {
    method: state.solution.method,
    ...(state.solution.method === 'perfect_foresight' || state.solution.solver_in_file ? { solver: state.solution.solver } : {}),
    ...(state.solution.ss_solver !== 'newton' || state.solution.ss_solver_in_file ? { ss_solver: state.solution.ss_solver } : {}),
    ...(state.solution.ss_reduction ? {} : { ss_reduction: false }),
    ...(state.solution.transition_reduction ? {} : { transition_reduction: false }),
    ...(state.solution.carried ?? {}),
    computational_params: [
      { param: 'T',  description: state.computational.descriptions?.T       ?? 'Truncation horizon: number of transition periods', value: state.computational.T },
      { param: 'ε',  description: state.computational.descriptions?.epsilon ?? 'Convergence tolerance',                            value: parseFloat(state.computational.epsilon) },
    ],
  }
}

// NFC, the form in which Julia reads a name: an accented letter typed as a
// letter and a combining mark is written as one character where Unicode has
// one (Vasudeva, 2026-12-07).
function dumpYaml(doc: Record<string, unknown>): string {
  return polishYaml(yaml.dump(doc, {
    indent: 2,
    lineWidth: -1,        // never fold long descriptions onto multiple lines
    noRefs: true,
    quotingType: '"',
    forceQuotes: true,    // quote all string values, matching the hand-written examples
  })).normalize('NFC')
}

// ── Cosmetic post-processing toward the hand-written example style ────────────

// A block list of short values, inline: "[1.0, 0.0, 0.0]". Distribution
// weights read as floats in the examples (1 → 1.0); labels do not.
function inlineList(indent: string, key: string, items: string, floats: boolean): string {
  const vals = items.trimEnd().split('\n').map(l => {
    const v = l.replace(/^\s*- /, '').trim()
    return floats && /^-?\d+$/.test(v) ? `${v}.0` : v
  })
  return `${indent}${key}: [${vals.join(', ')}]\n`
}

function polishYaml(out: string): string {
  return out
    // js-yaml renders 1e-8 as "1.e-8" — valid, but the examples write 1.0e-8
    .replace(/: (\d+)\.e([+-]\d+)$/gm, ': $1.0e$2')
    // Short dim-level vectors print inline ([0.5, 0.5]) as in the examples,
    // not as block lists
    .replace(
      /^(\s*)(equilibrium_distribution|labels):\n((?:\1 {2}- .*\n)+)/gm,
      (_m, indent: string, key: string, items: string) => inlineList(indent, key, items, key !== 'labels'))
    // The same for the vectors under an entry: section's distribution:, whose
    // keys are the names of the states ("j: [1.0, 0.0, 0.0]"), and for the
    // named vectors under a state's grid: ("β: [0.9666, 0.9866]")
    .replace(
      /^( *)(distribution|grid):\n((?:\1 {2}.*\n)+)/gm,
      (_m, indent: string, key: string, body: string) => `${indent}${key}:\n` + body.replace(
        new RegExp(`^(${indent}  )([^\\s-].*):\\n((?:${indent}    - .*\\n)+)`, 'gm'),
        (_n, ind: string, key: string, items: string) => inlineList(ind, key, items, true)))
    // js-yaml quotes a key such as "n", which YAML 1.1 could read as a
    // boolean; Helix reads the names under grid: as text, and the examples
    // write them bare
    .replace(/^( *)grid:\n((?:\1 {2}.*\n)+)/gm,
      (m: string) => m.replace(/^( +)"([\p{L}_][\p{L}\p{M}\p{N}_]*)":/gmu, '$1$2:'))
}
