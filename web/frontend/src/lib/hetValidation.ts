// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// hetValidation.ts — the form's own checks of an agent's states and of its
// entry: section. For a state they are only what the form can know without
// Helix (a required field is empty, a bracket is missing); the rules about the
// values have one copy, in Helix's parser (Vasudeva, 2026-12-03). The form
// still reads a matrix that is written in numbers, to show what it asks for
// (the equilibrium distribution, the Entry section). Where the
// Julia parser has words for a problem (src/message_registry.toml), the
// message here uses them.

import type { HetBlock, HetState, ModelParam, Variable } from '../types/model'
import { parseCall } from './calls'

export interface HetIssue {
  level: 'error' | 'warning'
  stateId?: string      // issue anchors to a specific state card when set
  // 'entry': the block's Entry section; 'states': the agent's states as a
  // whole, shown under the table of states.
  section?: 'entry' | 'states'
  message: string
}

// ── Identifier extraction ─────────────────────────────────────────────────────

// Unicode-aware: matches Julia-style identifiers including Greek letters and
// subscripted names like σ_e. Excludes pure numbers.
const IDENT_RE = /[\p{L}_][\p{L}\p{M}\p{N}_]*/gu

// Names that may appear in expressions without being declared anywhere
const BUILTINS = new Set(['Inf', 'NaN', 'exp', 'log', 'sqrt', 'abs', 'min', 'max'])

function identifiers(expr: string): string[] {
  return [...new Set(expr.match(IDENT_RE) ?? [])].filter(id => !BUILTINS.has(id))
}

// ── Numeric parsing of bracketed lists and matrices ───────────────────────────

// "[0.5, 0.5]" → [0.5, 0.5]; returns null if any entry is non-numeric
export function parseNumericVector(raw: string): number[] | null {
  const inner = raw.trim().replace(/^\[/, '').replace(/\]$/, '')
  if (!inner.trim()) return null
  const parts = inner.split(',').map(s => s.trim()).filter(Boolean)
  const nums = parts.map(Number)
  return nums.every(n => !isNaN(n)) ? nums : null
}

// "[1.0 0.0; 0.0 1.0]" → [[1,0],[0,1]]; null if any entry is non-numeric
// (a symbolic matrix like "[1-f f; s 1-s]" is legal — it just can't be
// analyzed numerically here). A matrix is written as Julia writes it: spaces
// between the entries of a row, so one with commas is not read here.
export function parseNumericMatrix(raw: string): number[][] | null {
  const inner = raw.trim().replace(/^\[/, '').replace(/\]$/, '')
  if (!inner.trim()) return null
  const rows = inner.split(';').map(r => r.trim()).filter(Boolean)
  const mat = rows.map(r => r.split(/\s+/).filter(Boolean).map(Number))
  return mat.every(row => row.every(n => !isNaN(n))) ? mat : null
}

function isIdentity(mat: number[][]): boolean {
  return mat.every((row, i) =>
    row.every((v, j) => Math.abs(v - (i === j ? 1 : 0)) < 1e-12))
}

// Classify a numeric transition matrix by its row sums
function rowSumRegime(mat: number[][]): 'stochastic' | 'leaky' | 'invalid' {
  let leaky = false
  for (const row of mat) {
    const s = row.reduce((a, b) => a + b, 0)
    if (s > 1 + 1e-9) return 'invalid'
    if (s < 1 - 1e-9) leaky = true
  }
  return leaky ? 'leaky' : 'stochastic'
}

// ── A field that is written out: an array, or a call to a function ────────────

/** A field that calls a function of the function file: `my_grid(n = 7, ρ = 0.9)`,
    or `my_grid()`. A function is always called with its parentheses (decision
    13): a bare name is not a call. `argNames` are the names of the arguments,
    which are not names of the model. */
export interface FieldCall { fn: string; args: string; argNames: string[] }

