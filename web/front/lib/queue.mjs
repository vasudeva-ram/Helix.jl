// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// queue.mjs — solves waiting for room. A
// request that finds no worker free, or a host without the memory its model
// needs, waits here in arrival order, its HTTP request held open, and is tried
// again every `tryEvery` ms and whenever `kick` is called (a job ended, a worker
// was released). The requests are tried in order, one after another; one that
// still cannot run stays in its place while those behind it are tried, so a
// session waiting for its own host does not hold up a session that can go to
// another. After `maxWait` the request is refused (HX-SITE-FULL).

import { FrontRefusal } from './sessions.mjs'

export class SolveQueue {
  constructor({ tryEvery = 2_000, maxWait = 10 * 60_000, now = Date.now, log = () => {} } = {}) {
    this.tryEvery = tryEvery
    this.maxWait = maxWait
    this.now = now
    this.log = log
    this.entries = []             // { sid, attempt, since, resolve, reject }
    this.timer = null
    this.pumping = null
    this.again = false
  }

  /**
   * `attempt()` resolves to a value when the request could run, or to null when
   * there is no room yet. Tried at once; on null the request joins the queue.
   * `signal` (the visitor's connection closing) takes it out of the queue.
   */
  async run(sid, attempt, signal = null) {
    const first = await attempt()
    if (first !== null) return first
    return new Promise((resolve, reject) => {
      const e = { sid, attempt, since: this.now(), resolve, reject }
      this.entries.push(e)
      this.log(`queue: session ${sid} waits (place ${this.entries.length})`)
      signal?.addEventListener('abort', () => {
        if (!this.entries.includes(e)) return
        this._leave(e)
        this.log(`queue: session ${sid} left`)
        reject(new Error('the request was closed while it waited'))
      })
      this._schedule()
    })
  }

  /** The session's place in the queue (1 = next), or null. */
  place(sid) {
    const i = this.entries.findIndex(e => e.sid === sid)
    return i < 0 ? null : i + 1
  }

  get length() {
    return this.entries.length
  }

  /** Try the waiting requests now. */
  kick() {
    if (this.entries.length) this._pump()
  }

  _schedule() {
    if (this.timer || !this.entries.length) return
    this.timer = setTimeout(() => { this.timer = null; this._pump() }, this.tryEvery)
    this.timer.unref?.()
  }

  _pump() {
    if (this.pumping) { this.again = true; return this.pumping }
    this.pumping = (async () => {
      do {
        this.again = false
        for (const e of [...this.entries]) {
          let value = null
          try {
            value = await e.attempt()
          } catch (err) {
            this._leave(e)
            e.reject(err)
            continue
          }
          if (value !== null) {
            this._leave(e)
            this.log(`queue: session ${e.sid} runs after ${((this.now() - e.since) / 1000).toFixed(0)} s`)
            e.resolve(value)
          } else if (this.now() - e.since > this.maxWait) {
            this._leave(e)
            e.reject(new FrontRefusal(503, 'HX-SITE-FULL'))
          }
        }
      } while (this.again)
    })().finally(() => { this.pumping = null; this._schedule() })
    return this.pumping
  }

  _leave(e) {
    const i = this.entries.indexOf(e)
    if (i >= 0) this.entries.splice(i, 1)
  }
}
