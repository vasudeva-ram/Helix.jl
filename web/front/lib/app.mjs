// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// app.mjs — the front's request handler: the site's files, and /api, which goes to
// the session's worker except for what the front answers itself (health; admit
// while a session has no worker; the stage list when it has none; the session's
// state; release). A request that needs a worker when none is free, or a solve
// its host has no room for, waits in the queue (queue.mjs). Refusals use
// Helix's message registry.
//
// A worker per solve: when a job ends, the
// front copies its record (event stream, log, status) and its results (the
// downloads and the figure bundle), then gives the worker back. Figures,
// downloads and the job's routes are answered from the copy from then on. A
// worker taken for a precheck with no solve after it goes back `hold` after
// the session's last request to Helix. `tick` (every few seconds) finds jobs
// that ended with no stream open, and holds that have run out.

import { readFile, stat } from 'node:fs/promises'
import { createHash, timingSafeEqual } from 'node:crypto'
import path from 'node:path'
import { forward, relay, answerJson, isEventStream, workerUrl } from './proxy.mjs'
import { isFigureRoute, figureAnswer, readBundle } from './figures.mjs'
import { readModel, modelName, hostedRefusal } from './model.mjs'
import { refusal } from './registry.mjs'
import { FrontRefusal, needFor } from './sessions.mjs'
import { HostsFull } from './hosts.mjs'
import { readFeedback, FeedbackLimiter } from './feedback.mjs'

const SESSION_RE = /^[A-Za-z0-9_-]{1,64}$/

const CONTENT_TYPES = {
  '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8', '.json': 'application/json', '.svg': 'image/svg+xml',
  '.png': 'image/png', '.jpg': 'image/jpeg', '.ico': 'image/x-icon', '.woff2': 'font/woff2',
  '.woff': 'font/woff', '.txt': 'text/plain; charset=utf-8', '.pdf': 'application/pdf',
  '.mp4': 'video/mp4', '.webm': 'video/webm', '.ttf': 'font/ttf',
}

// The part of a file that a Range header asks for ("bytes=a-b", "bytes=a-",
// "bytes=-n"), as [first, last]; null when the header is not one such range
// (the whole file is sent), false when the range lies outside the file.
export function byteRange(header, size) {
  const m = /^bytes=(\d*)-(\d*)$/.exec(String(header ?? '').trim())
  if (!m || (m[1] === '' && m[2] === '')) return null
  let first, last
  if (m[1] === '') { const n = Number(m[2]); if (n === 0) return false; first = Math.max(0, size - n); last = size - 1 }
  else { first = Number(m[1]); last = m[2] === '' ? size - 1 : Math.min(Number(m[2]), size - 1) }
  return first > last || first >= size ? false : [first, last]
}

// Routes that carry the model: they start the session's worker if it has none,
// wait in the queue while no worker is free, and replace a worker that has
// gone. The others need the worker that holds the session's results; without
// it the results are gone (HX-SITE-EXPIRED).
const MODEL_ROUTES = new Set(['/api/admit', '/api/precheck', '/api/solve'])

function sendJson(res, status, body) {
  const b = Buffer.from(JSON.stringify(body))
  res.writeHead(status, { 'content-type': 'application/json', 'content-length': b.length })
  res.end(b)
}

// Over the limit, the rest of the body is read and dropped rather than the
// connection cut, so the browser receives the refusal instead of a network
// error; the answer then closes the connection.
function readBody(req, limit) {
  return new Promise((resolve, reject) => {
    const chunks = []
    let n = 0
    req.on('data', c => {
      n += c.length
      if (n > limit) reject(new FrontRefusal(413, 'HX-SITE-TOO-LARGE'))
      else chunks.push(c)
    })
    req.on('end', () => resolve(Buffer.concat(chunks)))
    req.on('error', reject)
  })
}

// The largest model estimate a solve may have, in GB: the front's limit, or
// what the largest host could hold with nothing else on it if that is less (a
// larger solve would wait in the queue for ever).
function modelLimit(sessions, backend) {
  const cap = backend.capacity?.() ?? null
  return Math.min(sessions.limits.modelLimitGB, cap === null ? Infinity : Math.floor(cap / 2 ** 30))
}

