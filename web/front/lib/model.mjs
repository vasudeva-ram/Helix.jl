// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// model.mjs — what the front reads from a model file: its name (which picks
// the template a session's worker is started from) and the two refusals of
// the hosted site (Helix.hosted_refusal in src/ModelParser.jl). The front has
// no Helix: it answers /api/admit with these while a session has no worker,
// and the worker checks again when the model is solved. That check decides.

import { parse } from 'yaml'

/** The parsed model file, or null when it does not parse (Helix then decides). */
export function readModel(text) {
  try {
    const doc = parse(text)
    return doc !== null && typeof doc === 'object' && !Array.isArray(doc) ? doc : null
  } catch {
    return null
  }
}

/** The model's `name:`, or null. */
export function modelName(doc) {
  return doc && typeof doc.name === 'string' ? doc.name.trim() : null
}

/**
 * `[registry id, values]` when the hosted site refuses the model, else null:
 * a function file, or a `use:` entry naming a location under either steady
 * state (`use: saved` reads only Helix's own saved steady states: allowed).
 */
export function hostedRefusal(doc) {
  if (!doc) return null
  if (doc.function_file != null) return ['HX-SITE-FUNCTION-FILE', { file: String(doc.function_file) }]
  // The agents layout keeps steady states under `calibration:`; lowering
  // (src/AgentsSchema.jl) lifts them to the top, where Helix checks.
  const ss = doc.steady_states ?? doc.calibration?.steady_states
  if (ss && typeof ss === 'object') {
    for (const label of ['initial', 'ending']) {
      const spec = ss[label]
      const use = spec && typeof spec === 'object' ? spec.use : null
      if (use != null && String(use).trim() !== 'saved') return ['HX-SITE-USE', { label }]
    }
  }
  return null
}
