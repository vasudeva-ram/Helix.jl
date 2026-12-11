// V9 (Docs/form_redesign_spec.md §10): solves through the form, against a
// REAL backend. Run it only when Vasudeva says the Mac's Julia is free; it is
// not part of run-all.mjs.
//
// Before it, start (see tests/vite.real.config.mjs):
//   - the backend on 2049, from the top folder of the repository;
//   - the new form on 3010:  HELIX_REAL_PORT=3010 npx vite --config tests/vite.real.config.mjs
//   - the old form on 3011 (optional): the same, with HELIX_REAL_PORT=3011 and
//     HELIX_FRONTEND_ROOT=<web/frontend of an export of the earlier commit>.
//
//   node tests/browser/v9-solves.mjs <out-dir> [--new URL] [--old URL] [--backend URL]
//                                    [--models id,id] [--skip-solves] [--skip-checks]
//
// Part 1, for each model and each form (new first, then old):
//   open the tutorial file (?open=), click Solve, record the YAML the form
//   sends to /api/precheck and /api/solve (it must equal the golden), follow
//   the job on the backend to its end, open Results, take a screenshot and
//   download the results (format json) from the backend. Then compare the
//   new form's results with the old form's, series by series.
// Part 2: deliberately broken copies of a tutorial, opened by paste; Solve
//   must stop at the checks, with the status line, the red dot and the
//   section's box drawn from the server's real check results.
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { execSync } from 'node:child_process'
import { join } from 'node:path'
import { launch } from './cdp.mjs'
import { openModel } from './form.mjs'
import { allModels } from '../support/models.mjs'

const argv = process.argv.slice(2)
const opt = (name, dflt) => { const i = argv.indexOf(name); return i >= 0 ? argv[i + 1] : dflt }
const OUT = argv[0] && !argv[0].startsWith('--') ? argv[0] : null
if (!OUT) { console.error('usage: node tests/browser/v9-solves.mjs <out-dir> [options]'); process.exit(2) }
const NEW = opt('--new', 'http://127.0.0.1:3010')
const OLD = opt('--old', null)
// The backend is reached through the new form's server (its /api proxy):
// Node's fetch refuses port 2049 outright ("bad port": the Fetch standard
// blocks it), and the proxy is the path the page itself takes.
const BACKEND = opt('--backend', NEW)
const MODELS = (opt('--models', null)?.split(',')) ?? [
  'one-asset-hank/OneAssetHANK-Tutorial.yaml',
  'one-asset-hank/OneAssetHANK-Tutorial-Calibration.yaml',
  'krusell_smith/KrusellSmith-Tutorial-Calibration.yaml',
  'two-asset-hank/TwoAssetHANK-Tutorial.yaml',
]
const SOLVE_TIMEOUT = 90 * 60 * 1000
mkdirSync(OUT, { recursive: true })

const sleep = ms => new Promise(r => setTimeout(r, ms))
const tagOf = id => id.replace(/\.yaml$/, '').replace(/[^A-Za-z0-9-]+/g, '_')
let failed = 0
const check = (ok, label) => { if (!ok) { failed++; console.log(`FAIL  ${label}`) } return ok }
const log = s => console.log(`[${new Date().toISOString().slice(11, 19)}] ${s}`)

// The backend's resident memory (GB), for the record (two-asset peaks high).
const backendPid = (() => {
  try {
    const pids = execSync(`pgrep -f "web/backend/server.jl"`).toString().trim().split('\n')
    return pids.find(p => /julia$/.test(execSync(`ps -o comm= -p ${p}`).toString().trim())) ?? null
  } catch { return null }
})()
const rssGB = () => {
  if (!backendPid) return null
  try { return Number(execSync(`ps -o rss= -p ${backendPid}`).toString().trim()) / 2 ** 20 } catch { return null }
}

// Records what the page sends to the checks and to the solve.
const SPY = `(() => {
  window.__v9 = { prechecks: [], solves: [] }
  if (window.__v9patched) return
  window.__v9patched = true
  const orig = window.fetch.bind(window)
  window.fetch = async (input, init) => {
    const url = typeof input === 'string' ? input : input.url
    const r = await orig(input, init)
    try {
      if (url.startsWith('/api/precheck')) {
        const j = await r.clone().json()
        window.__v9.prechecks.push({ yaml: JSON.parse(init.body).yaml, checks: j.checks ?? null })
      } else if (url.startsWith('/api/solve') && init && init.method === 'POST') {
        const body = JSON.parse(init.body)
        let job = null
        try { job = (await r.clone().json()).job_id } catch {}
        window.__v9.solves.push({ yaml: body.yaml, session_id: body.session_id, status: r.status, job_id: job })
      }
    } catch (e) { window.__v9.spyError = String(e) }
    return r
  }
})()`

