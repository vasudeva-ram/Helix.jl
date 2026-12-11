// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// hosts.mjs — the host agents the front's workers come from
// (web/backend/host_agent.jl): one agent per
// host copy, each starting and ending the Helix workers of its own container.
//
// `url` is one agent or a comma-separated list. An agent whose host name ends
// in `.railway.internal` stands for every copy of that service: the name is
// resolved again every `refreshEvery` ms, and each address it returns is one
// agent. Railway's private network gives each copy an IPv6 and an IPv4 address
// (probed 2026-10-24); only the IPv6 ones are kept when there are any, so that
// no copy counts twice (the agent listens on both).
//
// A session's worker is asked first of the agents with room for its solve's
// expected memory (when the request says it), among those first of one with a
// ready spare, then of the most room (the memory the agent reports free); an
// agent that has no worker for it answers 503 and the next is asked. When none has one, `start`
// throws HostsFull: the caller queues the request. The front remembers which
// agent holds each session; after a restart, `recover` finds it again in the
// agents' own lists.

import { lookup } from 'node:dns/promises'

/** No host copy can give a session a worker now. */
export class HostsFull extends Error {
  constructor() {
    super('no host has a worker free')
  }
}

// A ready spare's memory at rest, about (a worker with Helix loaded).
const SPARE_BYTES = 2 * 2 ** 30

