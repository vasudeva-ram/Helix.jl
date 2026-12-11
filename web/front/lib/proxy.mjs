// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// proxy.mjs — one request passed to a worker and its answer passed back. The
// job event stream (SSE) is passed on as it arrives, with `Last-Event-ID`, so
// a reconnect resumes where it stopped (the platform cuts a long connection;
// Railway at 15 minutes). Every other answer is passed on whole.
//
// The hosting platform's own proxy can answer with an HTML page for a few
// seconds after a worker starts. A Helix server
// never answers /api with HTML, so such an answer is retried.

import { Readable } from 'node:stream'

const FORWARDED_REQUEST_HEADERS = ['content-type', 'accept', 'last-event-id']
const DROPPED_RESPONSE_HEADERS = new Set([
  'transfer-encoding', 'connection', 'content-length', 'content-encoding', 'keep-alive',
])

export const isEventStream = p => /^\/api\/jobs\/[0-9a-f]+\/events(\?|$)/.test(p)

/** target: { base, headers } from the backend; path includes the query. */
export function workerUrl(target, path) {
  return target.base.replace(/\/$/, '') + path
}

function requestHeaders(req, target) {
  const h = { ...target.headers }
  for (const k of FORWARDED_REQUEST_HEADERS) if (req.headers[k]) h[k] = req.headers[k]
  return h
}

function copyHeaders(from, res) {
  for (const [k, v] of from) if (!DROPPED_RESPONSE_HEADERS.has(k)) res.setHeader(k, v)
}

/**
 * Send `body` (a Buffer or null) to the worker. Returns the worker's answer as
 * { status, headers, buffer } for the caller to inspect and send, or, for the
 * event stream, streams it to `res` and returns null once it ends.
 */
export async function forward({ req, res, target, path, body, retries = 5, timeout = 600_000, onChunk, onStreamEnd }) {
  const url = workerUrl(target, path)
  const init = { method: req.method, headers: requestHeaders(req, target) }
  if (body && body.length && req.method !== 'GET' && req.method !== 'HEAD') init.body = body

  if (isEventStream(path)) {
    const ac = new AbortController()
    res.on('close', () => ac.abort())
    const r = await fetch(url, { ...init, signal: ac.signal })
    res.statusCode = r.status
    copyHeaders(r.headers, res)
    res.flushHeaders()
    if (!r.body) return res.end(), null
    const stream = Readable.fromWeb(r.body)
    stream.on('data', chunk => { res.write(chunk); onChunk?.(chunk) })
    await new Promise(resolve => {
      stream.on('end', resolve)
      stream.on('error', resolve)
      res.on('close', resolve)
    })
    // Before closing: the caller may add a last word (a worker lost mid-job).
    await onStreamEnd?.()
    res.end()
    return null
  }

  for (let attempt = 0; ; attempt++) {
    const r = await fetch(url, { ...init, signal: AbortSignal.timeout(timeout) })
    const buffer = Buffer.from(await r.arrayBuffer())
    const html = (r.headers.get('content-type') ?? '').includes('text/html')
    if (html && path.startsWith('/api/') && attempt < retries) {
      await new Promise(ok => setTimeout(ok, 1000 * (attempt + 1)))
      continue
    }
    return { status: r.status, headers: r.headers, buffer }
  }
}

/** Send a worker's answer (from `forward`) to the browser. */
export function relay(res, answer) {
  res.statusCode = answer.status
  copyHeaders(answer.headers, res)
  res.setHeader('content-length', answer.buffer.length)
  res.end(answer.buffer)
}

/** The answer's JSON, or null. */
export function answerJson(answer) {
  try {
    return JSON.parse(answer.buffer.toString('utf8'))
  } catch {
    return null
  }
}
