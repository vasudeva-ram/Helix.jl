// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// e2e.mjs — the hosted site end to end:
// each model solved through a front as the site does it, in a session of its
// own: admit, solve, the event stream to its end (resumed with Last-Event-ID if
// it is cut), the job's status, the results download.
//
// Usage, from web/front:
//   node test/e2e.mjs [--url URL] [--out DIR] [--ref DIR] [--tol 1e-9] [model ...]
// --url   the front (default http://127.0.0.1:8080). When it asks for a
//         password: HELIX_FRONT_PASSWORD.
// model   a tutorial's key in tutorials.json (rbc, ks, …) or a model file's
//         path; default: the ten tutorials.
// --out   where each result is saved, as <key>.json (default: not saved).
// --ref   a folder of earlier results: each series is compared with the same
//         series there, element by element, relative to max(1, |reference|),
//         within --tol.
//   node test/e2e.mjs --cases [--url URL]
// the refusals (a function file, use:), a stream cut on purpose and resumed,
// the results downloaded after the worker has gone, a solve stopped part-way,
// then a custom model (a Krusell–Smith variant) solved.
//   node test/e2e.mjs --compare DIR REF [--tol 1e-9]
// compares saved results (every <key>.json in DIR) with REF's, solving nothing.
// --figures DIR  after each model's worker has gone, every figure answer in
//         DIR/<key>.bundle.json
//         (web/backend/check_figure_bundle.jl: the worker's own answers) asked
//         of the front, from its copy, and compared within --tol.
// --direct AGENT  with --figures: each answer is also asked of the session's
//         own worker through its host agent (AGENT/host/s/<session>/…, a
//         local agent; the front must keep the worker after its solve,
//         HELIX_FRONT_HOLD_AFTER_SOLVE) and the copy's answer must equal it
//         exactly: the same solve on both sides.
// One line per model: the outcome, the wall time, the solve summary's seconds
// and compile, and when (seconds from the start) the admit answered, the solve
// request answered with a job (the worker started, if it had to be) and the
// event stream ended. Exit code 1 if any model failed or differed.
//
// A worker per solve: after each model the
// front gives the worker back by itself once the solve is copied; the line
// shows when (`back`). /api/release is still sent, for a front that keeps each session's worker.

