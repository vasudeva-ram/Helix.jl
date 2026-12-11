// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// EntrySection.tsx — the Entry section of an agent (Docs/entry_form_spec.md,
// layout B, Vasudeva 2026-11-23): the block's `entry:` section, between the
// states and the policies, as in the YAML. Leakiness is a property of the
// agent, even when it comes from one leaky dimension, so the form shows it
// at the level of the agent.
//
// Above the fold (Vasudeva, 2026-11-23, comment 1): only the states along
// which entry is required, the leaky ones (and a state whose matrix is a
// function, whose rows the form cannot read). Under the fold "Additional
// specifications": the other states with their defaults, `mass`, `growth`
// and one function that returns the joint array. When that function is
// given, the rows of the states are disabled.
//
// Shown by HetBlockSection by itself when lib/hetValidation.ts entryShown says
// so (a matrix known to be leaky, or values in the section), and otherwise when
// its link is used — for a matrix returned by a function or written in
// parameters, which may or may not be leaky (Vasudeva, 2026-11-28). Opened by
// the link, the fold opens too, so that everything is in view; the section can
// then be removed again while no state is known to be leaky.

import { useState } from 'react'
import type { CSSProperties } from 'react'
import type { HetBlock, HetEntry, HetState } from '../../types/model'
import { emptyHetEntry } from '../../types/model'
import { bareStateName, entryRole, statePoints } from '../../lib/hetValidation'
import type { HetIssue, SymbolContext } from '../../lib/hetValidation'
import { SymbolInput, CellExpr, IssueList } from './kit'
import HelpButton from './HelpButton'

const ENTRY_COLS = 'minmax(150px, 0.8fr) minmax(0, 1fr) minmax(0, 1fr)'
const ENTRY_COLS_NARROW = 'minmax(104px, 0.6fr) minmax(0, 1fr)'

const Caret = () => (
  <svg className="ws-caret" viewBox="0 0 10 10" aria-hidden="true"><path d="M3 1.5 7 5l-4 3.5" fill="none" stroke="currentColor" strokeWidth="1.4" /></svg>
)

/** "[1.0, 0.0, 0.0]" for a state of three points: entry at the first. */
function firstPointPlaceholder(n: number | null): string {
  if (n == null || n < 1) return '[1.0, 0.0, 0.0]'
  if (n > 6) return '[1.0, 0.0, 0.0, …]'
  return `[${['1.0', ...Array(n - 1).fill('0.0')].join(', ')}]`
}

/** A state above the fold: one along which the entry is required. */
function aboveFold(s: HetState, block: HetBlock, ctx: SymbolContext): boolean {
  const r = entryRole(s, block, ctx)
  return r.role === 'leaky' || r.byFunction === true
}