// The size refusal (HX-SITE-MODEL-LARGE) as `[id, values]`, or null.
function sizeRefusal(sessions, backend, doc) {
  try {
    needFor(doc, modelLimit(sessions, backend))
    return null
  } catch (e) {
    if (e instanceof FrontRefusal) return [e.id, e.vals]
    throw e
  }
}

// An event stream that ended before its job did, from a worker that no longer
// answers: the job ends with HX-SITE-WORKER-LOST instead of a lost connection.
function sseEnd(res, message) {
  res.write(`event: error\ndata: ${JSON.stringify({ message: `${message.title}\n${message.message}`, id: message.id })}\n\n`)
  res.write('event: status\ndata: {"status":"failed"}\n\n')
  res.write('event: done\ndata: {}\n\n')
}

// A solve whose worker our servers ended (a Stop it did not reach, the time
// limit it did not reach): the events a Helix server sends when the same solve
// stops at a check (src/server/jobs.jl), so that the Monitor shows it in the
// same way. The closer as a log line and a feed row; for a failure the error;
// then the status and `done`.
function sseClosed(res, { line, id, t, error = false, status }) {
  res.write(`event: log\ndata: ${JSON.stringify({ line })}\n\n`)
  res.write(`event: message\ndata: ${JSON.stringify({ class: 'progress', text: line, sub: null, id, indent: 0, level: 0, t, pre: false })}\n\n`)
  if (error) res.write(`event: error\ndata: ${JSON.stringify({ message: line, id })}\n\n`)
  res.write(`event: status\ndata: ${JSON.stringify({ status })}\n\n`)
  res.write('event: done\ndata: {}\n\n')
}

// Staging's password: HTTP Basic, any user
// name. The browser asks once and sends it again with every request to the
// site, the event stream and downloads included. Compared as hashes, so the
// time taken says nothing about the password.
function passwordGiven(req, password) {
  const m = /^Basic\s+(\S+)$/i.exec(req.headers.authorization ?? '')
  if (!m) return false
  const pair = Buffer.from(m[1], 'base64').toString('utf8')
  const given = pair.slice(pair.indexOf(':') + 1)
  const hash = s => createHash('sha256').update(s).digest()
  return pair.includes(':') && timingSafeEqual(hash(given), hash(password))
}

// The visitor's address, for the limits per address. Railway's edge sets
// X-Real-IP and X-Forwarded-For itself, replacing what a visitor sends; it
// passes `Forwarded` on as sent, so that one is never read (measured on
// staging, 2026-11-05).
function clientAddress(req) {
  const real = req.headers['x-real-ip']
  if (typeof real === 'string' && real.trim()) return real.trim()
  const fwd = req.headers['x-forwarded-for']
  return (typeof fwd === 'string' && fwd.split(',')[0].trim()) || req.socket.remoteAddress || ''
}