export function hostAgents({ url, secret = '', readyTimeout = 600, refreshEvery = 30_000, statusEvery = 3_000,
                             resolve = name => lookup(name, { all: true }), log = () => {} }) {
  const headers = secret ? { 'x-helix-secret': secret } : {}
  const configured = url.split(',').map(u => u.trim().replace(/\/$/, '')).filter(Boolean)
  const agents = new Map()          // base URL → { base, status, statusAt }
  const holders = new Map()         // session → base, from the agents' lists
  let refreshedAt = -Infinity

  async function request(base, method, path, body) {
    const r = await fetch(base + path, {
      method,
      headers: { ...headers, ...(body && { 'content-type': 'application/json' }) },
      body: body && JSON.stringify(body),
      signal: AbortSignal.timeout(30_000),
    })
    return { status: r.status, json: await r.json().catch(() => null) }
  }

  // The agents now: each configured URL, a Railway private name expanded to
  // one URL per address.
  async function refresh(force = false) {
    if (!force && Date.now() - refreshedAt < refreshEvery) return
    refreshedAt = Date.now()
    const bases = []
    for (const u of configured) {
      const parsed = new URL(u)
      if (!parsed.hostname.endsWith('.railway.internal')) { bases.push(u); continue }
      try {
        const all = await resolve(parsed.hostname)
        const v6 = all.filter(a => a.family === 6)
        for (const a of v6.length ? v6 : all) {
          const host = a.family === 6 ? `[${a.address}]` : a.address
          bases.push(`${parsed.protocol}//${host}${parsed.port ? `:${parsed.port}` : ''}`)
        }
      } catch (e) {
        log(`hosts: ${parsed.hostname} did not resolve (${e.code ?? e.message})`)
      }
    }
    for (const b of bases) if (!agents.has(b)) { agents.set(b, { base: b, status: null, statusAt: -Infinity }); log(`hosts: agent ${b}`) }
    for (const b of agents.keys()) if (!bases.includes(b)) { agents.delete(b); log(`hosts: agent ${b} gone`) }
    await Promise.all([...agents.values()].map(a => status(a, true)))
  }

  // An agent's /host/status (at most `statusEvery` old), null if it does not
  // answer. Its sessions are noted for `recover`.
  async function status(a, force = false) {
    if (!force && Date.now() - a.statusAt < statusEvery) return a.status
    a.statusAt = Date.now()
    try {
      const r = await request(a.base, 'GET', '/host/status')
      a.status = r.status === 200 ? r.json : null
    } catch {
      a.status = null
    }
    if (a.status) {
      const held = new Set((a.status.workers ?? []).map(w => w.session).filter(Boolean))
      for (const [s, b] of holders) if (b === a.base && !held.has(s)) holders.delete(s)
      for (const s of held) holders.set(s, a.base)
    }
    return a.status
  }

  // Agents in the order to ask: room for the solve first (a ready spare's own
  // memory counts toward it, since the solve takes the spare), then a ready
  // spare, then the most room.
  async function ranked(needBytes = 0) {
    await refresh()
    const list = await Promise.all([...agents.values()].map(async a => ({ a, st: await status(a) })))
    const room = st => st.room_bytes ?? 0
    const fits = st => room(st) + (st.spares > 0 ? SPARE_BYTES : 0) >= needBytes
    const rank = st => 2 * fits(st) + (st.spares > 0)
    // A draining agent (its host copy is being replaced) gives no worker.
    return list.filter(x => x.st && !x.st.draining).sort((x, y) => rank(y.st) - rank(x.st) || room(y.st) - room(x.st)).map(x => x.a)
  }

  async function waitReady(base, session) {
    const deadline = Date.now() + readyTimeout * 1000
    while (Date.now() < deadline) {
      try {
        const h = await fetch(`${base}/host/s/${session}/api/health`, { headers, signal: AbortSignal.timeout(30_000) })
        if ((await h.json().catch(() => null))?.solver === 'ready') return
      } catch {}
      await new Promise(ok => setTimeout(ok, 1000))
    }
    throw new Error(`host agent ${base}: session ${session}'s worker not ready in ${readyTimeout} s`)
  }

  return {
    name: 'hostagent',
    refresh,

    // A session's worker is started once it answers `solver: ready`: until
    // then the site says "Starting a solver" (a worker that is not a warm spare
    // takes a minute or more to boot).
    async start({ session, needMB = 0 }) {
      for (const a of await ranked(needMB * 2 ** 20)) {
        const r = await request(a.base, 'POST', '/host/assign', { session_id: session }).catch(() => null)
        a.statusAt = -Infinity                      // its spares and room have changed
        if (r?.status !== 200) continue
        holders.set(session, a.base)
        await waitReady(a.base, session)
        return { session, agent: a.base }
      }
      throw new HostsFull()
    },

    /** The session's worker on an agent, found in the agents' lists (a front restart). */
    recover(session) {
      const base = holders.get(session)
      return base && agents.has(base) ? { session, agent: base } : null
    },

    target(h) {
      return { base: `${h.agent}/host/s/${h.session}`, headers }
    },

    /** Why the worker has gone, when the answer says so; else null. */
    lostReason(answer) {
      if (answer.status !== 410) return null
      try {
        const j = JSON.parse(answer.buffer.toString('utf8'))
        return j.error === 'no_worker' ? (j.reason ?? 'no worker') : null
      } catch {
        return null
      }
    },

    async end(h, reason = 'released') {
      holders.delete(h.session)
      await request(h.agent, 'POST', '/host/release', { session_id: h.session, reason })
    },

    /**
     * The largest solve any host could take with nothing else on it (bytes,
     * from the agents' last answers), or null before any has answered.
     */
    capacity() {
      const caps = [...agents.values()].map(a => a.status?.capacity_bytes).filter(Number.isFinite)
      return caps.length ? Math.max(...caps) : null
    },

    /** Whether a host other than `agent` has room for a solve of `needBytes` now. */
    async fitsElsewhere(needBytes, agent) {
      for (const a of agents.values()) {
        if (a.base === agent) continue
        const st = await status(a)
        if (st && (st.room_bytes ?? 0) + (st.spares > 0 ? SPARE_BYTES : 0) >= needBytes) return true
      }
      return false
    },

    /** What the front reports of its hosts on /api/health. */
    summary() {
      return [...agents.values()].map(a => ({
        workers: a.status?.workers?.length ?? null,
        spares: a.status?.spares ?? null,
        room_gb: a.status?.room_bytes == null ? null : Math.round(a.status.room_bytes / 2 ** 27) / 8,
      }))
    },
  }
}
