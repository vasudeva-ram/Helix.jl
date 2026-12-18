// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// server.mjs — the hosted site's front. It serves the built site and passes each
// workspace session's API requests to that session's own Helix worker, which
// a host agent (web/backend/host_agent.jl) on one of the host copies provides.
//
// Usage, from the repo root (after `npm ci` in web/front and a site build):
//   node web/front/server.mjs
//
// Settings (environment variables):
//   PORT / HELIX_FRONT_PORT   where the front listens (default 8080; Railway sets PORT)
//   HELIX_FRONT_HOST          the address it listens on (default 127.0.0.1; "::" on Railway)
//   HELIX_AGENT_URL           the host agents, comma-separated (default
//                             http://127.0.0.1:2050); a `*.railway.internal` name
//                             stands for every copy of that service (lib/hosts.mjs)
//   HELIX_HOST_SECRET         the agents' shared secret, if they have one
//   HELIX_MAX_REQUEST_BYTES   largest request body (default 256 KB, as hosting.jl)
//   HELIX_FRONT_PASSWORD      when set, every request needs it (HTTP Basic, any
//                             user name): staging's address before the public site
//   HELIX_FRONT_MAX_LIVE, HELIX_FRONT_PER_HOUR, HELIX_FRONT_PER_ADDRESS_PER_HOUR
//                             limits on workers (defaults in lib/sessions.mjs)
//   HELIX_FRONT_MODEL_LIMIT_GB  the largest model estimate a worker may take
//   HELIX_FRONT_QUEUE_WAIT    seconds a request may wait in the queue (default 600)
//   HELIX_FEEDBACK_MAIL_KEY   the mail service's key (Resend); when set, the feedback
//                             form of How to contribute is sent from here (lib/feedback.mjs)
//   HELIX_FRONT_LOG_HEADERS   when set, log the forwarding headers of the first
//                             20 requests (which one holds the visitor's address)
//   HELIX_FRONT_HOLD          seconds a worker taken for a precheck waits for a
//                             solve before it is given back (default 300)
//   HELIX_FRONT_HOLD_AFTER_SOLVE  seconds a worker is kept after its solve is
//                             copied (default 0: given back at once)
//   HELIX_FRONT_WORKER_PER_SOLVE  0: keep each session's worker after its solve;
//                             default 1 (a worker per solve)

import http from 'node:http'
import { readFileSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { loadRegistry } from './lib/registry.mjs'
import { loadCatalog } from './lib/catalog.mjs'
import { Sessions } from './lib/sessions.mjs'
import { createApp } from './lib/app.mjs'
import { forward, answerJson } from './lib/proxy.mjs'
import { hostAgents } from './lib/hosts.mjs'
import { SolveQueue } from './lib/queue.mjs'
import { resendSender } from './lib/feedback.mjs'

const HERE = path.dirname(fileURLToPath(import.meta.url))
const ROOT = path.resolve(HERE, '..', '..')
const env = process.env
const int = (name, dflt) => (Number.isFinite(parseInt(env[name], 10)) ? parseInt(env[name], 10) : dflt)
const log = (...a) => console.log(new Date().toISOString().slice(11, 19), ...a)

const backend = hostAgents({ url: env.HELIX_AGENT_URL ?? 'http://127.0.0.1:2050', secret: env.HELIX_HOST_SECRET ?? '', log })
await backend.refresh(true)      // the agents, and the sessions they hold (a restart)

// The version of Helix that this deploy runs, from the package's Project.toml
// (the image of the workers is built from the same commit). /api/health gives
// it to the site, which shows it beside the wordmark.
function helixVersion() {
  try {
    const m = /^version\s*=\s*"([^"]+)"/m.exec(readFileSync(path.join(ROOT, 'Project.toml'), 'utf8'))
    return m ? m[1] : null
  } catch { return null }
}

const catalog = loadCatalog({ root: ROOT, tutorialsFile: path.join(HERE, 'tutorials.json') })

// The front's own requests to a worker.
async function call(s, method, p, body) {
  const req = { method, headers: { 'content-type': 'application/json', accept: 'application/json' } }
  const answer = await forward({ req, res: null, target: backend.target(s.handle), path: p,
                                 body: body ? Buffer.from(JSON.stringify(body)) : null, timeout: 30_000 })
  return { status: answer.status, json: answerJson(answer) }
}

const sessions = new Sessions({
  backend, catalog, call, log,
  limits: {
    ...(env.HELIX_FRONT_MAX_LIVE && { maxLive: int('HELIX_FRONT_MAX_LIVE') }),
    ...(env.HELIX_FRONT_PER_HOUR && { perHour: int('HELIX_FRONT_PER_HOUR') }),
    ...(env.HELIX_FRONT_PER_ADDRESS_PER_HOUR && { perAddressPerHour: int('HELIX_FRONT_PER_ADDRESS_PER_HOUR') }),
    ...(env.HELIX_FRONT_MODEL_LIMIT_GB && { modelLimitGB: Number(env.HELIX_FRONT_MODEL_LIMIT_GB) }),
  },
})
const queue = new SolveQueue({ maxWait: int('HELIX_FRONT_QUEUE_WAIT', 600) * 1000, log })

const app = createApp({
  sessions, backend, queue, log,
  registry: loadRegistry(path.join(ROOT, 'src', 'message_registry.toml')),
  distDir: path.join(ROOT, 'web', 'frontend', 'dist'),
  helixVersion: helixVersion(),
  maxRequestBytes: int('HELIX_MAX_REQUEST_BYTES', 256 * 1024),
  password: env.HELIX_FRONT_PASSWORD ?? '',
  logHeaders: Boolean(env.HELIX_FRONT_LOG_HEADERS),
  workerPerSolve: env.HELIX_FRONT_WORKER_PER_SOLVE !== '0',
  hold: int('HELIX_FRONT_HOLD', 300) * 1000,
  holdAfterSolve: int('HELIX_FRONT_HOLD_AFTER_SOLVE', 0) * 1000,
  // The feedback form is sent from here when the mail service's key is set.
  sendFeedback: env.HELIX_FEEDBACK_MAIL_KEY ? resendSender({ key: env.HELIX_FEEDBACK_MAIL_KEY }) : null,
})

// Ended jobs copied and their workers given back; holds that have run out.
setInterval(() => app.tick().catch(e => log(`tick: ${e.message}`)), 5_000).unref()

setInterval(() => sessions.sweep().catch(e => log(`sweep: ${e.message}`)), 30_000).unref()
// The host copies and their room, kept current for /api/health and the size
// limit; a copy that starts after the front is found here.
setInterval(() => backend.refresh().catch(e => log(`hosts: ${e.message}`)), 30_000).unref()

const port = int('PORT', int('HELIX_FRONT_PORT', 8080))
const host = env.HELIX_FRONT_HOST ?? '127.0.0.1'
http.createServer(app).listen(port, host, () => {
  log(`front on ${host}:${port}; backend ${backend.name}; ${catalog.tutorials.length} tutorials known` +
      (env.HELIX_FRONT_PASSWORD ? '; password required' : ''))
})
