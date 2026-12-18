// V0 step 2 (Docs/form_redesign_spec.md §10): in the browser, with the
// CURRENT form, open every model, switch to the YAML view, and compare the
// editor's text with the golden of step 1. This checks the method: the
// goldens recorded with the data layer are what the browser shows.
//
//   node tests/browser/v0-yaml-view.mjs [base-url]     (default http://127.0.0.1:3002)
//
// Tutorials open with ?open=<path>; the coverage fixture is pasted on the
// entry screen ("pasted directly", then "Open it"), which reads it as an uploaded
// file is read (readModelFile).
import { readFileSync } from 'node:fs'
import { launch, YAML_VIEW_TEXT } from './cdp.mjs'
import { allModels } from '../support/models.mjs'

const BASE = process.argv[2] ?? 'http://127.0.0.1:3002'
const b = await launch()
let failed = 0
try {
  for (const m of allModels()) {
    const golden = readFileSync(m.golden, 'utf8')
    if (m.kind === 'tutorial') {
      await b.goto(`${BASE}/workspace?open=${m.id}`)
    } else {
      await b.goto(`${BASE}/workspace`)
      await b.click('button', 'pasted directly')
      await b.waitFor(`document.activeElement && document.activeElement.tagName === 'TEXTAREA'`)
      await b.insertText(readFileSync(m.source, 'utf8'))
      await b.click('button', 'Open it')
    }
    await b.waitFor(`[...document.querySelectorAll('[role=radio]')].some(e => e.textContent.trim() === 'YAML')`, { what: 'the Form/YAML switch' })
    await b.click('[role=radio]', 'YAML')
    const text = await b.waitFor(YAML_VIEW_TEXT, { what: 'the YAML view' })
    const ok = text === golden
    if (!ok) failed++
    console.log(`${ok ? 'same   ' : 'DIFFERS'}  ${m.id}`)
    if (!ok) {
      const a = text.split('\n'), g = golden.split('\n')
      const i = a.findIndex((l, k) => l !== g[k])
      console.log(`         first difference at line ${i + 1}:\n           view:   ${JSON.stringify(a[i])}\n           golden: ${JSON.stringify(g[i])}`)
    }
  }
  if (b.errors.length) { console.log('\nPage errors:'); for (const e of b.errors) console.log('  ' + e) }
} finally {
  await b.close()
}
console.log(`\n${failed ? `${failed} DIFFER` : 'All the same.'}`)
process.exitCode = failed ? 1 : 0
