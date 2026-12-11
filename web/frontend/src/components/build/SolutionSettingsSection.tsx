// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// SolutionSettingsSection.tsx — the Solution settings section (form redesign
// 2026-11-14, §5.12): the two methods, perturbation first, and the truncation
// horizon T in view; the rest folded under "Advanced settings": the
// steady-state solver, the linear solver (shown only under perfect foresight,
// where it is used: the nonlinear path solves a linear system each
// iteration), the two model reductions and the tolerance ε.
// The disabled "Saved solution" placeholder was removed (W13, 2026-11-14).
//
// The builder writes `solver:` only under perfect foresight and `ss_solver:`
// only when it is not the default, unless the opened file had them
// (solver_in_file, ss_solver_in_file): those rules live in lib/yamlBuilder.ts.

import type { SolutionSettings, CompParams, SolverType, SSSolverType } from '../../types/model'
import { Select } from './kit'

interface Props {
  settings: SolutionSettings
  computational: CompParams
  onChange: (s: SolutionSettings) => void
  onCompChange: (c: CompParams) => void
}

const METHODS: { value: SolutionSettings['method']; label: string; description: string }[] = [
  {
    value: 'perturbation',
    label: 'Perturbation',
    description: 'The equilibrium conditions are linearized around the steady state, and the linear sequence-space system is solved directly.',
  },
  {
    value: 'perfect_foresight',
    label: 'Perfect foresight',
    description: 'The full nonlinear transition path is solved with a root-finding method. This is the right choice for large shocks, and for permanent changes, in which the ending steady state is different.',
  },
]

const SOLVERS: { value: SolverType; label: string; description: string }[] = [
  { value: 'gmres',               label: 'GMRES (default)',     description: 'The generalized minimal residual method. It uses little memory, and it is reliable for large sparse systems.' },
  { value: 'adaptive_richardson', label: 'Adaptive Richardson', description: 'Richardson iteration with an adaptive step length (Boehl 2025).' },
  { value: 'chord',               label: 'Chord',               description: 'Each step is a direct solve with the factorized steady-state Jacobian. It is simple, and fast when the Jacobian is well conditioned.' },
  { value: 'lm',                  label: 'Levenberg-Marquardt', description: 'Damped least squares. Recommended when the Jacobian is singular or nearly singular.' },
]

const SS_SOLVERS: { value: SSSolverType; label: string; description: string }[] = [
  { value: 'newton',   label: 'Newton (default)',    description: 'Newton’s method, which falls back to Levenberg–Marquardt when it does not converge.' },
  { value: 'broyden',  label: 'Broyden',             description: 'A quasi-Newton method. It updates the Jacobian with rank-one corrections, so it needs fewer Jacobian evaluations. It falls back to Levenberg–Marquardt when it does not converge.' },
  { value: 'lm',       label: 'Levenberg-Marquardt', description: 'Damped least squares only, with no fallback.' },
  { value: 'anderson', label: 'Anderson',            description: 'A fixed-point iteration with Anderson acceleration. It falls back to Levenberg–Marquardt when it does not converge.' },
]

const CARET = (
  <svg className="ws-caret" viewBox="0 0 10 10" aria-hidden="true"><path d="M3 1.5 7 5l-4 3.5" fill="none" stroke="currentColor" strokeWidth="1.4" /></svg>
)

export default function SolutionSettingsSection({ settings, computational, onChange, onCompChange }: Props) {
  const isPF = settings.method === 'perfect_foresight'
  const solver   = SOLVERS.find(o => o.value === settings.solver)
  const ssSolver = SS_SOLVERS.find(o => o.value === settings.ss_solver)

  return (
    <div>
      <div className="ws-methods" role="radiogroup" aria-label="Solution method">
        {METHODS.map(m => (
          <label key={m.value} className="ws-mcard">
            <input type="radio" name="method" value={m.value} checked={settings.method === m.value}
              onChange={() => onChange({ ...settings, method: m.value })} />
            <b>{m.label}</b>
            <p>{m.description}</p>
          </label>
        ))}
      </div>

      <div className="ws-tline">
        <label htmlFor="ws-T">Truncation horizon <span className="helix-expr">T</span></label>
        <input id="ws-T" type="text" inputMode="numeric" className="field-mono !w-[90px]" value={String(computational.T)}
          onChange={e => onCompChange({ ...computational, T: Math.round(Number(e.target.value)) || 0 })} />
        <span>periods</span>
      </div>

      <details className="ws-adv">
        <summary>{CARET}Advanced settings <span className="sub">— solver, model reduction, tolerance</span></summary>
        <div className="ws-adv-grid">
          <div>
            <label className="ws-lbl" htmlFor="ws-ss-solver">Steady-state solver</label>
            <Select id="ws-ss-solver" value={settings.ss_solver} options={SS_SOLVERS} onChange={v => onChange({ ...settings, ss_solver: v })} />
            <p className="ws-note">{ssSolver?.description}</p>
          </div>
          {isPF && (
            <div>
              <label className="ws-lbl" htmlFor="ws-solver">Linear solver</label>
              <Select id="ws-solver" value={settings.solver} options={SOLVERS} onChange={v => onChange({ ...settings, solver: v })} />
              <p className="ws-note">{solver?.description}</p>
            </div>
          )}
          <div className={isPF ? 'col-span-full' : ''}>
            <span className="ws-lbl">Model reduction</span>
            <div className="grid gap-[8px]">
              {([
                { key: 'ss_reduction',         label: 'Reduce the steady-state system',
                  hint: 'Attempts to reduce the steady-state model to its minimum representation before solving.' },
                { key: 'transition_reduction', label: 'Reduce the transition system',
                  hint: 'Attempts to reduce the sequence-space system before the Jacobian is built.' },
              ] as const).map(r => (
                <label key={r.key} className="ws-check">
                  <input type="checkbox" checked={settings[r.key]}
                    onChange={e => onChange({ ...settings, [r.key]: e.target.checked })} />
                  <span>{r.label}<span className="block text-[13.5px] text-ink-muted">{r.hint}</span></span>
                </label>
              ))}
            </div>
            <p className="ws-note">Turned on by default. Turn off if well-specified models fail to converge as expected, and if model reduction is suspected to be the reason.</p>
          </div>
          <div>
            <label className="ws-lbl" htmlFor="ws-eps">Tolerance <span className="nc">ε</span></label>
            <input id="ws-eps" type="text" className="field-mono" placeholder="1e-8" value={computational.epsilon}
              onChange={e => onCompChange({ ...computational, epsilon: e.target.value })} />
            <p className="ws-note">Convergence tolerance</p>
          </div>
        </div>
      </details>
    </div>
  )
}