const MATH_FNS = new Set(['exp', 'log', 'ln', 'log10', 'log2', 'sqrt', 'cbrt', 'abs', 'sign'])

/** The call in a field, or null for an array, an expression or a name. */
export function fieldCall(raw: string | undefined, _paramNames?: Set<string>): FieldCall | null {
  const call = parseCall(raw)
  if (!call || MATH_FNS.has(call.fn)) return null
  const v = (raw ?? '').trim()
  return { fn: call.fn, args: v.slice(v.indexOf('(') + 1, -1), argNames: call.args.map(a => a.name).filter(Boolean) }
}

// ── Known-symbol universe ─────────────────────────────────────────────────────

export function bareStateName(state: string): string {
  return state.replace(/\([+-]?\d+\)$/, '').trim()
}

export interface SymbolContext {
  variables: Variable[]      // aggregate endogenous + exogenous + dist aggregates
  params: ModelParam[]
  functionFile: string       // non-empty ⇒ user function names cannot be checked client-side
}

function knownSymbols(block: HetBlock, ctx: SymbolContext): Set<string> {
  const known = new Set<string>()
  for (const v of ctx.variables) if (v.name) known.add(v.name)
  for (const p of ctx.params) if (p.name) known.add(p.name)
  for (const s of block.state_spec) {
    const bare = bareStateName(s.state)
    if (bare) known.add(bare)
    for (const sv of s.grids ?? []) if (sv.name) known.add(sv.name)
    if (s.envelope_var) known.add(s.envelope_var)
  }
  for (const d of block.definitions) if (d.defined_var) known.add(d.defined_var)
  for (const p of block.policies) if (p.variable) known.add(p.variable)
  for (const c of block.constraints) if (c.multiplier) known.add(c.multiplier)
  return known
}

// ── Transition-matrix status (used for the inline hint in the state card) ─────

export type MatrixStatus =
  | { kind: 'empty' }
  | { kind: 'function'; fn: string }     // returned by a function when the model is built
  | { kind: 'symbolic'; symbols: string[]; unknown: string[] }
  | { kind: 'numeric'; n: number; regime: 'stochastic' | 'leaky' | 'invalid'; identity: boolean }
  | { kind: 'malformed' }

export function analyzeTransitionMatrix(
  raw: string | undefined, block: HetBlock, ctx: SymbolContext,
): MatrixStatus {
  if (!raw || !raw.trim()) return { kind: 'empty' }
  const call = fieldCall(raw, new Set(ctx.params.map(p => p.name)))
  if (call) return { kind: 'function', fn: call.fn }
  const mat = parseNumericMatrix(raw)
  if (mat) {
    const lens = new Set(mat.map(r => r.length))
    if (lens.size !== 1 || mat.length !== [...lens][0]) return { kind: 'malformed' }
    return { kind: 'numeric', n: mat.length, regime: rowSumRegime(mat), identity: isIdentity(mat) }
  }
  const syms = identifiers(raw)
  const known = knownSymbols(block, ctx)
  const unknown = ctx.functionFile ? [] : syms.filter(s => !known.has(s))
  return { kind: 'symbolic', symbols: syms, unknown }
}

// ── Full block validation ─────────────────────────────────────────────────────

