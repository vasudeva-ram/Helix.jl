// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// sessions.mjs — the visitors' sessions and their workers. A
// session is a workspace's own session id; it has at most one worker, which a
// host agent gives it:
//   - only at the first request that needs Helix (precheck, solve):
//     not when a model is loaded or edited (Vasudeva, 2026-11-06: "when they
//     hit solve, no sooner");
//   - within the limits on new workers (per visitor address and per hour, and
//     on live workers);
//   - when no host has a worker free, the request waits in the queue
//     (queue.mjs), which tries again.
// A worker per solve (Vasudeva 2026-11-06): when a solve ends, the front
// copies its job record and results and gives the worker back (app.mjs). The
// copies (`keepJob`, `keepResults`: the downloads and the figure bundle) are
// kept within a size per session and in all. A worker the front keeps
// (a copy too large) is ended by its host agent after 30 idle minutes; the
// front learns it at the session's next request (410) and, for a model route,
// starts another. The sweep forgets sessions idle for `forgetAfter`, their
// copies with them.

import { readModel, modelName } from './model.mjs'
import { estimateModel } from './estimate.mjs'
import { HostsFull } from './hosts.mjs'

/** A refusal the front gives itself: an HTTP status and a registry id. */
export class FrontRefusal extends Error {
  constructor(status, id, vals = {}) {
    super(id)
    this.status = status
    this.id = id
    this.vals = vals
  }
}

const HOUR = 3600_000

export const DEFAULT_LIMITS = {
  forgetAfter: 2 * HOUR,          // a session without a request for this long
  maxLive: 40,                    // workers held by sessions, all hosts
  // A solve takes a new worker, so these count solves. Provisional values.
  perHour: 600,                   // new workers an hour, all visitors
  perAddressPerHour: 60,          // new workers an hour, one visitor address
  modelLimitGB: 18,               // the largest estimate a worker may take
  resultsPerSession: 16 * 2 ** 20, // bytes of results copies kept for one session
  resultsInAll: 512 * 2 ** 20,    // and for all; the oldest copies go first
}

/**
 * The memory a model's solve is expected to need, in MB, from its file.
 * Throws HX-SITE-MODEL-LARGE above the limit.
 */
export function needFor(doc, limitGB) {
  const e = estimateModel(doc)
  if (e.gb > limitGB) {
    throw new FrontRefusal(422, 'HX-SITE-MODEL-LARGE', { need: `${Math.ceil(e.gb)} GB`, limit: `${limitGB} GB` })
  }
  return Math.round(e.gb * 1024)
}

export class Sessions {
  /**
   * backend: { start, recover, target, lostReason, end } (hosts.mjs)
   * catalog: from catalog.mjs
   * call(session, method, path, body) → { status, json } on the session's
   *   worker — the front's own requests (results copies)
   */
  constructor({ backend, catalog, call = null, limits = {}, now = Date.now, log = () => {} }) {
    this.backend = backend
    this.catalog = catalog
    this.call = call
    this.limits = { ...DEFAULT_LIMITS, ...limits }
    this.now = now
    this.log = log
    this.all = new Map()          // session id → session
    this.jobs = new Map()         // job id → session id
    this.started = []             // [time, address] of each new worker, last hour
    this.resultsBytes = 0         // the size of every session's results copy
  }

  session(id) {
    let s = this.all.get(id)
    if (!s) {
      s = { id, state: 'none', handle: null, entry: null, firstYaml: null, last: this.now(),
            streams: 0, inflight: 0, starting: null, copying: null,
            lastJob: null,          // the session's latest job (its solve route's answer)
            copiedJob: null,        // the latest job whose record the front holds
            resultsSeen: null,      // a job whose results event has passed, before its copy
            copiedAt: null, job: null, results: null, figures: null }
      // A session the front does not know may still have a worker: the front
      // restarted, and the hosts kept their workers.
      const h = this.backend.recover?.(id)
      if (h) {
        s.state = 'ready'
        s.handle = h
        s.recovered = true
        this.log(`session ${id}: worker found on its host after a restart`)
      }
      this.all.set(id, s)
    }
    s.last = this.now()
    return s
  }

