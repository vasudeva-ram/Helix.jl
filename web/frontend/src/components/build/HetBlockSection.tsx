// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// HetBlockSection.tsx — one agent (form redesign 2026-11-14, §5.7–§5.8): its
// name and summary on one line, then its tables in a fixed order — states,
// policies, constraints, definitions, aggregates — each shown only when the
// agent has rows of that kind, and a line of buttons to add the kinds it does
// not have yet. Every row declares its variable first, then the equation that
// determines it.
//
// A state's grid or set-up is one choice of three in a row, with fields only
// under the chosen one (Vasudeva, 2026-12-03; the keys of decision 13). An
// endogenous state: no grid (TANK), the double-exponential grid, or a vector
// or a function. An exogenous state: the Rouwenhorst discretization, a
// function that returns the whole state, or its fields entered by hand — grid
// vectors (named ones bundle attributes: two-beta, OLG) and a transition
// matrix (leaky: OLG; with model variables: labor search). What a choice means
// is behind the "?" beside the row, not under the fields. An open state shows, at its side, what Helix needs for it
// (StateTracker.tsx). Where the agents who leave re-enter is the agent's Entry
// section (EntrySection.tsx), between the states and the policies: it shows
// itself for a matrix known to be leaky, and otherwise opens with a link.

import { useState } from 'react'
import type { ReactNode } from 'react'
import type {
  HetBlock, HetState, HetGridVector, HetPolicy, HetConstraint,
  HetDefinition, HetAggregate, Variable, ModelParam,
} from '../../types/model'
import { agentHasContent, agentKind } from '../../types/model'
import {
  validateHetBlock, analyzeTransitionMatrix, bareStateName, entryShown, entryRole,
  fieldCall, statePoints, transitionKind,
} from '../../lib/hetValidation'
import type { HetIssue, SymbolContext } from '../../lib/hetValidation'
import { helixToHtml } from '../../lib/helixToHtml'
import {
  SymbolInput, UiInput, Select, Switch, Code, ReadsAs, CellExpr, IssueList, useActiveRow, doneKeys,
} from './kit'
import FormTable, { RestRow, OpenRow, C1, C2, C3 } from './FormTable'
import EntrySection from './EntrySection'
import StateTracker from './StateTracker'
import HelpButton from './HelpButton'
import type { HelpTopic } from './helpTexts'

// ── Helpers ───────────────────────────────────────────────────────────────────

function uid() { return crypto.randomUUID() }

function emptyState(type: HetState['type'] = 'endogenous'): HetState {
  return type === 'endogenous'
    ? { id: uid(), state: '', description: '', type, spec: 'double_exponential',
        envelope_var: '', envelope_condition: '' }
    : { id: uid(), state: '', description: '', type, spec: 'rouwenhorst_discretization' }
}
function emptyGridVector(): HetGridVector   { return { id: uid(), name: '', value: '' } }
function emptyPolicy(): HetPolicy           { return { id: uid(), variable: '', foc: '', description: '' } }
function emptyConstraint(): HetConstraint   { return { id: uid(), description: '', expression: '', multiplier: '' } }
function emptyDefinition(): HetDefinition   { return { id: uid(), defined_var: '', description: '', expression: '' } }
function emptyAggregate(): HetAggregate     { return { id: uid(), aggregate_var: '', description: '', expression: '' } }

/** "2 states · 3 policies · 2 constraints" — only the lists the agent has. */
export function agentCounts(a: HetBlock): string {
  const n = (k: number, one: string, many: string) => `${k} ${k === 1 ? one : many}`
  const parts = ([
    [a.state_spec.length, 'state', 'states'], [a.policies.length, 'policy', 'policies'],
    [a.constraints.length, 'constraint', 'constraints'], [a.definitions.length, 'definition', 'definitions'],
    [a.aggregates.length, 'aggregate', 'aggregates'],
  ] as [number, string, string][]).filter(([k]) => k > 0).map(([k, one, many]) => n(k, one, many))
  return parts.length ? parts.join(' · ') : 'empty'
}

/** An agent's line: "heterogeneous · 2 states · 3 policies", or "empty".
    Heterogeneous or representative is read off the states as the parser
    does (types/model.ts agentKind). */
export function agentLine(a: HetBlock): string {
  return agentHasContent(a) ? `${agentKind(a)} · ${agentCounts(a)}` : 'empty'
}