async function getJSON(url) {
  const r = await fetch(url)
  if (!r.ok) throw new Error(`${url}: HTTP ${r.status}: ${(await r.text()).slice(0, 300)}`)
  return r.json()
}

/** Follows a job on the backend until it ends; logs each stage as it starts. */
async function followJob(jobId) {
  const t0 = Date.now()
  let lastStage = null, peak = 0
  for (;;) {
    const j = await getJSON(`${BACKEND}/api/jobs/${jobId}`)
    const m = rssGB(); if (m && m > peak) peak = m
    const st = j.stages?.at(-1)
    if (st && st.stage !== lastStage) { lastStage = st.stage; log(`    stage: ${st.title}`) }
    if (['done', 'failed', 'cancelled'].includes(j.status)) return { ...j, seconds: (Date.now() - t0) / 1000, peakGB: peak }
    if (Date.now() - t0 > SOLVE_TIMEOUT) throw new Error(`job ${jobId}: still ${j.status} after ${SOLVE_TIMEOUT / 60000} min`)
    await sleep(3000)
  }
}

async function solveIn(b, form, base, m) {
  const golden = readFileSync(m.golden, 'utf8')
  const label = `${form} form, ${m.id}`
  if (form === 'new') await openModel(b, base, m)
  else {
    await b.goto(`${base}/workspace?open=${m.id}`)
    await b.waitFor(`[...document.querySelectorAll('[role=radio]')].some(e => e.textContent.trim() === 'YAML')`, { what: 'the old form' })
  }
  await b.eval(SPY)
  if (form === 'new') await b.click('.ws-solve button', 'Solve')
  else await b.click('button', 'Solve')
  const sent = await b.waitFor(`window.__v9.solves[0]`, { timeout: 120000, what: `${label}: the solve request` })
  const pre = await b.eval(`window.__v9.prechecks`)
  check(pre.length === 1 && pre[0].yaml === golden, `${label}: the YAML sent to the checks = golden`)
  check(sent.yaml === golden, `${label}: the YAML sent to the solve = golden`)
  check(sent.status >= 200 && sent.status < 300 && sent.job_id, `${label}: the solve was accepted (HTTP ${sent.status})`)
  writeFileSync(join(OUT, `${tagOf(m.id)}.${form}.sent.yaml`), sent.yaml)
  log(`  ${label}: job ${sent.job_id}, session ${sent.session_id}`)
  let job
  try { job = await followJob(sent.job_id) }
  catch (e) {
    // Never leave a job running behind the next one.
    await fetch(`${BACKEND}/api/jobs/${sent.job_id}/stop`, { method: 'POST' }).catch(() => {})
    throw e
  }
  log(`  ${label}: ${job.status} after ${job.seconds.toFixed(0)} s (backend peak ${job.peakGB.toFixed(2)} GB)${job.error ? `: ${job.error}` : ''}`)
  check(job.status === 'done', `${label}: the job ended done (it ended ${job.status})`)
  let results = null
  if (job.status === 'done') {
    await b.waitFor(`[...document.querySelectorAll('button')].some(e => e.textContent.includes('View results'))`, { timeout: 60000, what: `${label}: View results` })
    await b.click('button', 'View results')
    await b.waitFor(`[...document.querySelectorAll('button')].some(e => e.textContent.trim() === 'Download results')`, { timeout: 60000, what: `${label}: the Results page` })
    await sleep(2500)   // the figures draw
    await b.shot(join(OUT, `${tagOf(m.id)}.${form}.results.png`))
    const r = await fetch(`${BACKEND}/api/download/results?id=${encodeURIComponent(sent.session_id)}&format=json`)
    check(r.ok, `${label}: the results download (HTTP ${r.status})`)
    const text = await r.text()
    writeFileSync(join(OUT, `${tagOf(m.id)}.${form}.results.json`), text)
    results = { text, json: JSON.parse(text) }
  }
  return { form, id: m.id, seconds: job.seconds, peakGB: job.peakGB, status: job.status, results }
}

const flat = v => Array.isArray(v) ? v.flatMap(flat) : [v]