  /** A session already known, without counting the look as activity. */
  peek(id) {
    return this.all.get(id)
  }

  /**
   * What the site shows of a session's worker (GET /api/session): its state
   * (none, starting, ready), whether it serves a tutorial or a custom model,
   * and, while a request of the session waits in the queue, its place.
   */
  describe(s, place = null) {
    return { worker: s?.state ?? 'none', kind: s?.entry?.kind ?? null, queued: place !== null, place }
  }

  hasWorker(s) {
    return s.state === 'ready'
  }

  /**
   * An admit the front answered itself: the session's first model is the one
   * loaded, remembered for the Monitor's label (tutorial or custom). No worker
   * is started: that waits for the first request that needs Helix.
   */
  noteModel(s, yaml) {
    if (s.firstYaml === null) s.firstYaml = yaml
  }

  /**
   * The session's worker, started if it has none. Throws FrontRefusal (a
   * limit, or the hosts failing), or HostsFull when no host has a worker free
   * now (the caller queues).
   */
  async worker(s, { yaml = null, address = '', needMB = 0 } = {}) {
    s.last = this.now()
    if (s.starting) await s.starting.catch(() => {})
    if (s.state === 'ready') return s.handle
    s.starting = this._start(s, yaml ?? s.firstYaml, address, needMB).finally(() => { s.starting = null })
    await s.starting
    return s.handle
  }

  async _start(s, yaml, address, needMB = 0) {
    const t = this.now()
    this.started = this.started.filter(([at]) => t - at < HOUR)
    const live = [...this.all.values()].filter(x => x.state !== 'none').length
    if (live >= this.limits.maxLive ||
        this.started.length >= this.limits.perHour ||
        this.started.filter(([, a]) => a === address).length >= this.limits.perAddressPerHour) {
      throw new FrontRefusal(503, 'HX-SITE-FULL')
    }
    s.entry = this.catalog.match(modelName(readModel(yaml ?? '')))
    s.state = 'starting'
    try {
      s.handle = await this.backend.start({ session: s.id, needMB })
    } catch (e) {
      s.state = 'none'
      if (e instanceof HostsFull) throw e
      this.log(`session ${s.id}: no worker: ${e.message}`)
      throw new FrontRefusal(503, 'HX-SITE-UNAVAILABLE')
    }
    // Counted once started, so a request waiting in the queue spends none of
    // the visitor's allowance.
    this.started.push([t, address])
    s.state = 'ready'
    this.log(`session ${s.id}: worker started (${s.entry.key}) in ${((this.now() - t) / 1000).toFixed(1)} s`)
  }

  /**
   * The session gives its worker back (the page closed, or a test is done):
   * its results go with it, and its next solve starts a new one.
   */
  async release(s, reason = 'released') {
    if (s.starting) await s.starting.catch(() => {})
    if (s.copying) await s.copying
    // Two releases at once (the page's and the front's own after a copy):
    // one ends the worker, the other waits for it and gives nothing back.
    if (s.ending) { await s.ending; return false }
    if (!this.hasWorker(s)) return false
    s.ending = this.backend.end(s.handle, reason)
      .catch(e => this.log(`session ${s.id}: end failed: ${e.message}`))
      .finally(() => { s.ending = null })
    await s.ending
    this.lost(s, 'released')
    return true
  }

  lost(s, why) {
    this.log(`session ${s.id}: worker gone (${why})`)
    s.state = 'none'
    s.handle = null
    s.resultsSeen = null
  }

