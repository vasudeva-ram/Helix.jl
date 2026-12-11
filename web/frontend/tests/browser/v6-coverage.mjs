// V6 (Docs/form_redesign_spec.md §10): every setting of the form is
// reachable. The tables of the spec's §9 as a checklist: for each field, the
// models that set it (and so the step of V4, or the round trip of V5, that
// enters or keeps it), written to Docs/form_redesign_v6_coverage.md.
//
// A few settings are used by no model, since one file holds one choice of
// each: the other solvers, removing an agent, deleting a row. For those, a sweep in the browser makes the change through
// the form and compares the whole YAML with what the frozen data layer writes
// for the same change.
//
//   node tests/browser/v6-coverage.mjs
import { readFileSync, writeFileSync } from 'node:fs'
import { launch } from './cdp.mjs'
import { startServer } from './server.mjs'
import { openModel, yamlView, formView, openSection, choose, fill } from './form.mjs'
import { loadDataLayer } from '../support/datalayer.mjs'
import { allModels, REPO } from '../support/models.mjs'

const dl = await loadDataLayer()
const models = allModels().map(m => ({ ...m, f: { ...dl.emptyFormState(), ...dl.parseYaml(readFileSync(m.golden, 'utf8')) } }))
const states = f => f.agents.flatMap(a => a.state_spec)
const entries = f => f.agents.map(a => a.entry).filter(Boolean)
const procs = (f, t) => f.exog_processes.some(p => p.process_type === t)
const pv = (f, re) => f.model_params.some(p => re.test(String(p.value).trim()))

