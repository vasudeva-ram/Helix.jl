// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// useServerMode.ts — what the server behind this site says about itself, read
// once from /api/health and shared by every caller; null until known, or when
// the backend cannot be reached.
//   • mode: where the solver runs — 'hosted' (our servers) or 'local' (the
//     user's own machine, `Helix.serve()`); shown, not used for rules.
//   • version: the version of Helix that solves there, shown beside the
//     wordmark so that results can be cited by version.
//   • capabilities: what a workspace may do there. Controls are greyed because
//     the server says so, not because a mode was recognised by name
//     (Docs/site_modes_and_saved_results.md §1).

import { useEffect, useState } from 'react'

export type ServerMode = 'hosted' | 'local'

export interface ServerCapabilities {
  function_files: boolean            // a model's Julia function file runs
  load_own_steady_states: boolean    // `use:` a .helixss file the user chose
  download_steady_states: boolean    // Results → a loadable .helixss file
  feedback_form?: boolean            // the feedback form is sent by the server (Helix servers only)
}

interface Health { mode: ServerMode | null; capabilities: ServerCapabilities | null; version: string | null }

let pending: Promise<Health | null> | null = null

function fetchHealth(): Promise<Health | null> {
  if (!pending) {
    pending = fetch('/api/health')
      .then(r => r.json())
      .then(d => ({
        mode: d.mode === 'local' || d.mode === 'hosted' ? (d.mode as ServerMode) : null,
        capabilities: d.capabilities && typeof d.capabilities === 'object'
          ? (d.capabilities as ServerCapabilities) : null,
        version: typeof d.helix_version === 'string' && d.helix_version ? d.helix_version : null,
      }))
      .catch(() => {
        pending = null // ask again next time: the backend may still be starting
        return null
      })
  }
  return pending
}

function useHealth(): Health | null {
  const [health, setHealth] = useState<Health | null>(null)
  useEffect(() => {
    let dead = false
    fetchHealth().then(h => { if (!dead) setHealth(h) })
    return () => { dead = true }
  }, [])
  return health
}

export function useServerMode(): ServerMode | null {
  return useHealth()?.mode ?? null
}

/** The version of Helix that the server runs (the installed package under
 *  `Helix.serve()`); null until known. */
export function useHelixVersion(): string | null {
  return useHealth()?.version ?? null
}

export function useServerCapabilities(): ServerCapabilities | null {
  return useHealth()?.capabilities ?? null
}
