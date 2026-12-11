// V7, the public site (Docs/form_redesign_spec.md §8, §10): no public way to
// start a model in the legacy layout, no page that describes it, and no link
// to a removed page or section.
//
//   node tests/browser/v7-site.mjs
//
// 1. The text a visitor can read — the workspace's entry screen, the Build
//    tab of a new model, every Reference page — has no mention of the legacy
//    format. Allowed: the machinery's own words, which the site quotes (the
//    message registry on the Errors page; printed solver output in two
//    tutorials).
// 2. The Reference navigation has no entry for a removed page.
// 3. Every link to a Reference anchor — in the Reference pages, the tutorial
//    pages, and the form's blurbs and "?" texts — reaches an element with
//    that id. The see_also links of the message registry (src/, outside the
//    site) are checked too and reported, not counted: the registry belongs
//    to the machinery.
import { readFileSync } from 'node:fs'
import { launch } from './cdp.mjs'
import { startServer } from './server.mjs'
import { FRONTEND, REPO } from '../support/models.mjs'

const LEGACY = /legacy|aggregate[ -]block|heterogeneous_blocks|aggregate_block|both layouts|two layouts|other layout|use legacy/i
const server = await startServer({ port: 3006 })
const b = await launch({ width: 1440, height: 1000 })
let failed = 0
const fail = msg => { failed++; console.log(`FAIL  ${msg}`) }

const ia = readFileSync(`${FRONTEND}/src/site/ia.ts`, 'utf8')
const refPages = [...ia.matchAll(/path: '(\/reference\/[a-z-]+)'/g)].map(x => x[1])
const tutSrc = readFileSync(`${FRONTEND}/src/pages/TutorialsPage.tsx`, 'utf8')
const tutPages = [...tutSrc.matchAll(/slug:\s*'([^']+)'/g)].map(x => `/tutorials/${x[1]}`)

const visibleText = () => b.eval(`(document.querySelector('main') || document.body).innerText`)
const legacyLines = text => text.split('\n').filter(l => LEGACY.test(l))

try {
  // 1. What a visitor reads.
  await b.goto(`${server.url}/workspace`)
  for (const l of legacyLines(await visibleText())) fail(`entry screen mentions: ${l.slice(0, 120)}`)
  await b.click('button', 'Start building')
  await b.waitFor(`document.querySelector('.ws-root .ws-seg')`)
  for (const k of ['agents', 'markets', 'exogenous', 'parameters', 'steady-state', 'solution']) {
    await b.click(`#ws-sec-${k} > .ws-sec-head`)
    await b.sleep(80)
    for (const l of legacyLines(await visibleText())) fail(`Build tab (${k}) mentions: ${l.slice(0, 120)}`)
  }
  await b.click('button', 'More')
  for (const l of legacyLines(await visibleText())) fail(`More menu mentions: ${l.slice(0, 120)}`)

  const links = new Set()
  const collect = () => b.eval(`[...document.querySelectorAll('a[href]')].map(a => a.getAttribute('href')).filter(h => /^\\/reference\\/[^#]+#/.test(h))`)
  for (const p of refPages) {
    await b.goto(`${server.url}${p}`)
    await b.waitFor(`document.querySelector('main h1, main h2')`, { what: p })
    await b.sleep(150)
    const lines = legacyLines(await visibleText())
    // The Errors page quotes the message registry: the machinery's own words.
    if (p === '/reference/errors') { if (lines.length) console.log(`note  ${p}: ${lines.length} line(s) quote the message registry (allowed)`) }
    else for (const l of lines) fail(`${p} mentions: ${l.slice(0, 140)}`)
    // The Errors page is generated from the message registry: its links are
    // the registry's, checked (and reported) below with the registry.
    if (p !== '/reference/errors') for (const h of await collect()) links.add(h)
  }
  for (const p of tutPages) {
    await b.goto(`${server.url}${p}`)
    await b.waitFor(`document.querySelector('main h1')`, { what: p })
    await b.click('button', 'Open all sections').catch(() => {})
    await b.sleep(200)
    for (const h of await collect()) links.add(h)
  }

  // 2. The navigation.
  if (/Model layouts|The two layouts/.test(ia)) fail('the Reference navigation still names the layouts page')

  // 3. The form's own links (blurbs and "?" texts), then every link.
  for (const f of ['components/build/Blurb.tsx', 'components/build/helpTexts.ts']) {
    for (const x of readFileSync(`${FRONTEND}/src/${f}`, 'utf8').matchAll(/'(\/reference\/[a-z-]+(#[a-z0-9_-]+)?)'/g)) links.add(x[1])
  }
  const resolves = async href => {
    const [path, hash] = href.split('#')
    await b.goto(`${server.url}${path}`)
    await b.waitFor(`document.querySelector('main h1, main h2')`, { what: path })
    await b.sleep(100)
    return hash ? b.eval(`!!document.getElementById(${JSON.stringify(decodeURIComponent(hash))})`) : true
  }
  let n = 0
  for (const h of [...links].sort()) { n++; if (!(await resolves(h))) fail(`link does not resolve: ${h}`) }
  console.log(`${n} links to Reference pages and anchors checked`)

  const registry = readFileSync(`${REPO}/src/message_registry.toml`, 'utf8')
  const reg = [...new Set([...registry.matchAll(/"(\/reference\/[^"]+)"/g)].map(x => x[1]))].sort()
  const broken = []
  for (const h of reg) if (!(await resolves(h))) broken.push(h)
  console.log(`registry (src/message_registry.toml, shown on the Errors page): ${reg.length} links checked; ${broken.length ? `not resolving (reported only, the registry is the machinery's): ${broken.join(', ')}` : 'all resolve'}`)
  if (b.errors.length) { failed++; console.log(`Page errors:\n  ${b.errors.join('\n  ')}`) }
} finally {
  await b.close()
  server.stop()
}
console.log(failed ? `\nV7: ${failed} FAILED` : '\nV7: all passed')
process.exitCode = failed ? 1 : 0
