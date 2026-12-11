// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// StateTracker.tsx — what Helix needs for a state, at the side of the open
// state (Vasudeva's review of 2026-11-26 to 11-28; mockup
// Docs/lookfeel/mockups/states-tracker.html). Three pieces — the state vector,
// the transition, the equilibrium distribution — each with one status:
//
//   ○ required             (oxblood)  required, and not yet provided
//   ✓ required             (ink)      required, and provided
//   ✓ Calculated by Helix  (grey)     Helix obtains it
//   – not needed           (grey)     a state with no grid
//   ✕ not valid / not determined (oxblood)
//
// The text under the list (on hover, focus or tap) is the GENERAL requirement
// for the piece, the same for every choice of grid or process; a second
// sentence is added only when a condition of the model applies. What a grid or
// a process does is said in the note of that choice, not here. No sentence
// addresses the reader as "you" (Vasudeva, 2026-11-27).

import { useState } from 'react'
import type { HetBlock, HetState } from '../../types/model'
import { analyzeTransitionMatrix, transitionKind } from '../../lib/hetValidation'
import type { SymbolContext } from '../../lib/hetValidation'

type Mark = 'given' | 'req' | 'helix' | 'none' | 'bad'
interface Item { mark: Mark; status: string; tip: string }

// Vasudeva's words (2026-11-27): sv, trEndog, dist. The others are drafts
// (REVIEW.md §35).
const TIP = {
  sv: 'Provide the vector of states that the agent can occupy, directly or via a function.',
  trEndog: 'Helix generates the transition using the lottery method (Young, 2010).',
  trExog: 'Provide the transition matrix between the states, directly or via a function.',
  dist: 'Helix computes the distribution based on all the transitions together.',
  leaky: 'When the transition is leaky, the Entry section must also say where new agents enter.',
  identity: 'When the transition is the identity matrix, no agent moves along this state, so the share of agents at each point must be provided.',
  invalid: 'The matrix that is given is not a valid transition matrix. The note under the matrix says why.',
  mustIdentity: 'When the endogenous states of the agent have no grid, the transition of every exogenous state must be the identity matrix. The message under the table says more.',
  notDetermined: 'This requires at least one exogenous state whose transition is not the identity matrix. The message under the table says more.',
  noGridSv: 'A state with no grid has no state vector. Helix solves for its value with the aggregate equations.',
  noGridTr: 'A state with no grid has no transition.',
  noGridDist: 'A state with no grid has no distribution of its own.',
}
const MARK: Record<Mark, string> = { given: '✓', req: '○', helix: '✓', none: '–', bad: '✕' }
const STATUS: Record<Mark, string> = {
  given: 'required', req: 'required', helix: 'Calculated by Helix', none: 'not needed', bad: 'not valid',
}
const NAMES = ['State vector', 'Transition', 'Equilibrium distribution']

const has = (v: unknown) => v != null && String(v).trim() !== ''

export function trackerItems(s: HetState, block: HetBlock, ctx: SymbolContext): Item[] {
  const T = (mark: Mark, ...tips: string[]): Item => ({ mark, status: STATUS[mark], tip: tips.join(' ') })
  const endo = block.state_spec.filter(x => x.type === 'endogenous')
  const exo = block.state_spec.filter(x => x.type === 'exogenous')
  const gridded = endo.filter(x => x.spec !== 'gridless')
  const kinds = exo.map(x => transitionKind(x, block, ctx))

  if (s.type === 'endogenous') {
    if (s.spec === 'gridless') return [T('none', TIP.noGridSv), T('none', TIP.noGridTr), T('none', TIP.noGridDist)]
    const sv = s.spec === 'manual_entry'
      ? (s.grids ?? []).some(v => v.value.trim())
      : has(s.n) && has(s.grid_min) && has(s.grid_max)
    const unmoved = gridded.length > 0 && kinds.every(k => k === 'identity')
    return [
      T(sv ? 'given' : 'req', TIP.sv),
      T('helix', TIP.trEndog),
      unmoved ? { ...T('bad', TIP.dist, TIP.notDetermined), status: 'not determined' } : T('helix', TIP.dist),
    ]
  }

  // An exogenous state.
  let sv: Item, tr: Item, d: Item = T('helix', TIP.dist)
  if (s.spec === 'rouwenhorst_discretization') {
    const ok = has(s.n) && has(s.rho) && has(s.sigma)
    sv = T(ok ? 'given' : 'req', TIP.sv)
    tr = T(ok ? 'given' : 'req', TIP.trExog)
  } else if (s.spec === 'process_fn') {
    // A function returns the whole state; Helix checks it when it calls it.
    const ok = has(s.process_call)
    sv = T(ok ? 'given' : 'req', TIP.sv)
    tr = T(ok ? 'given' : 'req', TIP.trExog)
  } else {
    sv = T((s.grids ?? []).some(v => v.value.trim()) ? 'given' : 'req', TIP.sv)
    const m = analyzeTransitionMatrix(s.transition_matrix, block, ctx)
    const e = block.entry
    const entryGiven = !!(e && (e.joint.trim() || e.by_state[s.id]?.trim()))
    if (m.kind === 'empty') tr = T('req', TIP.trExog)
    else if (m.kind === 'malformed' || (m.kind === 'numeric' && m.regime === 'invalid')) tr = T('bad', TIP.trExog, TIP.invalid)
    else if (m.kind === 'numeric' && m.regime === 'leaky') tr = T(entryGiven ? 'given' : 'req', TIP.trExog, TIP.leaky)
    else tr = T('given', TIP.trExog)
    if (m.kind === 'numeric' && m.identity) d = T(has(s.equilibrium_distribution) ? 'given' : 'req', TIP.dist, TIP.identity)
    // A matrix returned by a function is known only when the model is built:
    // a given distribution is checked there.
    if (m.kind === 'function') {
      d = has(s.equilibrium_distribution)
        ? { ...T('given', TIP.dist, TIP.identity), status: 'provided' }
        : T('helix', TIP.dist, TIP.identity)
    }
  }
  const gridlessAgent = endo.length > 0 && gridded.length === 0
  if (gridlessAgent && transitionKind(s, block, ctx) === 'moves') tr = T('bad', TIP.trExog, TIP.mustIdentity)
  return [sv, tr, d]
}

export default function StateTracker({ state, block, ctx }: {
  state: HetState
  block: HetBlock
  ctx: SymbolContext
}) {
  const items = trackerItems(state, block, ctx)
  const [shown, setShown] = useState<number | null>(null)
  return (
    <aside className="st-trk" aria-label={`What Helix needs for ${state.state || 'this state'}`}>
      <div className="st-trk-h">Helix needs</div>
      <div className="st-trk-list">
        {items.map((it, i) => (
          <div key={i} className={`st-trk-i ${it.mark}`} tabIndex={0} role="note"
            aria-label={`${NAMES[i]}: ${it.status}. ${it.tip}`}
            onMouseEnter={() => setShown(i)} onMouseLeave={() => setShown(s => (s === i ? null : s))}
            onFocus={() => setShown(i)} onBlur={() => setShown(s => (s === i ? null : s))}
            onClick={() => setShown(i)}>
            <span className="st-trk-m" aria-hidden="true">{MARK[it.mark]}</span>
            <span className="st-trk-t">
              <span className="st-trk-n">{NAMES[i]}</span>
              <span className="st-trk-o">{it.status}</span>
            </span>
          </div>
        ))}
      </div>
      {shown != null && <p className="st-trk-tip" aria-hidden="true">{items[shown].tip}</p>}
    </aside>
  )
}
