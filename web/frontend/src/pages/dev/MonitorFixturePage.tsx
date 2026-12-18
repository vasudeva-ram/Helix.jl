// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// Dev only (not in the production build): the Monitor rendered from a canned
// SolveState, so the look can be iterated without paying for a solve.
//   /dev/monitor?state=running   the Krusell-Smith mock-up mid-Jacobian
//   /dev/monitor?state=solved    a finished NK2 run (feed as printed 2026-09-20)

import { useSearchParams } from 'react-router-dom'
import type { SolveState } from '../../hooks/useSolveStream'
import type { MonitorMessage, StageState } from '../../types/model'
import MonitorTab from '../../components/monitor/MonitorTab'
import WorkspaceTabs from '../../components/workspace/WorkspaceTabs'
import SolveButton from '../../components/workspace/SolveButton'

const base = (): SolveState => ({
  status: 'idle', stages: [], ssValues: {}, messages: [], search: null, logLines: [],
  results: null, errorMessage: null, sessionId: 'dev', jobId: null, queuePosition: null, queuePlace: null, stopping: false, startedAt: null,
  worker: null, sessionKind: null, compiling: false, summary: null,
})

const msg = (t: number, text: string, extra: Partial<MonitorMessage> = {}): MonitorMessage => ({ class: 'print', text, t, ...extra })
const sep = (t: number, text: string): MonitorMessage => ({ class: 'stage', text, t })

function running(): SolveState {
  const now = Date.now()
  const stages: StageState[] = [
    { stage: 'model_setup',      title: 'Parsing the model', status: 'done', seconds: 2 },
    { stage: 'reduction',        title: 'Model reduction',   status: 'done', seconds: 19 },
    { stage: 'ss_initial',       title: 'Steady state',      status: 'done', seconds: 34 },
    { stage: 'jacobian',         title: 'Jacobian',          status: 'running', startedAt: now - 17000 },
    { stage: 'transition_solve', title: 'Transition path',   status: 'pending' },
  ]
  return {
    ...base(), status: 'running', stages, startedAt: now - 72000, jobId: 'dev',
    messages: [
      msg(2, 'Model read: 15 equations, 15 unknowns.'),
      msg(21, 'Reduced to 2 equations in 2 unknowns.', { sub: 'Thirteen were solved in sequence and are recovered from those two. K and Z are what the solver searches over.' }),
      msg(55, 'Steady state found in 9 iterations.', { sub: 'K = 11.4083 · r = 0.0102 · w = 1.1957' }),
      msg(72, 'Building the Jacobian…', { pre: true }),
    ],
    search: { mode: 'iter', iter: 3, alpha: 1, since: Date.now() - 6000 },
  }
}

function solved(): SolveState {
  const stages: StageState[] = [
    { stage: 'model_setup',      title: 'Model setup',          status: 'done', seconds: 30.0 },
    { stage: 'ss_initial',       title: 'Initial steady state', status: 'done', seconds: 28.6 },
    { stage: 'ss_ending',        title: 'Ending steady state',  status: 'done', seconds: 0.0 },
    { stage: 'jacobian',         title: 'Jacobian',             status: 'done', seconds: 63.9 },
    { stage: 'transition_solve', title: 'Transition solve',     status: 'done', seconds: 5.5 },
    { stage: 'results',          title: 'Results',              status: 'done', seconds: 0.1 },
  ]
  return {
    ...base(), status: 'converged', stages, jobId: 'dev',
    // The summary's figures and a stand-in for the results, so that the heading
    // ("Model solved in …") and View results show as after a real solve.
    summary: { seconds: 128.1, compile: 96 }, results: {} as SolveState['results'],
    messages: [
      sep(59, 'Ending steady state'),
      msg(59, 'Same as initial (transitory experiment)', { indent: 1 }),
      sep(59, 'Jacobian'),
      msg(59, 'Original system:   13 unknowns × 299 periods', { indent: 1 }),
      msg(59, '└ Jacobian size: 3887×3887', { indent: 2 }),
      msg(59, 'Reduced system:    3 unknowns × 299 periods', { indent: 1 }),
      msg(59, '└ Remaining unknowns: Ld, π, C', { indent: 2 }),
      msg(59, '└ Jacobian size: 897×897', { indent: 2 }),
      msg(77, '✓ Heterogeneous agent differentiated  (11.8 s)', { indent: 1 }),
      msg(78, '✓ Jacobian generated  (total time: 12.2 s)', { indent: 1 }),
      sep(122, 'Transition solve'),
      msg(123, 'System:     3 unknowns × 299 periods (reduced)', { indent: 1 }),
      msg(123, 'Method:     perturbation', { indent: 1 }),
      msg(123, '                     └ 1 shock: ε_m', { indent: 21 }),
      msg(123, '  Solver:            Newton, until ‖F‖ ≤ 1.0e-8', { indent: 1 }),
      msg(128, '✓ Solved  joint ‖ΔFo‖ = 8.2e-2   (1 LU back-solve, 4.46 s)', { indent: 1 }),
      msg(128, 'Model solved.'),
    ],
  }
}

export default function MonitorFixturePage() {
  const [params] = useSearchParams()
  const state = params.get('state') === 'solved' ? solved() : running()
  const live = state.status === 'running'
  return (
    <div className="px-5 rail:px-10 py-6 max-w-[1240px]">
      <div className="flex items-center gap-x-4 pb-4 mb-1">
        <span className="font-spectral text-[19px] text-ink">Krusell–Smith</span>
        <span className="inline-flex items-center gap-[7px] bg-paper-2 border border-paper-inner2 rounded-[3px] px-[9px] py-[3px] font-plexmono text-[12px] text-ink-muted">
          <span className="inline-block w-[6px] h-[6px] rounded-full bg-paper-mute" /> Runs on Helix servers
        </span>
      </div>
      <WorkspaceTabs active="monitor" onSelect={() => {}} monitorEnabled monitorLive={live} resultsEnabled={!live}
        right={live ? (
          <>
            <span className="font-plexmono text-[12.5px] text-ink-muted tabular-nums">1:12<span className="hidden sm:inline"> elapsed</span></span>
            <button className="font-spectral text-[15px] text-oxblood bg-paper border border-oxblood-border rounded-[3px] px-[18px] py-[7px]">Stop</button>
          </>
        ) : <SolveButton onSolve={() => {}} solveDisabled={false} solveTitle="" checking={false} />} />
      <MonitorTab state={state} onViewResults={() => {}} />
    </div>
  )
}