export default function EntrySection({ block, ctx, issues, onChange, opened = false, onRemove }: {
  block: HetBlock
  ctx: SymbolContext
  issues: HetIssue[]
  onChange: (b: HetBlock) => void
  /** Opened with the link under the table of states: the fold starts open. */
  opened?: boolean
  onRemove?: () => void
}) {
  const e: HetEntry = block.entry ?? emptyHetEntry()
  const set = (patch: Partial<HetEntry>) => onChange({ ...block, entry: { ...e, ...patch } })
  const jointGiven = e.joint.trim() !== ''
  const above = block.state_spec.filter(s => aboveFold(s, block, ctx))
  const below = block.state_spec.filter(s => !aboveFold(s, block, ctx))
  // The fold starts open when something under it has a value (a loaded
  // file), and is then the user's to open and close.
  const [foldOpen] = useState(() => opened || jointGiven || !!e.mass.trim() || !!e.growth.trim()
    || below.some(s => e.by_state[s.id]?.trim()) || (e.unknown ?? []).length > 0)
  const style = { '--cols': ENTRY_COLS, '--cols-narrow': ENTRY_COLS_NARROW } as CSSProperties

  const stateRow = (s: HetState) => {
    const bare = bareStateName(s.state)
    const { role, byFunction } = entryRole(s, block, ctx)
    const value = e.by_state[s.id] ?? ''
    const missing = role === 'leaky' && !value.trim() && !jointGiven
    const note =
      role === 'leaky'      ? 'required' :
      byFunction            ? 'required if agents leave along this state' :
      role === 'ergodic'    ? 'default: stationary distribution' :
      role === 'frozen'     ? 'default: equilibrium distribution' :
      role === 'endogenous' ? 'default: the first position of the grid' :
                              'required if agents leave along this state'
    return (
      <div key={s.id} className="ft-row ws-entry-row">
        <span className="ft-c ws-entry-lbl">
          <span className="ft-sym"><CellExpr expr={bare} empty="unnamed" /></span>
          {s.description ? <span className="ft-ds"> · {s.description}</span> : null}
          {role === 'leaky' ? <span className="ws-entry-leaky"> (leaky)</span> : null}
        </span>
        <span className="ft-c">
          <SymbolInput value={value} disabled={jointGiven} ariaLabel={`Entry along ${bare || 'this state'}`}
            placeholder={role === 'leaky' ? firstPointPlaceholder(statePoints(s, block, ctx)) : ''}
            className={missing ? 'border-status-lookrule' : ''}
            onChange={v => set({ by_state: { ...e.by_state, [s.id]: v } })} />
        </span>
        <span className={`ft-c ft-c3 ws-entry-note ${role === 'leaky' ? 'req' : ''}`}>{note}</span>
      </div>
    )
  }

  return (
    <div className="ft ws-entry" style={style} role="group" aria-label={`Entry of ${block.agent_name || 'the agent'}`}>
      <div className="ft-head">
        <span className="ft-h">Entry<HelpButton topic="entry" /></span>
        {onRemove && !block.state_spec.some(s => entryRole(s, block, ctx).role === 'leaky') && (
          <span className="ft-add"><button type="button" className="link-ox" onClick={onRemove}>Remove</button></span>
        )}
      </div>
      {/* Vasudeva's text, 2026-11-23, its first sentence of 2026-11-28. */}
      <p className="ws-entry-text">
        Required if the joint transition for this agent is “leaky”; that is, if agent mass leaves the model every period.
        Indicate below where agent mass re-enters the distribution.
        This must be indicated for leaky states.
        For the other states, defaults will be assumed if left blank.
      </p>

      {above.length > 0 ? <div className="ws-entry-rows">{above.map(stateRow)}</div> : null}

      <details className="ws-adv ws-entry-more" open={foldOpen || undefined}>
        <summary><Caret />Additional specifications</summary>

        {below.length > 0 || (e.unknown ?? []).length > 0 ? (
          <div className="ws-entry-rows">
            {below.map(stateRow)}
            {/* Names under distribution: in a loaded file that are not states of
                the agent: shown so that they can be corrected or removed. */}
            {(e.unknown ?? []).map(u => (
              <div key={u.id} className="ft-row ws-entry-row">
                <span className="ft-c ws-entry-lbl">
                  <span className="ft-sym"><CellExpr expr={u.name} empty="unnamed" /></span>
                  <span className="ws-entry-leaky"> · not a state of this agent</span>
                </span>
                <span className="ft-c">
                  <SymbolInput value={u.value} disabled={jointGiven} ariaLabel={`Entry along ${u.name}`}
                    onChange={v => set({ unknown: (e.unknown ?? []).map(x => x.id === u.id ? { ...x, value: v } : x) })} />
                </span>
                <span className="ft-c ft-c3 ws-entry-note">
                  <button type="button" className="link-ox" onClick={() => set({ unknown: (e.unknown ?? []).filter(x => x.id !== u.id) })}>
                    Remove
                  </button>
                </span>
              </div>
            ))}
          </div>
        ) : null}

        <div className="ws-entry-rows ws-entry-scalars">
          {([
            ['mass', 'default: entrants replace lost mass'],
            ['growth', 'default: no population growth'],
          ] as const).map(([key, note]) => (
            <div key={key} className="ft-row ws-entry-row">
              <span className="ft-c ws-entry-lbl"><span className="ws-entry-key">{key}</span></span>
              <span className="ft-c">
                <SymbolInput value={e[key]} ariaLabel={key} onChange={v => set({ [key]: v })} />
              </span>
              <span className="ft-c ft-c3 ws-entry-note">{note} <HelpButton topic={key} /></span>
            </div>
          ))}
        </div>

        <div className="ws-entry-joint-body">
          {/* Vasudeva's words, 2026-11-28. */}
          <p className="ws-entry-sub">A single function that returns the joint re-entry distribution</p>
          <SymbolInput value={e.joint} placeholder="newborn_dist()" ariaLabel="A single function that returns the joint re-entry distribution"
            onChange={v => set({ joint: v })} />
          <p className="ws-note">
            The function should return an array with one axis for each state, in the order in which the states are declared.
            When this field has a value, the values in the fields for single states are discarded.
          </p>
        </div>
      </details>

      <IssueList issues={issues} />
    </div>
  )
}