export function validateHetBlock(block: HetBlock, ctx: SymbolContext): HetIssue[] {
  const issues: HetIssue[] = []
  const stateNames = block.state_spec.map(s => bareStateName(s.state)).filter(Boolean)
  const dupStates = stateNames.filter((n, i) => stateNames.indexOf(n) !== i)
  for (const d of [...new Set(dupStates)]) {
    issues.push({ level: 'error', message: `The state variable "${d}" is declared twice.` })
  }

  for (const s of block.state_spec) {
    const label = s.state || '(unnamed state)'

    // Spec/type compatibility
    if (s.type === 'endogenous' && s.spec === 'rouwenhorst_discretization') {
      issues.push({ level: 'error', stateId: s.id,
        message: `${label}: the Rouwenhorst discretization is for an exogenous state. An endogenous state has a double-exponential grid, a grid written out or returned by a function, or no grid.` })
    }
    if (s.type === 'exogenous' && ['double_exponential', 'gridless'].includes(s.spec)) {
      issues.push({ level: 'error', stateId: s.id,
        message: `${label}: an exogenous state needs the Rouwenhorst discretization, a function, or its grid and transition matrix written out.` })
    }

    // Endogenous states are written with a lag: a(-1)
    if (s.type === 'endogenous' && s.state && !/\(-\d+\)$/.test(s.state.trim())) {
      issues.push({ level: 'warning', stateId: s.id,
        message: `${label}: an endogenous state is written with an explicit lag, for example "${s.state.trim()}(-1)".` })
    }
    // The envelope pair: every endogenous state carries exactly one.
    if (s.type === 'endogenous') {
      const ev = (s.envelope_var ?? '').trim()
      const ec = (s.envelope_condition ?? '').trim()
      if (!ev || !ec) {
        issues.push({ level: 'error', stateId: s.id,
          message: `${label}: an endogenous state needs an envelope variable and an envelope condition. Name the envelope variable (for example "V${bareStateName(s.state) || 'a'}"), and write its condition.` })
      } else if (ec.split('=')[0].trim() !== ev) {
        issues.push({ level: 'error', stateId: s.id,
          message: `${label}: the envelope condition must have the form "${ev} = …", with the envelope variable on the left-hand side.` })
      }
    }
    if (s.type === 'exogenous' && /\([+-]?\d+\)$/.test(s.state.trim())) {
      issues.push({ level: 'warning', stateId: s.id,
        message: `${label}: an exogenous state is written as a plain name, without a lag.` })
    }

    // What follows is only what the form can know without Helix (Vasudeva,
    // 2026-12-03): a required field is empty, a bracket is missing, a call
    // has no function file to call into. Every rule about the values
    // themselves has one copy, in Helix's parser, and its message is shown
    // when the checks run.
    const err = (message: string) => issues.push({ level: 'error', stateId: s.id, message: `${label}: ${message}` })
    const empty = (v: string | undefined) => !(v ?? '').trim()
    const missing = (fields: [string, string | undefined][]) => fields.filter(([, v]) => empty(v)).map(([k]) => k)
    const needs = (what: string, names: string[]) => {
      if (names.length) err(`${what} needs ${names.join(', ')}.`)
    }
    const checkField = (what: string, v: string | undefined) => {
      const t = (v ?? '').trim()
      if (!t) return
      if (t.startsWith('[') !== t.endsWith(']')) err(`${what} is missing a bracket.`)
      const call = fieldCall(t)
      if (call && !ctx.functionFile) {
        err(`${what} calls the function "${call.fn}", which needs a function file. Name one in the Model section.`)
      }
    }

    if (s.spec === 'double_exponential') {
      needs('the double-exponential grid', missing([['the number of points (n)', s.n], ['the grid min', s.grid_min], ['the grid max', s.grid_max]]))
    } else if (s.spec === 'rouwenhorst_discretization') {
      needs('the Rouwenhorst discretization', missing([['the number of points (n)', s.n], ['ρ', s.rho], ['σ', s.sigma]]))
    } else if (s.spec === 'process_fn') {
      if (empty(s.process_call)) err('the function call is empty.')
      else if (!fieldCall(s.process_call)) err('the function is called with its parentheses, with its arguments between them if it takes any, for example "my_process()".')
      else checkField('the process', s.process_call)
    } else if (s.spec === 'manual_entry' && s.type === 'endogenous') {
      const v = (s.grids ?? []).find(x => x.value.trim())
      if (!v) err('the grid is empty. Write it as a vector, or as a call to a function in the function file.')
      else checkField('the grid', v.value)
    } else if (s.spec === 'manual_entry') {
      const vectors = (s.grids ?? []).filter(v => v.value.trim())
      if (vectors.length === 0) err('the grid is empty.')
      if (vectors.length > 1) {
        if (vectors.some(v => !v.name.trim())) {
          err('with more than one grid vector, every vector needs the name by which the equations refer to it.')
        }
        const names = vectors.map(v => v.name.trim()).filter(Boolean)
        for (const dup of [...new Set(names.filter((n, i) => names.indexOf(n) !== i))]) {
          err(`the grid vector name "${dup}" is used twice.`)
        }
      }
      for (const v of vectors) checkField(v.name && vectors.length > 1 ? `the grid vector "${v.name}"` : 'the grid', v.value)
      if (empty(s.transition_matrix)) err('the transition matrix is empty.')
      else checkField('the transition matrix', s.transition_matrix)
      const status = analyzeTransitionMatrix(s.transition_matrix, block, ctx)
      if (status.kind === 'numeric' && status.identity && empty(s.equilibrium_distribution)) {
        err('the transition matrix is the identity, so no agent ever moves along this state, and the matrix cannot determine the share of the population at each point. Give the equilibrium distribution.')
      }
      checkField('the equilibrium distribution', s.equilibrium_distribution)
    }
  }

  issues.push(...validateAgentStates(block, ctx))
  issues.push(...validateEntry(block, ctx))
  return issues
}