const TABLE_COLS = '112px minmax(0,1.55fr) minmax(0,1fr)'
// The constraints: the equation, then its multiplier (the two columns take the width of the other tables' first two).
const EXPR_FIRST_COLS = 'minmax(0,1.55fr) 112px minmax(0,1fr)'
const STATE_COLS = '112px minmax(150px,0.5fr) minmax(0,1.6fr)'

// ── The choices of a state's grid (endogenous) or set-up (exogenous) ──────────

interface Choice { value: HetState['spec']; label: string; help: HelpTopic }

const CHOICES: Record<HetState['type'], Choice[]> = {
  endogenous: [
    { value: 'gridless',           label: 'None',               help: 'gridless' },
    { value: 'double_exponential', label: 'Double-exponential', help: 'specDoubleExp' },
    { value: 'manual_entry',       label: 'Vector or function', help: 'specGrid' },
  ],
  exogenous: [
    { value: 'rouwenhorst_discretization', label: 'Rouwenhorst discretization', help: 'specRouwenhorst' },
    { value: 'process_fn',                 label: 'Custom function',            help: 'specProcessFn' },
    { value: 'manual_entry',               label: 'Enter manually',             help: 'specManual' },
  ],
}

// ── A state at rest: type · grid or process · its numbers · envelope (§5.8) ──

const Expr = ({ expr }: { expr: string }) =>
  <span className="helix-expr" dangerouslySetInnerHTML={{ __html: helixToHtml(expr) }} />

/** The line of a closed state (Vasudeva, 2026-11-27): the kind, the grid
    always, then the transition and the distribution only when something is
    asked of them; what is still required in oxblood. */
function specLine(s: HetState, block: HetBlock, ctx: SymbolContext): ReactNode {
  const P: [ReactNode, boolean?][] = [[s.type]]
  // n is the text of its field: a number, or an expression in parameters
  const pts = (n: number | string | null | undefined) => {
    const t = n == null ? '' : String(n).trim()
    return t ? `${t} point${t === '1' ? '' : 's'}` : '? points'
  }
  const arg = (v: string | undefined) => v?.trim() || '?'
  const Req = ({ children }: { children: ReactNode }) => <span className="req">{children}</span>
  const manualGrid = (): ReactNode => {
    const vs = (s.grids ?? []).filter(v => v.value.trim())
    if (!vs.length) return <Req>grid: required</Req>
    const named = vs.map(v => v.name.trim()).filter(Boolean)
    const n = statePoints(s, block, ctx)
    const fns = vs.map(v => fieldCall(v.value)?.fn).filter(Boolean) as string[]
    const what = n == null && fns.length === vs.length ? `function ${fns.join(', ')}` : pts(n)
    return `grid: ${what}${named.length > 1 ? ` (${named.join(', ')})` : ''}`
  }
  if (s.type === 'endogenous') {
    if (s.spec === 'double_exponential') P.push([`grid: ${pts(s.n)} (double-exponential)`])
    else if (s.spec === 'gridless') P.push(['grid: none'])
    else P.push([manualGrid()])
    const rhs = (s.envelope_condition ?? '').split('=').slice(1).join('=').trim()
    P.push([rhs ? <>envelope: <Expr expr={rhs} /></> : <>envelope: <Req>required</Req></>])
    const exo = block.state_spec.filter(x => x.type === 'exogenous')
    if (s.spec !== 'gridless' && exo.every(x => transitionKind(x, block, ctx) === 'identity')) {
      P.push([<Req>distribution: not determined</Req>])
    }
  } else if (s.spec === 'rouwenhorst_discretization') {
    P.push([`grid: ${pts(s.n)} (Rouwenhorst, ρ = ${arg(s.rho)}, σ = ${arg(s.sigma)})`])
    P.push(['transition: stochastic'])
  } else if (s.spec === 'process_fn') {
    const fn = fieldCall(s.process_call)?.fn
    P.push([s.process_call?.trim() ? `function ${fn ?? s.process_call.trim()}` : <Req>function: required</Req>])
  } else {
    P.push([manualGrid()])
    const m = analyzeTransitionMatrix(s.transition_matrix, block, ctx)
    const endo = block.state_spec.filter(x => x.type === 'endogenous')
    const gridlessAgent = endo.length > 0 && endo.every(x => x.spec === 'gridless')
    const mustI = gridlessAgent ? <> <Req>(must be the identity)</Req></> : null
    const e = block.entry
    const entryGiven = !!(e && (e.joint.trim() || e.by_state[s.id]?.trim()))
    const hasDist = !!s.equilibrium_distribution?.trim()
    if (m.kind === 'empty') P.push([<Req>transition: required</Req>])
    else if (m.kind === 'malformed' || (m.kind === 'numeric' && m.regime === 'invalid')) P.push([<Req>transition: not a valid matrix</Req>])
    else if (m.kind === 'function') {
      P.push([`transition: function ${m.fn}`])
      if (hasDist) P.push([`distribution: ${fieldCall(s.equilibrium_distribution) ? `function ${fieldCall(s.equilibrium_distribution)!.fn}` : 'given'}`])
    } else if (m.kind === 'symbolic') {
      if (entryRole(s, block, ctx).role === 'ergodic') { P.push([<>transition: dynamic{mustI}</>]); P.push(['distribution: dynamic']) }
      else P.push([<>transition: in parameters{mustI}</>])
    } else if (m.identity) {
      P.push(['transition: frozen'])
      P.push([hasDist ? 'distribution: given' : <>distribution: <Req>required</Req></>])
    } else if (m.regime === 'leaky') {
      P.push([entryGiven ? 'transition: leaky (augmented)' : <>transition: leaky (<Req>augmentation required</Req>)</>])
    } else P.push([<>transition: ergodic{mustI}</>])
  }
  return P.map(([p], i) => <span key={i}>{i > 0 ? ' · ' : ''}{p}</span>)
}

