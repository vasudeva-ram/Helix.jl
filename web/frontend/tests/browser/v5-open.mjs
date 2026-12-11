// V5 and the round trips of V7 (Docs/form_redesign_spec.md §10), on the NEW
// form. For every model (17 tutorial files and the coverage fixture):
//   - open it (a tutorial's file by ?open=, the others by pasting them as an
//     upload) → the YAML view equals the golden;
//   - Form → YAML → Form → YAML equals the golden;
//   - edit one field (the model's name), change it back → equals the golden;
//   - edit it again, then More → Reset form → Discard changes → equals the
//     golden;
// Then each tutorial page: its model pane loads the tutorial's file and
// writes the same YAML.
//
//   node tests/browser/v5-open.mjs
import { readFileSync } from 'node:fs'
import { launch } from './cdp.mjs'
import { startServer } from './server.mjs'
import { openModel, yamlView, formView } from './form.mjs'
import { allModels, TUTORIALS, FRONTEND } from '../support/models.mjs'

const server = await startServer({ port: 3004 })
const b = await launch({ width: 1440, height: 1000 })
let failed = 0
const check = (ok, label) => { if (!ok) { failed++; console.log(`FAIL  ${label}`) } return ok }

async function editName(b, extra) {
  await b.click('input[aria-label="Name of the model"]')
  await b.key('End')
  await b.insertText(extra)
}

try {
  for (const m of allModels()) {
    const golden = readFileSync(m.golden, 'utf8')
    const fails0 = failed
    await openModel(b, server.url, m)
    check(await b.exists('#ws-sec-agents') && !(await b.exists('#ws-sec-variables')), `${m.id}: opens with its agents`)
    check(await yamlView(b) === golden, `${m.id}: opened → YAML view = golden`)
    await formView(b)
    check(await yamlView(b) === golden, `${m.id}: Form → YAML → Form → YAML = golden`)
    await formView(b)
    await editName(b, 'x')
    check(await yamlView(b) !== golden, `${m.id}: an edit changes the YAML`)
    await formView(b)
    await b.click('input[aria-label="Name of the model"]')
    await b.key('End')
    await b.key('Backspace')
    check(await yamlView(b) === golden, `${m.id}: edited and changed back → = golden`)
    await formView(b)
    await editName(b, 'y')
    await b.click('button', 'More')
    await b.click('[role=menuitem]', 'Reset form')
    await b.click('[role=alertdialog] button', 'Discard changes')
    check(await yamlView(b) === golden, `${m.id}: Reset form → = golden`)
    console.log(`${failed === fails0 ? 'pass' : 'FAIL'}  ${m.id}`)
  }

  // The tutorial pages: the model pane opens the tutorial's own file.
  const src = readFileSync(`${FRONTEND}/src/pages/TutorialsPage.tsx`, 'utf8')
  const pages = [...src.matchAll(/slug:\s*'([^']+)'[^\n]*?source:\s*'([^']+)\.md'/g)].map(x => ({ slug: x[1], model: `${x[2]}.yaml` }))
  check(pages.length >= 10, `found the tutorial pages (${pages.length})`)
  for (const p of pages) {
    const m = allModels().find(x => x.id === p.model)
    if (!m) { console.log(`skip  /tutorials/${p.slug}: ${p.model} is not one of the 17 files`); continue }
    await b.goto(`${server.url}/tutorials/${p.slug}`)
    await b.waitFor(`document.querySelector('.ws-root .ws-seg')`, { what: `the model pane of ${p.slug}` })
    const ok = check(await yamlView(b) === readFileSync(m.golden, 'utf8'), `/tutorials/${p.slug}: the pane writes the golden of ${p.model}`)
    console.log(`${ok ? 'pass' : 'FAIL'}  /tutorials/${p.slug}`)
  }
  if (b.errors.length) { failed++; console.log(`Page errors:\n  ${b.errors.join('\n  ')}`) }
  else console.log('No page errors.')
} finally {
  await b.close()
  server.stop()
}
console.log(failed ? `\nV5: ${failed} FAILED` : `\nV5: all passed (${allModels().length} models, ${TUTORIALS.length} tutorial files)`)
process.exitCode = failed ? 1 : 0