// ── The states of the agent as a whole (DECIDED Vasudeva 2026-11-27) ──────────

/** Whether a state's transition is known, in the form, to be the identity, or
    to move agents. A matrix returned by a function, or written in parameters,
    is known only when the model is built. */
export function transitionKind(s: HetState, block: HetBlock, ctx: SymbolContext): 'identity' | 'moves' | 'unknown' {
  if (s.type !== 'exogenous') return 'unknown'
  if (s.spec === 'rouwenhorst_discretization') return 'moves'
  if (s.spec !== 'manual_entry') return 'unknown'   // a function's matrix is known when Helix calls it
  const status = analyzeTransitionMatrix(s.transition_matrix, block, ctx)
  if (status.kind === 'numeric') return status.identity ? 'identity' : status.regime === 'invalid' ? 'unknown' : 'moves'
  const r = entryRole(s, block, ctx)
  return r.role === 'ergodic' ? 'moves' : 'unknown'   // a dynamic matrix moves agents
}

/** An agent with a grid needs an exogenous state whose transition matrix is not
    the identity matrix (HX-PARSE-GRID-UNMOVED); an agent whose endogenous
    states have no grid needs identity matrices only (HX-PARSE-GL-IDENTITY). */
function validateAgentStates(block: HetBlock, ctx: SymbolContext): HetIssue[] {
  const out: HetIssue[] = []
  const agent = block.agent_name.trim() || 'The agent'
  const endo = block.state_spec.filter(s => s.type === 'endogenous')
  const exo = block.state_spec.filter(s => s.type === 'exogenous')
  const named = (xs: HetState[]) => xs.map(s => `"${bareStateName(s.state) || 'unnamed'}"`).join(', ')
  const gridded = endo.filter(s => s.spec !== 'gridless')
  const kinds = exo.map(s => transitionKind(s, block, ctx))
  if (gridded.length > 0 && kinds.every(k => k === 'identity')) {
    const g = named(gridded)
    out.push({ level: 'error', section: 'states', message: exo.length === 0
      ? `${agent} has a grid for ${g}, but no exogenous state. Agents in the same position then make the same choices in every period, and the model does not determine the equilibrium distribution. Add an exogenous state whose transition matrix is not the identity matrix, such as a Rouwenhorst process for productivity, or choose None for the grid.`
      : `${agent} has a grid for ${g}, but every exogenous state has the identity matrix as its transition matrix, so no agent moves between the points of the grid. Agents in the same position then make the same choices in every period, and the model does not determine the equilibrium distribution. Add an exogenous state whose transition matrix is not the identity matrix, or choose None for the grid.` })
  }
  if (endo.length > 0 && gridded.length === 0 && exo.length > 0) {
    const moving = exo.filter((_, k) => kinds[k] === 'moves')
    if (moving.length > 0) {
      const g = named(endo)
      out.push({ level: 'error', section: 'states',
        message: `${g} has no grid, so the transition matrix of every exogenous state of ${agent} must be the identity matrix. The transition matrix of ${named(moving)} is not the identity matrix. To let agents move between groups, give ${g} a grid.` })
    }
  }
  return out
}