// ── The fields of an exogenous state that is entered by hand ─────────────────

function ManualEntryEditor({ state, block, ctx, onChange }: {
  state: HetState
  block: HetBlock
  ctx: SymbolContext
  onChange: (s: HetState) => void
}) {
  const vectors = state.grids?.length ? state.grids : [emptyGridVector()]
  // One vector has no name: the state's own name stands for its values.
  const updV = (grids: HetGridVector[]) =>
    onChange({ ...state, grids: grids.length === 1 ? [{ ...grids[0], name: '' }] : grids })
  const several = vectors.length > 1

  const status = analyzeTransitionMatrix(state.transition_matrix, block, ctx)
  const needsEqDist = status.kind === 'numeric' && status.identity
  // The two optional fields stay closed until they are asked for, hold a
  // value, or (the distribution, for an identity matrix) are required.
  const [distOpen, setDistOpen] = useState(false)
  const [labelsOpen, setLabelsOpen] = useState(false)
  const showDist = needsEqDist || distOpen || !!state.equilibrium_distribution?.trim()
  const showLabels = labelsOpen || !!state.labels?.trim()

  return (
    <>
      <div>
        <span className="ws-lbl">{several ? 'Grid vectors' : 'Grid'}</span>
        <div className="space-y-[6px]">
          {vectors.map((v, i) => several ? (
            <div key={v.id} className="st-vec">
              <SymbolInput value={v.name} placeholder="name" ariaLabel={`Name of grid vector ${i + 1}`}
                onChange={nm => updV(vectors.map(x => x.id === v.id ? { ...x, name: nm } : x))} />
              <SymbolInput value={v.value} placeholder="[0.9666, 0.9866]"
                ariaLabel={`Values of grid vector ${i + 1}`}
                onChange={val => updV(vectors.map(x => x.id === v.id ? { ...x, value: val } : x))} />
              <button type="button" className="ft-del !static !inline-flex" aria-label={`Delete grid vector ${i + 1}`}
                onClick={() => updV(vectors.filter(x => x.id !== v.id))}>
                <svg viewBox="0 0 10 10" aria-hidden="true"><path d="M1 1l8 8M9 1L1 9" stroke="currentColor" strokeWidth="1.4" /></svg>
              </button>
            </div>
          ) : (
            <SymbolInput key={v.id} value={v.value} placeholder="[0.6, 1.0, 1.5]" ariaLabel="Values of grid vector 1"
              onChange={val => updV([{ ...v, value: val }])} />
          ))}
        </div>
        <div className="mt-[8px] inline-flex items-center gap-[8px]">
          <button type="button" className="link-ox" onClick={() => onChange({ ...state, grids: [...vectors, emptyGridVector()] })}>+ Add grid vector</button>
          <HelpButton topic="vectors" />
        </div>
      </div>

      <div>
        <span className="ws-lbl">Transition matrix</span>
        <SymbolInput value={state.transition_matrix ?? ''} ariaLabel="Transition matrix" placeholder="[0.9 0.1 0.0; 0.1 0.8 0.1; 0.0 0.1 0.9]"
          onChange={v => onChange({ ...state, transition_matrix: v })} />
        {/* A note only when the matrix asks something more of the form */}
        {status.kind === 'numeric' && (status.identity || status.regime !== 'stochastic') && (
          <p className="ws-note">
            {status.identity
              ? 'A frozen transition: the matrix is the identity matrix. No agent ever moves along this state, so the equilibrium distribution is required.'
              : status.regime === 'leaky'
                ? 'A leaky transition. At least one row sums to less than 1, so mass leaves the distribution. The Entry section of this agent, under the table of states, says where agent mass re-enters the distribution.'
                : 'A row sums to more than 1, so this is not a valid transition matrix.'}
          </p>
        )}
      </div>

      {showDist && (
        <div>
          <span className="ws-lbl">Equilibrium distribution{needsEqDist ? ' (required)' : ''}</span>
          <SymbolInput value={state.equilibrium_distribution ?? ''} placeholder="[0.3, 0.4, 0.3]" ariaLabel="Equilibrium Distribution"
            className={needsEqDist && !state.equilibrium_distribution?.trim() ? 'border-status-lookrule' : ''}
            onChange={v => onChange({ ...state, equilibrium_distribution: v })} />
        </div>
      )}
      {showLabels && (
        <div>
          <span className="ws-lbl">Index labels</span>
          <SymbolInput value={state.labels ?? ''} placeholder="L, M, H" ariaLabel="Index Labels" onChange={v => onChange({ ...state, labels: v })} />
        </div>
      )}
      {(!showDist || !showLabels) && (
        <div className="st-more">
          {!showDist && <button type="button" className="link-ox" onClick={() => setDistOpen(true)}>+ Add equilibrium distribution</button>}
          {!showLabels && <button type="button" className="link-ox" onClick={() => setLabelsOpen(true)}>+ Add index labels</button>}
        </div>
      )}
    </>
  )
}

