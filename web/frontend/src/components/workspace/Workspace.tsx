// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useState, useCallback, useEffect, useImperativeHandle, useMemo, useRef } from 'react'
import type { MutableRefObject } from 'react'
import { Link } from 'react-router-dom'
import CodeMirror from '@uiw/react-codemirror'
import { yaml as yamlLang } from '@codemirror/lang-yaml'
import { yamlTheme } from './yamlTheme'
import { yamlGreek } from './yamlGreek'
import { buildYaml, fixedValueOf } from '../../lib/yamlBuilder'
import { parseYaml } from '../../lib/yamlParser'
import { emptyFormState, agentKind } from '../../types/model'
import type { ModelFormState, Variable, SSSpec } from '../../types/model'
import { bareStateName } from '../../lib/hetValidation'
import type { SymbolContext } from '../../lib/hetValidation'
import { modelDescriptions } from '../../lib/modelDescriptions'
import { useSolveStream } from '../../hooks/useSolveStream'
import { useServerMode, useServerCapabilities } from '../../hooks/useServerMode'
import { useUnsavedWarning } from '../../hooks/useUnsavedWarning'
import MonitorTab from '../monitor/MonitorTab'
import ResultsTab from '../results/ResultsTab'
import WorkspaceTabs from './WorkspaceTabs'
import SolveButton from './SolveButton'
import FunctionFileField from './FunctionFileField'
import type { WorkspaceTab } from './WorkspaceTabs'
import VariablesSection from '../build/VariablesSection'
import ParametersSection, { isSteady } from '../build/ParametersSection'
import MarketsSection from '../build/MarketsSection'
import AgentsSection, { agentLine } from '../build/AgentsSection'
import SteadyStateSection from '../build/SteadyStateSection'
import SolutionSettingsSection from '../build/SolutionSettingsSection'
import FindingBox from '../build/FindingBox'
import type { Finding } from '../build/FindingBox'
import { validateHetBlock } from '../../lib/hetValidation'
import InlineConfirm from '../build/InlineConfirm'
import Blurb from '../build/Blurb'
import { SummaryText, ChecksRunContext } from '../build/kit'

// The workspace's build screen (design notes §4; form redesign of
// 2026-11-14, Docs/form_redesign_spec.md). From the top:
//   - the model's name, edited in place, and where it runs; under them the
//     function file (the Model section is gone, W1);
//   - Build · Monitor · Results, with the split Solve button at the right
//     (Solve runs the checks first; its arrow runs them alone), and under the
//     row a status line for the checks it ran (W3);
//   - on Build, a toolbar: Form | YAML, Download YAML (both views), the Greek
//     letters hint, and More (Reset form), asking first (W2);
//   - the sections, one open at a time: a dot (empty ring, filled when the
//     section holds something, red only after the checks found a problem in
//     it, W4), the name, and a one-line summary;
//   - Solve again at the foot, where the work ends (W3).
// Closing the tab with changes that were not downloaded brings up the
// browser's warning (§5.14).
//
// One component, two homes: the Workspace page (/workspace, after its entry
// screen) and the right pane of a tutorial (18a), where it opens with the
// tutorial's model already loaded. The narrow layouts follow the width of
// the workspace itself (container queries in index.css).

type View = 'form' | 'yaml'
// One list for the life of the page, so that the editor is not set up again on every keystroke.
const YAML_EXTENSIONS = [yamlLang(), yamlGreek]

export type SectionKey = 'agents' | 'markets' | 'exogenous' | 'parameters' | 'steady-state' | 'solution'
type Dot = 'empty' | 'has' | 'problem'
type Origin = 'top' | 'foot'

/** The server's answer when it will not solve the model (POST /api/admit). */
interface AdmitRefusal { id: string; title: string; message: string }

/** A registry message with its `code` spans set as code. */
function withCode(text: string): React.ReactNode[] {
  return text.split('`').map((part, i) =>
    i % 2 === 1 ? <code key={i} className="code-inline">{part}</code> : part)
}

const SECTION_LABEL: Record<SectionKey, string> = {
  'agents':       'Agents',
  'markets':      'Markets',
  'exogenous':    'Exogenous variables',
  'parameters':   'Parameters',
  'steady-state': 'Steady state',
  'solution':     'Solution settings',
}

/** The section a form key belongs to: editing it clears the section's mark
    from the last run of the checks, which no longer describes the model. */
function sectionOfKey(key: keyof ModelFormState): SectionKey | null {
  switch (key) {
    case 'agents': return 'agents'
    case 'markets': return 'markets'
    case 'variables': case 'exog_processes': return 'exogenous'
    case 'model_params': return 'parameters'
    case 'ss_initial': case 'ss_ending': case 'ss_same': return 'steady-state'
    case 'solution': case 'computational': return 'solution'
    default: return null   // the name, the function file
  }
}

const n = (k: number, one: string, many = one + 's') => `${k} ${k === 1 ? one : many}`

// ── Summaries: counts, not sample contents (§4.2, §5.4) ──────────────────────

// Nothing is declared up front: the symbols an agent may
// use are the ones every agent, market and exogenous variable determines.
function agentCtx(f: ModelFormState): SymbolContext {
  const names = new Set<string>()
  for (const a of f.agents) {
    for (const p of a.policies) names.add(p.variable)
    for (const c of a.constraints) names.add(c.multiplier)
    for (const d of a.definitions) names.add(d.defined_var)
    for (const g of a.aggregates) names.add(g.aggregate_var)
    for (const s of a.state_spec) { names.add(bareStateName(s.state)); if (s.envelope_var) names.add(s.envelope_var) }
  }
  for (const m of f.markets) names.add(m.clearing_var)
  const variables: Variable[] = [
    ...f.variables,
    ...[...names].filter(Boolean).map(name => ({ id: name, name, description: '' })),
  ]
  return { variables, params: f.model_params, functionFile: f.function_file }
}