export function createApp({ sessions, backend, queue, registry, distDir, helixVersion = null, maxRequestBytes = 256 * 1024, password = '',
                            logHeaders = false, moveAfter = 30_000, log = () => {},
                            workerPerSolve = true, hold = 5 * 60_000, holdAfterSolve = 0,
                            stopGrace = 30_000, stopPoll = 1_000,
                            sendFeedback = null, feedbackLimiter = new FeedbackLimiter() }) {
  let stagesCache = null
  const kb = `${Math.round(maxRequestBytes / 1024)} KB`

  function sendRefusal(res, status, id, vals = {}) {
    if (id === 'HX-SITE-TOO-LARGE') vals = { limit: kb, ...vals }
    sendJson(res, status, refusal(registry, id, vals))
  }

  // A file of the built site. A video player asks for a clip in parts (a Range
  // header) and some browsers play nothing without the answer 206, so a part
  // is served when one is asked for.
  async function serveStatic(req, res, urlPath) {
    const index = path.join(distDir, 'index.html')
    let file = path.normalize(path.join(distDir, decodeURIComponent(urlPath)))
    if (!file.startsWith(path.join(distDir, path.sep)) || !(await stat(file).catch(() => null))?.isFile()) {
      file = index
    }
    const body = await readFile(file).catch(() => null)
    if (!body) return sendJson(res, 404, { error: `Not found: ${urlPath}` })
    const rel = path.relative(distDir, file)
    const headers = {
      'content-type': CONTENT_TYPES[path.extname(file).toLowerCase()] ?? 'application/octet-stream',
      // Vite's hashed assets never change under the same name; index.html does.
      'cache-control': rel.startsWith('assets' + path.sep) ? 'public, max-age=31536000, immutable' : 'no-cache',
      'accept-ranges': 'bytes',
    }
    const range = file === index ? null : byteRange(req.headers.range, body.length)
    if (range === false) {
      res.writeHead(416, { 'content-range': `bytes */${body.length}`, 'accept-ranges': 'bytes' })
      return res.end()
    }
    if (range) {
      const [first, last] = range
      res.writeHead(206, { ...headers, 'content-range': `bytes ${first}-${last}/${body.length}`, 'content-length': last - first + 1 })
      return res.end(req.method === 'HEAD' ? undefined : body.subarray(first, last + 1))
    }
    res.writeHead(200, { ...headers, 'content-length': body.length })
    res.end(req.method === 'HEAD' ? undefined : body)
  }

  // Why the session's worker has gone, or null when it has not: it no longer
  // answers its health check ('no answer'), or the backend says why.
  async function workerGone(s) {
    if (!sessions.hasWorker(s)) return 'no worker'
    try {
      const a = await forward({ req: { method: 'GET', headers: {} }, res: null, target: backend.target(s.handle),
                                path: '/api/health', body: null, retries: 0, timeout: 10_000 })
      return backend.lostReason(a) ?? (answerJson(a)?.status !== 'ok' ? 'no answer' : null)
    } catch {
      return 'no answer'
    }
  }

  // One try of a model route: the session's worker (started if it has none),
  // then the request. Null when it must wait: no worker free on any host, or
  // the host has no room for the solve's `need` (MB, sent to the host agent).
  // A worker that has gone is replaced once. A solve that has waited
  // `moveAfter` ms for room on its worker's host moves, if another host has room
  // for it now: the worker is given back and one is started where the solve
  // fits (a worker start costs less than waiting for another solve to end).
  // `wait` carries the waiting across tries.
  async function modelAttempt(s, req, p, body, { yaml, address, need, wait }) {
    for (let tries = 0; tries < 2; tries++) {
      try {
        await sessions.worker(s, { yaml, address, needMB: need ?? 0 })
      } catch (e) {
        if (e instanceof HostsFull) return null
        throw e
      }
      const t = backend.target(s.handle)
      const target = need === null ? t : { ...t, headers: { ...t.headers, 'x-helix-need-mb': String(need) } }
      let answer
      try {
        answer = await forward({ req, res: null, target, path: p, body })
      } catch (e) {
        answer = { lostReason: e.message }
      }
      const lost = answer.lostReason ?? backend.lostReason(answer)
      if (lost) { sessions.lost(s, lost); continue }
      if (answer.status === 503 && answerJson(answer)?.error === 'host_full') {
        wait.since ??= Date.now()
        if (Date.now() - wait.since < moveAfter) return null
        if (!(await backend.fitsElsewhere?.(need * 2 ** 20, s.handle.agent))) return null
        log(`session ${s.id}: no room for its solve on its host after ${Math.round((Date.now() - wait.since) / 1000)} s; moving`)
        wait.since = Date.now()
        await sessions.release(s)
        continue
      }
      return answer
    }
    if (wait.since !== null) return null               // moved, and the new host is full too: wait
    throw new FrontRefusal(503, 'HX-SITE-UNAVAILABLE')
  }

  // ── The copies ──────────────────────────────────────────────────────────
  // The downloads the site offers (results as JSON, CSV and .helixss) and the
  // model file; with them the figure bundle (figures.mjs). A failed or stopped
  // job leaves no results on the worker, so only its record is copied.
  const COPIES = { json: '/api/download/results?format=json', csv: '/api/download/results?format=csv',
                   helixss: '/api/download/results?format=helixss', yaml: '/api/download/yaml' }
  const TERMINAL = new Set(['done', 'failed', 'cancelled'])

  // A whole answer from the worker (the event stream of an ended job ends at
  // its `done`), or null.
  async function fetchWhole(target, p, timeout = 120_000) {
    try {
      const r = await fetch(workerUrl(target, p), { headers: target.headers, signal: AbortSignal.timeout(timeout) })
      return { status: r.status, headers: r.headers, buffer: Buffer.from(await r.arrayBuffer()) }
    } catch {
      return null
    }
  }

  // The copy of an ended job (`jobId`; null: the results only). True when the
  // front holds everything the session needs once its worker has gone.
  async function copyJob(s, jobId) {
    if (!sessions.hasWorker(s)) return false
    const target = backend.target(s.handle)
    const id = encodeURIComponent(s.id)
    const t0 = Date.now()
    let complete = true
    // Every part at once (each is its own request to the worker); the time
    // each took goes in the log line.
    const took = {}
    const timed = (name, p, timeout) => fetchWhole(target, p, timeout)
      .then(a => { took[name] = Date.now() - t0; return a })
    const parts = Object.entries(COPIES).map(([name, p]) => timed(name, `${p}${p.includes('?') ? '&' : '?'}id=${id}`))
    const bundleP = timed('bundle', `/api/figure/bundle?id=${id}`, 300_000)
    const jobP = jobId ? Promise.all([timed('events', `/api/jobs/${jobId}/events?from=0`),
                                      timed('log', `/api/jobs/${jobId}/log`),
                                      timed('status', `/api/jobs/${jobId}`)]) : null
    const answers = await Promise.all(parts)
    const copy = {}
    Object.keys(COPIES).forEach((name, i) => { if (answers[i]?.status === 200) copy[name] = answers[i] })
    const b = await bundleP
    let note = 'no results'
    if (copy.json) {
      let figures = null
      try { if (b?.status === 200) figures = readBundle(b.buffer) } catch {}
      if (!figures) {
        log(`session ${s.id}: no figure bundle (${b ? `${b.status} ${b.buffer.toString('utf8').slice(0, 200)}` : 'no answer'})`)
        complete = false
      }
      if (!sessions.keepResults(s, copy, figures, figures ? b.buffer.length : 0)) complete = false
      note = `results ${(s.resultsBytes / 2 ** 20).toFixed(2)} MB`
    }
    if (jobId) {
      const [events, logA, status] = await jobP
      if (![events, logA, status].every(a => a?.status === 200) ||
          !sessions.keepJob(s, { id: jobId, events: events.buffer, log: logA, status })) complete = false
      else note += `, job record ${(s.jobBytes / 2 ** 20).toFixed(2)} MB`
      s.copiedJob = jobId
    }
    note += ` (ms: ${Object.entries(took).map(([k, v]) => `${k} ${v}`).join(', ')})`
    s.copiedAt = sessions.now()
    s.resultsSeen = null
    log(`session ${s.id}: copied${jobId ? ` job ${jobId}` : ''} in ${((Date.now() - t0) / 1000).toFixed(1)} s: ${note}` +
        (complete ? '' : '; INCOMPLETE, the worker is kept'))
    return complete
  }

  function startCopy(s, jobId) {
    if (s.copying) return s.copying
    s.copying = copyJob(s, jobId)
      .catch(e => { log(`session ${s.id}: copy failed: ${e.message}`); return false })
      .then(complete => { s.copyComplete = complete })
      .finally(() => { s.copying = null })
    s.copying.then(() => maybeRelease(s, 'its solve is copied'))
    return s.copying
  }

  // Give the session's worker back if nothing needs it any more: no
  // request to it under way, no ended job left to copy, the copy complete, and
  // its hold run out: `holdAfterSolve` after the copy of a solve that was the
  // last thing it did, else `hold` after the session's last request to Helix.
  async function maybeRelease(s, why) {
    if (!workerPerSolve || !sessions.hasWorker(s) || s.starting || s.copying || s.inflight > 0 || s.releasing) return false
    if (s.lastJob && s.copiedJob !== s.lastJob) return false
    if (s.copyComplete === false) return false
    const t = sessions.now()
    const solvedLast = s.lastJob !== null && s.copiedAt !== null && s.copiedAt >= (s.lastModelAt ?? 0)
    const left = solvedLast ? holdAfterSolve - (t - s.copiedAt) : hold - (t - (s.lastModelAt ?? s.last))
    if (left > 0) return false
    s.releasing = true
    try {
      const released = await sessions.release(s)
      if (released) {
        log(`session ${s.id}: worker given back (${solvedLast ? 'its solve is copied' : `no solve within the hold; ${why}`})`)
        queue.kick()
      }
      return released
    } finally {
      s.releasing = false
    }
  }

  // Stop always stops (Vasudeva, 2026-12-08). A solve stops at its next check;
  // one inside a long call (a compile, a symbolic solve) reaches none. If the
  // job has not ended `stopGrace` after its Stop, its worker is ended: the
  // solve's open stream closes as a stop (`sseClosed`), and the session's next
  // solve starts on a new worker. Resolves when the job has ended either way.
  async function forceStop(s, jobId) {
    for (let i = 0; i < Math.ceil(stopGrace / stopPoll); i++) {
      await new Promise(ok => setTimeout(ok, stopPoll))
      if (!sessions.hasWorker(s)) return
      const a = await fetchWhole(backend.target(s.handle), `/api/jobs/${jobId}`, 10_000)
      if (a?.status !== 200 || TERMINAL.has(answerJson(a)?.status)) return
    }
    if (!sessions.hasWorker(s)) return
    s.forcedStop = jobId
    log(`session ${s.id}: job ${jobId} still running ${Math.round(stopGrace / 1000)} s after its Stop; its worker is ended`)
    if (await sessions.release(s, 'stopped: the solve did not stop after Stop')) queue.kick()
  }

  // Every few seconds: jobs that ended while no stream was open (the page
  // closed, a stream dropped), copied and their workers given back; holds
  // that have run out; a worker found after a front restart, its results
  // copied before it goes.
  let ticking = false
  async function tick() {
    if (ticking) return
    ticking = true
    try {
      for (const s of [...sessions.all.values()]) {
        if (!sessions.hasWorker(s) || s.starting || s.copying || s.inflight > 0 || s.streams > 0) continue
        if (s.lastJob && s.copiedJob !== s.lastJob) {
          const a = await fetchWhole(backend.target(s.handle), `/api/jobs/${s.lastJob}`, 10_000)
          if (a?.status === 404) {                 // the worker does not know it: nothing to copy but results
            s.copiedJob = s.lastJob
            startCopy(s, null)
          } else if (a?.status === 200 && TERMINAL.has(answerJson(a)?.status)) {
            startCopy(s, s.lastJob)
          }
        } else if (s.recovered && !s.recoveryCopied) {
          s.recoveryCopied = true
          startCopy(s, null)
        } else {
          await maybeRelease(s, 'idle')
        }
      }
    } finally {
      ticking = false
    }
  }

  // A request answered from the session's copy; false if the copy does not
  // hold it. The job's routes by job id; the results (figures, downloads) when
  // the copy holds the session's latest: not between an ended job's results
  // event and its copy, while the worker holds newer ones.
  function fromCopy(s, req, res, p) {
    const u = new URL(p, 'http://front')
    const route = u.pathname
    const job = route.match(/^\/api\/jobs\/([0-9a-f]+)(?:\/(log|events|stop))?$/)
    if (job) {
      if (s.job?.id !== job[1]) return false
      const kind = job[2] ?? 'status'
      if (kind === 'status') relay(res, s.job.status)
      else if (kind === 'log') relay(res, s.job.log)
      else if (kind === 'stop') {
        const st = answerJson(s.job.status)?.status ?? 'done'
        sendJson(res, 200, { job_id: job[1], outcome: st, status: st })
      } else {
        // As the worker replays: from `?from=N`, else Last-Event-ID, clamped.
        const raw = u.searchParams.has('from') ? u.searchParams.get('from') : (req.headers['last-event-id'] ?? '0')
        const n = s.job.blocks.length
        const after = Math.min(Math.max(Number.isFinite(parseInt(raw, 10)) ? parseInt(raw, 10) : 0, 0), n)
        const text = Buffer.from(s.job.blocks.slice(after).map(b => b.text).join(''))
        res.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-cache',
                             'content-length': text.length })
        res.end(text)
      }
      return true
    }
    if (sessions.hasWorker(s) && s.resultsSeen && s.resultsSeen !== s.copiedJob) return false
    if (isFigureRoute(route)) {
      const a = s.figures && figureAnswer(s.figures, route, u.searchParams)
      if (!a) return false
      sendJson(res, a.status, a.body)
      return true
    }
    const name = route === '/api/download/yaml' ? 'yaml'
               : route === '/api/download/results' ? (u.searchParams.get('format') ?? 'json') : null
    const a = name && s.results?.[name]
    if (!a) return false
    relay(res, a)
    return true
  }

  // One request to the session's worker, counted while it is under way (a
  // worker is not given back under a request). A model route goes through the
  // queue (`modelAttempt`); a visitor who leaves while it waits leaves the
  // queue. Other routes are answered from the copy when it holds them.
  async function viaWorker(s, req, res, p, body, opts = {}) {
    const route = p.split('?')[0]
    const model = MODEL_ROUTES.has(route)
    s.inflight++
    if (model) s.lastModelAt = sessions.now()
    try {
      return await toWorker(s, req, res, p, body, opts)
    } finally {
      s.inflight--
      if (model) s.lastModelAt = sessions.now()
      if (s.inflight === 0) maybeRelease(s, 'its solve is copied').catch(() => {})
    }
  }

  async function toWorker(s, req, res, p, body, { yaml, address, onAnswer, need = null } = {}) {
    const route = p.split('?')[0]
    if (MODEL_ROUTES.has(route)) {
      const gone = new AbortController()
      res.on('close', () => { if (!res.writableEnded) gone.abort() })
      const wait = { since: null }
      const answer = await queue.run(s.id, () => modelAttempt(s, req, p, body, { yaml, address, need, wait }), gone.signal)
      onAnswer?.(answerJson(answer))
      return relay(res, answer)
    }
    if (s.copying) await s.copying
    if (fromCopy(s, req, res, p)) return
    if (!sessions.hasWorker(s)) return sendRefusal(res, 404, 'HX-SITE-EXPIRED')
    const stream = isEventStream(p)
    const jobId = stream ? p.match(/^\/api\/jobs\/([0-9a-f]+)\//)[1] : null
    if (stream) s.streams++
    let answer
    const seen = { done: false, tail: '' }
    try {
      answer = await forward({ req, res, target: backend.target(s.handle), path: p, body,
                               onChunk: chunk => {
                                 s.last = sessions.now()
                                 // Did the job's results pass, did it end? (An event's
                                 // name may straddle two chunks.)
                                 const text = seen.tail + (chunk?.toString?.('utf8') ?? '')
                                 if (text.includes('event: results')) s.resultsSeen = jobId
                                 if (!seen.done && text.includes('event: done')) {
                                   seen.done = true
                                   queue.kick()
                                   // A release waits for the copy (sessions.release), so the
                                   // results survive a page closed just after its solve.
                                   if (s.copiedJob !== jobId) startCopy(s, jobId)
                                 }
                                 seen.tail = text.slice(-16)
                               },
                               onStreamEnd: async () => {
                                 if (seen.done || res.writableEnded || res.destroyed) return
                                 const t = sessions.jobSeconds(s, jobId)
                                 // Our servers ended it after a Stop it did not reach (`forceStop`).
                                 if (s.forcedStop === jobId) {
                                   return sseClosed(res, { line: refusal(registry, 'HX-RUN-STOPPED').message,
                                                           id: 'HX-RUN-STOPPED', t, status: 'cancelled' })
                                 }
                                 const why = await workerGone(s)
                                 if (why) {
                                   sessions.lost(s, `stopped during a solve: ${why}`)
                                   // The host agent ended it past the time limit
                                   // (host_agent.jl): as the limit's own stop.
                                   if (why.startsWith('time limit')) {
                                     const limit = why.slice('time limit:'.length).trim()
                                     return sseClosed(res, { line: refusal(registry, 'HX-SITE-TIME-LIMIT', { limit }).message,
                                                             id: 'HX-SITE-TIME-LIMIT', t, error: true, status: 'failed' })
                                   }
                                   // The host agent ended it at the end of a drain
                                   // (host_agent.jl): a restart, not memory.
                                   sseEnd(res, refusal(registry, why.startsWith('restart') ? 'HX-SITE-RESTARTED'
                                                                                            : 'HX-SITE-WORKER-LOST'))
                                 }
                               } })
    } catch (e) {
      if (stream) return
      answer = { lostReason: e.message }
    } finally {
      if (stream) { s.streams--; s.last = sessions.now() }
    }
    if (answer === null) return                       // the event stream, already sent
    const lost = answer.lostReason ?? backend.lostReason(answer)
    if (lost) {
      sessions.lost(s, lost)
      return fromCopy(s, req, res, p) || sendRefusal(res, 404, 'HX-SITE-EXPIRED')
    }
    onAnswer?.(answerJson(answer))
    return relay(res, answer)
  }

  async function handleApi(req, res, url) {
    const p = url.pathname + url.search
    const route = url.pathname
    const address = clientAddress(req)

    if (req.method === 'GET' && route === '/api/health') {
      // The same capabilities a Helix server states (web/backend/server.jl),
      // for our servers: no function files, no user's own saved steady states,
      // downloads of a loadable one allowed.
      return sendJson(res, 200, {
        status: 'ok', mode: 'hosted', solver: 'ready', backend: backend.name, front: sessions.status(),
        // The version of Helix of this deploy (Project.toml), shown beside the
        // wordmark as on a user's own computer; null when the file is not there.
        helix_version: helixVersion,
        queue: queue.length, hosts: backend.summary?.() ?? null,
        // `feedback_form`: the form of How to contribute is sent from here
        // (lib/feedback.mjs); without it the page opens the e-mail program.
        capabilities: { function_files: false, load_own_steady_states: false, download_steady_states: true,
                        feedback_form: Boolean(sendFeedback) },
      })
    }

    // The session's worker as the site shows it (starting, resuming, …). A
    // look, not activity: it neither creates a session nor keeps one awake.
    if (req.method === 'GET' && route === '/api/session') {
      const sid = url.searchParams.get('session')
      if (typeof sid !== 'string' || !SESSION_RE.test(sid)) return sendJson(res, 400, { error: 'Missing session.' })
      return sendJson(res, 200, sessions.describe(sessions.peek(sid), queue.place(sid)))
    }

    const body = req.method === 'POST' ? await readBody(req, maxRequestBytes) : null
    const json = body?.length && (req.headers['content-type'] ?? '').startsWith('application/json')
      ? (() => { try { return JSON.parse(body.toString('utf8')) } catch { return null } })()
      : null

    // The feedback form (lib/feedback.mjs). The log line holds neither the
    // message nor who wrote it.
    if (req.method === 'POST' && route === '/api/feedback') {
      if (!sendFeedback) return sendJson(res, 404, { error: `Not found: ${route}` })
      const f = readFeedback(json)
      if (!f.ok) return sendJson(res, 400, { error: f.error })
      if (!feedbackLimiter.take(address)) {
        log('feedback: refused, too many messages')
        return sendJson(res, 429, { error: 'Too many messages were sent in a short time.' })
      }
      try {
        await sendFeedback(f)
        log('feedback: one message sent')
        return sendJson(res, 200, { sent: true })
      } catch (e) {
        log(`feedback: not sent (${e.message})`)
        return sendJson(res, 502, { error: 'The message could not be sent.' })
      }
    }

    const jobMatch = route.match(/^\/api\/jobs\/([0-9a-f]+)(\/.*)?$/)
    const sid = [req.headers['x-helix-session'], url.searchParams.get('session'),
                 url.searchParams.get('id'), json?.session_id]
      .find(x => typeof x === 'string' && SESSION_RE.test(x))
    const s = sid ? sessions.session(sid)
            : jobMatch ? sessions.sessionOfJob(jobMatch[1])
            : undefined

    if (req.method === 'GET' && route === '/api/stages') {
      if (s && s.state === 'ready') {
        return viaWorker(s, req, res, p, null, { onAnswer: j => { if (j?.stages) stagesCache = j } })
      }
      return stagesCache ? sendJson(res, 200, stagesCache) : sendJson(res, 503, { error: 'stages not known yet' })
    }

    if (req.method === 'POST' && route === '/api/admit') {
      const yaml = json?.yaml
      if (typeof yaml !== 'string') return sendJson(res, 400, { error: 'Missing field: yaml' })
      const doc = readModel(yaml)
      const large = sizeRefusal(sessions, backend, doc)
      if (large) {
        if (s) sessions.noteModel(s, yaml)
        return sendJson(res, 200, { admitted: false, ...refusal(registry, large[0], large[1]) })
      }
      if (s && sessions.hasWorker(s)) return viaWorker(s, req, res, p, body, { yaml, address })
      const r = hostedRefusal(doc)
      if (s) sessions.noteModel(s, yaml)
      return sendJson(res, 200, r ? { admitted: false, ...refusal(registry, r[0], r[1]) } : { admitted: true })
    }

    if (!s) return sendJson(res, 400, { error: 'Missing session: send X-Helix-Session.' })

    // A Stop: forwarded; if the job is stopping (running), watched until it
    // ends, and its worker ended if it does not (`forceStop`). Set before the
    // answer, so that a solve sent just after the Stop (the site stops the job
    // it leaves) waits for it and does not queue behind a stuck one.
    if (req.method === 'POST' && jobMatch?.[2] === '/stop') {
      const jobId = jobMatch[1]
      let outcome = null
      const answered = viaWorker(s, req, res, p, body, { onAnswer: j => { outcome = j?.outcome ?? null } })
      const stopping = answered.then(() => (outcome === 'stopping' ? forceStop(s, jobId) : null)).catch(() => {})
        .finally(() => { if (s.stopping === stopping) s.stopping = null })
      s.stopping = stopping
      return answered
    }

    if (req.method === 'POST' && route === '/api/solve') {
      if (s.stopping) await s.stopping
      const yaml = typeof json?.yaml === 'string' ? json.yaml : null
      const doc = readModel(yaml ?? '')
      const r = hostedRefusal(doc)
      if (r) return sendJson(res, 422, refusal(registry, r[0], r[1]))
      const need = needFor(doc, modelLimit(sessions, backend))       // HX-SITE-MODEL-LARGE
      return viaWorker(s, req, res, p, body, {
        yaml, address, need, onAnswer: j => { if (j?.job_id) sessions.noteJob(j.job_id, s) },
      })
    }

    // The session gives its worker back. Not yet sent by the site; the
    // end-to-end checker (test/e2e.mjs) sends it after each model.
    if (req.method === 'POST' && route === '/api/release') {
      const released = await sessions.release(s)
      if (released) queue.kick()
      return sendJson(res, 200, { released })
    }

    if (req.method === 'POST' && route === '/api/precheck') {
      const yaml = typeof json?.yaml === 'string' ? json.yaml : null
      if (yaml !== null) needFor(readModel(yaml), modelLimit(sessions, backend))   // HX-SITE-MODEL-LARGE
      return viaWorker(s, req, res, p, body, { yaml, address })
    }

    if (route === '/api/figure/bundle') return sendJson(res, 404, { error: `Not found: ${route}` })   // the front's own
    if (jobMatch || route.startsWith('/api/figure/') || route.startsWith('/api/download/')) {
      return viaWorker(s, req, res, p, body)
    }

    return sendJson(res, 404, { error: `Not found: ${route}` })
  }

  // Which header the platform's edge gives the
  // visitor's address in. With `logHeaders`, the first 20 requests' forwarding
  // headers are logged.
  let headersLogged = 0
  const FORWARDING = /forward|real-ip|client-ip|envoy|true-client|^via$/i

  async function handle(req, res) {
    const url = new URL(req.url, 'http://front')
    if (logHeaders && headersLogged < 20) {
      headersLogged++
      const h = Object.entries(req.headers).filter(([k]) => FORWARDING.test(k))
      log(`headers of ${req.method} ${url.pathname}: ${JSON.stringify(Object.fromEntries(h))} socket ${req.socket.remoteAddress}`)
    }
    // Railway's health check at each deploy: the
    // front answers. Outside the staging password, and it says nothing else.
    if (req.method === 'GET' && url.pathname === '/healthz') return sendJson(res, 200, { status: 'ok' })
    if (password && !passwordGiven(req, password)) {
      res.writeHead(401, { 'www-authenticate': 'Basic realm="Helix preview", charset="UTF-8"',
                           'content-type': 'text/plain; charset=utf-8' })
      return res.end('This site needs a password.\n')
    }
    try {
      if (url.pathname.startsWith('/api/')) return await handleApi(req, res, url)
      if (req.method !== 'GET' && req.method !== 'HEAD') return sendJson(res, 405, { error: 'Method not allowed' })
      return await serveStatic(req, res, url.pathname)
    } catch (e) {
      if (e instanceof FrontRefusal) {
        if (e.status === 413) res.setHeader('connection', 'close')
        return res.headersSent ? res.end() : sendRefusal(res, e.status, e.id, e.vals)
      }
      log(`request ${req.method} ${url.pathname}: ${e.stack ?? e}`)
      if (!res.headersSent) sendJson(res, 500, { error: 'Internal error in the front' })
      else res.end()
    }
  }

  handle.tick = tick
  return handle
}