// ── The block's entry: section ────────────────────────────────────────────────

/** How a state takes part in the Entry section, read off its specification as
    the Julia parser reads the kind of a transition:
      leaky      — a numeric matrix with a row that sums to less than 1;
      ergodic    — Rouwenhorst, a numeric stochastic matrix, or a matrix that
                   reads model variables (a dynamic transition; left out, it
                   takes its stationary distribution at the steady state);
      frozen     — the identity matrix;
      endogenous — an endogenous state;
      unknown    — the form cannot tell: the matrix is returned by a function,
                   or written in parameters only.
    `byFunction` marks those two (a matrix that may be leaky, the way a leaky
    age dimension is often written: a survival probability
    `[0 s 0; 0 0 s; 0 0 0]`): in an Entry section opened with its link, they
    sit with the leaky states, above the fold. */
export interface EntryRole {
  role: 'leaky' | 'ergodic' | 'frozen' | 'endogenous' | 'unknown'
  byFunction?: boolean
}

export function entryRole(s: HetState, block: HetBlock, ctx: SymbolContext): EntryRole {
  if (s.type === 'endogenous') return { role: 'endogenous' }
  if (s.spec === 'rouwenhorst_discretization') return { role: 'ergodic' }
  if (s.spec === 'process_fn') return { role: 'unknown', byFunction: true }
  if (s.spec !== 'manual_entry') return { role: 'unknown' }
  const raw = (s.transition_matrix ?? '').trim()
  const status = analyzeTransitionMatrix(raw, block, ctx)
  if (status.kind === 'numeric') {
    if (status.identity) return { role: 'frozen' }
    if (status.regime === 'leaky') return { role: 'leaky' }
    if (status.regime === 'stochastic') return { role: 'ergodic' }
    return { role: 'unknown' }
  }
  if (status.kind === 'function') return { role: 'unknown', byFunction: true }
  if (status.kind === 'symbolic') {
    if (!raw.startsWith('[')) return { role: 'unknown', byFunction: true }
    const params = new Set(ctx.params.map(p => p.name))
    // A symbol that is not a parameter is a model variable: a dynamic transition.
    if (status.symbols.some(x => !params.has(x))) return { role: 'ergodic' }
    return { role: 'unknown', byFunction: true }
  }
  return { role: 'unknown' }
}

/** The number of grid points of a state, when the form can tell. */
export function statePoints(s: HetState, block: HetBlock, ctx: SymbolContext): number | null {
  if (s.spec === 'double_exponential' || s.spec === 'rouwenhorst_discretization') {
    return /^\d+$/.test((s.n ?? '').trim()) ? Number(s.n) : null   // n may be an expression in parameters
  }
  if (s.spec !== 'manual_entry') return null
  const status = analyzeTransitionMatrix(s.transition_matrix, block, ctx)
  if (status.kind === 'numeric') return status.n
  const lens = (s.grids ?? []).map(v => parseNumericVector(v.value)?.length).filter((n): n is number => n != null)
  return lens.length ? lens[0] : null
}

/** Whether the Entry section has any value in it. */
export function entryHasContent(block: HetBlock): boolean {
  const e = block.entry
  if (!e) return false
  return !!(e.joint.trim() || e.mass.trim() || e.growth.trim()
    || block.state_spec.some(s => e.by_state[s.id]?.trim())
    || (e.unknown ?? []).some(u => u.name.trim() || u.value.trim()))
}

