// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// registry.mjs — the front's messages, read from Helix's own message registry
// (src/message_registry.toml), so that a refusal the front gives reads exactly
// as the same refusal from a Helix server. Rendering follows
// src/MessageRegistry.jl: `{name}` placeholders, two passes, and the headline
// (when an entry has one) in place of the title.

import { readFileSync } from 'node:fs'
import { parse } from 'smol-toml'

export function loadRegistry(path) {
  return parse(readFileSync(path, 'utf8'))
}

function interpolate(template, vals) {
  let msg = template
  for (let pass = 0; pass < 2 && msg.includes('{'); pass++) {
    msg = msg.replace(/\{(\w+)\}/g, (m, key) => (key in vals ? String(vals[key]) : m))
  }
  return msg
}

/**
 * A registry message as the JSON fields a Helix server sends (hosting.jl,
 * `refusal_response`): `id`, `title`, `message`, and `error` = the message.
 * `id` is the registry's spelling ("HX-SITE-BUSY").
 */
export function refusal(registry, id, vals = {}) {
  const entry = registry[id]
  if (!entry) throw new Error(`no registry entry ${id}`)
  const message = interpolate(entry.message, vals)
  const title = entry.headline ? interpolate(entry.headline, vals) : entry.title
  return { id, title, message, error: message }
}
