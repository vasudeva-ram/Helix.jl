// V4 (Docs/form_redesign_spec.md §10): build every model from a blank form.
//
//   node tests/browser/v4-build.mjs [model-id …]
//
// For each model (the 17 tutorial files and the coverage fixture) the driver
// reads the form state with the frozen parser, then enters it into the NEW
// form as a user would — "Build a new model", the name, "Start building", and
// every agent, row, field and choice through the controls — and compares the
// YAML view, and once the Download YAML of the Form view, with the basis.
//
// The basis (agreed with Vasudeva, 2026-11-14): the golden, with the settings
// that have no control in the form (§9.6, round-trip only) as a blank form
// leaves them — solver_in_file and ss_solver_in_file unset, the standard
// descriptions of T and ε. It is computed by the frozen data layer from the
// golden; the golden files are not changed. (Since 2026-12-03 a path function
// is one call, arguments included, so the form can enter all of it.)
//
// Runs on a server of its own with the local answer and a mock of
// POST /api/store (function files and saved steady states can be chosen).
import { mkdirSync, writeFileSync, readFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { launch, YAML_VIEW_TEXT } from './cdp.mjs'
import { startServer } from './server.mjs'
import { fill, choose, focusIs, noOpenRow, openSection, captureDownload } from './form.mjs'
import { loadDataLayer } from '../support/datalayer.mjs'
import { allModels } from '../support/models.mjs'

const q = JSON.stringify
const only = process.argv.slice(2)
const models = allModels().filter(m => !only.length || only.includes(m.id))
const dl = await loadDataLayer()

/** The golden as a form typed from blank writes it (see above). */
export function basisFor(golden) {
  const f = { ...dl.emptyFormState(), ...dl.parseYaml(golden) }
  f.solution = { ...f.solution }
  delete f.solution.solver_in_file
  delete f.solution.ss_solver_in_file
  f.computational = { ...f.computational }
  delete f.computational.descriptions
  return dl.buildYaml(f)
}

// Files chosen with the file pickers: their names are what the model names.
const FILES = join(tmpdir(), 'helix-form-v4-files')
mkdirSync(FILES, { recursive: true })
const fileNamed = name => { const p = join(FILES, name); writeFileSync(p, '# a test file\n'); return p }

const OPEN = '.ft-row-wrap.open'
let typedBeta = false   // once: \beta then Tab, instead of β

/** Types an expression; the first β of the run is typed as \beta then Tab. */
async function typeExpr(b, text) {
  const i = text.indexOf('β')
  if (typedBeta || i < 0) { await b.insertText(text); return }
  typedBeta = true
  if (i > 0) await b.insertText(text.slice(0, i))
  await b.insertText('\\beta')
  await b.key('Tab')
  if (i + 1 < text.length) await b.insertText(text.slice(i + 1))
}

async function fillExpr(b, sel, text) {
  await b.click(sel)
  await b.eval(`document.activeElement.select()`)
  if (!text) { await b.key('Backspace'); return }
  await typeExpr(b, text)
}

// ── Agents ────────────────────────────────────────────────────────────────────

const KINDS = [
  { list: 'policies',    add: '+ Policies',    table: 'Policies',    h: ['Policy', 'FOC/Policy equation'],               sym: 'variable',      expr: 'foc' },
  { list: 'constraints', add: '+ Constraints', table: 'Constraints', h: ['Multiplier', 'Constraint'],              sym: 'multiplier',    expr: 'expression', exprFirst: true },
  { list: 'definitions', add: '+ Definitions', table: 'Definitions', h: ['Defines', 'Definition'],                 sym: 'defined_var',   expr: 'expression' },
  { list: 'aggregates',  add: '+ Aggregates',  table: 'Aggregates',  h: ['Aggregate', 'Sum over the distribution'], sym: 'aggregate_var', expr: 'expression' },
]

async function num(b, label, v) {
  await fill(b, `${OPEN} input[aria-label=${q(label)}]`, v == null ? '' : String(v))
}

// The label of each choice of a state's grid or set-up (HetBlockSection.tsx).
const CHOICE = {
  endogenous: { gridless: 'None', double_exponential: 'Double-exponential', manual_entry: 'Vector or function' },
  exogenous: { rouwenhorst_discretization: 'Rouwenhorst discretization', process_fn: 'Custom function', manual_entry: 'Enter manually' },
}

async function enterState(b, s) {
  await focusIs(b, 'State')
  await b.insertText(s.state)
  if (s.description) await fill(b, `${OPEN} input[aria-label="Description"]`, s.description)
  if (s.type !== 'endogenous') await choose(b, `${OPEN} select[aria-label="Type"]`, s.type)
  const dflt = s.type === 'endogenous' ? 'double_exponential' : 'rouwenhorst_discretization'
  if (s.spec !== dflt) await b.click(`${OPEN} [role=radio]`, CHOICE[s.type][s.spec])
  if (s.spec === 'double_exponential') {
    await num(b, 'Points (n)', s.n); await num(b, 'Grid min', s.grid_min); await num(b, 'Grid max', s.grid_max)
  } else if (s.spec === 'rouwenhorst_discretization') {
    await num(b, 'Points (n)', s.n); await num(b, 'ρ (persistence)', s.rho); await num(b, 'σ (std. deviation)', s.sigma)
  } else if (s.spec === 'process_fn') {
    await fill(b, `${OPEN} input[aria-label="Function call"]`, s.process_call ?? '')
  } else if (s.spec === 'manual_entry' && s.type === 'endogenous') {
    // An endogenous state from a vector or a function: one field.
    await fill(b, `${OPEN} input[aria-label="Grid vector"]`, s.grids?.[0]?.value ?? '')
  } else if (s.spec === 'manual_entry') {
    // The names show from the second vector on, so every vector is added first.
    const vs = s.grids ?? []
    for (let i = 1; i < vs.length; i++) await b.click(`${OPEN} button`, '+ Add grid vector')
    for (const [i, v] of vs.entries()) {
      if (vs.length > 1) await fill(b, `${OPEN} input[aria-label="Name of grid vector ${i + 1}"]`, v.name)
      await fill(b, `${OPEN} input[aria-label="Values of grid vector ${i + 1}"]`, v.value)
    }
    if (s.transition_matrix) await fill(b, `${OPEN} input[aria-label="Transition matrix"]`, s.transition_matrix)
    // The two optional fields are closed until asked for (the distribution
    // opens by itself for an identity matrix).
    for (const [key, label, add] of [['equilibrium_distribution', 'Equilibrium Distribution', '+ Add equilibrium distribution'],
      ['labels', 'Index Labels', '+ Add index labels']]) {
      if (!s[key]) continue
      if (!(await b.exists(`${OPEN} input[aria-label=${q(label)}]`))) await b.click(`${OPEN} button`, add)
      await fill(b, `${OPEN} input[aria-label=${q(label)}]`, s[key])
    }
  }
  if (s.type === 'endogenous' && s.envelope_var) {
    await b.click(`${OPEN} button`, '+ Add the envelope variable and condition')
    await fill(b, `${OPEN} input[aria-label="Envelope variable"]`, s.envelope_var)
    await fillExpr(b, `${OPEN} input[aria-label="Envelope condition"]`, s.envelope_condition ?? '')
  }
  await b.click(`${OPEN} input[aria-label="State"]`)
  await b.key('Enter')
  await noOpenRow(b)
}

// The Entry section of the agent (Docs/entry_form_spec.md): it shows by itself
// once a state is known to be leaky, and otherwise opens with its link
// (Vasudeva, 2026-11-28), so it is filled after the states.
async function enterEntry(b, a) {
  const e = a.entry
  if (!e) return
  const bare = st => st.replace(/\([+-]?\d+\)$/, '').trim()
  if (!(await b.eval(`!!document.querySelector('.ws-entry')`))) await b.click('.ws-entry-add button')
  await b.waitFor(`document.querySelector('.ws-entry')`, { what: 'the Entry section' })
  // A field under the fold "Additional specifications": open the fold first,
  // as a user does (it starts closed on a blank form).
  const put = async (sel, v) => {
    const closed = await b.eval(`!!document.querySelector(${q(sel)})?.closest('details:not([open])')`)
    if (closed) await b.click('.ws-entry-more summary')
    await fill(b, sel, v)
  }
  for (const s of a.state_spec) {
    const v = e.by_state[s.id]
    if (v) await put(`.ws-entry input[aria-label=${q('Entry along ' + bare(s.state))}]`, v)
  }
  if (e.mass) await put('.ws-entry input[aria-label="mass"]', e.mass)
  if (e.growth) await put('.ws-entry input[aria-label="growth"]', e.growth)
  if (e.joint) await put('.ws-entry input[aria-label="A single function that returns the joint re-entry distribution"]', e.joint)
}

async function enterAgents(b, agents) {
  await openSection(b, 'agents')
  for (const a of agents) {
    await b.click('button.ws-stab-add')
    await b.waitFor(`document.activeElement?.getAttribute('aria-label') === 'Name of the agent'`, { what: 'the new agent' })
    if (a.agent_name) await b.insertText(a.agent_name)
    const of = a.agent_name || 'the agent'
    for (const [i, s] of a.state_spec.entries()) {
      if (i === 0) await b.click('.ws-add-groups button', '+ States')
      else await b.click(`[role=group][aria-label=${q('States of ' + of)}] .ft-add`)
      await enterState(b, s)
    }
    await enterEntry(b, a)
    for (const k of KINDS) {
      for (const [i, r] of a[k.list].entries()) {
        if (i === 0) await b.click('.ws-add-groups button', k.add)
        else await b.click(`[role=group][aria-label=${q(`${k.table} of ${of}`)}] .ft-add`)
        // The constraints show the equation first: the new row opens on it.
        if (k.exprFirst) { await focusIs(b, k.h[1]); await fill(b, `${OPEN} input[aria-label=${q(k.h[0])}]`, r[k.sym]) }
        else { await focusIs(b, k.h[0]); await b.insertText(r[k.sym]) }
        await fillExpr(b, `${OPEN} input[aria-label=${q(k.h[1])}]`, r[k.expr])
        if (r.description) await fill(b, `${OPEN} input[aria-label="Description"]`, r.description)
        await b.key('Enter')
        await noOpenRow(b)
      }
    }
  }
}

// ── Markets, exogenous variables, parameters ─────────────────────────────────

async function enterMarkets(b, markets) {
  await openSection(b, 'markets')
  for (const m of markets) {
    await b.click('[role=group][aria-label="Markets"] .ft-add')
    await focusIs(b, 'Clearing condition')
    await typeExpr(b, m.expression)
    await fill(b, `${OPEN} input[aria-label="Clears in"]`, m.clearing_var)
    if (m.description) await fill(b, `${OPEN} input[aria-label="Description"]`, m.description)
    await b.key('Enter')
    await noOpenRow(b)
  }
}

async function enterExogenous(b, variables, processes) {
  await openSection(b, 'exogenous')
  for (const v of variables) {
    await b.click('[role=group][aria-label="Exogenous variables"] .ft-add')
    await focusIs(b, 'Variable')
    await b.insertText(v.name)
    if (v.description) await fill(b, `${OPEN} input[aria-label="Description"]`, v.description)
    const p = processes.find(x => x.variable_name === v.name)
    if (p?.process_type === 'AR1') {
      await fill(b, `${OPEN} input[aria-label="z₀"]`, p.z0 ?? '')
      await fill(b, `${OPEN} input[aria-label="ρ"]`, p.rho ?? '')
      await fill(b, `${OPEN} input[aria-label="σ"]`, p.sigma ?? '')
    } else if (p?.process_type === 'constant') {
      await b.click(`${OPEN} [role=radio]`, 'Held constant')
      await fill(b, `${OPEN} input[aria-label="level"]`, String(p.level ?? 0))
    } else if (p?.process_type === 'custom') {
      await b.click(`${OPEN} [role=radio]`, 'Path function')
      await fill(b, `${OPEN} input[aria-label="Path function"]`, p.call ?? '')
    }
    await b.click(`${OPEN} input[aria-label="Variable"]`)
    await b.key('Enter')
    await noOpenRow(b)
  }
}

async function enterParameters(b, params) {
  await openSection(b, 'parameters')
  for (const p of params) {
    await b.click('[role=group][aria-label="Parameters"] .ft-add')
    await focusIs(b, 'Parameter')
    await b.insertText(p.name)
    await fillExpr(b, `${OPEN} input[aria-label="Value"]`, String(p.value))
    if (p.description) await fill(b, `${OPEN} input[aria-label="Description"]`, p.description)
    await b.key('Enter')
    await noOpenRow(b)
  }
}

// ── Steady state ──────────────────────────────────────────────────────────────

async function enterSS(b, which, spec) {
  const panel = '[role=tabpanel]#ss-panel'
  if (spec.mode === 'provided') {
    await b.click(`${panel} label`, 'Load a saved steady state')
    if (spec.use !== 'saved') {
      await b.click(`${panel} [role=radio]`, 'Choose')
      await b.setFiles(`${panel} input[type=file][accept=".helixss"]`, [fileNamed(spec.use)])
      await b.waitFor(`document.querySelector('${panel}').textContent.includes(${q(spec.use)})`, { what: 'the chosen file' })
      if (spec.use_which) await choose(b, `${panel} select[aria-label="Which steady state of the file"]`, spec.use_which)
    }
    return
  }
  for (const f of spec.fixed) {
    await b.click(`[role=group][aria-label=${q(`Fixed values of the ${which} steady state`)}] .ft-add`)
    await focusIs(b, 'Fixed')
    await b.insertText(f.name)
    await fill(b, `${OPEN} input[aria-label="Value"]`, f.value)
    await b.key('Enter')
    await noOpenRow(b)
  }
  for (const g of spec.guesses) {
    const table = `[role=group][aria-label=${q(`Guesses for the ${which} steady state`)}]`
    await b.click(`${table} .ft-add > button`)
    await b.sleep(40)
    if (await b.exists(`${table} [role=menu] button[aria-label=${q(g.name)}]`)) {
      await b.click(`${table} [role=menu] button[aria-label=${q(g.name)}]`)
      await focusIs(b, 'Guess')
    } else {
      if (await b.exists(`${table} [role=menu] button`, 'Other…')) await b.click(`${table} [role=menu] button`, 'Other…')
      await focusIs(b, 'Guess for')
      await b.insertText(g.name)
      await b.click(`${OPEN} input[aria-label="Guess"]`)
    }
    await b.insertText(g.value)
    await fill(b, `${OPEN} input[aria-label="Bounds"]`, g.bounds)
    await b.key('Enter')
    await noOpenRow(b)
  }
}

async function enterSteadyStates(b, f) {
  await openSection(b, 'steady-state')
  await enterSS(b, 'initial', f.ss_initial)
  if (!f.ss_same) {
    await b.click('[role=tab]', 'Ending steady state')
    await b.click('label', 'different from the initial one')
    await enterSS(b, 'ending', f.ss_ending)
  }
}

// ── Solution settings ────────────────────────────────────────────────────────

async function enterSolution(b, f) {
  await openSection(b, 'solution')
  const s = f.solution, c = f.computational
  if (s.method === 'perfect_foresight') await b.click('label.ws-mcard', 'Perfect foresight')
  await fill(b, '#ws-T', String(c.T))
  await b.click('summary', 'Advanced settings')
  if (s.ss_solver !== 'newton') await choose(b, '#ws-ss-solver', s.ss_solver)
  if (s.method === 'perfect_foresight' && s.solver !== 'gmres') await choose(b, '#ws-solver', s.solver)
  if (!s.ss_reduction) await b.click('label.ws-check', 'Reduce the steady-state system')
  if (!s.transition_reduction) await b.click('label.ws-check', 'Reduce the transition system')
  if (c.epsilon !== '1e-8') await fill(b, '#ws-eps', c.epsilon)
}

// ── One model ─────────────────────────────────────────────────────────────────

async function build(b, base, f) {
  await b.goto(`${base}/workspace`)
  await b.click('input[placeholder="My model"]')
  await b.insertText(f.model_name)
  await b.click('button', 'Start building')
  await b.waitFor(`document.querySelector('.ws-root .ws-seg')`, { what: 'the new model' })
  if (f.function_file) {
    // The row opens from More (Vasudeva 2026-12-15: it is not shown until asked for).
    if (!(await b.eval(`!!document.querySelector('input[type=file][accept=".jl"]')`))) {
      await b.click('button', 'More')
      await b.click('[role=menuitem]', 'Add function file')
      await b.waitFor(`!!document.querySelector('input[type=file][accept=".jl"]')`, { what: 'the function file row' })
    }
    await b.setFiles('input[type=file][accept=".jl"]', [fileNamed(f.function_file)])
    await b.waitFor(`document.getElementById('ws-ff-value')?.textContent === ${q(f.function_file)}`, { what: 'the function file' })
  }
  await enterAgents(b, f.agents)
  await enterMarkets(b, f.markets)
  await enterExogenous(b, f.variables, f.exog_processes)
  await enterParameters(b, f.model_params)
  await enterSteadyStates(b, f)
  await enterSolution(b, f)
}

const server = await startServer({ port: 3005, local: true, store: true })
const b = await launch({ width: 1440, height: 1000 })
let failed = 0, downloaded = false
const t0 = Date.now()
try {
  for (const m of models) {
    const golden = readFileSync(m.golden, 'utf8')
    const basis = basisFor(golden)
    const f = { ...dl.emptyFormState(), ...dl.parseYaml(golden) }
    const t = Date.now()
    let got, err = null
    try {
      await build(b, server.url, f)
      if (!downloaded) {
        // Once: Download YAML in the Form view writes the same text.
        const text = await captureDownload(b)
        downloaded = true
        if (text !== basis) { failed++; console.log(`DIFFERS   ${m.id}: Download YAML in the Form view`) }
      }
      await b.click('.ws-seg button', 'YAML')
      got = await b.waitFor(YAML_VIEW_TEXT, { what: 'the YAML view' })
    } catch (e) { err = e }
    const ok = !err && got === basis
    if (!ok) failed++
    const note = basis === golden ? '' : ' (basis ≠ golden: no-control settings)'
    console.log(`${ok ? 'same     ' : 'DIFFERS  '} ${m.id}  ${((Date.now() - t) / 1000).toFixed(0)} s${note}`)
    if (err) console.log(`          ${err.message}`)
    else if (!ok) {
      const a = got.split('\n'), g = basis.split('\n')
      const i = a.findIndex((l, k) => l !== g[k])
      console.log(`          first difference at line ${i + 1}:\n            form:  ${q(a[i])}\n            basis: ${q(g[i])}`)
      writeFileSync(join(tmpdir(), `helix-v4-${m.id.replace(/\//g, '__')}`), got)
    }
  }
  console.log(`\nβ typed as \\beta then Tab: ${typedBeta ? 'yes' : 'NO'}`)
  console.log(b.errors.length ? `Page errors:\n  ${b.errors.join('\n  ')}` : 'No page errors.')
  if (b.errors.length) failed++
} finally {
  await b.close()
  server.stop()
}
console.log(`\nV4: ${models.length} models, ${failed ? `${failed} FAILED` : 'all the same'} (${((Date.now() - t0) / 1000).toFixed(0)} s)`)
process.exitCode = failed ? 1 : 0
