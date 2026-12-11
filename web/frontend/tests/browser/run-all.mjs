// Every browser test of the form redesign, one after the other
// (Docs/form_redesign_spec.md §10): V5 (open, switch, reset; the tutorial
// panes), V7 (the public site), V4 (every model
// built from a blank form), V6 (every setting reachable) and V8 (looks,
// keyboard, checks, closing the tab).
// Each starts its own mock server; none needs Julia or solves anything.
//
//   npm run test:browser [folder for the V8 screenshots]
import { spawnSync } from 'node:child_process'
import { tmpdir } from 'node:os'
import { join, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const shots = process.argv[2] ?? join(tmpdir(), 'helix-form-v8-shots')
const runs = [
  ['V5', ['v5-open.mjs']],
  ['V7', ['v7-site.mjs']],
  ['V4', ['v4-build.mjs']],
  ['V6', ['v6-coverage.mjs']],
  ['V8', ['v8-looks.mjs', shots]],
  ['T', ['t-tutorial.mjs']],          // the tutorial page (Docs/tutorial_redesign_spec.md §9)
]
const results = []
for (const [name, [file, ...args]] of runs) {
  console.log(`\n=== ${name} (${file}) ===`)
  const r = spawnSync(process.execPath, [join(HERE, file), ...args], { stdio: 'inherit' })
  results.push([name, r.status === 0])
}
console.log('\n' + results.map(([n, ok]) => `${n}: ${ok ? 'passed' : 'FAILED'}`).join('   '))
console.log(`V8 screenshots: ${shots}`)
process.exitCode = results.every(([, ok]) => ok) ? 0 : 1