/** Whether the Entry section shows by itself (DECIDED Vasudeva 2026-11-28):
    when a state's matrix is known to be leaky, or when the section has a value
    (a loaded file's entry: section, so that nothing in it is hidden).
    Otherwise — a matrix from a function or in parameters, which may or may not
    be leaky — a link under the table of states opens it (HetBlockSection). The
    Weil case (no leaky state, `growth` above 1) is not offered in v1.0. */
export function entryShown(block: HetBlock, ctx: SymbolContext): boolean {
  if (entryHasContent(block)) return true
  return block.state_spec.some(s => entryRole(s, block, ctx).role === 'leaky')
}

const isBareName = (v: string) => /^[\p{L}_][\p{L}\p{M}\p{N}_]*$/u.test(v.trim())
const fmt = (x: number) => String(Math.round(x * 1e8) / 1e8)

function validateEntry(block: HetBlock, ctx: SymbolContext): HetIssue[] {
  const out: HetIssue[] = []
  const e = block.entry
  const roles = block.state_spec.map(s => entryRole(s, block, ctx))
  const named = (s: HetState) => !!e?.by_state[s.id]?.trim()
  const joint = e?.joint.trim() ?? ''
  const err = (message: string, level: HetIssue['level'] = 'error') =>
    out.push({ level, section: 'entry', message: `The \`entry:\` section: ${message}` })
  const params = new Set(ctx.params.map(p => p.name))
  const vars = new Set(ctx.variables.map(v => v.name))

  // A leaky state must be named (HX-PARSE-ENTRY, leaky_unnamed).
  const missing = block.state_spec.filter((s, k) => roles[k].role === 'leaky' && !named(s) && bareStateName(s.state))
  if (missing.length && !joint) {
    const d = bareStateName(missing[0].state)
    err(`agents leave this agent's distribution along ${missing.map(s => `\`${bareStateName(s.state)}\``).join(', ')} (a row of the transition matrix sums to less than one), so the agent's \`entry:\` section must say where entrants start along each. Under \`distribution:\`, give a vector of shares by state, for example \`${d}: [1.0, 0.0, 0.0]\` for entry at the first state.`)
  }
  if (!e) return out

  // With the function for the joint distribution, the values of the single
  // states are discarded (Vasudeva 2026-11-28; yamlBuilder.ts writes the
  // function only): nothing to check on them.

  // The names an expression in parameters reads (HX-PARSE-ENTRY, reads_var
  // and unknown_sym).
  const checkRefs = (key: string, v: string) => {
    // A call to a function of the function file, as in the fields of manual
    // entry (2026-11-28): a function file, and arguments in parameters.
    const call = isBareName(v) ? null : fieldCall(v, params)
    if (call) {
      if (!ctx.functionFile) err(`\`${key}\` calls the function \`${call.fn}\`, which needs a function file. Name one in the Model section.`)
      const reads = identifiers(call.args).filter(x => !call.argNames.includes(x) && vars.has(x) && !params.has(x))
      if (reads.length) err(`\`${key}\`: an argument of \`${call.fn}\` uses the model variable(s) ${reads.join(', ')}. An argument is a number or an expression in parameters, because Helix calls the function once, when it reads the model.`)
      return
    }
    const ids = identifiers(v)
    const reads = ids.filter(x => vars.has(x) && !params.has(x))
    if (reads.length) err(`\`${key}\` reads the model variable(s) ${reads.join(', ')}. Helix does not yet solve a model whose entry changes with the model variables. Write it in parameters only.`)
    for (const x of ids.filter(y => !params.has(y) && !vars.has(y))) {
      // A name alone is a parameter. A function is called with its parentheses
      // (decision 13; HX-PARSE-DIMFN-CALL, `bare`).
      err(isBareName(v)
        ? `\`${key}\` is the name \`${x}\`, which is not a parameter of the model. A function of the function file is called with its parentheses: \`${x}()\`.`
        : `\`${key}\` uses \`${x}\`, which is not a parameter of the model.`)
    }
  }

  // The vector of each named state (HX-PARSE-PROBVEC; HX-PARSE-ENTRY, frozen_named).
  if (!joint) {
    block.state_spec.forEach((s, k) => {
      const raw = e.by_state[s.id]?.trim()
      const d = bareStateName(s.state)
      if (!raw || !d) return
      const key = `distribution: ${d}`
      const vec = parseNumericVector(raw)
      if (!vec) { checkRefs(key, raw); return }
      const n = statePoints(s, block, ctx)
      if (n != null && vec.length !== n) err(`\`${key}\` has length ${vec.length}, expected ${n} (= number of grid points).`)
      if (vec.some(x => x < -1e-12)) err(`\`${key}\` has negative entries.`)
      const sum = vec.reduce((a, b) => a + b, 0)
      if (Math.abs(sum - 1) >= 1e-8) err(`\`${key}\` sums to ${fmt(sum)}, must sum to 1.`)
      if (roles[k].role === 'frozen') {
        const mu = parseNumericVector(s.equilibrium_distribution ?? '')
        if (mu && mu.length === vec.length && vec.some((x, i) => Math.abs(x - mu[i]) > 1e-10)) {
          err(`\`${key}\` gives [${vec.join(', ')}], and '${d}' is a permanent type with \`equilibrium_distribution\` [${mu.join(', ')}]. Every type leaves at the same rate, so the shares of entrants and of the population are one fact. Remove the line, or make the two agree.`)
        }
      }
    })
    // A name in a loaded file that is not a state (HX-PARSE-ENTRY, unknown_state).
    const names = block.state_spec.map(s => `\`${bareStateName(s.state)}\``).join(', ')
    for (const u of e.unknown ?? []) {
      if (!u.name.trim()) continue
      err(`\`distribution\` names \`${u.name}\`, which is not a state of this agent. Its states are ${names}.`)
    }
  } else if (isBareName(joint)) {
    err(`\`distribution\` is the name \`${joint}\`. A function of the function file is called with its parentheses: \`${joint}()\`.`)
  } else if (!fieldCall(joint, params)) {
    err(`\`distribution\` must be a map from state names to vectors (\`j: [1.0, 0.0, 0.0]\`), or a call to a function of the function file that returns the joint array, such as \`newborn_dist()\` (got ${JSON.stringify(joint)}).`)
  } else if (!ctx.functionFile) {
    err(`\`distribution\` calls the function \`${fieldCall(joint, params)!.fn}\`, which needs a function file. Name one in the Model section.`)
  }

  // mass and growth (HX-SS-ENTRY-VALUE, mass and growth).
  for (const key of ['mass', 'growth'] as const) {
    const v = e[key].trim()
    if (!v) continue
    const x = Number(v)
    if (isNaN(x)) { checkRefs(key, v); continue }
    if (key === 'mass' && !(x >= 0)) err(`the entry mass \`mass\` is ${v}. It must be a finite number of at least zero.`)
    if (key === 'growth' && !(x > 0)) err(`the normalisation \`growth\` is ${v}. It must be a finite number above zero.`)
  }

  // Entry where no agent leaves (HX-PARSE-ENTRY, no_exit): only when the form
  // can read every transition, and growth is not above 1.
  const g = e.growth.trim() ? Number(e.growth) : 1
  if (entryHasContent(block) && roles.every(r => r.role !== 'leaky' && r.role !== 'unknown') && !isNaN(g) && g <= 1) {
    err(`no agent leaves this agent's distribution: no state has a transition matrix with a row that sums to less than one, so no agent can enter. Remove the section, or give a state along which agents leave.`)
  }
  return out
}