import { readFileSync, writeFileSync, mkdirSync, existsSync, readdirSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { randomBytes } from 'node:crypto'

const HERE = path.dirname(fileURLToPath(import.meta.url))
const ROOT = path.resolve(HERE, '..', '..', '..')
const TUTORIALS = JSON.parse(readFileSync(path.join(HERE, '..', 'tutorials.json'), 'utf8')).tutorials

const args = process.argv.slice(2)
const opt = (name, dflt) => {
  const i = args.indexOf(name)
  return i < 0 ? dflt : args.splice(i, 2)[1]
}
const url = opt('--url', 'http://127.0.0.1:8080').replace(/\/$/, '')
const out = opt('--out', null)
const ref = opt('--ref', null)
const figDir = opt('--figures', null)
const direct = opt('--direct', null)
const tol = Number(opt('--tol', '1e-9'))
const runCases = args.includes('--cases') && Boolean(args.splice(args.indexOf('--cases'), 1))
const compareAt = args.indexOf('--compare')
const compareDirs = compareAt < 0 ? null : args.splice(compareAt, 3).slice(1)
const models = (args.length ? args : Object.keys(TUTORIALS)).map(m =>
  TUTORIALS[m] ? { key: m, file: path.join(ROOT, TUTORIALS[m].file) }
               : { key: path.basename(m).replace(/\.ya?ml$/, ''), file: path.resolve(m) })

const password = process.env.HELIX_FRONT_PASSWORD ?? ''
const auth = password ? { authorization: `Basic ${Buffer.from(`e2e:${password}`).toString('base64')}` } : {}

async function call(method, p, session, body) {
  const r = await fetch(url + p, {
    method,
    headers: { ...auth, 'x-helix-session': session, ...(body && { 'content-type': 'application/json' }) },
    body: body && JSON.stringify(body),
  })
  const text = await r.text()
  let json = null
  try { json = JSON.parse(text) } catch {}
  return { status: r.status, json, text }
}

// The job's event stream to its `done` event; a stream that ends before it is
// opened again from the last event id it gave, as the browser's EventSource
// does. Returns the events and why each earlier connection ended. `cutAfter`:
// the connection is dropped once, on purpose, after that many events.
// `onEvent(ev)` sees each event as it arrives.
async function follow(jobId, session, { cutAfter = 0, onEvent } = {}) {
  const events = []
  let lastId = null
  const cuts = []
  let cutDone = false
  while (!events.some(e => e.event === 'done')) {
    if (cuts.length > 20) throw new Error('event stream: more than 20 reconnections')
    const ac = new AbortController()
    const r = await fetch(`${url}/api/jobs/${jobId}/events?session=${encodeURIComponent(session)}`, {
      headers: { ...auth, accept: 'text/event-stream', ...(lastId && { 'last-event-id': lastId }) },
      signal: ac.signal,
    })
    if (r.status !== 200) throw new Error(`event stream: HTTP ${r.status} ${await r.text()}`)
    const decoder = new TextDecoder()
    let buf = ''
    try {
      for await (const chunk of r.body) {
        buf += decoder.decode(chunk, { stream: true })
        let cut
        while ((cut = buf.indexOf('\n\n')) >= 0) {
          const block = buf.slice(0, cut)
          buf = buf.slice(cut + 2)
          const ev = { event: 'message', data: '' }
          for (const line of block.split('\n')) {
            const m = /^(\w+): ?(.*)$/.exec(line)
            if (!m) continue
            if (m[1] === 'id') lastId = ev.id = m[2]
            else if (m[1] === 'event') ev.event = m[2]
            else if (m[1] === 'data') ev.data += m[2]
          }
          if (block.trim()) {
            try { ev.data = JSON.parse(ev.data) } catch {}
            events.push(ev)
            onEvent?.(ev)
            if (cutAfter && !cutDone && events.length >= cutAfter) { cutDone = true; ac.abort() }
          }
        }
      }
      if (!events.some(e => e.event === 'done')) cuts.push(`ended after event ${lastId}`)
    } catch (e) {
      // A cut connection: opened again from lastId.
      cuts.push(`${ac.signal.aborted ? 'cut on purpose' : e.cause?.code ?? e.cause?.message ?? e.message} after event ${lastId}`)
    }
  }
  return { events, cuts }
}

// Two JSON values equal, numbers within `tol` (relative to max(1, |ref|)).
function sameJson(a, b, at = '', within = tol) {
  if (typeof a === 'number' && typeof b === 'number') {
    return Math.abs(a - b) / Math.max(1, Math.abs(b)) <= within ? null : `${at}: ${a} vs ${b}`
  }
  if (Array.isArray(a) && Array.isArray(b)) {
    if (a.length !== b.length) return `${at}: length ${a.length} vs ${b.length}`
    for (let i = 0; i < a.length; i++) { const d = sameJson(a[i], b[i], `${at}[${i}]`, within); if (d) return d }
    return null
  }
  if (a && b && typeof a === 'object' && typeof b === 'object') {
    const ka = Object.keys(a).sort(), kb = Object.keys(b).sort()
    if (ka.join() !== kb.join()) return `${at}: keys ${ka} vs ${kb}`
    for (const k of ka) { const d = sameJson(a[k], b[k], `${at}.${k}`, within); if (d) return d }
    return null
  }
  return a === b ? null : `${at}: ${JSON.stringify(a)} vs ${JSON.stringify(b)}`
}

// The request for a bundle key (figures_route.jl, `_bundle_key`):
// "path|k=v|k=v".
function bundleQuery(key) {
  const [kind, ...f] = key.split('|')
  const q = new URLSearchParams()
  for (const p of f) { const i = p.indexOf('='); q.set(p.slice(0, i), p.slice(i + 1)) }
  return [kind, q]
}

// Every figure answer the worker gave (the checker's files), asked of the front.
async function checkFigures(key, session) {
  const bf = path.join(figDir, `${key}.bundle.json`)
  if (!existsSync(bf)) return 'no bundle file'
  const answers = JSON.parse(readFileSync(bf, 'utf8')).answers
  const asks = Object.entries(answers).map(([k, a]) => [...bundleQuery(k), a])
  let bad = 0
  let first = null
  for (const [kind, q, a0] of asks) {
    q.set('id', session)
    const r = await call('GET', `/api/figure/${kind}?${q}`, session)
    let a = a0
    if (direct) {
      const w = await fetch(`${direct}/host/s/${session}/api/figure/${kind}?${q}`)
      const text = await w.text()
      let body = null
      try { body = JSON.parse(text) } catch {}
      a = { status: w.status, body }
    }
    const d = r.status !== a.status ? `status ${r.status} vs ${a.status} ${r.text.slice(0, 120)}`
                                    : sameJson(r.json, a.body, '', direct ? 0 : tol)
    if (d) { bad++; first ??= `${kind}?${q}: ${d}` }
  }
  const how = direct ? ' (exactly, vs the same worker)' : ''
  return bad ? `${bad} of ${asks.length} DIFFER${how} (first: ${first})` : `${asks.length} same${how}`
}

// After a job's end: the seconds until the front has given its worker back.
async function workerBack(session, t0, limit = 300_000) {
  while (Date.now() - t0 < limit) {
    const w = (await call('GET', `/api/session?session=${session}`, session)).json?.worker
    if (w === 'none') return (Date.now() - t0) / 1000
    await new Promise(ok => setTimeout(ok, 500))
  }
  return null
}

function compare(result, reference) {
  let worst = { diff: 0, series: null, at: null }
  const missing = []
  for (const [name, refSeries] of Object.entries(reference.sequences)) {
    const got = result.sequences[name]
    if (!got || got.length !== refSeries.length) { missing.push(name); continue }
    refSeries.forEach((r, t) => {
      const d = Math.abs(got[t] - r) / Math.max(1, Math.abs(r))
      if (!(d <= worst.diff)) worst = { diff: d, series: name, at: t }
    })
  }
  return { ...worst, missing }
}

// --cases: what the site must refuse or survive, beyond a plain solve.
async function cases() {
  let bad = 0
  const check = (name, ok, detail) => { if (!ok) bad++; console.log(`${ok ? 'ok  ' : 'FAIL'}  ${name}: ${detail}`) }
  const newSession = () => `e2e-case-${randomBytes(6).toString('hex')}`
  const tutorial = key => readFileSync(path.join(ROOT, TUTORIALS[key].file), 'utf8')

  for (const [name, yaml, id] of [
    ['a function file is refused', tutorial('rbc') + '\nfunction_file: mine.jl\n', 'HX-SITE-FUNCTION-FILE'],
    ['use: is refused', 'name: "Mine"\nsteady_states:\n  initial:\n    use: my_steady_state.helixss\n', 'HX-SITE-USE'],
  ]) {
    const s = newSession()
    const a = await call('POST', '/api/admit', s, { yaml })
    const v = await call('POST', '/api/solve', s, { yaml, session_id: s })
    const w = await call('GET', `/api/session?session=${s}`, s)
    check(name, a.json?.admitted === false && a.json?.id === id && v.status === 422 && v.json?.id === id &&
                w.json?.worker === 'none',
          `admit ${a.json?.id}, solve HTTP ${v.status} ${v.json?.id}, worker ${w.json?.worker}`)
  }

  {
    const s = newSession()
    const yaml = tutorial('ks')
    const j = await call('POST', '/api/solve', s, { yaml, session_id: s })
    const { events, cuts } = await follow(j.json.job_id, s, { cutAfter: 20 })
    const ids = events.map(e => Number(e.id)).filter(Number.isFinite)
    const contiguous = ids.every((id, i) => i === 0 || id === ids[i - 1] + 1)
    check('a stream cut on purpose resumes with nothing lost or repeated',
          cuts.length === 1 && contiguous && events.some(e => e.event === 'done'),
          `${cuts.join('; ')}; ${ids.length} events, ids ${ids[0]}..${ids.at(-1)}${contiguous ? '' : ' NOT CONTIGUOUS'}`)
    await call('POST', '/api/release', s, {})
  }

  {
    // A worker per solve: the worker goes back by itself once the solve is copied; the
    // results, the figures, the log and the event stream come from the copy.
    const s = newSession()
    const yaml = tutorial('ks')
    const j = await call('POST', '/api/solve', s, { yaml, session_id: s })
    const { events } = await follow(j.json.job_id, s)
    const back = await workerBack(s, Date.now())
    const csv = await call('GET', `/api/download/results?id=${s}&format=csv`, s)
    const fig = await call('GET', `/api/figure/options?id=${s}`, s)
    const dim = fig.json?.dimensions?.[0]?.name
    // Two answers of the front's copy of the figures (the Results tab's
    // steady-state views; the route ss_profile left with the redesign).
    const vals = await call('GET', `/api/figure/ss_values?id=${s}&steady_state=initial`, s)
    const lor = await call('GET', `/api/figure/ss_lorenz?id=${s}&steady_state=initial`, s)
    const logA = await call('GET', `/api/jobs/${j.json.job_id}/log`, s)
    const replay = await follow(j.json.job_id, s)
    const released = await call('POST', '/api/release', s, {})
    check('a worker per solve: given back after the solve; downloads, figures, log, stream from the copy',
          back !== null && csv.status === 200 && fig.status === 200 && vals.status === 200 && lor.status === 200 && logA.status === 200 &&
            replay.events.length === events.length && released.json?.released === false,
          `back after ${back} s, csv ${csv.status}, options ${fig.status} (${dim}), values ${vals.status}, Lorenz ${lor.status}, ` +
            `log ${logA.status} (${logA.text.length} chars), replay ${replay.events.length}/${events.length} events, ` +
            `released again ${released.json?.released}`)
  }
  {
    // A steady state that does not converge (the RBC tutorial with a guess and
    // bounds that hold `rk` away from its value, as web/backend/check_hosting.jl
    // has it): the job fails, its `results` event says `converged: false` (on
    // which the site keeps the Results tab closed), and the figure and results
    // routes refuse: 409 "did not converge" from a server asked directly
    // (check_hosting.jl); 404 HX-SITE-EXPIRED from the front, which copies only
    // the record of a failed job and holds no results for it.
    const s = newSession()
    const rbc = tutorial('rbc')
    const a = '        rk: 0.085, (0.0, 1.0)\n'
    if (!rbc.includes(a) || !rbc.includes('solution:\n')) throw new Error('the RBC tutorial changed: this case needs its rk guess')
    const yaml = rbc.replace(a, '        rk: 0.3, (0.25, 1.0)\n').replace('solution:\n', 'solution:\n  ss_reduction: false\n')
    const j = await call('POST', '/api/solve', s, { yaml, session_id: s })
    const { events } = await follow(j.json.job_id, s)
    const res = events.filter(e => e.event === 'results').map(e => e.data)
    const status = events.filter(e => e.event === 'status').pop()?.data?.status
    await workerBack(s, Date.now())
    const answers = []
    for (const p of [`/api/figure/options?id=${s}`, `/api/figure/ss_values?id=${s}&steady_state=initial`,
                     `/api/download/results?id=${s}&format=json`, `/api/download/results?id=${s}&format=helixss`]) {
      const r = await call('GET', p, s)
      answers.push(r.status === 409 && /did not converge/.test(r.text) ? '409'
                   : r.status === 404 && r.json?.id === 'HX-SITE-EXPIRED' ? '404 HX-SITE-EXPIRED' : `${r.status} ${r.text.slice(0, 80)}`)
    }
    const model = await call('GET', `/api/download/yaml?id=${s}`, s)
    await call('POST', '/api/release', s, {})
    check('a steady state that does not converge: failed, results say so, figures and downloads refuse',
          status === 'failed' && res.length === 1 && res[0].converged === false &&
            answers.every(x => x === '409' || x === '404 HX-SITE-EXPIRED'),
          `status ${status}, results events ${res.length} (converged ${res[0]?.converged}), ` +
            `options/values/json/helixss ${answers.join(', ')}, model file ${model.status}`)
  }

  {
    // The page closed during the solve: no stream open when it ends.
    const s = newSession()
    const yaml = tutorial('oah')
    const j = await call('POST', '/api/solve', s, { yaml, session_id: s })
    const ac = new AbortController()
    const r = await fetch(`${url}/api/jobs/${j.json.job_id}/events?session=${s}`, { headers: auth, signal: ac.signal })
    for await (const chunk of r.body) { if (chunk) break }
    ac.abort()
    let st = null
    const t0 = Date.now()
    while (Date.now() - t0 < 600_000) {
      st = (await call('GET', `/api/jobs/${j.json.job_id}`, s)).json?.status
      if (['done', 'failed', 'cancelled'].includes(st)) break
      await new Promise(ok => setTimeout(ok, 2000))
    }
    const back = await workerBack(s, Date.now(), 60_000)
    const json = await call('GET', `/api/download/results?id=${s}&format=json`, s)
    check('a page closed during its solve: the job ends, is copied, the worker goes back',
          st === 'done' && back !== null && json.status === 200,
          `status ${st}, back after ${back} s, results ${json.status}`)
  }

  {
    const s = newSession()
    const yaml = tutorial('tb')
    const j = await call('POST', '/api/solve', s, { yaml, session_id: s })
    const jobId = j.json.job_id
    let stages = 0
    let stop = null
    await follow(jobId, s, {
      onEvent: ev => {
        if (ev.event === 'stage' && ++stages === 2) stop = call('POST', `/api/jobs/${jobId}/stop`, s, {})
      },
    })
    const st = (await call('GET', `/api/jobs/${jobId}`, s)).json?.status
    check('a solve stopped in its second stage ends cancelled', Boolean(stop) && st === 'cancelled',
          `stop ${stop ? 'sent' : 'never sent'}, status ${st}`)
    await call('POST', '/api/release', s, {})
  }
  return bad
}

let failed = 0
if (runCases) {
  failed += await cases()
  models.splice(0, models.length, { key: 'custom', file: path.join(ROOT, 'bench/hosting/modelspec_probe/KS-unusedparam.yaml') })
}
if (compareDirs) {
  for (const f of readdirSync(compareDirs[0]).filter(f => f.endsWith('.json')).sort()) {
    const refFile = path.join(compareDirs[1], f)
    if (!existsSync(refFile)) { console.log(`--    ${f.padEnd(10)} no reference`); continue }
    const c = compare(JSON.parse(readFileSync(path.join(compareDirs[0], f), 'utf8')),
                      JSON.parse(readFileSync(refFile, 'utf8')))
    const same = c.diff <= tol && !c.missing.length
    if (!same) failed++
    console.log(`${same ? 'same' : 'DIFF'}  ${f.replace(/\.json$/, '').padEnd(8)} ${c.diff.toExponential(1)} (${c.series}[${c.at}])` +
                (c.missing.length ? `  MISSING ${c.missing.join(',')}` : ''))
  }
  process.exit(failed ? 1 : 0)
}
for (const m of models) {
  const session = `e2e-${m.key}-${randomBytes(6).toString('hex')}`
  const yaml = readFileSync(m.file, 'utf8')
  const t0 = Date.now()
  let line
  try {
    const lap = []                     // seconds since t0 at each step's end
    const mark = () => lap.push(((Date.now() - t0) / 1000).toFixed(1))
    const admit = await call('POST', '/api/admit', session, { yaml })
    mark()
    if (admit.status !== 200 || admit.json?.admitted !== true) {
      throw new Error(`admit: HTTP ${admit.status} ${admit.text.slice(0, 300)}`)
    }
    const solve = await call('POST', '/api/solve', session, { yaml, session_id: session })
    if (!solve.json?.job_id) throw new Error(`solve: HTTP ${solve.status} ${solve.text.slice(0, 300)}`)
    mark()
    const { events, cuts } = await follow(solve.json.job_id, session)
    mark()
    const wall = (Date.now() - t0) / 1000
    const status = (await call('GET', `/api/jobs/${solve.json.job_id}`, session)).json?.status
    const summary = events.find(e => e.event === 'summary')?.data ?? {}
    const errors = events.filter(e => e.event === 'error').map(e => e.data?.message ?? e.data)
    if (status !== 'done') throw new Error(`job ${status}: ${errors.join(' | ').slice(0, 300)}`)
    // --direct: the figures while the worker is still held, then its release.
    const tEnd = Date.now()
    let figs = null
    if (direct) { await new Promise(ok => setTimeout(ok, 3000)); figs = await checkFigures(m.key, session) }
    const back = await workerBack(session, tEnd)
    const res = await call('GET', `/api/download/results?id=${session}&format=json`, session)
    if (res.status !== 200 || !res.json?.sequences) throw new Error(`results: HTTP ${res.status}`)
    if (figDir && !direct) figs = await checkFigures(m.key, session)
    if (figs && figs.includes('DIFFER')) failed++
    if (out) {
      mkdirSync(out, { recursive: true })
      writeFileSync(path.join(out, `${m.key}.json`), res.text)
    }
    line = `ok    ${m.key.padEnd(8)} wall ${wall.toFixed(1).padStart(6)} s  solve ${String(summary.seconds ?? '?').padStart(6)} s` +
           `  compile ${String(summary.compile ?? '?').padStart(5)} s  events ${events.length}` +
           (cuts.length ? `  reconnects ${cuts.length} (${cuts.join('; ')})` : '') + `  [admit ${lap[0]} · job ${lap[1]} · done ${lap[2]}]` +
           `  back ${back === null ? 'NEVER' : `+${back.toFixed(1)} s`}` + (figs ? `  figures ${figs}` : '')
    if (back === null) failed++
    if (ref) {
      const refFile = path.join(ref, `${m.key}.json`)
      if (!existsSync(refFile)) {
        line += '  (no reference)'
      } else {
        const c = compare(res.json, JSON.parse(readFileSync(refFile, 'utf8')))
        const same = c.diff <= tol && !c.missing.length
        line += `  vs ref ${c.diff.toExponential(1)} (${c.series}[${c.at}])` +
                (c.missing.length ? `  MISSING ${c.missing.join(',')}` : '') + (same ? '' : '  DIFFERS')
        if (!same) { failed++; line = 'DIFF' + line.slice(4) }
      }
    }
  } catch (e) {
    failed++
    line = `FAIL  ${m.key.padEnd(8)} after ${((Date.now() - t0) / 1000).toFixed(1)} s: ${e.message}`
  }
  // The worker back to the host, so the next model can have one.
  await call('POST', '/api/release', session, {}).catch(() => {})
  console.log(line)
}
process.exit(failed ? 1 : 0)
