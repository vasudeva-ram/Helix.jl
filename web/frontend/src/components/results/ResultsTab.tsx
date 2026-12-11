// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useEffect, useState } from 'react'
import type { SolveState } from '../../hooks/useSolveStream'
import type { ResultVariable } from '../../types/model'
import PathsView from './PathsView'
import ValuesView from './ValuesView'
import DistributionView from './DistributionView'
import PoliciesView from './PoliciesView'
import InequalityView from './InequalityView'
import DownloadAllButton from './DownloadAllButton'
import { apiUrl, useJson, type SSChoices, type SSOptions } from './ss'

// The Results tab (redesign of 2026-11-22, Docs/results_redesign_spec.md §4.1):
// the views chosen with tiles in two groups — TRANSITION (Paths) and STEADY
// STATE (Values, Distribution, Policies, Inequality) — each tile a small
// drawing above its name, the group names in the options panel's
// section-label style. A model whose agent has no distribution shows Paths and
// Values only. Download results at the right of the row. The distribution
// through time (DistributionsView.tsx) stays off the tabs (Vasudeva,
// 2026-11-06); the file is kept.

type View = 'paths' | 'values' | 'dist' | 'pol' | 'ineq'

const GLYPH: Record<View, JSX.Element> = {
  paths: (<><path d="M2 8 H40" strokeDasharray="2 2.5" strokeWidth="1" /><path d="M2 8 C6 8 7 20 12 20 S20 13 26 10.5 S36 8.6 40 8.3" /></>),
  values: (<><path d="M2 4 H40 M2 11 H40 M2 18 H40" strokeWidth="1" /><path d="M2 4 H14 M2 11 H11 M2 18 H16 M30 4 H40 M27 11 H40 M32 18 H40" strokeWidth="2" /></>),
  dist: (<><path d="M2 21 H40" strokeWidth="1" /><path d="M4 21 V7 M10 21 V5 M16 21 V9 M22 21 V12 M28 21 V15 M34 21 V17.5 M39 21 V19" strokeWidth="3.2" strokeLinecap="butt" /></>),
  pol: (<><path d="M2 21 H40" strokeWidth="1" /><path d="M3 18 C12 16 22 11 39 3" /><path d="M3 20 C14 19 24 16 39 10" strokeOpacity=".55" /></>),
  ineq: (<><path d="M3 21 L39 3" strokeDasharray="2 2.5" strokeWidth="1" /><path d="M3 21 C20 20.5 31 16 39 3" /></>),
}
const LABEL: Record<View, string> = { paths: 'Paths', values: 'Values', dist: 'Distribution', pol: 'Policies', ineq: 'Inequality' }

export default function ResultsTab({
  state,
  sessionId,
  onShowMonitor,
}: {
  state: SolveState
  sessionId: string
  descriptions?: Record<string, string>   // name → description, of the model as solved (the options carry the file's own)
  onShowMonitor?: () => void
}) {
  const [view, setView] = useState<View>('paths')
  const r = state.results
  const hasSequences = !!r?.sequences && Object.keys(r.sequences).length > 0
  const opts = useJson<SSOptions>(r && hasSequences ? apiUrl('options', { id: sessionId }) : null)
  const o = opts.data
  // The choices the steady-state views share (kept when the view changes).
  const [ch, setChState] = useState<SSChoices>({ which: 'initial', across: '', range: 'support', sep: true })
  const setCh = (c: Partial<SSChoices>) => setChState(prev => ({ ...prev, ...c }))
  useEffect(() => {
    if (o && !ch.across) {
      const e = o.dimensions.find(d => d.type === 'endogenous')
      if (e) setCh({ across: e.name })
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [o])

  if (!r) {
    return (
      <div className="bg-paper rounded-lg border border-paper-rule p-6">
        <p className="font-spectral text-[15.5px] italic text-paper-mute">
          There are no results yet. The model must be solved first.
        </p>
      </div>
    )
  }

  const converged = state.status === 'converged'

  // 17c: a stopped solve carries no transition results — the Results tab
  // explains its own emptiness rather than being blank, and hands the reader
  // back to what Helix reported.
  if (!hasSequences) {
    const failedStage = state.stages.find(st => st.status === 'failed' || st.status === 'cancelled')
    const where = failedStage ? ` The last solve stopped at ${failedStage.title.toLowerCase()}.` : ''
    return (
      <div className="bg-paper rounded-lg border border-paper-rule p-6">
        <p className="font-spectral text-[15.5px] text-ink">
          Nothing to show.{where}{' '}
          {onShowMonitor && (
            <button onClick={onShowMonitor} className="text-oxblood hover:underline">
              See what it reported →
            </button>
          )}
        </p>
      </div>
    )
  }

  // Rail fallback for payloads that predate the variables metadata.
  const variables: ResultVariable[] =
    r.variables ??
    Object.keys(r.sequences).map(name => ({ name, description: '', distributional: false }))

  const hasDist = !!o?.has_distribution
  const steady: View[] = hasDist ? ['values', 'dist', 'pol', 'ineq'] : ['values']
  const current: View = view !== 'paths' && !steady.includes(view) ? 'values' : view
  const groups: [string, View[]][] = [['Transition', ['paths']], ['Steady state', steady]]

  const chooser = (
    <div className="flex flex-wrap gap-x-[30px] gap-y-4 items-end mb-6 pb-[22px] border-b border-paper-rule">
      {groups.map(([g, vs]) => (
        <div key={g} role="tablist" aria-label={g}>
          <div className="font-plexmono text-[12px] uppercase tracking-[0.08em] text-oxblood mb-[9px]">{g}</div>
          <div className="ss-tiles flex flex-wrap gap-[10px]">
            {vs.map(v => (
              <button key={v} type="button" role="tab" aria-selected={current === v} className="ss-tile" onClick={() => setView(v)}>
                <svg width="42" height="24" viewBox="0 0 42 24" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" aria-hidden="true">
                  {GLYPH[v]}
                </svg>
                {LABEL[v]}
              </button>
            ))}
          </div>
        </div>
      ))}
      <span className="ml-auto self-end">
        <DownloadAllButton sessionId={sessionId} />
      </span>
    </div>
  )

  return (
    <div className="bg-paper rounded-lg border border-paper-rule p-6 [container-type:inline-size] [container-name:results]">
      {chooser}

      {!converged && (
        <p className="font-plexmono text-[12.5px] text-oxblood -mt-3 mb-4">
          ✗ did not converge — these paths are the last iterate
          {r.final_residual != null && `, ‖f‖ = ${r.final_residual.toExponential(1)}`}
        </p>
      )}

      {current === 'paths' && (
        <PathsView sequences={r.sequences} variables={variables} ssValues={state.ssValues} options={o} method={r.method} />
      )}
      {current !== 'paths' && !o && (
        opts.error
          ? <p className="font-plexmono text-[13px] text-oxblood py-3 whitespace-pre-wrap">{opts.error}</p>
          : <p className="font-spectral text-[14.5px] italic text-paper-mute py-3">loading…</p>
      )}
      {o && current === 'values' && <ValuesView sessionId={sessionId} o={o} ch={ch} setCh={setCh} />}
      {o && hasDist && current === 'dist' && <DistributionView sessionId={sessionId} o={o} ch={ch} setCh={setCh} />}
      {o && hasDist && current === 'pol' && <PoliciesView sessionId={sessionId} o={o} ch={ch} setCh={setCh} />}
      {o && hasDist && current === 'ineq' && <InequalityView sessionId={sessionId} o={o} ch={ch} setCh={setCh} />}
    </div>
  )
}
