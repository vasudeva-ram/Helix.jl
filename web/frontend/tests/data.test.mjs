// V1 and V2 (Docs/form_redesign_spec.md §10): the data layer.
//
//   npm run test:data
//
// V1: the frozen files (types/model.ts, lib/yamlParser.ts, lib/yamlBuilder.ts,
//     lib/hetValidation.ts, lib/calls.ts) have the fingerprints written below.
// V2: for every model, buildYaml(parseYaml(source)) equals its golden byte
//     for byte, and reading the golden back writes it again unchanged.
import { readFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { loadDataLayer, formWrites } from './support/datalayer.mjs'
import { allModels, legacyFiles, REPO } from './support/models.mjs'

// The data layer changed on purpose twice since the form redesign: the Entry
// section (site/entry-form, b062624, Docs/entry_form_spec.md), and the States
// section — one Manual entry for every state, calls in its fields (site/states-form,
// 6194ceb, REVIEW.md §35; the entry section's calls, b39e2df). A third time in
// chunk 2: the keys of decision 13 and the States section in Vasudeva's layout
// (1a185d3, Docs/chunk2_record.md, seventh round; the legacy layout removed, e1d4719). A fourth
// time after the chunk's merge: what the form drops and writes (477d000, thirteenth round). A fifth time in
// chunk 4: three messages of the Entry section say "agent" where they said "block"
// (04e09b7, REVIEW.md §46; wording only). A sixth time in chunk 4: a path
// written out as a YAML list is kept as the text of the vector (d660dc8, REVIEW.md §53).
// A seventh time: names with an accent, NFC on reading and writing (12c00c7, REVIEW.md §54).
// Then the licence lines at the top of each file (0a299af, comments only; before that 9e9693d).
// Then one word of hetValidation.ts in US spelling: "the normalization `growth`", as the
// registry's HX-SS-ENTRY-VALUE writes it (look/website, 2026-12-17; spelling only).
// V1 compared with the last of these through git (0a299af). The public
// repository has no such history, so since 2026-12-11 V1 compares each file
// with its SHA-256 fingerprint, written here. A change made on purpose writes
// the new fingerprint (`shasum -a 256 web/frontend/src/<file>`) and a line above.
const FROZEN = {
  'types/model.ts':       'a7f5a09f689542fa6a29e244486ec5d4d830e0c47dd9c3b5e2012d61450750db',
  'lib/yamlParser.ts':    '4c79f9c3fcf1e71c09c8e17017a4ba10e1d4c0f79e620063b94eaa043e8a1d57',
  'lib/yamlBuilder.ts':   'da6bad0ba14c736b48c00bfc86bfa62566dc790e59183eb437e68d43624d14b7',
  'lib/hetValidation.ts': 'a612dd3343c60f80fe4a125413fc4767c4e51b8cb98bc39806b313e28ab100c8',
  'lib/calls.ts':         'a0b349c9f6506d50608cb6d422e8dbc7e1fbb4a638e3d2b6fde251d8b13f4dd1',
}

let failed = 0
const check = (ok, label) => { console.log(`${ok ? 'pass' : 'FAIL'}  ${label}`); if (!ok) failed++ }

// V1
for (const [f, want] of Object.entries(FROZEN)) {
  const got = createHash('sha256').update(readFileSync(`${REPO}/web/frontend/src/${f}`)).digest('hex')
  check(got === want, `V1  frozen file unchanged: ${f}`)
}

// V2
const dl = await loadDataLayer()
for (const m of allModels()) {
  const golden = readFileSync(m.golden, 'utf8')
  check(formWrites(dl, readFileSync(m.source, 'utf8')) === golden, `V2  ${m.id}: written as the golden`)
  check(formWrites(dl, golden) === golden, `V2  ${m.id}: the golden reads back unchanged`)
}

// A file in the earlier layout (no `agents:`) is refused when it is opened,
// in the words of Helix's parser (HX-PARSE-NO-AGENTS), and so is a file that
// still has a retired key.
const refusal = (text) => { try { dl.parseYaml(text); return '' } catch (e) { return e.message } }
for (const f of legacyFiles()) {
  check(refusal(readFileSync(f, 'utf8')).includes('This file has no `agents:` section'), `V2  ${f.split('/fixtures/')[1]}: refused, no agents: section`)
}
const olg = readFileSync(allModels().find(m => m.id === 'olg/OLG-Tutorial.yaml').source, 'utf8')
for (const [what, text, says] of [
  ['grid_spec:', olg.replace('grid: "double_exponential', 'grid_spec: "double_exponential'), 'has `grid_spec:`, which Helix no longer reads'],
  ['path_params:', olg.replace(/( +)path: "ar1_path.*/, '$&\n$1path_params: {z_0: 1.0}'), 'has `path_params:`, which Helix no longer reads'],
  ['an argument without its name', olg.replace('rouwenhorst_discretization(n = 5,', 'rouwenhorst_discretization(5,'), 'are written with their names'],
  ['ASCII rho', olg.replace('ρ = 0.7', 'rho = 0.7'), 'does not take the argument(s) `rho`'],
  ['equilibrium_distribution: beside process:', olg.replace(/( +)process: "rouwenhorst.*/, '$&\n$1equilibrium_distribution: [0.2, 0.2, 0.2, 0.2, 0.2]'), 'cannot be written beside it'],
]) {
  check(text !== olg && refusal(text).includes(says), `V2  refused when opened: ${what}`)
}

// What the form drops and what it writes (Vasudeva, 2026-12-05; Docs/chunk2_record.md).
import yaml from 'js-yaml'
const ks = readFileSync(allModels().find(m => m.id === 'krusell_smith/KrusellSmith-Tutorial.yaml').source, 'utf8')
const edited = f => { const d = yaml.load(ks); f(d); return yaml.dump(d, { lineWidth: -1 }) }

// An unknown key is refused when the file opens, wherever it stands.
for (const [what, f, says] of [
  ['the top level', d => { d.toplevel_extra = 1 }, 'Unknown key `toplevel_extra` in the top level of the file'],
  ['an agent', d => { d.agents[0].polices = [] }, "Unknown key `polices` in agent 'Household'"],
  ['an entry of an agent', d => { d.agents[0].policies[0].polcy = 'c' }, "Unknown key `polcy` in agent 'Household', `policies:` entry 1"],
  ['a state', d => { d.agents[0].state_spec[0].grd = '[0, 1]' }, "Unknown key `grd` in state 'a(-1)'"],
  ['a market', d => { d.markets[0].clearing = 'w' }, 'Unknown key `clearing` in `markets:` entry 1'],
  ['calibration:', d => { d.calibration.params = [] }, 'Unknown key `params` in `calibration:`'],
  ['a parameter', d => { d.calibration.parameters[0].val = 1 }, 'Unknown key `val` in `parameters:` entry 1'],
  ['steady_states:', d => { d.calibration.steady_states.final = {} }, 'Unknown key `final` in `steady_states:`'],
  ['a steady state', d => { d.calibration.steady_states.initial.guesess = { w: 1.3 } }, 'Unknown key `guesess` in `initial:` under `steady_states:`'],
  ['an exogenous variable', d => { d.exogenous_vars[0].pth = 'x' }, "Unknown key `pth` in the exogenous variable 'Z'"],
  ['solution:', d => { d.solution.sovler = 'gmres' }, 'Unknown key `sovler` in `solution:`'],
  ['a computational parameter', d => { d.solution.computational_params[0].val = 1 }, 'Unknown key `val` in `computational_params:` entry 1'],
  ['a computational parameter that Helix does not read', d => { d.solution.computational_params[1].param = 'epsilon' }, 'has an entry for `epsilon`'],
  ['method: projection', d => { d.solution.method = 'projection' }, 'Unknown solution method "projection"'],
  ['solver: cg', d => { d.solution.solver = 'cg' }, 'Unknown solver "cg"'],
  ['ss_solver: nelder', d => { d.solution.ss_solver = 'nelder' }, 'Unknown ss_solver "nelder"'],
]) {
  check(refusal(edited(f)).includes(says), `V2  refused when opened: ${what}`)
}

// The lists of keys are the parser's own (src/AgentsSchema.jl).
const schema = readFileSync(`${REPO}/src/AgentsSchema.jl`, 'utf8')
const juliaKeys = name => [...schema.match(new RegExp(`const ${name}\\s*=\\s*\\(([^)]*)\\)`))[1].matchAll(/"([^"]+)"/g)].map(m => m[1])
for (const [mine, theirs] of [
  ['top', '_AGENTS_TOP_KEYS'], ['agent', '_AGENT_KEYS'], ['state', '_STATE_KEYS'], ['entry', '_ENTRY_KEYS'],
  ['market', '_MARKET_KEYS'], ['calibration', '_CALIBRATION_KEYS'], ['parameter', '_PARAMETER_KEYS'],
  ['ss_section', '_SS_SECTION_KEYS'], ['ss_spec', '_SS_SPEC_KEYS'], ['shock', '_SHOCK_KEYS'],
  ['solution', '_SOLUTION_KEYS'], ['comp_param', '_COMP_PARAM_KEYS'], ['comp_param_names', '_COMP_PARAM_NAMES'],
]) {
  check(JSON.stringify([...dl.FILE_KEYS[mine]].sort()) === JSON.stringify(juliaKeys(theirs).sort()), `V2  the form's keys of ${mine} are the parser's ${theirs}`)
}

// A setting that the form has no field for, and the description of an agent, are written back.
const carried = { order: 2, jbi_mode: 'fd_secant', vfi_acceleration: false, ordered_backward: 'off', jbi_fd_h: 0.00001 }
const back = yaml.load(formWrites(dl, edited(d => { Object.assign(d.solution, carried); d.agents[0].description = 'Savers' })))
check(Object.entries(carried).every(([k, v]) => back.solution[k] === v), 'V2  the settings without a field are written back')
check(back.agents[0].description === 'Savers', 'V2  the description of an agent is written back')

// A path written out (Vasudeva, 2026-12-05): a YAML list, and the vector as
// Julia writes it, are both written as the text of the vector (a number of the
// list as JavaScript writes it: 1.0 is 1).
for (const [what, path, written] of [
  ['a YAML list', [1.01, '1 + 0.005', 1.0], '[1.01, 1 + 0.005, 1]'],
  ['the text of a vector', '[1.01, 1 + 0.005, 1.0]', '[1.01, 1 + 0.005, 1.0]'],
]) {
  const out = yaml.load(formWrites(dl, edited(d => { d.exogenous_vars[0].path = path })))
  check(out.exogenous_vars[0].path === written, `V2  a path written out as ${what} is written as the vector`)
}

// Names with an accent (Vasudeva, 2026-12-07): `\\tilde{K}`, `\\hat{\\beta}`, `\\bar{x}`
// and Julia's `K\\tilde`, with Tab, give the letter and its combining mark, in
// the composed form (NFC) in which Julia reads the name.
const tab = text => dl.detectLatexCommand(text, text.length)
for (const [typed, gives, start] of [
  ['\\tilde{K}', 'K\u0303', 0], ['Y = \\hat{\\beta}', 'β\u0302', 4], ['\\bar{x}', 'x\u0304', 0],
  ['K\\tilde', 'K\u0303', 0], ['1 + c\\bar', 'c\u0304', 4],
  ['\\tilde{a}', '\u00e3', 0], ['\\hat{e}', '\u00ea', 0], ['\\bar{o}', '\u014d', 0],
]) {
  const r = tab(typed)
  check(r?.replacement === gives && r.start === start && r.end === typed.length, `V2  Tab after ${typed} gives ${gives}`)
}
check(tab('\\tilde{1}') === null && tab('1 + \\tilde') === null, 'V2  an accent on no letter is left as typed')
check(tab('\\beta')?.replacement === 'β', 'V2  \\beta still gives β')
// shown as the letter with its accent, before and after Tab, with its time index
for (const typed of ['\\tilde{K}(-1)', 'K\\tilde(-1)', 'K\u0303(-1)'])
  check(dl.helixToHtml(typed) === 'K\u0303<sub>−1</sub>', `V2  ${typed} is shown as K̃ with its lag`)
check(dl.helixToHtml('\\hat{\\beta} * c\u0304') === 'β\u0302<span class="op">·</span>c\u0304', 'V2  β̂ and c̄ are shown as names')
check(dl.parseCall('f(K\u0303 = 1)')?.args[0].name === 'K\u0303', 'V2  an argument may be named K̃')
// the names of a model file: kept, and written composed
{
  const tilde = ks.replaceAll('Ktil', 'K\u0303').replaceAll('"c"', '"a\u0303"').replaceAll('c(+1)', 'a\u0303(+1)')
  const written = formWrites(dl, tilde)
  check(written.includes('K\u0303') && !written.includes('Ktil'), 'V2  K̃ is kept as a name')
  check(written.includes('\u00e3') && !written.includes('a\u0303'), 'V2  ã typed as a and a mark is written as one character')
  check(formWrites(dl, written) === written, 'V2  the file with accented names reads back unchanged')
}

// Rows of the form: an empty row is left out; a row with a variable and no
// equation, or the reverse, is written as it stands (the parser refuses it,
// HX-PARSE-ENTRY-HALF); a guess without a value is left out.
const form = { ...dl.emptyFormState(), ...structuredClone(dl.parseYaml(ks)) }
const [hh, firm] = form.agents
hh.policies.push({ id: 'p0', variable: '', foc: '', description: '' }, { id: 'p1', variable: 'x', foc: '', description: '' })
hh.constraints.push({ id: 'c0', multiplier: '', expression: '', description: '' }, { id: 'c1', multiplier: '', expression: 'c >= 0', description: '' })
hh.aggregates.push({ id: 'a0', aggregate_var: '', expression: '', description: '' }, { id: 'a1', aggregate_var: 'AA', expression: '', description: '' })
firm.definitions.push({ id: 'd0', defined_var: '', expression: '', description: '' }, { id: 'd1', defined_var: 'q', expression: '', description: '' }, { id: 'd2', defined_var: '', expression: 'qq = 1', description: '' })
form.markets.push({ id: 'm0', clearing_var: '', expression: '', description: '' }, { id: 'm1', clearing_var: 'p', expression: '', description: '' })
form.ss_initial.guesses.push({ id: 'g0', name: 'C', value: '', bounds: '' }, { id: 'g1', name: 'D', value: '', bounds: '(0, Inf)' })
const rows = yaml.load(dl.buildYaml(form))
const last = (list, n) => JSON.stringify(list.slice(-n))
check(last(rows.agents[0].policies, 1) === JSON.stringify([{ policy: 'x', expression: '' }]) && rows.agents[0].policies.length === 4, 'V2  policies: the empty row left out, the half-filled row written')
check(last(rows.agents[0].constraints, 1) === JSON.stringify([{ expression: 'c >= 0' }]) && rows.agents[0].constraints.length === 3, 'V2  constraints: the empty row left out, the half-filled row written')
check(last(rows.agents[0].aggregates, 1) === JSON.stringify([{ aggregate_var: 'AA', expression: '' }]) && rows.agents[0].aggregates.length === 4, 'V2  aggregates: the empty row left out, the half-filled row written')
check(last(rows.agents[1].definitions, 2) === JSON.stringify([{ defined_var: 'q', expression: '' }, { defined_var: '', expression: 'qq = 1' }]) && rows.agents[1].definitions.length === 6, 'V2  definitions: the empty row left out, the half-filled rows written')
check(last(rows.markets, 1) === JSON.stringify([{ clearing_var: 'p', expression: '' }]) && rows.markets.length === 3, 'V2  markets: the empty row left out, the half-filled row written')
check(!('C' in rows.calibration.steady_states.initial.guesses) && !('D' in rows.calibration.steady_states.initial.guesses), 'V2  a guess without a value is left out')

console.log(failed ? `\n${failed} FAILED` : '\nAll passed.')
process.exitCode = failed ? 1 : 0