// ── The rail under an open state ──────────────────────────────────────────────

/** A labelled field for one argument of a built-in function: a number, or an
    expression in parameters. */
function ArgField({ label, ariaLabel, value, placeholder, onChange }: {
  label: ReactNode; ariaLabel: string; value: string | undefined; placeholder: string; onChange: (v: string) => void
}) {
  return (
    <label>
      <span className="ws-lbl">{label}</span>
      <SymbolInput value={value ?? ''} ariaLabel={ariaLabel} placeholder={placeholder} onChange={onChange} />
    </label>
  )
}

function StateRail({ state, block, ctx, issues, onChange }: {
  state: HetState
  block: HetBlock
  ctx: SymbolContext
  issues: HetIssue[]
  onChange: (s: HetState) => void
}) {
  const choices = CHOICES[state.type]
  const choice = choices.find(c => c.value === state.spec)
  const title = state.type === 'endogenous' ? 'Grid' : 'State set-up'

  const bare = bareStateName(state.state)
  const suggestEnvelope = () => {
    const ev = `V${bare || 'a'}`
    onChange({ ...state, envelope_var: ev, envelope_condition: `${ev} = ` })
  }
  const endoGrid = state.grids?.[0] ?? emptyGridVector()

  return (
    <div className="st-rail-box">
    <div className="st-rail">
    <div className="st-fields">
      {/* The envelope pair (endogenous states) */}
      {state.type === 'endogenous' && (
        <div>
          {state.envelope_var?.trim() ? (
            <>
              <span className="ws-lbl">Envelope condition</span>
              <div className="two">
                <SymbolInput value={state.envelope_var ?? ''} placeholder={`V${bare || 'a'}`} ariaLabel="Envelope variable"
                  onChange={v => onChange({ ...state, envelope_var: v })} />
                <SymbolInput value={state.envelope_condition ?? ''} placeholder={`V${bare || 'a'} = λ * (1 + r)`} ariaLabel="Envelope condition"
                  onChange={v => onChange({ ...state, envelope_condition: v })} />
              </div>
              <div className="two"><span /><ReadsAs expr={state.envelope_condition ?? ''} /></div>
            </>
          ) : (
            <button type="button" className="link-ox" onClick={suggestEnvelope}>
              + Add the envelope variable and condition for {bare || 'this state'}
            </button>
          )}
        </div>
      )}

      {/* The choice, in one row; the fields of the chosen one under it */}
      <div className="st-choice" role="group" aria-label={title}>
        <span className="ws-lbl">{title}</span>
        <Switch value={state.spec} onChange={spec => onChange({ ...state, spec })}
          options={choices.map(c => ({ value: c.value, label: c.label }))} />
        {choice && <HelpButton topic={choice.help} />}
      </div>

      {/* The fields of the chosen kind stand under the choice, set in from the
          left as far as the choice itself: they are options of that choice,
          not fields of the state (Vasudeva 2026-12-14). */}
      {state.spec === 'double_exponential' && (
        <div className="three st-sub">
          <ArgField label={<>Points <span className="nc">(n)</span></>} ariaLabel="Points (n)" value={state.n} placeholder="200" onChange={v => onChange({ ...state, n: v })} />
          <ArgField label="Grid min" ariaLabel="Grid min" value={state.grid_min} placeholder="0.0" onChange={v => onChange({ ...state, grid_min: v })} />
          <ArgField label="Grid max" ariaLabel="Grid max" value={state.grid_max} placeholder="200.0" onChange={v => onChange({ ...state, grid_max: v })} />
        </div>
      )}

      {state.spec === 'rouwenhorst_discretization' && (
        <div className="three st-sub">
          <ArgField label={<>Points <span className="nc">(n)</span></>} ariaLabel="Points (n)" value={state.n} placeholder="7" onChange={v => onChange({ ...state, n: v })} />
          <ArgField label={<><span className="nc">ρ</span> (persistence)</>} ariaLabel="ρ (persistence)" value={state.rho} placeholder="0.966" onChange={v => onChange({ ...state, rho: v })} />
          <ArgField label={<><span className="nc">σ</span> (std. deviation)</>} ariaLabel="σ (std. deviation)" value={state.sigma} placeholder="0.283" onChange={v => onChange({ ...state, sigma: v })} />
        </div>
      )}

      {state.spec === 'process_fn' && (
        <div className="st-sub">
          <span className="ws-lbl">Function call</span>
          <SymbolInput value={state.process_call ?? ''} placeholder="my_tauchen(n = 7, ρ = 0.9)" ariaLabel="Function call"
            onChange={v => onChange({ ...state, process_call: v })} />
        </div>
      )}

      {state.spec === 'manual_entry' && state.type === 'endogenous' && (
        <div className="st-sub">
          <span className="ws-lbl">Grid vector or function call</span>
          <SymbolInput value={endoGrid.value} placeholder="[0.0, 0.5, 1.0, 2.0, 5.0]" ariaLabel="Grid vector"
            onChange={val => onChange({ ...state, grids: [{ ...endoGrid, name: '', value: val }] })} />
        </div>
      )}

      {state.spec === 'manual_entry' && state.type === 'exogenous' && (
        <div className="st-sub"><ManualEntryEditor state={state} block={block} ctx={ctx} onChange={onChange} /></div>
      )}

      {issues.length > 0 && <div><IssueList issues={issues} /></div>}
    </div>
    <StateTracker state={state} block={block} ctx={ctx} />
    </div>
    </div>
  )
}