/** The names "+ Add guess" offers: the model's aggregate variables and its
    STEADY() parameters (§5.11): what representative
    agents choose and define, what heterogeneous agents add up, the
    variables markets clear in, and the exogenous variables. */
function guessCandidates(f: ModelFormState): string[] {
  const out: string[] = []
  const add = (s: string) => { const t = s.trim(); if (t && !out.includes(t)) out.push(t) }
  for (const a of f.agents) {
    if (agentKind(a) === 'representative') {
      a.policies.forEach(p => add(p.variable))
      a.constraints.forEach(c => add(c.multiplier))
      a.definitions.forEach(d => add(d.defined_var))
    }
    a.aggregates.forEach(g => add(g.aggregate_var))
  }
  f.markets.forEach(m => add(m.clearing_var))
  // (An exogenous variable is not offered: no equation determines it, so it
  // is fixed, not guessed. Its row is under "Fixed".)
  f.model_params.filter(p => isSteady(p.value)).forEach(p => add(p.name))
  return out
}

const PATH_KIND: Record<string, string> = { AR1: 'AR(1)', constant: 'held constant', custom: 'path function' }

function ssPart(s: SSSpec): string {
  if (s.mode === 'provided') {
    const use = s.use.trim()
    return use === 'saved' ? 'saved steady state loaded' : use ? `loaded from ${use}` : 'no file named to load from'
  }
  const fixed = new Set(s.fixed.map(x => x.name.trim()).filter(Boolean)).size
  const guesses = new Set(s.guesses.map(x => x.name.trim()).filter(Boolean)).size
  return `${fixed} fixed · ${n(guesses, 'guess', 'guesses')}`
}
const ssHas = (s: SSSpec) => s.mode === 'provided' || s.fixed.length > 0 || s.guesses.length > 0

/** Whether a section has something written in it (the dot: an empty ring or
    a filled dot; this says nothing about whether it is right, §5.6), and its
    one-line summary. */
function summarize(key: SectionKey, f: ModelFormState): { has: boolean; text: string } {
  switch (key) {
    case 'agents':
      return f.agents.length ? { has: true, text: n(f.agents.length, 'agent') } : { has: false, text: 'none yet' }
    case 'markets':
      return f.markets.length ? { has: true, text: n(f.markets.length, 'market') } : { has: false, text: 'none yet' }
    case 'exogenous': {
      const vs = f.variables
      if (!vs.length) return { has: false, text: 'none yet' }
      const kinds = vs.map(v => f.exog_processes.find(p => p.variable_name === v.name)?.process_type).filter(Boolean) as string[]
      const counts = [...new Set(kinds)].map(k => ({ k, c: kinds.filter(x => x === k).length }))
      const kindText = counts.length === 1 && counts[0].c === vs.length
        ? [PATH_KIND[counts[0].k]]
        : counts.map(({ k, c }) => `${c} ${PATH_KIND[k]}`)
      return { has: true, text: [n(vs.length, 'exogenous variable'), ...kindText].join(' · ') }
    }
    case 'parameters': {
      if (!f.model_params.length) return { has: false, text: 'none yet' }
      const steady = f.model_params.filter(p => isSteady(p.value)).length
      return { has: true, text: [n(f.model_params.length, 'parameter'), steady ? `${steady} STEADY()` : ''].filter(Boolean).join(' · ') }
    }
    case 'steady-state': {
      const has = ssHas(f.ss_initial) || (!f.ss_same && ssHas(f.ss_ending))
      if (!has && f.ss_same) return { has: false, text: 'none yet' }
      const parts = [f.ss_same ? 'temporary shock' : 'permanent shock', ssPart(f.ss_initial)]
      if (!f.ss_same) parts.push(`ending: ${ssPart(f.ss_ending)}`)
      return { has, text: parts.join(' · ') }
    }
    case 'solution': {
      const s = f.solution
      const method = s.method === 'perturbation' ? 'perturbation' : 'perfect foresight'
      const solver = s.method === 'perfect_foresight' ? { gmres: 'GMRES', adaptive_richardson: 'adaptive Richardson', chord: 'chord', lm: 'Levenberg–Marquardt' }[s.solver] : ''
      const T = f.computational.T
      const decay = f.exog_processes.reduce((m, p) => Math.max(m, p.process_type === 'AR1' ? (parseFloat(p.rho ?? '') || 0) : 0), 0)
      const short = decay > 0 && T < Math.log(1e-4) / Math.log(decay)
      return { has: true, text: [method, solver, `T = ${T}`, short ? 'T may be too short' : ''].filter(Boolean).join(' · ') }
    }
  }
}

/** The section of the form for the section of the model file that Helix
    names in a finding (`check_model`: "agents", "exogenous_vars", …). */
const FILE_SECTION: Record<string, SectionKey> = {
  agents: 'agents', markets: 'markets', exogenous_vars: 'exogenous',
  parameters: 'parameters', steady_states: 'steady-state', solution: 'solution',
}

/** What the last run of the checks came to.
      passed — Helix's parser accepts the model;
      found  — the parser stopped at a problem: its one finding, and the
               section it concerns (null: none, the finding is shown under
               the status line);
      own    — the form's own ✕ marks stopped the run before anything was
               sent: how many, in which section, and their sentences.
    A failed run is shown in one box under the Solve row (FindingBox). */
type CheckOutcome =
  | { kind: 'passed' }
  | { kind: 'found'; finding: Finding; section: SectionKey | null }
  | { kind: 'own'; count: number; section: SectionKey; messages: string[] }

/** "1:12" — the elapsed clock while a solve runs (m:ss, as every clock time; look round 2026-12-13). */
const fmtElapsed = (secs: number) => {
  const t = Math.max(0, Math.floor(secs))
  return `${Math.floor(t / 60)}:${String(t % 60).padStart(2, '0')}`
}

