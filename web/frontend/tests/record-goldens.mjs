// V0 step 1 (Docs/form_redesign_spec.md §10): record what the CURRENT form
// writes for every model, before any component changes.
//
//   node tests/record-goldens.mjs
//
// For each model: buildYaml(parseYaml(source)), exactly as Workspace.tsx
// shows it in the YAML view, is written to tests/goldens/. A golden that
// already exists is never overwritten: the goldens change only with
// Vasudeva's word (§3), by deleting the file by hand and recording again,
// with the reason in Docs/form_redesign_changes.md.
import { readFileSync, writeFileSync, existsSync, mkdirSync } from 'node:fs'
import { relative } from 'node:path'
import { loadDataLayer, formWrites } from './support/datalayer.mjs'
import { allModels, GOLDENS, FRONTEND } from './support/models.mjs'

mkdirSync(GOLDENS, { recursive: true })
const dl = await loadDataLayer()
let wrote = 0, kept = 0
for (const m of allModels()) {
  const out = formWrites(dl, readFileSync(m.source, 'utf8'))
  if (existsSync(m.golden)) {
    const same = readFileSync(m.golden, 'utf8') === out
    console.log(`${same ? 'kept     ' : 'DIFFERS  '} ${relative(FRONTEND, m.golden)}`)
    if (!same) process.exitCode = 1
    kept++
    continue
  }
  writeFileSync(m.golden, out)
  console.log(`recorded  ${relative(FRONTEND, m.golden)}`)
  wrote++
}
console.log(`\n${wrote} recorded, ${kept} already there.`)
if (process.exitCode) console.log('A golden differs from what the form writes now. Do not overwrite it: find out why (§3).')