// ── The states table ──────────────────────────────────────────────────────────

function StatesTable({ block, ctx, issues, openId, onStates, first }: {
  block: HetBlock
  ctx: SymbolContext
  issues: HetIssue[]
  openId: string | null
  onStates: (s: HetState[]) => void
  first: boolean
}) {
  const { activeId, setActiveId, onBlur } = useActiveRow(openId)
  const states = block.state_spec
  const set = (id: string, s: HetState) => onStates(states.map(x => x.id === id ? s : x))
  const remove = (id: string) => { onStates(states.filter(x => x.id !== id)); if (activeId === id) setActiveId(null) }
  const add = () => { const s = emptyState(); onStates([...states, s]); setActiveId(s.id) }
  const forState = (id: string) => issues.filter(i => i.stateId === id)

  // The ✕ marks of the states whose rows are closed (an open row shows its
  // own): after the checks have stopped on them, they must be in sight.
  const closedIssues = issues.filter(i => i.stateId != null && i.stateId !== activeId && i.level === 'error')

  return (
    <>
    <FormTable label={`States of ${block.agent_name || 'the agent'}`} first={first}
      headings={['State', 'Description', 'Specification']} cols={STATE_COLS} help="state"
      addLabel="state" onAdd={add} onBlur={onBlur}>
      {states.map(s => {
        const name = s.state || 'unnamed'
        if (s.id === activeId) {
          const keys = doneKeys(() => setActiveId(null))
          return (
            <OpenRow key={s.id} onRemove={() => remove(s.id)} removeLabel={`Delete state ${name}`}
              rail={<StateRail state={s} block={block} ctx={ctx} issues={forState(s.id)} onChange={u => set(s.id, u)} />}>
              <span className={C1}>
                <SymbolInput value={s.state} onChange={v => set(s.id, { ...s, state: v })} autoFocus onKeyDown={keys}
                  ariaLabel="State" placeholder={s.type === 'endogenous' ? 'a(-1)' : 'e'} />
              </span>
              <span className={C2}>
                <UiInput value={s.description} onChange={v => set(s.id, { ...s, description: v })} onKeyDown={keys} placeholder="Description" />
              </span>
              <span className={C3}>
                {/* The type sits under SPECIFICATION, so the open row lines up
                    with the headings and needs no labels of its own (§5.8). */}
                <Select value={s.type} ariaLabel="Type" className="max-w-[220px]"
                  onChange={t => set(s.id, { ...emptyState(t), id: s.id, state: s.state, description: s.description })}
                  options={[{ value: 'endogenous', label: 'Endogenous' }, { value: 'exogenous', label: 'Exogenous' }]} />
              </span>
            </OpenRow>
          )
        }
        return (
          <RestRow key={s.id} label={`Edit state ${name}`} onOpen={() => setActiveId(s.id)}
            onRemove={() => remove(s.id)} removeLabel={`Delete state ${name}`}>
            <span className={`${C1} ft-sym`}><CellExpr expr={s.state} empty="unnamed" /></span>
            <span className={`${C2} ft-ds`}>{s.description}</span>
            <span className={`${C3} ft-spec`}>{specLine(s, block, ctx)}</span>
          </RestRow>
        )
      })}
    </FormTable>
    <IssueList issues={closedIssues} />
    </>
  )
}