const CARET = (
  <svg className="ws-caret" viewBox="0 0 10 10" aria-hidden="true"><path d="M3 1.5 7 5l-4 3.5" fill="none" stroke="currentColor" strokeWidth="1.4" /></svg>
)
const DOWNLOAD = (
  <svg viewBox="0 0 13 13" width="13" height="13" aria-hidden="true"><path d="M6.5 1v7.5M3 5.5l3.5 3.5L10 5.5M1.5 11.5h10" fill="none" stroke="currentColor" strokeWidth="1.3" /></svg>
)

// ── A section (§5.4, §5.6) ────────────────────────────────────────────────────

const DOT_TITLE: Record<Dot, string> = {
  empty: 'Empty',
  has: 'Has content',
  problem: 'A problem was found by the checks',
}

function SectionRow({ id, label, summary, dot, problems, own = false, open, onToggle, children, detail }: {
  id: SectionKey
  label: string
  summary: string
  dot: Dot
  problems: number          // problems the last run of the checks found here
  own?: boolean             // they are the form's own marks, not Helix's finding
  open: boolean
  onToggle: () => void
  children: React.ReactNode
  detail?: React.ReactNode  // shown under the header while the section is closed
}) {
  return (
    <section id={`ws-sec-${id}`} className={`ws-sec ${open ? 'open' : ''} ${dot === 'problem' ? 'problem' : ''}`}>
      <button type="button" className="ws-sec-head" onClick={onToggle} aria-expanded={open} aria-controls={`ws-body-${id}`}>
        <span className={`ws-dot ${dot}`} title={DOT_TITLE[dot]} role="img" aria-label={DOT_TITLE[dot]} />
        {CARET}
        <span className="ws-sec-title">{label}</span>
        <span className={`ws-sec-sum ${problems ? 'bad' : ''}`}>
          {problems ? (own ? `${n(problems, 'problem')} marked in the form` : `${n(problems, 'problem')} found by the checks`) : <SummaryText text={summary} />}
        </span>
      </button>
      {!open && detail}
      {open && <div className="ws-sec-body" id={`ws-body-${id}`}>{children}</div>}
    </section>
  )
}

// ── The workspace ─────────────────────────────────────────────────────────────

/** The model a workspace opens with: the form's reading of it, the text it
    was read from ('' when there is none), and whether it came from a file
    (an uploaded file fixes the layout). */
export interface WorkspaceModel {
  form: Partial<ModelFormState>
  yaml: string
  uploaded: boolean
  openSection?: SectionKey | null
  /** The model is a tutorial's file (it may have a saved steady state). */
  tutorial?: boolean
}

/** What a tutorial page can ask of the workspace beside it
    (Docs/tutorial_redesign_spec.md, T1 and T8). */
export interface WorkspaceControl {
  /** The YAML differs from the model as opened or as last downloaded. */
  isDirty(): boolean
  /** Download YAML, as the toolbar's button does. */
  downloadYaml(): void
  /** Show a part of the form: Build tab, Form view, its section open, the
      agent's tab, the named row open. `path` is a helix:opens path
      ("agents/Household/states/e", "steady-state/guesses/β"; "solve" is the
      Solve button, not pressed). Returns the element to scroll to, or null
      when the form cannot show it. */
  reveal(path: string): Promise<HTMLElement | null>
}

const frames = (n: number) => new Promise<void>(res => {
  const step = (k: number) => (k <= 0 ? res() : requestAnimationFrame(() => step(k - 1)))
  step(n)
})

/** The form a model opens with, as its own copy: edits never reach the
    model it came from, so Reset form can go back to it. */
const openingForm = (m: WorkspaceModel): ModelFormState => ({ ...emptyFormState(), ...structuredClone(m.form) })

