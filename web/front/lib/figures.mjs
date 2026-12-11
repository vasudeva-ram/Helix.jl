// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// figures.mjs — the Results figures answered from a figure bundle, after the
// session's worker has gone.
//
// The bundle (GET /api/figure/bundle on the worker, src/server/routes/
// figures_route.jl) holds every answer the Results tab can ask the figure
// routes for. Each is keyed by its route and its query without `id`, the
// parameters sorted by name:
//   "ss_policies|dimension=b|split_by=z|steady_state=initial|y_values=c,b"
// and the key of a request is built here the same way, so the choices are
// listed once, on the worker. A request the bundle does not hold (another
// choice, an empty parameter that the site leaves out) gives null (the caller
// answers HX-SITE-EXPIRED). The distribution through time (dist_irfs) is off
// the Results tab and not bundled.

const FIGURE_ROUTES = new Set(['/api/figure/options', '/api/figure/ss_values',
                               '/api/figure/ss_distribution', '/api/figure/ss_policies',
                               '/api/figure/ss_lorenz', '/api/figure/dist_irfs'])

export const isFigureRoute = route => FIGURE_ROUTES.has(route)

/** The bundle as the worker sent it (a Buffer), read: { answers }. */
export function readBundle(buffer) {
  const b = JSON.parse(buffer.toString('utf8'))
  if (!b || typeof b.answers !== 'object' || !b.answers.options) throw new Error('not a figure bundle')
  return b
}

/** The bundle's key of a request: figures_route.jl, `_bundle_key`. */
export function bundleKey(route, q) {
  const path = route.replace(/^\/api\/figure\//, '')
  const pairs = [...q.entries()].filter(([k]) => k !== 'id')
  // Julia sorts the names by code point; so does this (not localeCompare).
  pairs.sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
  return [path, ...pairs.map(([k, v]) => `${k}=${v}`)].join('|')
}

/**
 * The answer to a figure request from the bundle, as { status, body } (body an
 * object, to be sent as JSON), or null when the bundle does not hold it.
 * `route` is the path (/api/figure/…), `q` its URLSearchParams.
 */
export function figureAnswer(bundle, route, q) {
  if (route === '/api/figure/options') return bundle.answers.options
  return bundle.answers[bundleKey(route, q)] ?? null
}
