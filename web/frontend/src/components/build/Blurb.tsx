// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// Blurb.tsx — the plain text at the top of an open section (form redesign
// 2026-11-14, §5.4): one or two sentences on what the section holds, then the
// link to its Reference page, glued to the last word with a non-breaking
// space so that it never ends up alone on a line (Vasudeva, 2026-11-14). The
// Greek-letter hint is said once, in the toolbar, not here.

import { Link } from 'react-router-dom'

export type BlurbId =
  | 'parameters'
  | 'steady-state'
  | 'solution'
  | 'agents'
  | 'markets'
  | 'exogenous'

interface BlurbCopy {
  /** Everything but the last word. */
  lead: React.ReactNode
  /** The last word, which the link is glued to. */
  last: string
  link: { to: string; label: string }
}


/** A plain sentence: the lead and the last word split at the last space. */
function plain(text: string, link: BlurbCopy['link']): BlurbCopy {
  const i = text.lastIndexOf(' ')
  return { lead: text.slice(0, i), last: text.slice(i + 1), link }
}

export const BLURBS: Record<BlurbId, BlurbCopy> = {
  'agents': plain(
    'Describe the agents of the model. For each agent, write its states, the policies it chooses, the constraints it faces, and any definitions it uses.',
    { to: '/reference/agent-blocks', label: 'Writing the agents' }),
  'markets': plain(
    'The market-clearing conditions of the model, and the variable that each one determines.',
    { to: '/reference/aggregates#markets', label: 'Markets' }),
  'exogenous': plain(
    'The exogenous variables of the model, and the paths they follow after a shock.',
    { to: '/reference/aggregates#exogenous-variables', label: 'Exogenous variables' }),
  'parameters': plain(
    'The parameters of the model. A parameter is a number, an expression of other parameters, or a keyword such as STEADY(), which asks Helix to find its value in the steady state.',
    { to: '/reference/parameters', label: 'Parameters' }),
  'steady-state': plain(
    'The steady state at which the economy starts, and the one at which it ends. Variables whose steady-state values are known are fixed. Helix searches for all the others; a guess and bounds can be given for any of them.',
    { to: '/reference/steady-state', label: 'The steady state' }),
  'solution': plain(
    'This section sets how Helix solves the transition, the horizon, and the tolerances.',
    { to: '/reference/solution', label: 'Solution settings' }),
}

export default function Blurb({ id }: { id: BlurbId }) {
  const c = BLURBS[id]
  return (
    <p className="ws-blurb">
      {c.lead}{' '}
      <span className="whitespace-nowrap">
        {c.last}{' '}
        <Link to={c.link.to} target="_blank" rel="noreferrer" className="ref">{c.link.label} →</Link>
      </span>
    </p>
  )
}