// ── A table of symbol · equation · description rows ───────────────────────────

interface RowShape { id: string; description: string }

function ExprTable<T extends RowShape>({ agentName, kind, headings, help, rows, symbolKey, exprKey, symbolPlaceholder, exprPlaceholder, make, onRows, note, openId, first, exprFirst = false }: {
  agentName: string
  kind: string                // "policy" — in "+ Add policy", "Edit policy c"
  headings: [string, string, string]
  help: HelpTopic
  rows: T[]
  symbolKey: keyof T & string
  exprKey: keyof T & string
  symbolPlaceholder: string
  exprPlaceholder: string
  make: () => T
  onRows: (rows: T[]) => void
  note?: ReactNode
  openId?: string | null   // the row to open when the table first appears (added from "Add to …")
  first: boolean
  /** The expression is the first column and the symbol the second (the
      constraints: Constraint, then Multiplier; look round, 2026-12-13).
      `headings` are then in the order shown. What is stored is the same. */
  exprFirst?: boolean
}) {
  const { activeId, setActiveId, onBlur } = useActiveRow(openId)
  const set = (id: string, patch: Partial<T>) => onRows(rows.map(r => r.id === id ? { ...r, ...patch } : r))
  const remove = (id: string) => { onRows(rows.filter(r => r.id !== id)); if (activeId === id) setActiveId(null) }
  const add = () => { const r = make(); onRows([...rows, r]); setActiveId(r.id) }
  const plural = kind === 'policy' ? 'Policies' : kind[0].toUpperCase() + kind.slice(1) + 's'

  return (
    <FormTable label={`${plural} of ${agentName || 'the agent'}`} first={first} headings={headings}
      cols={exprFirst ? EXPR_FIRST_COLS : TABLE_COLS} colsNarrow={exprFirst ? 'minmax(0,1fr) 84px' : undefined} narrow={exprFirst ? 'full' : 'under'}
      help={help} addLabel={kind} onAdd={add} onBlur={onBlur}>
      {rows.map(r => {
        const sym  = String(r[symbolKey] ?? '')
        const expr = String(r[exprKey] ?? '')
        const name = sym || 'unnamed'
        if (r.id === activeId) {
          const keys = doneKeys(() => setActiveId(null))
          return (
            <OpenRow key={r.id} onRemove={() => remove(r.id)} removeLabel={`Delete ${kind} ${name}`}
              rail={note ? <p className="ws-note !mt-0">{note}</p> : undefined}>
              {(() => {
                const symField = (
                  <SymbolInput value={sym} onChange={v => set(r.id, { [symbolKey]: v } as Partial<T>)} autoFocus={!exprFirst} onKeyDown={keys}
                    placeholder={symbolPlaceholder} ariaLabel={headings[exprFirst ? 1 : 0]} />
                )
                const exprField = (
                  <>
                    <SymbolInput value={expr} onChange={v => set(r.id, { [exprKey]: v } as Partial<T>)} autoFocus={exprFirst} onKeyDown={keys}
                      placeholder={exprPlaceholder} ariaLabel={headings[exprFirst ? 0 : 1]} />
                    <ReadsAs expr={expr} />
                  </>
                )
                return exprFirst
                  ? <><span className={C1}>{exprField}</span><span className={C2}>{symField}</span></>
                  : <><span className={C1}>{symField}</span><span className={C2}>{exprField}</span></>
              })()}
              <span className={C3}>
                <UiInput value={r.description} onChange={v => set(r.id, { description: v } as Partial<T>)} onKeyDown={keys} placeholder="Description" />
              </span>
            </OpenRow>
          )
        }
        return (
          <RestRow key={r.id} label={`Edit ${kind} ${name}`} onOpen={() => setActiveId(r.id)}
            onRemove={() => remove(r.id)} removeLabel={`Delete ${kind} ${name}`}>
            {exprFirst
              ? <><span className={`${C1} ft-ex`}><CellExpr expr={expr} /></span><span className={`${C2} ft-sym`}><CellExpr expr={sym} empty="unnamed" /></span></>
              : <><span className={`${C1} ft-sym`}><CellExpr expr={sym} empty="unnamed" /></span><span className={`${C2} ft-ex`}><CellExpr expr={expr} /></span></>}
            <span className={`${C3} ft-ds`}>{r.description}</span>
          </RestRow>
        )
      })}
    </FormTable>
  )
}