  /**
   * Keep a copy of a session's results: `copy` maps a download's name (json,
   * csv, helixss, yaml) to the worker's answer ({ status, headers, buffer });
   * `figures`, the figure bundle read (figures.mjs), counted at `figureBytes`.
   * Replaces the session's earlier copy. A copy larger than the per-session
   * size is not kept (false); to stay within the size in all, the oldest
   * copies go.
   */
  keepResults(s, copy, figures = null, figureBytes = 0) {
    // The earlier copy goes first, kept or not: it no longer holds the
    // session's latest results (the worker does).
    this._dropResults(s)
    const bytes = Object.values(copy).reduce((n, a) => n + a.buffer.length, 0) + figureBytes
    if (bytes + (s.jobBytes ?? 0) > this.limits.resultsPerSession) {
      this.log(`session ${s.id}: results of ${(bytes / 2 ** 20).toFixed(1)} MB not kept (above the limit)`)
      return false
    }
    this._makeRoom(bytes)
    s.results = copy
    s.figures = figures
    s.resultsAt = this.now()
    s.resultsBytes = bytes
    this.resultsBytes += bytes
    return true
  }

  /**
   * Keep a copy of a job's record: { id, events (Buffer, the whole stream),
   * log, status (the worker's answers) }. Replaces the session's earlier
   * record. False when it is above the size per session.
   */
  keepJob(s, job) {
    this._dropJob(s)
    const bytes = job.events.length + job.log.buffer.length + job.status.buffer.length
    if (bytes + (s.resultsBytes ?? 0) > this.limits.resultsPerSession) {
      this.log(`session ${s.id}: job record of ${(bytes / 2 ** 20).toFixed(1)} MB not kept (above the limit)`)
      return false
    }
    this._makeRoom(bytes)
    s.job = { ...job, blocks: eventBlocks(job.events) }
    s.jobBytes = bytes
    s.resultsAt ??= this.now()
    this.resultsBytes += bytes
    return true
  }

  // The oldest sessions' copies go until `bytes` more fit in all.
  _makeRoom(bytes) {
    const byAge = [...this.all.values()].filter(x => x.results || x.job).sort((a, b) => a.resultsAt - b.resultsAt)
    while (this.resultsBytes + bytes > this.limits.resultsInAll && byAge.length) {
      const x = byAge.shift()
      this._dropResults(x)
      this._dropJob(x)
    }
  }

  _dropResults(s) {
    if (!s.results) return
    this.resultsBytes -= s.resultsBytes
    s.results = null
    s.figures = null
    s.resultsBytes = 0
  }

  _dropJob(s) {
    if (!s.job) return
    this.resultsBytes -= s.jobBytes
    s.job = null
    s.jobBytes = 0
  }

  noteJob(jobId, s) {
    this.jobs.set(jobId, s.id)
    s.lastJob = jobId
    s.lastJobAt = this.now()
  }

  /** Seconds since the session's job was submitted, for a feed row's `t`. */
  jobSeconds(s, jobId) {
    return s.lastJob === jobId && s.lastJobAt != null ? Math.round((this.now() - s.lastJobAt) / 100) / 10 : 0
  }

  sessionOfJob(jobId) {
    const id = this.jobs.get(jobId)
    return id ? this.all.get(id) : undefined
  }

  /** One pass of the idle rule: sessions idle for `forgetAfter` are forgotten. */
  async sweep() {
    const t = this.now()
    for (const s of [...this.all.values()]) {
      if (s.starting || s.streams > 0) continue
      if (t - s.last > this.limits.forgetAfter) this._forget(s)
    }
  }

  _forget(s) {
    this._dropResults(s)
    this._dropJob(s)
    this.all.delete(s.id)
    for (const [job, id] of this.jobs) if (id === s.id) this.jobs.delete(job)
  }

  status() {
    const counts = {}
    for (const s of this.all.values()) counts[s.state] = (counts[s.state] ?? 0) + 1
    return { sessions: this.all.size, ...counts, startedLastHour: this.started.length,
             resultsMB: Math.round(this.resultsBytes / 2 ** 20) }
  }
}

/**
 * A job's event stream (the worker's SSE text, from the start to `done`) cut
 * into its events: [{ id, text }], `text` ready to send again. Comments
 * (keepalives) are left out.
 */
export function eventBlocks(buffer) {
  const out = []
  for (const block of buffer.toString('utf8').split('\n\n')) {
    const m = /^id: (\d+)$/m.exec(block)
    if (m) out.push({ id: Number(m[1]), text: block + '\n\n' })
  }
  return out
}