// [section, field, test, how it is entered]
const ROWS = [
  ['9.1', 'model_name', f => !!f.model_name, 'V4: typed on the entry screen'],
  ['9.1', 'function_file', f => !!f.function_file, 'V4: the header\'s file chooser'],
  ['9.2', 'add an agent', f => f.agents.length > 0, 'V4: "+ Add agent"'],
  ['9.2', 'remove an agent', f => false, 'sweep: "Remove … from the model", confirmed'],
  ['9.2', 'agent_name', f => f.agents.some(a => a.agent_name), 'V4: the agent\'s name'],
  ['9.2', 'policies', f => f.agents.some(a => a.policies.length), 'V4: POLICY table'],
  ['9.2', 'constraints', f => f.agents.some(a => a.constraints.length), 'V4: MULTIPLIER table'],
  ['9.2', 'definitions', f => f.agents.some(a => a.definitions.length), 'V4: DEFINES table'],
  ['9.2', 'aggregates', f => f.agents.some(a => a.aggregates.length), 'V4: AGGREGATE table'],
  ['9.2', 'add a kind the agent lacks', f => f.agents.length > 0, 'V4: "Add to …:" buttons (every first row)'],
  ['9.3', 'state, description', f => states(f).length > 0, 'V4: STATE table'],
  ['9.3', 'type: exogenous', f => states(f).some(s => s.type === 'exogenous'), 'V4: type selector'],
  ['9.3', 'spec: double-exponential', f => states(f).some(s => s.spec === 'double_exponential'), 'V4: GRID'],
  ['9.3', 'spec: Rouwenhorst', f => states(f).some(s => s.spec === 'rouwenhorst_discretization'), 'V4: STATE SET-UP'],
  ['9.3', 'spec: entered manually', f => states(f).some(s => s.spec === 'manual_entry' && s.type === 'exogenous'), 'V4: STATE SET-UP'],
  ['9.3', 'spec: a function for the whole state', f => states(f).some(s => s.spec === 'process_fn'), 'V4: STATE SET-UP, Function call'],
  ['9.3', 'spec: gridless', f => states(f).some(s => s.spec === 'gridless'), 'V4: GRID'],
  ['9.3', 'spec: an endogenous grid as a vector or a function', f => states(f).some(s => s.spec === 'manual_entry' && s.type === 'endogenous'), 'V4: GRID, Grid vector'],
  ['9.3', 'a field as a call to a function', f => states(f).some(s => (s.grids ?? []).some(v => /^[\p{L}_][\p{L}\p{N}_]*\(/u.test(v.value)) || /^[\p{L}_][\p{L}\p{N}_]*\(/u.test(s.transition_matrix ?? '')), 'V4: Grid vectors, Transition matrix'],
  ['9.3', 'n, grid_min, grid_max', f => states(f).some(s => s.grid_max != null), 'V4: POINTS (n), GRID MIN, GRID MAX'],
  ['9.3', 'rho, sigma', f => states(f).some(s => s.rho != null), 'V4: ρ, σ'],
  ['9.3', 'grids (named vectors)', f => states(f).some(s => (s.grids ?? []).some(v => v.name)), 'V4: Grid vectors, "+ Add grid vector"'],
  ['9.3', 'grids (one unnamed vector)', f => states(f).some(s => (s.grids ?? []).length === 1 && !s.grids[0].name), 'V4: Grid vectors'],
  ['9.3', 'transition_matrix', f => states(f).some(s => s.transition_matrix), 'V4: Transition matrix'],
  ['9.3', 'labels', f => states(f).some(s => s.labels), 'V4: Index Labels'],
  ['9.3', 'equilibrium_distribution', f => states(f).some(s => s.equilibrium_distribution), 'V4'],
  ['9.3', 'entry: shares along a state', f => entries(f).some(e => Object.values(e.by_state).some(Boolean)), 'V4: the Entry section of the agent'],
  ['9.3', 'entry: mass', f => entries(f).some(e => e.mass), 'V4: the Entry section, mass'],
  ['9.3', 'entry: growth', f => entries(f).some(e => e.growth), 'V4: the Entry section, growth'],
  ['9.3', 'entry: one function for the joint array', f => entries(f).some(e => e.joint), 'sweep: the fold "Additional specifications", one function for the joint array'],
  ['9.3', 'entry: every field cleared', f => false, 'sweep: the value of j cleared in OLG HANK (no entry: section is written)'],
  ['9.3', 'envelope_var, envelope_condition', f => states(f).some(s => s.envelope_var), 'V4: "+ Add the envelope variable…", two fields'],
  ['9.4', 'markets', f => f.markets.length > 0, 'V4: CLEARING CONDITION table'],
  ['9.4', 'exogenous variables', f => f.variables.length > 0, 'V4: VARIABLE table'],
  ['9.4', 'path: AR(1)', f => procs(f, 'AR1'), 'V4: z₀, ρ, σ'],
  ['9.4', 'path: held constant', f => procs(f, 'constant'), 'V4: PATH, level'],
  ['9.4', 'path: path function', f => procs(f, 'custom'), 'V4: PATH, the call'],
  ['9.4', 'path function with arguments', f => f.exog_processes.some(p => /\(.*=.*\)/.test(p.call ?? '')), 'V4: PATH, the call'],
  ['9.4', 'parameter: number', f => pv(f, /^-?[\d.]+(e-?\d+)?$/i), 'V4: PARAMETER table'],
  ['9.4', 'parameter: expression', f => pv(f, /[a-zA-Zα-ωΑ-Ω/*+]/) , 'V4'],
  ['9.4', 'parameter: STEADY()', f => pv(f, /^STEADY\(\s*\)$/), 'V4'],
  ['9.4', 'parameter: STEADY(var)', f => pv(f, /^STEADY\(\s*\S/), 'V4'],
  ['9.4', 'parameter: HETERO(expr)', f => pv(f, /^HETERO\(/), 'V4'],
  ['9.4', 'delete a row', f => false, 'sweep: the × of a parameter row'],
  ['9.5', 'ss_same = false (permanent shock)', f => !f.ss_same, 'V4: Ending tab, "different from the initial one"'],
  ['9.5', 'fixed', f => f.ss_initial.fixed.length > 0, 'V4: FIXED table'],
  ['9.5', 'guesses with bounds', f => f.ss_initial.guesses.some(g => g.bounds), 'V4: GUESS FOR table, picker'],
  ['9.5', 'guesses without bounds', f => f.ss_initial.guesses.some(g => !g.bounds), 'V4: bounds cleared'],
  ['9.5', 'mode provided: saved', f => [f.ss_initial, f.ss_ending].some(s => s.mode === 'provided' && s.use === 'saved'), 'V4: "Load …", Automatic'],
  ['9.5', 'mode provided: a file', f => [f.ss_initial, f.ss_ending].some(s => s.mode === 'provided' && s.use !== 'saved'), 'V4: Choose, the file chooser'],
  ['9.5', 'use_which', f => [f.ss_initial, f.ss_ending].some(s => s.use_which), 'V4: the selector'],
  ['9.6', 'method: perfect foresight', f => f.solution.method === 'perfect_foresight', 'V4: method card'],
  ['9.6', 'T', f => true, 'V4: Truncation horizon'],
  ['9.6', 'ss_solver: broyden', f => f.solution.ss_solver === 'broyden', 'V4: Advanced'],
  ['9.6', 'ss_solver: lm', f => f.solution.ss_solver === 'lm', 'V4: Advanced'],
  ['9.6', 'ss_solver: anderson', f => f.solution.ss_solver === 'anderson', 'sweep'],
  ['9.6', 'solver: chord', f => f.solution.method === 'perfect_foresight' && f.solution.solver === 'chord', 'V4: Advanced'],
  ['9.6', 'solver: adaptive Richardson', f => f.solution.solver === 'adaptive_richardson', 'sweep'],
  ['9.6', 'solver: Levenberg–Marquardt', f => f.solution.solver === 'lm', 'sweep'],
  ['9.6', 'ss_reduction off', f => !f.solution.ss_reduction, 'V4: Advanced checkbox'],
  ['9.6', 'transition_reduction off', f => !f.solution.transition_reduction, 'V4: Advanced checkbox'],
  ['9.6', 'ε changed', f => f.computational.epsilon !== '1e-8', 'V4: Tolerance ε'],
  ['9.6', 'solver_in_file, ss_solver_in_file, descriptions', f => !!(f.solution.solver_in_file || f.computational.descriptions), 'V2/V5 round trip only (no control)'],
]

// ── The sweep: changes no model makes, through the form ──────────────────────
const server = await startServer({ port: 3008, local: true })
const b = await launch({ width: 1440, height: 1000 })
const swept = new Set()
let failed = 0
const expectYaml = (label, got, form) => {
  const want = dl.buildYaml(form)
  if (got === want) { swept.add(label); console.log(`pass  sweep: ${label}`) }
  else { failed++; console.log(`FAIL  sweep: ${label}`) }
}
try {
  const cov = models.find(m => m.kind === 'coverage')
  const opts = [['solver', '#ws-solver', ['gmres', 'adaptive_richardson', 'chord', 'lm']], ['ss_solver', '#ws-ss-solver', ['newton', 'broyden', 'lm', 'anderson']]]
  for (const [key, sel, values] of opts) {
    for (const v of values) {
      await openModel(b, server.url, cov)
      await openSection(b, 'solution')
      await b.click('summary', 'Advanced settings')
      await choose(b, sel, v)
      expectYaml(`${key}: ${v}`, await yamlView(b), { ...cov.f, solution: { ...cov.f.solution, [key]: v } })
    }
  }
  if (swept.has('solver: adaptive_richardson')) swept.add('solver: adaptive Richardson')
  if (swept.has('solver: lm')) swept.add('solver: Levenberg–Marquardt')
  if (swept.has('ss_solver: anderson')) swept.add('ss_solver: anderson')

  const oah = models.find(m => m.id === 'one-asset-hank/OneAssetHANK-Tutorial.yaml')
  await openModel(b, server.url, oah)
  await openSection(b, 'agents')
  await b.click('[role=tab]', 'Government')
  await b.click('button', 'Remove Government from the model')
  await b.click('[role=alertdialog] button', 'Remove')
  expectYaml('remove an agent', await yamlView(b), { ...oah.f, agents: oah.f.agents.filter(a => a.agent_name !== 'Government') })

  await formView(b)
  await openSection(b, 'parameters')
  const first = oah.f.model_params[0]
  await b.click(`button[aria-label=${JSON.stringify(`Delete parameter ${first.name}`)}]`).catch(async () => {
    // The × shows on hover or focus: focus the row first.
    await b.eval(`document.querySelector('[role=button][aria-label=${JSON.stringify(`Edit parameter ${first.name}`)}]').focus()`)
    await b.click(`button[aria-label=${JSON.stringify(`Delete parameter ${first.name}`)}]`)
  })
  expectYaml('delete a row', await yamlView(b), { ...oah.f, agents: oah.f.agents.filter(a => a.agent_name !== 'Government'), model_params: oah.f.model_params.slice(1) })

  // The Entry section of OLG HANK: one function for the joint array, and
  // every field cleared.
  const olg = models.find(m => m.id === 'olg/OLG-Tutorial.yaml')
  const olgEntry = patch => ({ ...olg.f, agents: olg.f.agents.map(a => a.entry ? { ...a, entry: { ...a.entry, ...patch } } : a) })
  await openModel(b, server.url, olg)
  await openSection(b, 'agents')
  await b.click('.ws-entry-more summary')
  await fill(b, 'input[aria-label="A single function that returns the joint re-entry distribution"]', 'olg_newborns()')
  expectYaml('entry: one function for the joint array', await yamlView(b), olgEntry({ joint: 'olg_newborns()' }))
  await openModel(b, server.url, olg)
  await openSection(b, 'agents')
  await fill(b, 'input[aria-label="Entry along j"]', '')
  expectYaml('entry: every field cleared', await yamlView(b), olgEntry({ by_state: {} }))

  if (b.errors.length) { failed++; console.log(`Page errors:\n  ${b.errors.join('\n  ')}`) }
} finally {
  await b.close()
  server.stop()
}

// ── The checklist ─────────────────────────────────────────────────────────────
const lines = [
  '# V6: every setting of the form is reachable',
  '',
  `Generated by \`web/frontend/tests/browser/v6-coverage.mjs\` on ${new Date().toISOString().slice(0, 10)}.`,
  'Each row of Docs/form_redesign_spec.md §9: the models that set it, and how',
  'the tests enter it. A model listed is entered from a blank form by V4 (the',
  '17 tutorial files and the coverage fixture); "sweep" means the browser',
  'sweep of this test.',
  '',
  '| § | Field | Set by | Entered by |',
  '|---|---|---|---|',
]
let uncovered = 0
for (const [sec, field, test, how] of ROWS) {
  const by = models.filter(m => test(m.f)).map(m => m.id.replace(/^fixtures\//, '').replace(/\.yaml$/, ''))
  const sweepOk = swept.has(field)
  const covered = by.length > 0 || sweepOk || /^not public/.test(how)
  if (!covered) uncovered++
  const shown = by.length > 4 ? `${by.slice(0, 3).join(', ')} and ${by.length - 3} more` : by.join(', ')
  lines.push(`| ${sec} | ${field} | ${shown || (sweepOk ? '— (sweep passed)' : '**none**')} | ${how} |`)
}
writeFileSync(`${REPO}/Docs/form_redesign_v6_coverage.md`, lines.join('\n') + '\n')
console.log(`\n${ROWS.length} rows of §9; ${uncovered ? `${uncovered} NOT COVERED` : 'every one set at least once'} → Docs/form_redesign_v6_coverage.md`)
if (uncovered) failed++
console.log(failed ? `\nV6: ${failed} FAILED` : '\nV6: all passed')
process.exitCode = failed ? 1 : 0