export default function Workspace({
  model,
  sessionId: givenSessionId,
  onReset,
  onStartOver,
  compact = false,
  control,
}: {
  model: WorkspaceModel
  sessionId?: string
  /** Replaces what Reset form does. Without it, the form goes back to the
      model it opened with, and the solve and its results stay. */
  onReset?: () => void
  /** The Workspace page's way back to its entry screen. */
  onStartOver?: () => void
  /** Narrower padding, for a pane. */
  compact?: boolean
  /** Set to this workspace's control while it is mounted (a tutorial page). */
  control?: MutableRefObject<WorkspaceControl | null>
}) {
  const [view, setView]                   = useState<View>('form')
  const [formState, setFormState]         = useState<ModelFormState>(() => openingForm(model))
  const [yamlText, setYamlText]           = useState(model.yaml)
  const [yamlError, setYamlError]         = useState<string | null>(null)
  const [outcome, setOutcome]             = useState<CheckOutcome | null>(null)
  const [checking, setChecking]           = useState(false)
  const [checkOrigin, setCheckOrigin]     = useState<Origin>('top')
  // While a check waits on our servers: how many requests are ahead of it
  // (null: it is being read, or the server has no queue to ask about).
  const [ahead, setAhead]                 = useState<number | null>(null)
  // Sections the last run of the checks marked; editing one clears its mark.
  const [marked, setMarked]               = useState<Partial<Record<SectionKey, true>>>({})
  const [openSection, setOpenSection]     = useState<SectionKey | null>(model.openSection ?? null)
  const [pickedAgent, setPickedAgent]     = useState<string | null>(null)
  const [activeTab, setActiveTab]         = useState<WorkspaceTab>('build')
  const [moreOpen, setMoreOpen]           = useState(false)
  const [confirm, setConfirm]             = useState<'reset' | 'start' | 'leave' | null>(null)
  const [ownSessionId] = useState(() => crypto.randomUUID())
  const sessionId = givenSessionId ?? ownSessionId
  const moreRef = useRef<HTMLDivElement>(null)
  const rootRef = useRef<HTMLDivElement>(null)

  const { state: solveState, solve, reset: resetSolve, stop: stopSolve } = useSolveStream()

  // The elapsed clock while a solve is live (design sheet 2026-09-20).
  const solveLive = solveState.status === 'queued' || solveState.status === 'running'
  const [now, setNow] = useState(() => Date.now())
  useEffect(() => {
    if (!solveLive) return
    const id = setInterval(() => setNow(Date.now()), 1000)
    return () => clearInterval(id)
  }, [solveLive])

  const currentYaml = view === 'yaml' ? yamlText : buildYaml(formState)

  // Changes not downloaded (§5.14): the YAML differs from the model as it was
  // opened, as it was last downloaded, or as Reset form left it.
  const [cleanYaml, setCleanYaml] = useState(() => buildYaml(openingForm(model)))
  useUnsavedWarning(currentYaml !== cleanYaml)

  // Where the solver runs, and whether it will take this model (canvas 10a):
  // the server answers from the same check its solve route applies, so a
  // refusal shows as soon as the model is loaded or edited, before Solve.
  const serverMode = useServerMode()
  const capabilities = useServerCapabilities()
  // The function-file row: in the header when the server runs function files
  // (Helix on the reader's own computer) or the model names one; on the
  // Helix servers it is asked for from More (look round, 2026-12-13).
  const [functionFileAsked, setFunctionFileAsked] = useState(false)
  const [refusal, setRefusal] = useState<AdmitRefusal | null>(null)
  useEffect(() => {
    let dead = false
    const t = setTimeout(() => {
      fetch('/api/admit', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Helix-Session': sessionId },
        body: JSON.stringify({ yaml: currentYaml }),
      })
        .then(r => r.json())
        .then(d => {
          if (!dead) setRefusal(d.admitted === false ? { id: d.id, title: d.title, message: d.message } : null)
        })
        .catch(() => {}) // no answer: the solve route still checks
    }, 400)
    return () => { dead = true; clearTimeout(t) }
  }, [currentYaml, sessionId])

  const set = <K extends keyof ModelFormState>(key: K, val: ModelFormState[K]) => {
    setFormState(s => ({ ...s, [key]: val }))
    const sec = sectionOfKey(key)
    if (sec) setMarked(h => (h[sec] ? { ...h, [sec]: undefined } : h))
    // The last run of the checks no longer describes the model: its error
    // goes when its section is edited, or on any edit when it had no section.
    setOutcome(o => o && o.kind !== 'passed' && (o.section === null || o.section === sec) ? null : o)
  }

  const visibleSections: SectionKey[] = ['agents', 'markets', 'exogenous', 'parameters', 'steady-state', 'solution']

  const summaries = useMemo(() => {
    const out = {} as Record<SectionKey, { has: boolean; text: string }>
    for (const k of visibleSections) out[k] = summarize(k, formState)
    return out
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [formState, visibleSections.join('|')])

  // The section the last run of the checks marked, while it is still marked
  // (an edit in a section clears its mark: the result no longer describes it).
  const outcomeSection = outcome && outcome.kind !== 'passed' ? outcome.section : null
  const problemsIn = (k: SectionKey) =>
    !outcome || outcome.kind === 'passed' || outcomeSection !== k || !marked[k] ? 0
      : outcome.kind === 'own' ? outcome.count : 1

  const agentVars = useMemo(() => agentCtx(formState).variables, [formState])
  const candidates = useMemo(() => guessCandidates(formState), [formState])

  // Under the closed Agents section: one line per agent with what it carries.
  const agentDetail = formState.agents.length > 0 ? (
    <div className="ws-lines">
      {formState.agents.map(a => (
        <button key={a.id} type="button" onClick={() => { setPickedAgent(a.id ?? null); setOpenSection('agents') }}
          aria-label={`Open ${a.agent_name || 'unnamed agent'}`}>
          <span className="nm">{a.agent_name || <span className="text-paper-mute">unnamed agent</span>}</span>
          <span className="ln"><SummaryText text={agentLine(a)} /></span>
        </button>
      ))}
    </div>
  ) : null

  // Reset form: the model as it was opened (the tutorial's file, the uploaded
  // file, or the empty model with its name), in whichever view is showing.
  // Whether the checks have been run on this model: the form's own ✕ marks
  // stay hidden until then (kit.tsx, ChecksRunContext).
  const [checksRun, setChecksRun] = useState(false)
  const resetForm = () => {
    if (onReset) { onReset(); return }
    const form = openingForm(model)
    setFormState(form)
    setYamlText(view === 'yaml' ? buildYaml(form) : model.yaml)
    setYamlError(null)
    setOutcome(null); setMarked({}); setChecksRun(false)
    setOpenSection(model.openSection ?? null)
    setCleanYaml(buildYaml(form))
  }

  // Form ⇄ YAML: two views of one model, switchable at any time.
  const switchView = (v: View) => {
    if (v === view) return
    if (v === 'yaml') {
      setYamlText(buildYaml(formState))
      setYamlError(null)
      setView('yaml')
    } else {
      try {
        const parsed = parseYaml(yamlText)
        setFormState(s => ({ ...s, ...parsed }))
        setYamlError(null)
        setView('form')
      } catch (e) {
        setYamlError((e as Error).message)
      }
    }
  }

  // Runs the check. Resolves true when the model may be solved. The result is
  // shown under the Solve button that was pressed, and in the section it
  // concerns. Two steps (mock-up mockups/build-gate, 2026-12-03):
  //   1. the form's own ✕ marks: while there is one, nothing is sent and no
  //      worker is taken (Form view only; in the YAML view the text is the
  //      model, and the form has not read it);
  //   2. Helix's parser, on the server: `{ok: true}`, or its one finding.
  const runChecks = useCallback(async (origin: Origin): Promise<boolean> => {
    setChecksRun(true)   // from here on the form shows its own ✕ marks
    setActiveTab('build')
    setCheckOrigin(origin)
    setOutcome(null)
    const finish = (o: CheckOutcome) => {
      setOutcome(o)
      setMarked(o.kind !== 'passed' && o.section ? { [o.section]: true } : {})
      setChecking(false)
      return o.kind === 'passed'
    }

    if (view === 'form') {
      const ctx = agentCtx(formState)
      const own = formState.agents.flatMap(a =>
        validateHetBlock(a, ctx).filter(i => i.level === 'error').map(i => i.message))
      if (own.length > 0) return finish({ kind: 'own', count: own.length, section: 'agents', messages: own })
    }

    setChecking(true)
    setAhead(null)
    // On our servers a check may wait for a worker: ask where it stands.
    const look = setInterval(async () => {
      try {
        const r = await fetch(`/api/session?session=${encodeURIComponent(sessionId)}`)
        if (!r.ok) return
        const d = await r.json() as { queued?: boolean; place?: number | null }
        setAhead(d.queued && d.place != null ? Math.max(0, d.place - 1) : null)
      } catch { /* no queue to ask about */ }
    }, 2000)
    try {
      const res = await fetch('/api/precheck', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Helix-Session': sessionId },
        body: JSON.stringify({ yaml: currentYaml, session_id: sessionId }),
      })
      const data = await res.json() as {
        ok?: boolean
        finding?: Finding & { section?: string | null }
        id?: string, title?: string, message?: string, error?: string
      }
      if (data.ok === true) return finish({ kind: 'passed' })
      if (data.finding) {
        const sec = data.finding.section ? FILE_SECTION[data.finding.section] ?? null : null
        return finish({ kind: 'found', finding: data.finding, section: sec })
      }
      // A refusal of the site itself (its registry message), or an answer
      // that is not a check's: shown as it is, under the line.
      return finish({ kind: 'found', section: null, finding: {
        id: data.id ?? null, title: data.title ?? 'The model could not be checked',
        message: data.message ?? data.error ?? 'The server gave an answer that is not the result of a check.',
      } })
    } catch {
      return finish({ kind: 'found', section: null, finding: {
        id: null, title: 'The Helix server could not be reached',
        message: 'Check that Helix is running. On a computer of your own, Helix is started in Julia with `Helix.serve()`, and the Julia window must stay open while the workspace is in use.',
      } })
    } finally {
      clearInterval(look)
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [currentYaml, sessionId, view, formState])

  // Solve runs the checks first (Vasudeva, 2026-11-02). A check that fails
  // keeps the model on Build, with the results under the button and in the
  // sections; otherwise the solve starts and the Monitor tab opens (13a).
  // The names and descriptions of the model as solved, for the Results
  // figures (lib/modelDescriptions): taken when Solve is clicked.
  const [solvedDescriptions, setSolvedDescriptions] = useState<Record<string, string>>({})
  const handleSolve = useCallback(async (origin: Origin) => {
    const yaml = currentYaml
    if (!(await runChecks(origin))) return
    setSolvedDescriptions(modelDescriptions(formState))
    resetSolve()
    setActiveTab('monitor')
    solve(yaml, sessionId)
  }, [currentYaml, formState, sessionId, solve, resetSolve, runChecks])

  // Download YAML: in the YAML view the editor's text as it stands (it may
  // hold an edit not yet read into the form); in the Form view the form's YAML.
  const downloadYaml = () => {
    const blob = new Blob([currentYaml], { type: 'text/yaml' })
    const url  = URL.createObjectURL(blob)
    const a    = document.createElement('a')
    a.href = url
    a.download = (formState.model_name || 'model') + '.yaml'
    a.click()
    URL.revokeObjectURL(url)
    setCleanYaml(currentYaml)
  }

  // A tutorial page drives the form from its text (T1) and asks before it
  // replaces an edited model (T8).
  useImperativeHandle(control, () => ({
    isDirty: () => currentYaml !== cleanYaml,
    downloadYaml,
    reveal: async (path: string) => {
      const parts = path.split('/').filter(Boolean)
      const sec = parts[0] as SectionKey
      setActiveTab('build')
      if (sec === ('solve' as SectionKey)) {
        await frames(2)
        return rootRef.current?.querySelector<HTMLElement>('.ws-solve') ?? null
      }
      if (view === 'yaml') switchView('form')
      if (!visibleSections.includes(sec)) { console.warn(`helix:opens ${path}: no section "${sec}" in this form`); return null }
      setOpenSection(sec)
      if (sec === 'agents' && parts[1]) {
        const a = formState.agents.find(x => x.agent_name === parts[1])
        if (a) setPickedAgent(a.id ?? null)
        else console.warn(`helix:opens ${path}: no agent "${parts[1]}"`)
      }
      await frames(2)
      const root = rootRef.current
      const secEl = root?.querySelector<HTMLElement>(`#ws-sec-${sec}`) ?? null
      if (!root || !secEl) return secEl
      const byLabel = (sel: string, label: string) =>
        [...secEl.querySelectorAll<HTMLElement>(sel)].find(e => e.getAttribute('aria-label') === label) ?? null
      let table: string | null = null
      let row: string | null = null
      if (sec === 'agents' && parts[2]) {
        const kinds: Record<string, [string, string]> = {
          states: ['States', 'state'], policies: ['Policies', 'policy'], constraints: ['Constraints', 'constraint'],
          definitions: ['Definitions', 'definition'], aggregates: ['Aggregates', 'aggregate'],
        }
        const k = kinds[parts[2]]
        if (k) { table = `${k[0]} of ${parts[1]}`; if (parts[3]) row = `Edit ${k[1]} ${parts.slice(3).join('/')}` }
      } else if (sec === 'steady-state' && parts[1]) {
        const initial = [...secEl.querySelectorAll<HTMLElement>('[role=tab]')].find(t => t.textContent?.trim() === 'Initial steady state')
        if (initial && initial.getAttribute('aria-selected') !== 'true') { initial.click(); await frames(2) }
        const guesses = parts[1] === 'guesses'
        table = guesses ? 'Guesses for the initial steady state' : 'Fixed values of the initial steady state'
        if (parts[2]) row = `${guesses ? 'Edit guess for' : 'Edit fixed value'} ${parts.slice(2).join('/')}`
      } else if (parts[1]) {
        const single: Record<string, [string, string]> = {
          markets: ['Markets', 'market'], exogenous: ['Exogenous variables', 'exogenous variable'], parameters: ['Parameters', 'parameter'],
        }
        const k = single[sec]
        if (k) { table = k[0]; row = `Edit ${k[1]} ${parts.slice(1).join('/')}` }
      }
      let el: HTMLElement = secEl
      const t = table ? byLabel('.ft', table) : null
      if (table && !t) console.warn(`helix:opens ${path}: no table "${table}"`)
      if (t) el = t
      if (row) {
        const r = byLabel('.ft-row', row)
        // A row already open has fields, not its label: find it by its name.
        const name = row.replace(/^Edit (state|policy|constraint|definition|aggregate|market|exogenous variable|parameter|fixed value|guess for) /, '')
        const already = r ? null : [...(t ?? secEl).querySelectorAll<HTMLElement>('.ft-row-wrap.open')]
          .find(w => w.querySelector<HTMLInputElement | HTMLSelectElement>('input, select')?.value === name) ?? null
        if (already) el = already
        else if (!r) console.warn(`helix:opens ${path}: no row "${row}"`)
        else {
          const wrap = r.closest<HTMLElement>('.ft-row-wrap')
          const list = wrap?.parentElement
          const at = wrap && list ? [...list.children].indexOf(wrap) : -1
          if (wrap?.classList.contains('rest')) { r.click(); await frames(2) }
          el = (list && at >= 0 ? list.children[at] as HTMLElement : null) ?? wrap ?? r
        }
      }
      return el
    },
  }))

  // The More menu: a click elsewhere or Escape closes it.
  useEffect(() => {
    if (!moreOpen) return
    moreRef.current?.querySelector<HTMLButtonElement>('[role=menuitem]')?.focus()
    const onDown = (e: MouseEvent) => { if (!moreRef.current?.contains(e.target as Node)) setMoreOpen(false) }
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setMoreOpen(false) }
    document.addEventListener('mousedown', onDown)
    document.addEventListener('keydown', onKey)
    return () => { document.removeEventListener('mousedown', onDown); document.removeEventListener('keydown', onKey) }
  }, [moreOpen])

  const failed = solveState.status === 'failed' || solveState.status === 'error' || solveState.status === 'cancelled'
  const live = solveState.status === 'queued' || solveState.status === 'running'
  // The Results tab opens only after a solve that converged (Vasudeva,
  // 2026-12-09). The server's `results` event says `converged: false` after a
  // steady state that stopped (no paths at all) and after a perfect-foresight
  // search that did not converge (the last iterate, which is not a solution).
  const resultsOpen = solveState.results != null && solveState.results.converged

  const toggle = (k: SectionKey) => setOpenSection(o => (o === k ? null : k))
  const openAndShow = (k: SectionKey) => {
    setOpenSection(k)
    setTimeout(() => document.getElementById(`ws-sec-${k}`)?.scrollIntoView({ behavior: 'smooth', block: 'start' }), 60)
  }

  // ── The Solve button, or the clock and Stop while a solve runs ─────────────
  const solveControls = (origin: Origin) => live ? (
    <span className="inline-flex items-center gap-3">
      <span className="font-plexmono text-[12.5px] text-ink-muted tabular-nums">
        {fmtElapsed(solveState.startedAt != null ? (now - solveState.startedAt) / 1000 : 0)} elapsed
      </span>
      <button
        type="button"
        onClick={stopSolve}
        disabled={solveState.stopping}
        className="font-spectral text-[15px] text-oxblood bg-paper border border-oxblood-border rounded-[3px] px-[18px] py-[7px] hover:bg-oxblood-tint transition-colors disabled:text-paper-mute disabled:border-paper-field disabled:cursor-default"
      >
        {solveState.stopping ? 'Stopping…' : 'Stop'}
      </button>
    </span>
  ) : (
    <SolveButton
      onSolve={() => { handleSolve(origin) }}
      solveDisabled={refusal !== null || checking}
      solveTitle={refusal !== null ? refusal.title : ''}
      checking={checking && checkOrigin === origin}
      label={origin === 'top' ? 'Solve' : 'Solve, at the foot of the form'}
    />
  )

  // ── The line under the Solve button that ran the checks: only while they
  //    run, and when they passed. An error is not said here: it has its box.
  const status = (origin: Origin) => {
    if (checkOrigin !== origin) return null
    if (checking) {
      return (
        <div className="ws-status" role="status">
          {ahead == null ? 'Reading the model…'
            : ahead === 0 ? 'Waiting for a free worker. This request is the next one.'
            : `Waiting for a free worker. ${n(ahead, 'request is', 'requests are')} ahead of this one.`}
        </div>
      )
    }
    if (outcome?.kind !== 'passed') return null
    return <div className="ws-status" role="status"><span className="ok">The checks passed.</span> The model can be solved.</div>
  }

  // ── The one box for an error that stopped the model (FindingBox): under the
  //    Solve row, as wide as the form, whichever Solve button was pressed. It
  //    is brought into view when it appears.
  const errorBoxRef = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (outcome && outcome.kind !== 'passed') errorBoxRef.current?.scrollIntoView({ behavior: 'smooth', block: 'nearest' })
  }, [outcome])
  const errorBox = !checking && outcome && outcome.kind !== 'passed' ? (
    <div ref={errorBoxRef}>
      <FindingBox
        section={outcome.section ? SECTION_LABEL[outcome.section] : null}
        onOpenSection={outcome.section ? (k => () => openAndShow(k))(outcome.section) : undefined}
        finding={outcome.kind === 'found' ? outcome.finding : undefined}
        own={outcome.kind === 'own' ? outcome.messages : undefined}
      />
    </div>
  ) : null

  const functionFilesAllowed = capabilities?.function_files ?? true
  // The row is shown once a model has a function file, or once "Add function
  // file" is chosen under More, on Helix servers and on an installed copy
  // alike (Vasudeva 2026-12-15; before, an installed copy always showed it).
  const showFunctionFile = !!formState.function_file || functionFileAsked
  const method = formState.solution.method === 'perturbation' ? 'Perturbation' : 'Perfect foresight'
  const where = serverMode === 'local' ? 'solved on your own computer' : 'solved on Helix servers'

  return (
    <ChecksRunContext.Provider value={checksRun}>
    <div className="ws-root" ref={rootRef}>
    <div className={`ws-pad ${compact ? 'compact' : ''}`}>
      {/* Header, row 1 (look round, 2026-12-13): the model's name, edited in
          place, and where it runs; at the right More, Check model and Solve.
          Row 2 is the tabs, with Download YAML and Form | YAML on Build. */}
      {/* The way back to the first screen of the workspace, on every tab
          (round 2, 6.3). It asks first when there are changes that were not
          downloaded, and while a solve runs (leaving stops the solve). Not shown where there is no first screen to go back to
          (the pane of a tutorial). */}
      {onStartOver && (
        <p className="ws-crumb">
          <button type="button" onClick={() => { if (live) setConfirm('leave'); else if (currentYaml !== cleanYaml) setConfirm('start'); else onStartOver() }}>← Workspace</button>
        </p>
      )}
      <div className="ws-top">
        <div className="ws-top-l">
          <input className="ws-name" aria-label="Name of the model" placeholder="Model Name"
            value={formState.model_name} onChange={e => set('model_name', e.target.value)} />
          <span className="ws-where">
            <span className={`dot ${serverMode === 'local' ? 'local' : ''}`} />
            {serverMode === 'local' ? 'Runs on your own computer' : 'Runs on Helix servers'}
          </span>
        </div>
        <div className="ws-acts">
          {activeTab === 'build' && !live && (
            <>
              <div ref={moreRef} className="relative">
                <button type="button" className="btn-quiet" aria-haspopup="menu" aria-expanded={moreOpen} onClick={() => setMoreOpen(o => !o)}>
                  More
                  <svg width="9" height="6" viewBox="0 0 9 6" aria-hidden="true"><path d="M0 0h9L4.5 6z" fill="currentColor" /></svg>
                </button>
                {moreOpen && (
                  <div role="menu" className="ws-menu ws-menu-more top-[calc(100%+6px)]">
                    <button type="button" role="menuitem" onClick={() => { setMoreOpen(false); setConfirm('reset') }}>
                      Reset form<span className="sub">Go back to the model as it was opened</span>
                    </button>
                    {!showFunctionFile && (
                      <button type="button" role="menuitem" onClick={() => { setMoreOpen(false); setFunctionFileAsked(true) }}>
                        Add function file<span className="sub">Only with Helix on your own computer</span>
                      </button>
                    )}
                  </div>
                )}
              </div>
              <button type="button" className="btn-quiet" disabled={checking} onClick={() => { runChecks('top') }}
                title="Runs the checks that Solve runs first. Nothing is solved.">
                Check model
              </button>
            </>
          )}
          <div className="ws-solve-wrap">{solveControls('top')}</div>
        </div>
      </div>
      {/* The function file: in the header when Helix runs on the reader's own
          computer or the model names one; otherwise behind More. */}
      {showFunctionFile && (
        <FunctionFileField value={formState.function_file} sessionId={sessionId}
          allowed={functionFilesAllowed}
          onChange={name => set('function_file', name)}>
        </FunctionFileField>
      )}

      {/* The server will not solve this model (canvas 10a, the red refusal). */}
      {refusal && (
        <div className="border border-oxblood-border bg-oxblood-tint rounded-wp-lg px-4 py-3.5 my-3 max-w-[80ch]">
          <div className="font-spectral text-[16.5px] mb-1 text-status-blocks">{refusal.title}</div>
          <p className="text-[15px] leading-[1.65] text-ink-body">
            {withCode(refusal.message)}{' '}
            <Link to="/ways-to-run#local" className="wp-link whitespace-nowrap">Ways to run Helix →</Link>
          </p>
        </div>
      )}

      <div className="ws-tabs-row">
        <WorkspaceTabs
          bare
          active={activeTab}
          onSelect={setActiveTab}
          monitorEnabled={solveState.status !== 'idle'}
          monitorLive={live}
          monitorFailed={failed}
          resultsEnabled={resultsOpen}
        />
        {activeTab === 'build' && (
          <div className="ws-tabs-right">
            <button type="button" className="btn-quiet" onClick={downloadYaml}>{DOWNLOAD}Download YAML</button>
            <div className="ws-seg" role="group" aria-label="View as">
              <button type="button" aria-pressed={view === 'form'} onClick={() => switchView('form')}>Form</button>
              <button type="button" aria-pressed={view === 'yaml'} onClick={() => switchView('yaml')}>YAML</button>
            </div>
          </div>
        )}
      </div>
      {activeTab === 'build' && <div className="pt-[10px] empty:hidden">{status('top')}</div>}
      {activeTab === 'build' && errorBox}

      {/* The question before a model is closed or reset: under the header, on
          any tab (the way back is on every tab; round 2, 6.3). */}
      {(activeTab === 'build' || confirm) && <div className="pt-[14px]" />}
      {confirm && (
        <InlineConfirm className="mb-[14px]"
          message={confirm === 'reset'
            ? 'Discard the changes and go back to the model as it was opened?'
            : confirm === 'leave'
              // Leaving closes the workspace, which stops the solve (useSolveStream).
              ? (currentYaml !== cleanYaml
                ? 'A solve is running. Leaving this model stops the solve, and changes that were not downloaded are lost.'
                : 'A solve is running. Leaving this model stops the solve.')
              : 'Close this model? Changes that were not downloaded are lost.'}
          confirmLabel={confirm === 'leave' ? 'Stop the solve and leave' : 'Discard changes'}
          onDownload={confirm === 'leave' && currentYaml === cleanYaml ? undefined : downloadYaml}
          onConfirm={() => {
            const what = confirm
            setConfirm(null)
            if (what === 'reset') resetForm()
            else onStartOver?.()
          }}
          onCancel={() => setConfirm(null)} />
      )}

      {activeTab === 'monitor' && (
        <div className="pt-6">
          <MonitorTab state={solveState} onViewResults={() => setActiveTab('results')} onBackToModel={() => setActiveTab('build')} />
        </div>
      )}
      {activeTab === 'results' && resultsOpen && (
        <div className="pt-6">
          <ResultsTab
            state={solveState}
            sessionId={sessionId}
            descriptions={solvedDescriptions}
            onShowMonitor={() => setActiveTab('monitor')}
          />
        </div>
      )}

      {activeTab === 'build' && view === 'yaml' && (
        <div className="space-y-4">
          <div className="bg-paper border border-paper-rule rounded-wp-lg overflow-hidden">
            <div className="print-strip flex items-center">
              <span className="normal-case tracking-normal text-paper-mute">edits here are copied to the form when you switch views</span>
            </div>
            <CodeMirror
              value={yamlText}
              height="560px"
              extensions={YAML_EXTENSIONS}
              onChange={setYamlText}
              theme={yamlTheme}
              basicSetup={{ lineNumbers: true, foldGutter: true }}
            />
          </div>
          {yamlError && (
            <div className="border border-status-lookrule bg-status-lookbg rounded-wp-lg px-4 py-3 text-[15px] text-status-looktext">
              <span className="eyebrow mr-2">Worth a look</span>
              The YAML could not be read back into the form: {yamlError}. The YAML view stays open until the YAML can be read.
            </div>
          )}
        </div>
      )}

      {activeTab === 'build' && view === 'form' && (
        <>
          <div className="ws-legend">
            <span aria-hidden="true"><span className="ws-dot has" />Has content</span>
            <span aria-hidden="true"><span className="ws-dot empty" />Empty</span>
            <span aria-hidden="true"><span className="ws-dot problem" />A problem was found by the checks</span>
          </div>
          <div className="grid gap-[12px]">
            {visibleSections.map(k => {
              const s = summaries[k]
              const errs = problemsIn(k)
              const common = {
                id: k, label: SECTION_LABEL[k], summary: s.text, problems: errs,
                own: outcome?.kind === 'own',
                dot: (errs ? 'problem' : s.has ? 'has' : 'empty') as Dot,
                open: openSection === k, onToggle: () => toggle(k),
              }
              switch (k) {
                case 'agents':
                  return (
                    <SectionRow key={k} {...common} detail={agentDetail}>
                      <Blurb id="agents" />
                      <AgentsSection
                        agents={formState.agents}
                        variables={agentVars}
                        params={formState.model_params}
                        functionFile={formState.function_file}
                        selectedId={pickedAgent}
                        onSelect={setPickedAgent}
                        onChange={a => set('agents', a)}
                      />
                    </SectionRow>
                  )
                case 'markets':
                  return (
                    <SectionRow key={k} {...common}>
                      <Blurb id="markets" />
                      <MarketsSection markets={formState.markets} onChange={m => set('markets', m)} />
                    </SectionRow>
                  )
                case 'exogenous':
                  return (
                    <SectionRow key={k} {...common}>
                      <Blurb id="exogenous" />
                      <VariablesSection
                        variables={formState.variables}
                        exogProcesses={formState.exog_processes}
                        onChange={v => set('variables', v)}
                        onExogChange={p => set('exog_processes', p)}
                        fixedValue={name => fixedValueOf(formState, name)}
                      />
                    </SectionRow>
                  )
                case 'parameters':
                  return (
                    <SectionRow key={k} {...common}>
                      <Blurb id="parameters" />
                      <ParametersSection
                        params={formState.model_params}
                        onParamsChange={p => set('model_params', p)}
                        onOpenSteadyState={() => openAndShow('steady-state')}
                      />
                    </SectionRow>
                  )
                case 'steady-state':
                  return (
                    <SectionRow key={k} {...common}>
                      <Blurb id="steady-state" />
                      <SteadyStateSection
                        ssInitial={formState.ss_initial}
                        ssEnding={formState.ss_ending}
                        ssSame={formState.ss_same}
                        onInitialChange={ss => set('ss_initial', ss)}
                        onEndingChange={ss => set('ss_ending', ss)}
                        onSameChange={same => set('ss_same', same)}
                        capabilities={capabilities}
                        sessionId={sessionId}
                        candidates={candidates}
                        tutorial={model.tutorial ?? false}
                        exogenous={formState.variables.map(v => v.name)}
                      />
                    </SectionRow>
                  )
                case 'solution':
                  return (
                    <SectionRow key={k} {...common}>
                      <Blurb id="solution" />
                      <SolutionSettingsSection
                        settings={formState.solution}
                        computational={formState.computational}
                        onChange={s => set('solution', s)}
                        onCompChange={c => set('computational', c)}
                      />
                    </SectionRow>
                  )
              }
            })}
          </div>

          {/* Solve again, where the work ends (W3). */}
          <div className="ws-foot">
            <p className="what">
              {method} · <span className="helix-expr">T</span> = {formState.computational.T} · <span className="where">{where}</span>
            </p>
            <div className="right">
              <div className="ws-foot-acts">
                {!live && (
                  <button type="button" className="btn-quiet" disabled={checking} onClick={() => { runChecks('foot') }}
                    title="Runs the checks that Solve runs first. Nothing is solved.">
                    Check model
                  </button>
                )}
                <div className="ws-solve-wrap">{solveControls('foot')}</div>
              </div>
              {status('foot')}
            </div>
          </div>
        </>
      )}
    </div>
    </div>
    </ChecksRunContext.Provider>
  )
}