// ── Main section ──────────────────────────────────────────────────────────────

type Kind = 'state' | 'policy' | 'constraint' | 'definition' | 'aggregate'

export default function HetBlockSection({
  block, variables, params, functionFile, onChange, autoFocusName = false,
}: {
  block: HetBlock
  variables: Variable[]
  params: ModelParam[]
  functionFile: string
  onChange: (b: HetBlock) => void
  /** A new agent: the cursor starts in its name. */
  autoFocusName?: boolean
}) {
  const ctx: SymbolContext = { variables, params, functionFile }
  const issues = validateHetBlock(block, ctx)
  const blockIssues = issues.filter(i => i.stateId == null && i.section == null)
  const statesIssues = issues.filter(i => i.section === 'states')
  const entryIssues = issues.filter(i => i.section === 'entry')

  // The Entry section shows by itself for a matrix known to be leaky (or a
  // section with values); otherwise a link opens it, for a matrix that may be
  // leaky — one returned by a function, or written in parameters (Vasudeva,
  // 2026-11-28). An agent without a grid has no Entry section.
  const [entryOpened, setEntryOpened] = useState(false)
  const entryAuto = entryShown(block, ctx)
  const hasGrid = block.state_spec.some(st => st.type === 'endogenous' && st.spec !== 'gridless')
  const showEntry = block.state_spec.length > 0 && (entryAuto || entryOpened)

  // Only the kinds of row the agent has are shown (Vasudeva, 2026-11-02); the
  // others are added with the buttons under the tables. A button adds the
  // table with its first row open; a table whose last row is removed goes back
  // to the buttons.
  const [fresh, setFresh] = useState<string | null>(null)
  const [renaming, setRenaming] = useState(!!autoFocusName)
  const name = block.agent_name
  const KINDS: { key: Kind; label: string; has: boolean; add: () => void }[] = [
    { key: 'state',      label: 'States',      has: block.state_spec.length > 0,  add: () => { const s = emptyState();      setFresh(s.id); onChange({ ...block, state_spec: [s] }) } },
    { key: 'policy',     label: 'Policies',    has: block.policies.length > 0,    add: () => { const r = emptyPolicy();     setFresh(r.id); onChange({ ...block, policies: [r] }) } },
    { key: 'constraint', label: 'Constraints', has: block.constraints.length > 0, add: () => { const r = emptyConstraint(); setFresh(r.id); onChange({ ...block, constraints: [r] }) } },
    { key: 'definition', label: 'Definitions', has: block.definitions.length > 0, add: () => { const r = emptyDefinition(); setFresh(r.id); onChange({ ...block, definitions: [r] }) } },
    { key: 'aggregate',  label: 'Aggregates',  has: block.aggregates.length > 0,  add: () => { const r = emptyAggregate();  setFresh(r.id); onChange({ ...block, aggregates: [r] }) } },
  ]
  const missing = KINDS.filter(k => !k.has)
  // The first table sits closer to the agent's name than the others to each other.
  const firstKind = KINDS.find(k => k.has)?.key

  return (
    <div>
      {/* The agent's name is on its tab; the field shows for a new agent, an
          agent without a name, and after "Rename" (look round, 2026-12-13). */}
      <div className="ws-agent-head">
        {(renaming || !name) && (
          <input className="ws-agent-name" aria-label="Name of the agent" placeholder="Household" value={name} autoFocus={autoFocusName || renaming}
            onChange={e => onChange({ ...block, agent_name: e.target.value })}
            onKeyDown={e => { if (e.key === 'Enter' || e.key === 'Escape') e.currentTarget.blur() }}
            onBlur={() => setRenaming(false)} />
        )}
        <span className="ws-agent-sum">{agentLine(block)}</span>
        {!(renaming || !name) && <button type="button" className="link-ox" onClick={() => setRenaming(true)}>Rename</button>}
      </div>

      {block.state_spec.length > 0 && (
        <StatesTable block={block} ctx={ctx} issues={issues} openId={fresh} first={firstKind === 'state'}
          onStates={state_spec => onChange({ ...block, state_spec })} />
      )}

      {statesIssues.length > 0 && <IssueList issues={statesIssues} />}

      {showEntry ? (
        <EntrySection block={block} ctx={ctx} issues={entryIssues} onChange={onChange}
          opened={entryOpened && !entryAuto}
          onRemove={() => { setEntryOpened(false); onChange({ ...block, entry: undefined }) }} />
      ) : hasGrid && (
        <div className="ws-entry-add">
          <button type="button" className="link-ox" onClick={() => setEntryOpened(true)}>+ Add an entry of new agents</button>
          <HelpButton topic="entry" />
        </div>
      )}

      {block.policies.length > 0 && <ExprTable agentName={name} kind="policy" first={firstKind === 'policy'}
        headings={['Policy', 'FOC/Policy equation', 'Description']} help="policy"
        rows={block.policies} openId={fresh} symbolKey="variable" exprKey="foc"
        symbolPlaceholder="c" exprPlaceholder="λ = c^(-γ)" make={emptyPolicy}
        onRows={policies => onChange({ ...block, policies })}
        note={<>A choice variable and its first-order condition. A lead such as <Code>Va(+1)</Code> is the envelope variable of the next period.</>} />}

      {block.constraints.length > 0 && <ExprTable agentName={name} kind="constraint" first={firstKind === 'constraint'}
        headings={['Constraint', 'Multiplier', 'Description']} help="multiplier" exprFirst
        rows={block.constraints} openId={fresh} symbolKey="multiplier" exprKey="expression"
        symbolPlaceholder="λ" exprPlaceholder="c + a = (1 + r)*a(-1) + w*e" make={emptyConstraint}
        onRows={constraints => onChange({ ...block, constraints })}
        note="A constraint of the problem of the agent, and the name of its multiplier. The policies can use the multiplier." />}

      {block.definitions.length > 0 && <ExprTable agentName={name} kind="definition" first={firstKind === 'definition'}
        headings={['Defines', 'Definition', 'Description']} help="defines"
        rows={block.definitions} openId={fresh} symbolKey="defined_var" exprKey="expression"
        symbolPlaceholder="n" exprPlaceholder="n = 1" make={emptyDefinition}
        onRows={definitions => onChange({ ...block, definitions })}
        note="A named quantity in the problem of the agent, computed on the grid. It can be used in the policies, the constraints, and the aggregates." />}

      {block.aggregates.length > 0 && <ExprTable agentName={name} kind="aggregate" first={firstKind === 'aggregate'}
        headings={['Aggregate', 'Sum over the distribution', 'Description']} help="aggregate"
        rows={block.aggregates} openId={fresh} symbolKey="aggregate_var" exprKey="expression"
        symbolPlaceholder="B" exprPlaceholder="B = Σ(b)" make={emptyAggregate}
        onRows={aggregates => onChange({ ...block, aggregates })}
        note={<>A sum over the distribution, written <Code>X = Σ(…)</Code>.</>} />}

      {missing.length > 0 && (
        <div className="ws-add-groups">
          <span>Add to {name || 'this agent'}:</span>
          {missing.map(k => (
            <button key={k.key} type="button" className="btn-quiet" onClick={k.add}>+ {k.label}</button>
          ))}
        </div>
      )}

      <IssueList issues={blockIssues} />
    </div>
  )
}