/** The new form's results against the old form's: every series, every value. */
function compare(a, b) {
  const ka = Object.keys(a.sequences).sort(), kb = Object.keys(b.sequences).sort()
  const sameKeys = JSON.stringify(ka) === JSON.stringify(kb)
  let identical = 0, worst = { rel: 0, abs: 0, key: null }
  for (const k of ka) {
    if (!(k in b.sequences)) continue
    const x = flat(a.sequences[k]), y = flat(b.sequences[k])
    if (x.length !== y.length) { worst = { rel: Infinity, abs: Infinity, key: `${k} (lengths ${x.length} vs ${y.length})` }; continue }
    if (x.every((v, i) => Object.is(v, y[i]))) { identical++; continue }
    const scale = Math.max(...y.map(v => Math.abs(v)), 1e-300)
    const abs = Math.max(...x.map((v, i) => Math.abs(v - y[i])))
    if (abs / scale > worst.rel) worst = { rel: abs / scale, abs, key: k }
  }
  return { sameKeys, n: ka.length, identical, worst,
           iterations: [a.n_iterations, b.n_iterations], residual: [a.final_residual, b.final_residual],
           converged: [a.converged, b.converged] }
}

const report = ['# V9 — solves through the form', '', `Backend ${BACKEND}; new form ${NEW}; old form ${OLD ?? '(not run)'}.`, '']
const b = await launch({ width: 1440, height: 1000 })
try {
  // ── Part 1: solves ──────────────────────────────────────────────────────
  if (!argv.includes('--skip-solves')) {
    report.push('## Solves', '', '| model | form | ended | time | backend peak | sent YAML = golden |', '|---|---|---|---|---|---|')
    const cmp = []
    for (const id of MODELS) {
      const m = allModels().find(x => x.id === id)
      if (!m) { check(false, `${id}: not one of the models of models.mjs`); continue }
      log(`${id}`)
      const runs = []
      for (const [form, base] of [['new', NEW], ...(OLD ? [['old', OLD]] : [])]) {
        const f0 = failed
        try { runs.push(await solveIn(b, form, base, m)) }
        catch (e) { check(false, `${form} form, ${id}: ${e.message}`) }
        const r = runs.at(-1)
        if (r && r.form === form) report.push(`| ${id} | ${form} | ${r.status} | ${r.seconds.toFixed(0)} s | ${r.peakGB.toFixed(1)} GB | ${failed === f0 ? 'yes' : 'see failures'} |`)
      }
      const [n, o] = [runs.find(r => r.form === 'new'), runs.find(r => r.form === 'old')]
      if (n?.results && o?.results) {
        const c = compare(n.results.json, o.results.json)
        c.textIdentical = n.results.text === o.results.text
        cmp.push([id, c])
        check(c.sameKeys, `${id}: the same series from both forms`)
        log(`  new vs old: ${c.textIdentical ? 'the downloads are byte-identical' : `${c.identical}/${c.n} series bit-identical; worst ${c.worst.key} rel ${c.worst.rel.toExponential(2)} (abs ${c.worst.abs.toExponential(2)})`}`)
      }
    }
    if (cmp.length) {
      report.push('', '## New form against old form (the results download, format json)', '',
        '| model | series | bit-identical | worst series (relative to its max) | iterations new / old | final residual new / old | download bytes equal |',
        '|---|---|---|---|---|---|---|')
      for (const [id, c] of cmp) {
        const w = c.identical === c.n ? '—' : `${c.worst.key}: ${c.worst.rel.toExponential(2)}`
        report.push(`| ${id} | ${c.n}${c.sameKeys ? '' : ' (different names!)'} | ${c.identical} | ${w} | ${c.iterations.join(' / ')} | ${c.residual.map(x => x == null ? '—' : Number(x).toExponential(2)).join(' / ')} | ${c.textIdentical ? 'yes' : 'no'} |`)
      }
    }
  }

  // ── Part 2: a check that fails, end to end ──────────────────────────────
  if (!argv.includes('--skip-checks')) {
    const base = readFileSync(allModels().find(x => x.id === 'one-asset-hank/OneAssetHANK-Tutorial.yaml').golden, 'utf8')
    const cut = (text, from, to) => {
      const i = text.indexOf(from); const j = text.indexOf(to, i + from.length)
      if (i < 0 || j < 0) throw new Error(`broken copy: cannot find ${from}`)
      return text.slice(0, i) + text.slice(j)
    }
    const broken = [
      { tag: 'no-phi', what: 'the parameter φ deleted (the Taylor rule uses it)',
        yaml: cut(base, '    - param: "φ"\n', '    - param: "r_ss"\n') },
      { tag: 'typo-market', what: 'a market condition names Bgov, which is not declared',
        yaml: base.replace('expression: "B = Bg"', 'expression: "B = Bgov"') },
      { tag: 'no-market', what: 'the market for Y deleted (one condition fewer than unknowns)',
        yaml: cut(base, '  - description: "Aggregate output (OAH-15)"\n', 'calibration:\n') },
    ]
    report.push('', '## Checks that fail (OneAssetHANK-Tutorial, broken copies, new form)', '')
    for (const x of broken) {
      check(x.yaml !== base, `${x.tag}: the copy differs from the tutorial`)
      const src = join(OUT, `broken-${x.tag}.yaml`)
      writeFileSync(src, x.yaml)
      await openModel(b, NEW, { kind: 'fixture', source: src })
      await b.eval(SPY)
      await b.click('.ws-solve button', 'Solve')
      await b.waitFor(`window.__v9.prechecks.length && !document.querySelector('.ws-status')?.textContent.includes('Checking')`, { timeout: 60000, what: `${x.tag}: the checks` })
      await sleep(400)
      const solves = await b.eval(`window.__v9.solves`)
      if (solves.length) {
        for (const s of solves) if (s.job_id) await fetch(`${BACKEND}/api/jobs/${s.job_id}/stop`, { method: 'POST' })
      }
      check(!solves.length, `${x.tag}: Solve stopped at the checks (no solve started)`)
      const SEEN = `(() => {
        const t = e => (e?.innerText || '').replace(/\\s+/g, ' ').trim()
        return {
          status: t(document.querySelector('.ws-status')),
          problemSections: [...document.querySelectorAll('section.ws-sec.problem')].map(s => s.id.replace('ws-sec-', '')),
          dots: [...document.querySelectorAll('section.ws-sec')].map(s => s.id.replace('ws-sec-', '') + ':' + (s.querySelector('.ws-dot')?.className.replace('ws-dot', '').trim() || '?')),
          boxes: [...document.querySelectorAll('.ws-problem')].map(e => (e.closest('section.ws-sec')?.id.replace('ws-sec-', '') || 'outside') + ': ' + t(e)),
        }
      })()`
      const seen = await b.eval(SEEN)
      const failing = (await b.eval(`window.__v9.prechecks[0].checks`) || []).filter(c => !c.passed && c.severity !== 'info')
      check(failing.length > 0, `${x.tag}: the server reports a failing check`)
      check(seen.status.length > 0, `${x.tag}: the status line shows`)
      await b.shot(join(OUT, `broken-${x.tag}.png`), { full: true })
      // The status line's "Open <section>" opens the section with its box.
      if (seen.problemSections.length) {
        await b.click('.ws-status button', 'Open')
        await b.waitFor(`document.querySelector('.ws-problem')`, { what: `${x.tag}: the box in the section` })
        await sleep(800)
        Object.assign(seen, { boxes: (await b.eval(SEEN)).boxes })
        check(seen.boxes.some(s => s.startsWith(seen.problemSections[0])), `${x.tag}: the box shows in ${seen.problemSections[0]}`)
        await b.shot(join(OUT, `broken-${x.tag}-open.png`))
      }
      log(`  ${x.tag}: failing ${failing.map(c => `${c.id} (${c.severity})`).join(', ') || 'none'}; status "${seen.status}"; red dot: ${seen.problemSections.join(', ') || 'none'}`)
      report.push(`### ${x.what}`, '',
        `- Server: ${failing.map(c => `\`${c.id}\` (${c.severity}): ${c.message}`).join('; ') || 'no failing check'}`,
        `- Status line: "${seen.status}"`,
        `- Sections with the red dot: ${seen.problemSections.join(', ') || 'none'}`,
        `- Dots: ${seen.dots.join(', ')}`,
        `- Boxes: ${seen.boxes.length ? seen.boxes.map(s => `"${s}"`).join('; ') : 'none'}`,
        `- Solve started: ${solves.length ? 'YES (stopped)' : 'no'}`,
        `- Screenshot: broken-${x.tag}.png`, '')
    }
  }
  if (b.errors.length) { report.push('', '## Page errors', '', ...b.errors.map(e => `- ${e}`)); console.log(`Page errors:\n  ${b.errors.join('\n  ')}`) }
} finally {
  await b.close()
}
report.push('', failed ? `**${failed} failed.**` : '**All passed.**')
writeFileSync(join(OUT, 'v9-report.md'), report.join('\n') + '\n')
console.log(failed ? `\nV9: ${failed} FAILED (report: ${join(OUT, 'v9-report.md')})` : `\nV9: all passed (report: ${join(OUT, 'v9-report.md')})`)
process.exitCode = failed ? 1 : 0
