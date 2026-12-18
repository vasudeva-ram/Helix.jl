// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// front.test.mjs — the front against fake workers and a fake backend: routing
// by session, admit without a worker, when a worker is started, the event
// stream, the limits, the queue, the memory a solve asks its host for, a
// front restart; and the host agents (lib/hosts.mjs) against fake agents.
// Run: cd web/front && npm test

import { test, after } from 'node:test'
import assert from 'node:assert/strict'
import http from 'node:http'
import path from 'node:path'
import { mkdirSync, mkdtempSync, writeFileSync, readFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { fileURLToPath } from 'node:url'
import { loadRegistry } from '../lib/registry.mjs'
import { loadCatalog } from '../lib/catalog.mjs'
import { Sessions } from '../lib/sessions.mjs'
import { SolveQueue } from '../lib/queue.mjs'
import { HostsFull, hostAgents } from '../lib/hosts.mjs'
import { createApp } from '../lib/app.mjs'
import { FeedbackLimiter, resendSender, FEEDBACK_TO, FEEDBACK_FROM, FEEDBACK_LIMITS } from '../lib/feedback.mjs'

const HERE = path.dirname(fileURLToPath(import.meta.url))
const ROOT = path.resolve(HERE, '..', '..', '..')
const RBC = readFileSync(path.join(ROOT, 'tutorials/rbc/RBC-Tutorial.yaml'), 'utf8')
const CUSTOM = 'name: "My own model"\nparameters: {}\n'
// A custom household model of a given grid size (the estimate reads its shape).
const household = (name, n) => `name: "${name}"
agents:
  - agent_name: "Household"
    state_spec:
      - { state: "a(-1)", type: "endogenous", grid: "double_exponential(n = ${n}, grid_min = 0, grid_max = 100)" }
      - { state: "e", type: "exogenous", process: "rouwenhorst_discretization(n = 10, ρ = 0.9, σ = 0.5)" }
    constraints:
      - { multiplier: "μ", expression: "a >= 0" }
    aggregates:
      - { expression: "K = Σ(a)" }
      - { expression: "C = Σ(c)" }
      - { expression: "L = Σ(e)" }
      - { expression: "Λ = Σ(c)" }
solution:
  computational_params:
    - { param: "T", value: 300 }
`
const BIG = household('A big model', 1000)      // ≈ 7.0 GB
const HUGE = household('A huge model', 5000)    // ≈ 23.8 GB: above the limit

// A small figure bundle, as GET /api/figure/bundle answers (figures_route.jl).
const fakeBundle = sid => ({ answers: {
  options: { status: 200, body: { id: sid, dimensions: [{ name: 'a', type: 'endogenous', n: 2 }], policies: ['c'],
                                  ending_same: true, has_distribution: true, gridless: false, dist_periods: 3 } },
  'ss_values|steady_state=initial': { status: 200, body: { rows: [{ name: 'K', kind: 'variable', initial: 1 }] } },
  'ss_distribution|dimension=a|steady_state=initial': { status: 200, body: { results: [{ x: [0, 1], curves: [[0.5, 0.5]] }] } },
  'ss_distribution|dimension=a|steady_state=initial|y_value=c': { status: 200, body: { results: [{ x: [0, 1], curves: [[0.2, 0.8]] }] } },
  'ss_policies|dimension=a|steady_state=initial|y_values=c': { status: 400, body: { error: 'a stored refusal' } },
} })

let fakeJobs = 0

// ── A fake Helix worker: one per started session ────────────────────────────
// Its jobs end when their event stream is read, unless `holdJobs` (then the
// test sets `w.status`). `bundle: false` stands for a worker whose bundle
// fails.
function fakeWorker() {
  const w = { requests: [], busy: false, jobs: 0, lastEventId: null, hostFull: false, status: 'done',
              holdJobs: false, bundle: true, sid: null }
  const EVENTS = ['id: 1\nevent: stage\ndata: {}\n\n', 'id: 2\nevent: results\ndata: {"converged":true}\n\n',
                  'id: 3\nevent: done\ndata: {}\n\n']
  w.server = http.createServer((req, res) => {
    let body = ''
    req.on('data', c => (body += c))
    req.on('end', () => {
      w.requests.push({ method: req.method, url: req.url, body, need: req.headers['x-helix-need-mb'] ?? null })
      const json = (status, obj) => { res.writeHead(status, { 'content-type': 'application/json' }); res.end(JSON.stringify(obj)) }
      const u = new URL(req.url, 'http://w')
      // After a drain ended it, the host agent answers for the worker: 410 and why.
      if (w.restarted) return json(410, { error: 'no_worker', reason: 'restart: our servers are restarting' })
      if (w.timedOut) return json(410, { error: 'no_worker', reason: 'time limit: 30 minutes' })
      if (u.pathname === '/api/health') return json(200, { status: 'ok' })
      if (u.pathname === '/api/admit') return json(200, { admitted: true, from: 'worker' })
      if (u.pathname === '/api/stages') return json(200, { stages: [{ stage: 'model_setup', title: 'Model setup' }] })
      if (u.pathname === '/api/worker') return json(200, { busy: w.busy })
      // The host agent's answer when its host has no room for the solve.
      if (u.pathname === '/api/solve' && w.hostFull) return json(503, { error: 'host_full' })
      if (u.pathname === '/api/solve') {
        w.sid = JSON.parse(body).session_id
        if (w.holdJobs) w.status = 'running'
        w.jobs++
        return json(200, { job_id: `ab${++fakeJobs}`, session_id: w.sid })   // ids unique, as a worker's are
      }
      if (/^\/api\/jobs\/\w+\/stop$/.test(u.pathname)) {
        // `stuck`: a solve inside a long call never reaches the stop's check;
        // `stopsAfter`: one that does, that many ms later.
        if (w.stuck || w.stopsAfter != null) {
          if (w.stopsAfter != null) setTimeout(() => { w.status = 'cancelled' }, w.stopsAfter)
          return json(200, { job_id: u.pathname.split('/')[3], outcome: 'stopping', status: 'running' })
        }
        return json(200, { stopped: true })
      }
      if (/^\/api\/jobs\/ab\d+$/.test(u.pathname)) return json(200, { job_id: u.pathname.split('/')[3], status: w.status })
      if (/^\/api\/jobs\/ab\d+\/log$/.test(u.pathname)) {
        res.writeHead(200, { 'content-type': 'text/plain; charset=utf-8' })
        return res.end(`log of ${u.pathname.split('/')[3]}`)
      }
      if (/^\/api\/jobs\/\w+\/events$/.test(u.pathname)) {
        w.lastEventId = req.headers['last-event-id'] ?? null
        res.writeHead(200, { 'content-type': 'text/event-stream' })
        if (u.searchParams.get('from') === '0') return res.end(EVENTS.join(''))     // the front's copy
        res.write(EVENTS[0])
        if (w.restartMidStream) {
          // The host copy's drain ended the solve: the stream breaks; the agent says why.
          return setTimeout(() => { w.restarted = true; res.destroy() }, 50)
        }
        if (w.timeLimitMidStream) {
          // The host agent ended a solve past its time limit: the same, another reason.
          return setTimeout(() => { w.timedOut = true; res.destroy() }, 50)
        }
        if (w.stuck || w.stopsAfter != null) return        // the stream stays open while the solve runs
        if (w.dieMidStream) {
          // The machine stops mid-solve: the stream breaks and nothing answers.
          return setTimeout(() => { w.server.close(); res.destroy(); w.server.closeAllConnections() }, 50)
        }
        return setTimeout(() => { w.status = 'done'; res.end(EVENTS[1] + EVENTS[2]) }, 50)
      }
      if (u.pathname === '/api/figure/bundle') {
        if (!w.bundle) return json(500, { error: 'no bundle' })
        const b = fakeBundle(u.searchParams.get('id'))
        b.answers.options.body.worker = w.base
        return setTimeout(() => json(200, b), w.bundleDelay ?? 0)
      }
      if (u.pathname.startsWith('/api/figure/')) return json(200, { id: u.searchParams.get('id'), from: 'worker' })
      if (u.pathname === '/api/download/results' || u.pathname === '/api/download/yaml') {
        if (w.jobs === 0 || w.status !== 'done') return json(404, { error: 'no results' })
        const what = u.pathname.endsWith('yaml') ? 'yaml' : u.searchParams.get('format')
        res.writeHead(200, { 'content-type': 'text/plain', 'content-disposition': `attachment; filename="r.${what}"` })
        return res.end(`${what} of ${u.searchParams.get('id')} (${w.jobs} solves)`)
      }
      json(404, { error: 'not found' })
    })
  })
  return new Promise(ok => w.server.listen(0, '127.0.0.1', () => {
    w.base = `http://127.0.0.1:${w.server.address().port}`
    ok(w)
  }))
}

// ── A fake backend (the hosts): records what it was asked ───────────────────
function fakeBackend() {
  const b = {
    name: 'fake',
    started: [], ended: [], workers: [],
    full: false,                 // no host has a worker free: start throws HostsFull
    held: new Map(),             // session → handle, as the agents' lists after a restart
    hold: null,                  // a promise: start waits for it
    async start({ session }) {
      if (b.full) throw new HostsFull()
      if (b.hold) await b.hold
      const w = await fakeWorker()
      b.workers.push(w)
      b.started.push(session)
      return { session, w }
    },
    recover: session => b.held.get(session) ?? null,
    capacityBytes: null,         // the largest host's room with nothing on it
    elsewhere: true,             // another host has room for a waiting solve
    capacity: () => b.capacityBytes,
    fitsElsewhere: async () => b.elsewhere,
    target: h => ({ base: h.w.base, headers: { 'x-test': '1' } }),
    lostReason: a => {
      if (a.status !== 410) return null
      try { return JSON.parse(a.buffer.toString('utf8')).reason ?? 'gone' } catch { return 'gone' }
    },
    async end(h) { b.ended.push(h.session); h.w.server.close() },
  }
  return b
}

async function makeFront({ limits = {}, password = '', maxWait = 5_000, moveAfter = 30_000, backend = fakeBackend(),
                          hold = 5 * 60_000, holdAfterSolve = 0, workerPerSolve = true,
                          stopGrace = 30_000, stopPoll = 1_000, sendFeedback = null, feedbackLimiter = undefined } = {}) {
  const dist = mkdtempSync(path.join(tmpdir(), 'front-dist-'))
  writeFileSync(path.join(dist, 'index.html'), '<!doctype html><title>Helix</title>')
  const catalog = loadCatalog({ root: ROOT, tutorialsFile: path.join(HERE, '..', 'tutorials.json') })
  const clock = { t: 1_000_000 }
  const sessions = new Sessions({ backend, catalog, limits, now: () => clock.t })
  const queue = new SolveQueue({ tryEvery: 30, maxWait })
  const app = createApp({ sessions, backend, queue, registry: loadRegistry(path.join(ROOT, 'src/message_registry.toml')), helixVersion: '9.8.7',
                          distDir: dist, maxRequestBytes: 64 * 1024, password, moveAfter,
                          hold, holdAfterSolve, workerPerSolve, stopGrace, stopPoll, sendFeedback,
                          ...(feedbackLimiter && { feedbackLimiter }) })
  const server = http.createServer(app)
  await new Promise(ok => server.listen(0, '127.0.0.1', ok))
  const base = `http://127.0.0.1:${server.address().port}`
  const api = async (method, p, { session, body, headers = {}, signal } = {}) => {
    const r = await fetch(base + p, {
      method,
      headers: { 'content-type': 'application/json', ...(session && { 'x-helix-session': session }), ...headers },
      body: body === undefined ? undefined : JSON.stringify(body),
      signal,
    })
    const text = await r.text()
    let json = null
    try { json = JSON.parse(text) } catch {}
    return { status: r.status, json, text }
  }
  const close = () => {
    for (const s of [server, ...backend.workers.map(w => w.server)]) {
      s.close()
      s.closeAllConnections()
    }
  }
  fronts.push(close)
  return { api, app, backend, sessions, queue, clock, close, base, dist }
}

// A failed assertion skips the test's own f.close(); open servers would then
// keep the run from ending.
const fronts = []
after(() => fronts.forEach(close => close()))

const settle = (ms = 50) => new Promise(ok => setTimeout(ok, ms))

test('health is the front\'s own, in hosted mode', async () => {
  const f = await makeFront()
  const r = await f.api('GET', '/api/health')
  assert.equal(r.json.mode, 'hosted')
  assert.equal(r.json.helix_version, '9.8.7')   // the deploy's version, for the wordmark
  assert.deepEqual(r.json.capabilities,
    { function_files: false, load_own_steady_states: false, download_steady_states: true, feedback_form: false })
  assert.equal(r.json.queue, 0)
  assert.equal(f.backend.started.length, 0)
  f.close()
})

test('with a password, every route asks for it, and a wrong one starts nothing', async () => {
  const f = await makeFront({ password: 'open sesame' })
  const basic = pair => ({ authorization: `Basic ${Buffer.from(pair).toString('base64')}` })
  for (const [method, p, body] of [['GET', '/'], ['GET', '/api/health'], ['POST', '/api/solve', { yaml: RBC }]]) {
    const r = await f.api(method, p, { session: 's1', body })
    assert.equal(r.status, 401, `${method} ${p}`)
  }
  assert.equal((await f.api('GET', '/api/health', { headers: basic('helix:wrong') })).status, 401)
  assert.equal((await f.api('GET', '/api/health', { headers: basic('open sesame') })).status, 401)  // no colon
  assert.equal(f.backend.started.length, 0)
  const hz = await f.api('GET', '/healthz')
  assert.equal(hz.status, 200, 'the health check needs no password')
  assert.deepEqual(hz.json, { status: 'ok' })
  const r = await f.api('GET', '/api/health', { headers: basic('anyone:open sesame') })
  assert.equal(r.status, 200)
  assert.equal(r.json.mode, 'hosted')
  assert.equal((await f.api('GET', '/', { headers: basic(':open sesame') })).status, 200)
  f.close()
})

test('loading a model starts no worker; refusals read as Helix\'s', async () => {
  const f = await makeFront()
  let r = await f.api('POST', '/api/admit', { session: 's1', body: { yaml: RBC } })
  assert.deepEqual(r.json, { admitted: true })
  r = await f.api('POST', '/api/admit', { session: 's2', body: { yaml: 'name: x\nfunction_file: fns.jl\n' } })
  assert.equal(r.json.admitted, false)
  assert.equal(r.json.id, 'HX-SITE-FUNCTION-FILE')
  assert.match(r.json.message, /`fns\.jl`/)
  // The agents layout keeps steady states under calibration:
  r = await f.api('POST', '/api/admit', { session: 's3', body: { yaml: 'name: x\nagents: {}\ncalibration:\n  steady_states:\n    ending:\n      use: old\n' } })
  assert.equal(r.json.id, 'HX-SITE-USE')
  assert.match(r.json.message, /ending steady state/)
  // `use: saved` reaches only Helix's own collection: allowed.
  r = await f.api('POST', '/api/admit', { session: 's4', body: { yaml: 'name: x\nsteady_states:\n  initial:\n    use: saved\n' } })
  assert.deepEqual(r.json, { admitted: true })
  await settle()
  assert.equal(f.backend.started.length, 0)
  f.close()
})

test('editing a model starts no worker; a precheck does', async () => {
  const f = await makeFront()
  await f.api('POST', '/api/admit', { session: 's1', body: { yaml: RBC } })
  await f.api('POST', '/api/admit', { session: 's1', body: { yaml: RBC + '\n# edited\n' } })
  await f.api('POST', '/api/admit', { session: 's1', body: { yaml: RBC + '\n# edited again\n' } })
  await settle()
  assert.equal(f.backend.started.length, 0, 'no worker while the model is written')
  await f.api('POST', '/api/precheck', { session: 's1', body: { yaml: RBC, session_id: 's1' } })
  assert.deepEqual(f.backend.started, ['s1'])
  assert.equal(f.sessions.peek('s1').entry.key, 'rbc', 'the first model loaded names the session')
  // With a worker, admit is the worker's.
  const r = await f.api('POST', '/api/admit', { session: 's1', body: { yaml: RBC } })
  assert.equal(r.json.from, 'worker')
  f.close()
})

test('a solve starts the worker and tells its host the memory the model needs', async () => {
  const f = await makeFront()
  const r = await f.api('POST', '/api/solve', { body: { yaml: CUSTOM, session_id: 'c1' } })
  assert.equal(r.status, 200)
  assert.deepEqual(f.backend.started, ['c1'])
  assert.equal(f.sessions.peek('c1').entry.kind, 'custom')
  const solve = f.backend.workers[0].requests.find(x => x.url === '/api/solve')
  assert.equal(solve.need, String(Math.round(2.8 * 1024)), 'a model without a household: the base')
  await f.api('POST', '/api/solve', { body: { yaml: BIG, session_id: 'c2' } })
  const big = Number(f.backend.workers[1].requests.find(x => x.url === '/api/solve').need)
  assert.ok(big > 6.5 * 1024 && big < 7.5 * 1024, `BIG asks for ${big} MB`)
  // Not the other routes.
  await f.api('POST', '/api/precheck', { session: 'c1', body: { yaml: CUSTOM, session_id: 'c1' } })
  assert.equal(f.backend.workers[0].requests.find(x => x.url === '/api/precheck').need, null)
  // The job's routes find the session through the job id, even without the header.
  const stop = await f.api('POST', `/api/jobs/${r.json.job_id}/stop`, { body: {} })
  assert.equal(stop.json.stopped, true)
  f.close()
})

test('the hosted refusals are applied at solve too, with no worker started', async () => {
  const f = await makeFront()
  const r = await f.api('POST', '/api/solve', { session: 'c1', body: { yaml: 'name: x\nfunction_file: a.jl\n', session_id: 'c1' } })
  assert.equal(r.status, 422)
  assert.equal(r.json.id, 'HX-SITE-FUNCTION-FILE')
  assert.equal(f.backend.started.length, 0)
  f.close()
})

test('the event stream passes through, Last-Event-ID included', async () => {
  const f = await makeFront()
  const s = await f.api('POST', '/api/solve', { session: 'e1', body: { yaml: RBC, session_id: 'e1' } })
  const r = await f.api('GET', `/api/jobs/${s.json.job_id}/events?session=e1`, { headers: { 'last-event-id': '7' } })
  assert.equal(r.status, 200)
  assert.match(r.text, /id: 1\n/)
  assert.match(r.text, /event: done/)
  assert.equal(f.backend.workers[0].lastEventId, '7')
  f.close()
})

test('results routes without a worker: expired, and no worker started', async () => {
  const f = await makeFront()
  const r = await f.api('GET', '/api/figure/options?id=nobody')
  assert.equal(r.status, 404)
  assert.equal(r.json.id, 'HX-SITE-EXPIRED')
  assert.equal(f.backend.started.length, 0)
  f.close()
})

test('the stage list: the worker\'s, then remembered for sessions without one', async () => {
  const f = await makeFront()
  let r = await f.api('GET', '/api/stages', { session: 'x' })
  assert.equal(r.status, 503)
  await f.api('POST', '/api/solve', { session: 'x', body: { yaml: RBC, session_id: 'x' } })
  await f.api('GET', '/api/stages', { session: 'x' })
  r = await f.api('GET', '/api/stages', { session: 'y' })
  assert.equal(r.json.stages[0].stage, 'model_setup')
  f.close()
})

test('the limit on new workers per visitor address', async () => {
  const f = await makeFront({ limits: { perAddressPerHour: 2 } })
  for (const id of ['a', 'b']) {
    assert.equal((await f.api('POST', '/api/solve', { session: id, body: { yaml: RBC, session_id: id } })).status, 200)
  }
  const r = await f.api('POST', '/api/solve', { session: 'c', body: { yaml: RBC, session_id: 'c' } })
  assert.equal(r.status, 503)
  assert.equal(r.json.id, 'HX-SITE-FULL')
  f.close()
})

test('the limit per address goes by X-Real-IP, the header the platform sets', async () => {
  const f = await makeFront({ limits: { perAddressPerHour: 1 } })
  const solve = (id, headers) => f.api('POST', '/api/solve', { session: id, body: { yaml: RBC, session_id: id }, headers })
  assert.equal((await solve('p1', { 'x-real-ip': '10.0.0.1', forwarded: 'for=1.1.1.1' })).status, 200)
  // The same visitor, whatever it puts in Forwarded or X-Forwarded-For:
  const r = await solve('p2', { 'x-real-ip': '10.0.0.1', forwarded: 'for=2.2.2.2', 'x-forwarded-for': '3.3.3.3' })
  assert.equal(r.json.id, 'HX-SITE-FULL')
  assert.equal((await solve('p3', { 'x-real-ip': '10.0.0.2' })).status, 200, 'another visitor')
  f.close()
})

test('a request body over the limit is refused', async () => {
  const f = await makeFront()
  const r = await f.api('POST', '/api/solve', { session: 'big', body: { yaml: 'x'.repeat(70_000), session_id: 'big' } })
  assert.equal(r.status, 413)
  assert.equal(r.json.id, 'HX-SITE-TOO-LARGE')
  assert.match(r.json.message, /64 KB/)
  f.close()
})

test('the sweep forgets idle sessions', async () => {
  const f = await makeFront()
  await f.api('POST', '/api/admit', { session: 'i1', body: { yaml: RBC } })
  f.clock.t += 3 * 3600_000
  await f.sessions.sweep()
  assert.equal(f.sessions.peek('i1'), undefined)
  f.close()
})

test('a worker that has gone is replaced for a model route', async () => {
  const f = await makeFront()
  await f.api('POST', '/api/solve', { session: 'g1', body: { yaml: RBC, session_id: 'g1' } })
  // The first worker now answers 410, as the host agent does for a session it ended.
  const w = f.backend.workers[0]
  w.server.removeAllListeners('request')
  w.server.on('request', (req, res) => { res.writeHead(410, { 'content-type': 'application/json' }); res.end('{"error":"no_worker"}') })
  const r = await f.api('POST', '/api/solve', { session: 'g1', body: { yaml: RBC, session_id: 'g1' } })
  assert.equal(r.status, 200)
  assert.equal(f.backend.started.length, 2)
  f.close()
})

test('a session gives its worker back; its next solve starts a new one', async () => {
  const f = await makeFront()
  await f.api('POST', '/api/solve', { session: 's1', body: { yaml: RBC, session_id: 's1' } })
  assert.equal(f.backend.started.length, 1)
  assert.deepEqual((await f.api('POST', '/api/release', { session: 's1', body: {} })).json, { released: true })
  assert.deepEqual(f.backend.ended, ['s1'])
  assert.deepEqual((await f.api('POST', '/api/release', { session: 's1', body: {} })).json, { released: false })
  assert.equal((await f.api('GET', '/api/download/results?id=s1', { session: 's1' })).json.id, 'HX-SITE-EXPIRED')
  await f.api('POST', '/api/solve', { session: 's1', body: { yaml: RBC, session_id: 's1' } })
  assert.equal(f.backend.started.length, 2)
  f.close()
})

test('two releases at once end the worker once', async () => {
  const f = await makeFront()
  await f.api('POST', '/api/precheck', { session: 'w1', body: { yaml: RBC, session_id: 'w1' } })
  const end = f.backend.end
  f.backend.end = async h => { await settle(100); return end(h) }     // an agent takes a moment
  const [a, b] = await Promise.all([f.api('POST', '/api/release', { session: 'w1', body: {} }),
                                    f.api('POST', '/api/release', { session: 'w1', body: {} })])
  assert.deepEqual([a.json.released, b.json.released].sort(), [false, true])
  assert.deepEqual(f.backend.ended, ['w1'])
  f.close()
})

test('the session as the site sees it: none, starting, ready', async () => {
  const f = await makeFront()
  const look = async id => (await f.api('GET', `/api/session?session=${id}`)).json
  assert.deepEqual(await look('v1'), { worker: 'none', kind: null, queued: false, place: null })
  assert.equal(f.sessions.peek('v1'), undefined, 'a look creates no session')

  let release
  f.backend.hold = new Promise(ok => (release = ok))
  const solving = f.api('POST', '/api/solve', { session: 'v1', body: { yaml: CUSTOM, session_id: 'v1' } })
  await settle()
  assert.deepEqual(await look('v1'), { worker: 'starting', kind: 'custom', queued: false, place: null })
  release()
  assert.equal((await solving).status, 200)
  assert.deepEqual(await look('v1'), { worker: 'ready', kind: 'custom', queued: false, place: null })
  const last = f.sessions.peek('v1').last
  await look('v1')
  assert.equal(f.sessions.peek('v1').last, last, 'a look is not activity')
  assert.equal((await f.api('GET', '/api/session')).status, 400)
  f.close()
})

test('no worker free: solves wait in the queue in order, with their place, and run when one is', async () => {
  const f = await makeFront()
  f.backend.full = true
  const a = f.api('POST', '/api/solve', { session: 'qa', body: { yaml: RBC, session_id: 'qa' } })
  await settle()
  const b = f.api('POST', '/api/solve', { session: 'qb', body: { yaml: RBC, session_id: 'qb' } })
  await settle()
  const look = async id => (await f.api('GET', `/api/session?session=${id}`)).json
  assert.deepEqual(await look('qa'), { worker: 'none', kind: 'tutorial', queued: true, place: 1 })
  assert.equal((await look('qb')).place, 2)
  assert.equal((await f.api('GET', '/api/health')).json.queue, 2)
  f.backend.full = false
  assert.equal((await a).status, 200)
  assert.equal((await b).status, 200)
  assert.deepEqual(f.backend.started, ['qa', 'qb'], 'in arrival order')
  assert.equal(f.queue.length, 0)
  f.close()
})

test('a host without room for the solve: it waits on the same worker, and runs once there is room', async () => {
  const f = await makeFront()
  await f.api('POST', '/api/solve', { session: 'm1', body: { yaml: RBC, session_id: 'm1' } })
  const w = f.backend.workers[0]
  w.hostFull = true
  const waiting = f.api('POST', '/api/solve', { session: 'm1', body: { yaml: RBC, session_id: 'm1' } })
  await settle()
  assert.equal(f.queue.place('m1'), 1)
  w.hostFull = false
  const r = await waiting
  assert.equal(r.status, 200)
  assert.ok(w.requests.filter(x => x.url === '/api/solve').length >= 3, 'tried, refused, tried again')
  assert.equal(f.backend.started.length, 1, 'the same worker')
  f.close()
})

test('a solve that waits too long for room on its host moves to a new worker', async () => {
  const f = await makeFront({ moveAfter: 100 })
  await f.api('POST', '/api/solve', { session: 'mv', body: { yaml: RBC, session_id: 'mv' } })
  f.backend.workers[0].hostFull = true                 // its host stays full
  const r = await f.api('POST', '/api/solve', { session: 'mv', body: { yaml: RBC, session_id: 'mv' } })
  assert.equal(r.status, 200)
  assert.deepEqual(f.backend.ended, ['mv'], 'the first worker given back')
  assert.deepEqual(f.backend.started, ['mv', 'mv'], 'a second one started')
  assert.ok(f.backend.workers[1].requests.some(x => x.url === '/api/solve'), 'the solve ran on the new worker')
  f.close()
})

test('a solve waits on its host, without moving, when no other host has room for it', async () => {
  const f = await makeFront({ moveAfter: 50, maxWait: 400 })
  await f.api('POST', '/api/solve', { session: 'nm', body: { yaml: RBC, session_id: 'nm' } })
  f.backend.workers[0].hostFull = true
  f.backend.elsewhere = false
  const r = await f.api('POST', '/api/solve', { session: 'nm', body: { yaml: RBC, session_id: 'nm' } })
  assert.equal(r.json.id, 'HX-SITE-FULL', 'it waited until the limit')
  assert.deepEqual(f.backend.started, ['nm'], 'no move, no new worker')
  f.close()
})

test('a model larger than any host could hold is refused, not queued', async () => {
  const f = await makeFront()
  f.backend.capacityBytes = 6 * 2 ** 30
  const r = await f.api('POST', '/api/solve', { session: 'cap', body: { yaml: BIG, session_id: 'cap' } })
  assert.equal(r.status, 422)
  assert.equal(r.json.id, 'HX-SITE-MODEL-LARGE')
  assert.match(r.json.message, /\(6 GB\)/)
  const admit = await f.api('POST', '/api/admit', { session: 'cap', body: { yaml: BIG } })
  assert.equal(admit.json.id, 'HX-SITE-MODEL-LARGE', 'at admit too')
  assert.equal(f.backend.started.length, 0)
  assert.equal((await f.api('POST', '/api/solve', { session: 'cap2', body: { yaml: RBC, session_id: 'cap2' } })).status, 200)
  f.close()
})

test('a request that waits too long is refused; one whose visitor leaves leaves the queue', async () => {
  const f = await makeFront({ maxWait: 150 })
  f.backend.full = true
  const r = await f.api('POST', '/api/solve', { session: 't1', body: { yaml: RBC, session_id: 't1' } })
  assert.equal(r.status, 503)
  assert.equal(r.json.id, 'HX-SITE-FULL')
  const ac = new AbortController()
  const leaving = f.api('POST', '/api/solve', { session: 't2', body: { yaml: RBC, session_id: 't2' }, signal: ac.signal })
  await settle()
  assert.equal(f.queue.place('t2'), 1)
  ac.abort()
  await leaving.catch(() => {})
  await settle()
  assert.equal(f.queue.place('t2'), null)
  f.close()
})

test('a worker per solve: the solve ends, its copy is made, the worker goes back', async () => {
  const f = await makeFront()
  const s = await f.api('POST', '/api/solve', { session: 'o1', body: { yaml: RBC, session_id: 'o1' } })
  const job = s.json.job_id
  const stream = await f.api('GET', `/api/jobs/${job}/events?session=o1`)
  assert.match(stream.text, /event: results/)
  await settle(100)
  assert.deepEqual(f.backend.ended, ['o1'], 'given back once copied')
  assert.equal(f.sessions.peek('o1').state, 'none')
  // Everything the Results tab and the Monitor ask for, from the copy.
  for (const fmt of ['json', 'csv', 'helixss']) {
    const r = await f.api('GET', `/api/download/results?id=o1&format=${fmt}`, { session: 'o1' })
    assert.equal(r.status, 200, fmt)
    assert.equal(r.text, `${fmt} of o1 (1 solves)`)
  }
  assert.equal((await f.api('GET', '/api/download/yaml?id=o1', { session: 'o1' })).text, 'yaml of o1 (1 solves)')
  let r = await f.api('GET', '/api/figure/options?id=o1', { session: 'o1' })
  assert.deepEqual(r.json.policies, ['c'])
  r = await f.api('GET', '/api/figure/ss_values?id=o1&steady_state=initial', { session: 'o1' })
  assert.equal(r.json.rows[0].name, 'K')
  r = await f.api('GET', '/api/figure/ss_distribution?id=o1&dimension=a&steady_state=initial', { session: 'o1' })
  assert.deepEqual(r.json.results[0].curves, [[0.5, 0.5]])
  // The order of the query does not matter; the key sorts it.
  r = await f.api('GET', '/api/figure/ss_distribution?steady_state=initial&y_value=c&id=o1&dimension=a', { session: 'o1' })
  assert.deepEqual(r.json.results[0].curves, [[0.2, 0.8]])
  r = await f.api('GET', '/api/figure/ss_policies?id=o1&dimension=a&y_values=c&steady_state=initial', { session: 'o1' })
  assert.equal(r.status, 400, 'a stored error answer keeps its status')
  assert.equal(r.json.error, 'a stored refusal')
  r = await f.api('GET', '/api/figure/ss_distribution?id=o1&dimension=a&steady_state=ending', { session: 'o1' })
  assert.equal(r.json.id, 'HX-SITE-EXPIRED', 'a choice the bundle does not hold')
  r = await f.api('GET', '/api/figure/dist_irfs?id=o1&dimension=a', { session: 'o1' })
  assert.equal(r.json.id, 'HX-SITE-EXPIRED', 'the distribution through time is not bundled')
  // The job's own routes (by job id: the Monitor's log link has no session).
  assert.equal((await f.api('GET', `/api/jobs/${job}/log`)).text, `log of ${job}`)
  assert.equal((await f.api('GET', `/api/jobs/${job}`)).json.status, 'done')
  assert.deepEqual((await f.api('POST', `/api/jobs/${job}/stop`)).json, { job_id: job, outcome: 'done', status: 'done' })
  r = await f.api('GET', `/api/jobs/${job}/events?session=o1`, { headers: { 'last-event-id': '1' } })
  assert.equal(r.text, 'id: 2\nevent: results\ndata: {"converged":true}\n\nid: 3\nevent: done\ndata: {}\n\n')
  r = await f.api('GET', `/api/jobs/${job}/events?session=o1&from=0`)
  assert.match(r.text, /^id: 1\n/)
  assert.equal((await f.api('GET', '/api/figure/bundle?id=o1', { session: 'o1' })).status, 404, 'the front\'s own')
  assert.equal(f.backend.started.length, 1, 'no worker started for any of these')
  // The next solve takes a new worker; the copy answers until it is replaced.
  await f.api('POST', '/api/solve', { session: 'o1', body: { yaml: RBC, session_id: 'o1' } })
  assert.equal(f.backend.started.length, 2)
  assert.deepEqual((await f.api('GET', '/api/figure/options?id=o1', { session: 'o1' })).json.policies, ['c'])
  f.close()
})

test('a figure asked for while its solve is being copied waits for that copy, not the last one', async () => {
  const f = await makeFront()
  let s = await f.api('POST', '/api/solve', { session: 'c1', body: { yaml: RBC, session_id: 'c1' } })
  await f.api('GET', `/api/jobs/${s.json.job_id}/events?session=c1`)
  await settle(100)
  const first = f.backend.workers[0].base
  assert.equal((await f.api('GET', '/api/figure/options?id=c1', { session: 'c1' })).json.worker, first)
  s = await f.api('POST', '/api/solve', { session: 'c1', body: { yaml: RBC, session_id: 'c1' } })
  const second = f.backend.workers[1]
  second.bundleDelay = 300
  await f.api('GET', `/api/jobs/${s.json.job_id}/events?session=c1`)
  assert.ok(f.sessions.peek('c1').copying, 'the copy is under way')
  const r = await f.api('GET', '/api/figure/options?id=c1', { session: 'c1' })
  assert.equal(r.json.worker, second.base)
  await settle(100)
  assert.deepEqual(f.backend.ended, ['c1', 'c1'])
  f.close()
})

test('a job that ends with no stream open: the tick copies it and gives the worker back', async () => {
  const f = await makeFront()
  f.backend.hold = null
  const s = await f.api('POST', '/api/solve', { session: 'n1', body: { yaml: RBC, session_id: 'n1' } })
  const w = f.backend.workers[0]
  w.status = 'running'
  await f.app.tick()
  await settle()
  assert.equal(f.backend.ended.length, 0, 'running: kept')
  w.status = 'done'
  await f.app.tick()
  await settle(100)
  assert.deepEqual(f.backend.ended, ['n1'])
  assert.equal((await f.api('GET', `/api/jobs/${s.json.job_id}/log`)).text, `log of ${s.json.job_id}`)
  assert.equal((await f.api('GET', '/api/download/results?id=n1&format=json', { session: 'n1' })).status, 200)
  f.close()
})

test('a precheck with no solve: the worker is held for the hold, then given back; a solve inside it uses it', async () => {
  const f = await makeFront({ hold: 60_000 })
  await f.api('POST', '/api/precheck', { session: 'p1', body: { yaml: RBC, session_id: 'p1' } })
  f.clock.t += 59_000
  await f.app.tick()
  assert.equal(f.backend.ended.length, 0, 'inside the hold')
  const s = await f.api('POST', '/api/solve', { session: 'p1', body: { yaml: RBC, session_id: 'p1' } })
  assert.equal(f.backend.started.length, 1, 'the same worker')
  await f.api('GET', `/api/jobs/${s.json.job_id}/events?session=p1`)
  await settle(100)
  assert.deepEqual(f.backend.ended, ['p1'], 'given back after its solve')
  // A precheck after: a new worker, held, then given back when the hold has run out.
  await f.api('POST', '/api/precheck', { session: 'p1', body: { yaml: RBC, session_id: 'p1' } })
  assert.equal(f.backend.started.length, 2)
  f.clock.t += 61_000
  await f.app.tick()
  await settle()
  assert.deepEqual(f.backend.ended, ['p1', 'p1'])
  assert.equal((await f.api('GET', '/api/figure/options?id=p1', { session: 'p1' })).json.dist_periods, 3,
               'the copy of the solve is still there')
  f.close()
})

test('a copy that cannot be made whole keeps the worker: too large, or no bundle', async () => {
  let f = await makeFront({ limits: { resultsPerSession: 50 } })
  let s = await f.api('POST', '/api/solve', { session: 'k1', body: { yaml: RBC, session_id: 'k1' } })
  await f.api('GET', `/api/jobs/${s.json.job_id}/events?session=k1`)
  await settle(100)
  assert.equal(f.backend.ended.length, 0)
  f.clock.t += 3_600_000
  await f.app.tick()
  assert.equal(f.backend.ended.length, 0, 'the tick does not give it back either')
  assert.equal((await f.api('GET', '/api/figure/options?id=k1', { session: 'k1' })).json.from, 'worker')
  f.close()

  f = await makeFront()
  f.backend.start = (start => async a => { const h = await start(a); h.w.bundle = false; return h })(f.backend.start)
  s = await f.api('POST', '/api/solve', { session: 'k2', body: { yaml: RBC, session_id: 'k2' } })
  await f.api('GET', `/api/jobs/${s.json.job_id}/events?session=k2`)
  await settle(100)
  assert.equal(f.backend.ended.length, 0)
  assert.equal((await f.api('GET', '/api/figure/options?id=k2', { session: 'k2' })).json.from, 'worker')
  assert.equal((await f.api('GET', '/api/download/results?id=k2&format=csv', { session: 'k2' })).status, 200)
  f.close()
})

test('with workerPerSolve off, the worker stays with its session', async () => {
  const f = await makeFront({ workerPerSolve: false })
  const s = await f.api('POST', '/api/solve', { session: 'q1', body: { yaml: RBC, session_id: 'q1' } })
  await f.api('GET', `/api/jobs/${s.json.job_id}/events?session=q1`)
  await settle(100)
  f.clock.t += 3_600_000
  await f.app.tick()
  assert.equal(f.backend.ended.length, 0)
  assert.equal((await f.api('GET', '/api/figure/options?id=q1', { session: 'q1' })).json.dist_periods, 3, 'from the copy')
  f.close()
})

test('results copies: within the size per session and in all, the oldest dropped first', async () => {
  const f = await makeFront({ limits: { resultsPerSession: 100, resultsInAll: 100 } })
  const answer = n => ({ status: 200, headers: new Headers(), buffer: Buffer.alloc(n) })
  const [a, b, c] = ['ra', 'rb', 'rc'].map(id => f.sessions.session(id))
  f.sessions.keepResults(a, { json: answer(60) }); f.clock.t += 1
  f.sessions.keepResults(b, { json: answer(60) }); f.clock.t += 1
  assert.ok(!a.results, 'the oldest went to make room')
  assert.ok(b.results)
  f.sessions.keepResults(c, { json: answer(120) })
  assert.ok(!c.results, 'above the per-session size: not kept')
  assert.equal(f.sessions.status().resultsMB, 0)
  assert.equal(f.sessions.resultsBytes, 60)
  f.close()
})

test('after a front restart, a session\'s worker is found on its host', async () => {
  const backend = fakeBackend()
  const w = await fakeWorker()
  backend.workers.push(w)
  backend.held.set('r1', { session: 'r1', w })
  const f = await makeFront({ backend })
  const r = await f.api('GET', '/api/figure/options?id=r1')
  assert.equal(r.json.id, 'r1')
  assert.equal(f.sessions.peek('r1').state, 'ready')
  assert.equal(backend.started.length, 0)
  f.close()
})

test('the estimate: every tutorial fits; too large is refused before any worker', async () => {
  const { estimateModel } = await import('../lib/estimate.mjs')
  const { readModel } = await import('../lib/model.mjs')
  const { DEFAULT_LIMITS } = await import('../lib/sessions.mjs')
  const conf = JSON.parse(readFileSync(path.join(HERE, '..', 'tutorials.json'), 'utf8'))
  for (const [key, t] of Object.entries(conf.tutorials)) {
    const e = estimateModel(readModel(readFileSync(path.join(ROOT, t.file), 'utf8')))
    assert.ok(e.gb <= DEFAULT_LIMITS.modelLimitGB, `${key}: estimate ${e.gb} GB`)
  }

  const f = await makeFront()
  let r = await f.api('POST', '/api/admit', { session: 'h1', body: { yaml: HUGE } })
  assert.equal(r.json.admitted, false)
  assert.equal(r.json.id, 'HX-SITE-MODEL-LARGE')
  assert.match(r.json.message, /about 24 GB .*\(18 GB\)/)
  r = await f.api('POST', '/api/solve', { session: 'h1', body: { yaml: HUGE, session_id: 'h1' } })
  assert.equal(r.status, 422)
  assert.equal(r.json.id, 'HX-SITE-MODEL-LARGE')
  r = await f.api('POST', '/api/precheck', { session: 'h1', body: { yaml: HUGE, session_id: 'h1' } })
  assert.equal(r.json.id, 'HX-SITE-MODEL-LARGE')
  await settle()
  assert.equal(f.backend.started.length, 0)
  f.close()
})

test('a worker lost in the middle of a solve ends the job with HX-SITE-WORKER-LOST', async () => {
  const f = await makeFront()
  const s = await f.api('POST', '/api/solve', { session: 'd1', body: { yaml: RBC, session_id: 'd1' } })
  f.backend.workers[0].dieMidStream = true
  const r = await f.api('GET', `/api/jobs/${s.json.job_id}/events?session=d1`)
  assert.match(r.text, /event: stage/)
  assert.match(r.text, /event: error\ndata: .*HX-SITE-WORKER-LOST/)
  assert.match(r.text, /event: done/)
  assert.equal(f.sessions.peek('d1').state, 'none', 'the session knows its worker has gone')
  f.close()
})

test('a solve ended by a restart of Helix servers ends the job with HX-SITE-RESTARTED, not memory', async () => {
  const f = await makeFront()
  const s = await f.api('POST', '/api/solve', { session: 'd2', body: { yaml: RBC, session_id: 'd2' } })
  f.backend.workers[0].restartMidStream = true
  const r = await f.api('GET', `/api/jobs/${s.json.job_id}/events?session=d2`)
  assert.match(r.text, /event: error\ndata: .*HX-SITE-RESTARTED/)
  assert.doesNotMatch(r.text, /HX-SITE-WORKER-LOST/)
  assert.match(r.text, /event: done/)
  assert.equal(f.sessions.peek('d2').state, 'none')
  f.close()
})

// Stop always stops (Vasudeva, 2026-12-08): a worker ended by the host closes
// its connections, the job's event stream among them.
function endsAtOnce(f) {
  f.backend.end = async h => { f.backend.ended.push(h.session); h.w.server.close(); h.w.server.closeAllConnections() }
}

test('a Stop the solve does not reach ends its worker; the visitor sees a stop', async () => {
  const f = await makeFront({ stopGrace: 300, stopPoll: 50 })
  endsAtOnce(f)
  const s = await f.api('POST', '/api/solve', { session: 'k1', body: { yaml: RBC, session_id: 'k1' } })
  const w = f.backend.workers[0]
  w.stuck = true
  w.status = 'running'
  const events = f.api('GET', `/api/jobs/${s.json.job_id}/events?session=k1`)
  await settle()
  const stop = await f.api('POST', `/api/jobs/${s.json.job_id}/stop`, { session: 'k1', body: {} })
  assert.equal(stop.json.outcome, 'stopping')
  const r = await events
  assert.match(r.text, /event: log\ndata: .*User stopped the model solve/)
  assert.match(r.text, /event: message\ndata: .*"id":"HX-RUN-STOPPED"/)
  assert.match(r.text, /event: status\ndata: \{"status":"cancelled"\}/)
  assert.match(r.text, /event: done/)
  assert.doesNotMatch(r.text, /HX-SITE-WORKER-LOST|event: error/)
  assert.deepEqual(f.backend.ended, ['k1'])
  assert.equal(f.sessions.peek('k1').state, 'none')
  // The next solve starts on a new worker.
  await f.api('POST', '/api/solve', { session: 'k1', body: { yaml: RBC, session_id: 'k1' } })
  assert.deepEqual(f.backend.started, ['k1', 'k1'])
  f.close()
})

test('a solve sent just after a Stop waits for it, then goes to a new worker', async () => {
  const f = await makeFront({ stopGrace: 300, stopPoll: 50 })
  endsAtOnce(f)
  const s = await f.api('POST', '/api/solve', { session: 'k2', body: { yaml: RBC, session_id: 'k2' } })
  const w = f.backend.workers[0]
  w.stuck = true
  w.status = 'running'
  // As the site does when a new solve replaces a running one: the Stop, then at once the solve.
  const stop = f.api('POST', `/api/jobs/${s.json.job_id}/stop`, { session: 'k2', body: {} })
  const again = await f.api('POST', '/api/solve', { session: 'k2', body: { yaml: RBC, session_id: 'k2' } })
  await stop
  assert.equal(again.status, 200)
  assert.equal(w.requests.filter(x => x.url === '/api/solve').length, 1, 'nothing queued behind the stuck solve')
  assert.equal(f.backend.workers[1].requests.filter(x => x.url === '/api/solve').length, 1)
  f.close()
})

test('a Stop the solve reaches ends no worker', async () => {
  const f = await makeFront({ stopGrace: 300, stopPoll: 50 })
  endsAtOnce(f)
  const s = await f.api('POST', '/api/solve', { session: 'k3', body: { yaml: RBC, session_id: 'k3' } })
  const w = f.backend.workers[0]
  w.status = 'running'
  w.stopsAfter = 100
  await f.api('POST', `/api/jobs/${s.json.job_id}/stop`, { session: 'k3', body: {} })
  await settle(500)
  assert.deepEqual(f.backend.ended, [])
  f.close()
})

test('a solve ended past the time limit ends with the limit\'s own message', async () => {
  const f = await makeFront()
  const s = await f.api('POST', '/api/solve', { session: 'k4', body: { yaml: RBC, session_id: 'k4' } })
  f.backend.workers[0].timeLimitMidStream = true
  const r = await f.api('GET', `/api/jobs/${s.json.job_id}/events?session=k4`)
  assert.match(r.text, /event: error\ndata: .*time limit on Helix servers \(30 minutes\).*HX-SITE-TIME-LIMIT/)
  assert.match(r.text, /event: status\ndata: \{"status":"failed"\}/)
  assert.doesNotMatch(r.text, /HX-SITE-WORKER-LOST/)
  assert.equal(f.sessions.peek('k4').state, 'none')
  f.close()
})

// ── The host agents (lib/hosts.mjs) against fake agents ─────────────────────
function fakeAgent({ spares = 0, room = 10 * 2 ** 30, full = false, draining = false, sessions = [] } = {}) {
  const a = { assigned: [], released: [], spares, room, full, draining, sessions: [...sessions] }
  a.server = http.createServer((req, res) => {
    let body = ''
    req.on('data', c => (body += c))
    req.on('end', () => {
      const json = (status, obj) => { res.writeHead(status, { 'content-type': 'application/json' }); res.end(JSON.stringify(obj)) }
      const u = new URL(req.url, 'http://a')
      if (u.pathname === '/host/status') {
        return json(200, { spares: a.spares, room_bytes: a.room, draining: a.draining,
                           workers: a.sessions.map(s => ({ session: s })) })
      }
      if (u.pathname === '/host/assign') {
        if (a.draining) return json(503, { state: 'draining' })
        if (a.full) return json(503, { state: 'full' })
        const s = JSON.parse(body).session_id
        a.assigned.push(s)
        a.sessions.push(s)
        return json(200, { state: 'ready' })
      }
      if (u.pathname === '/host/release') {
        a.released.push(JSON.parse(body).session_id)
        return json(200, { released: true })
      }
      if (/^\/host\/s\/[\w-]+\/api\/health$/.test(u.pathname)) return json(200, { status: 'ok', solver: 'ready' })
      json(404, {})
    })
  })
  return new Promise(ok => a.server.listen(0, '127.0.0.1', () => {
    a.url = `http://127.0.0.1:${a.server.address().port}`
    fronts.push(() => { a.server.close(); a.server.closeAllConnections() })
    ok(a)
  }))
}

test('hosts: a session goes to the agent with a ready spare, then the most room; a full one is passed over', async () => {
  const roomy = await fakeAgent({ room: 20 * 2 ** 30 })
  const spare = await fakeAgent({ spares: 1, room: 5 * 2 ** 30 })
  const hosts = hostAgents({ url: `${roomy.url}, ${spare.url}`, statusEvery: 0 })
  await hosts.refresh(true)
  const h1 = await hosts.start({ session: 'x1' })
  assert.equal(h1.agent, spare.url, 'the ready spare first')
  spare.spares = 0
  const h2 = await hosts.start({ session: 'x2' })
  assert.equal(h2.agent, roomy.url, 'then the most room')
  roomy.full = true
  spare.full = true
  await assert.rejects(hosts.start({ session: 'x3' }), HostsFull)
  roomy.full = false
  assert.equal((await hosts.start({ session: 'x3' })).agent, roomy.url, 'a full agent is passed over')
  await hosts.end(h1)
  assert.deepEqual(spare.released, ['x1'])
  assert.equal(hosts.target(h2).base, `${roomy.url}/host/s/x2`)
})

test('hosts: a draining agent (its copy being replaced) is not asked, even with a spare and the most room', async () => {
  const old = await fakeAgent({ spares: 1, room: 30 * 2 ** 30, draining: true })
  const fresh = await fakeAgent({ room: 5 * 2 ** 30 })
  const hosts = hostAgents({ url: `${old.url},${fresh.url}`, statusEvery: 0 })
  await hosts.refresh(true)
  assert.equal((await hosts.start({ session: 'r1' })).agent, fresh.url)
  assert.deepEqual(old.assigned, [])
  fresh.full = true
  await assert.rejects(hosts.start({ session: 'r2' }), HostsFull, 'none left but the draining one')
})

test('hosts: a solve\'s worker goes where the solve fits, before a ready spare too small for it', async () => {
  const spare = await fakeAgent({ spares: 1, room: 1 * 2 ** 30 })
  const roomy = await fakeAgent({ room: 12 * 2 ** 30 })
  const hosts = hostAgents({ url: `${spare.url},${roomy.url}`, statusEvery: 0 })
  await hosts.refresh(true)
  assert.equal((await hosts.start({ session: 'n1', needMB: 8 * 1024 })).agent, roomy.url, 'room for 8 GB')
  assert.equal((await hosts.start({ session: 'n2', needMB: 2 * 1024 })).agent, spare.url, 'small: the spare')
})

test('hosts: the sessions each agent holds are found again after a restart', async () => {
  const a = await fakeAgent({ sessions: ['old1'] })
  const b = await fakeAgent({ sessions: ['old2'] })
  const hosts = hostAgents({ url: `${a.url},${b.url}` })
  await hosts.refresh(true)
  assert.deepEqual(hosts.recover('old2'), { session: 'old2', agent: b.url })
  assert.equal(hosts.recover('never'), null)
})

test('hosts: a Railway private name stands for every copy of the service, each copy once', async () => {
  const a = await fakeAgent()
  const port = new URL(a.url).port
  const seen = []
  const hosts = hostAgents({
    url: `http://host.railway.internal:${port}`,
    resolve: async name => { seen.push(name); return [{ address: '127.0.0.1', family: 4 }] },
  })
  await hosts.refresh(true)
  assert.deepEqual(seen, ['host.railway.internal'])
  assert.equal((await hosts.start({ session: 'z1' })).agent, `http://127.0.0.1:${port}`)
  // A copy with an IPv6 and an IPv4 address: the IPv6 one only.
  const both = hostAgents({
    url: `http://host.railway.internal:${port}`,
    resolve: async () => [{ address: 'fd12::1', family: 6 }, { address: '10.0.0.1', family: 4 },
                          { address: 'fd12::2', family: 6 }, { address: '10.0.0.2', family: 4 }],
    readyTimeout: 1,
  })
  await both.refresh(true).catch(() => {})
  assert.equal(both.summary().length, 2, 'two copies, not four addresses')
})

// ── The feedback form (lib/feedback.mjs) ────────────────────────────────────

test('feedback: without a mail key there is no route, and /api/health says so', async () => {
  const f = await makeFront()
  assert.equal((await f.api('GET', '/api/health')).json.capabilities.feedback_form, false)
  assert.equal((await f.api('POST', '/api/feedback', { body: { message: 'hello' } })).status, 404)
})

test('feedback: a message is sent once, checked, with nothing of the visitor\'s choosing but the text', async () => {
  const sent = []
  const f = await makeFront({ sendFeedback: async m => { sent.push(m) } })
  assert.equal((await f.api('GET', '/api/health')).json.capabilities.feedback_form, true)
  const ok = await f.api('POST', '/api/feedback', { body: { name: ' Ada\nLovelace ', email: 'ada@example.org', message: '  A question.  ', to: 'someone@else.org' } })
  assert.equal(ok.status, 200)
  assert.deepEqual(ok.json, { sent: true })
  assert.deepEqual(sent, [{ ok: true, name: 'Ada Lovelace', email: 'ada@example.org', message: 'A question.' }])
  for (const body of [{ message: '   ' }, { message: 'x'.repeat(FEEDBACK_LIMITS.message + 1) }, { message: 'hi', email: 'not an address' },
                      { message: 'hi', email: 'a@b.org\nbcc: x@y.org' }, { message: 'hi', name: 'n'.repeat(FEEDBACK_LIMITS.name + 1) }, {}]) {
    assert.equal((await f.api('POST', '/api/feedback', { body })).status, 400, JSON.stringify(body).slice(0, 60))
  }
  assert.equal(sent.length, 1)
})

test('feedback: the limits per address and per day, and a mail service that refuses', async () => {
  let t = 0
  const sent = []
  const f = await makeFront({ sendFeedback: async m => { sent.push(m) },
                              feedbackLimiter: new FeedbackLimiter({ perAddressPerHour: 2, perDay: 3, now: () => t }) })
  const post = address => f.api('POST', '/api/feedback', { body: { message: 'hi' }, headers: { 'x-real-ip': address } })
  assert.deepEqual([(await post('1.1.1.1')).status, (await post('1.1.1.1')).status, (await post('1.1.1.1')).status], [200, 200, 429])
  assert.equal((await post('2.2.2.2')).status, 200)
  assert.equal((await post('3.3.3.3')).status, 429)          // the day's total
  t = 3601_000
  assert.equal((await post('1.1.1.1')).status, 429)          // the hour has passed, the day has not
  t = 24 * 3600_000 + 1
  assert.equal((await post('1.1.1.1')).status, 200)
  assert.equal(sent.length, 4)
  const down = await makeFront({ sendFeedback: async () => { throw new Error('the mail service answered 500') } })
  const r = await down.api('POST', '/api/feedback', { body: { message: 'hi' } })
  assert.equal(r.status, 502)
  assert.equal(r.json.error, 'The message could not be sent.')
})

test('feedback: the e-mail that goes to the mail service has a fixed recipient and sender', async () => {
  const calls = []
  const send = resendSender({ key: 're_test', fetchFn: async (url, req) => { calls.push({ url, req }); return { ok: true, status: 200 } } })
  await send({ name: 'Ada', email: 'ada@example.org', message: 'A question.' })
  await send({ name: '', email: '', message: 'No name.' })
  const [a, b] = calls.map(c => ({ url: c.url, auth: c.req.headers.authorization, ...JSON.parse(c.req.body) }))
  assert.equal(a.url, 'https://api.resend.com/emails')
  assert.equal(a.auth, 'Bearer re_test')
  assert.deepEqual([a.to, a.from, a.reply_to, a.subject], [[FEEDBACK_TO], FEEDBACK_FROM, 'ada@example.org', 'Helix feedback from Ada'])
  assert.ok(a.text.startsWith('A question.\n'))
  assert.deepEqual([b.to, b.reply_to, b.subject], [[FEEDBACK_TO], undefined, 'Helix feedback'])
  await assert.rejects(resendSender({ key: 'k', fetchFn: async () => ({ ok: false, status: 403 }) })({ name: '', email: '', message: 'x' }), /403/)
})

test('static files: a clip has its file type, and a part of it is served when a part is asked for', async () => {
  const f = await makeFront()
  mkdirSync(path.join(f.dist, 'assets'))
  writeFileSync(path.join(f.dist, 'assets', 'clip-abc.mp4'), Buffer.from('0123456789'))
  const get = async range => {
    const r = await fetch(f.base + '/assets/clip-abc.mp4', { headers: range ? { range } : {} })
    return { status: r.status, type: r.headers.get('content-type'), ranges: r.headers.get('accept-ranges'),
             part: r.headers.get('content-range'), text: await r.text() }
  }
  assert.deepEqual(await get(), { status: 200, type: 'video/mp4', ranges: 'bytes', part: null, text: '0123456789' })
  assert.deepEqual(await get('bytes=2-5'), { status: 206, type: 'video/mp4', ranges: 'bytes', part: 'bytes 2-5/10', text: '2345' })
  assert.equal((await get('bytes=7-')).text, '789')
  assert.equal((await get('bytes=-3')).text, '789')
  assert.equal((await get('bytes=4-99')).part, 'bytes 4-9/10')
  assert.equal((await get('bytes=10-')).status, 416)
  assert.equal((await get('lines=1-2')).status, 200)
  // A path that is no file gets the site's page, whole, whatever part is asked for.
  const page = await fetch(f.base + '/tutorials/x', { headers: { range: 'bytes=0-3' } })
  assert.equal(page.status, 200)
})
