// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// VariablesSection.tsx — the exogenous variables (form redesign 2026-11-14,
// §5.9): VARIABLE | DESCRIPTION | PATH. The path is shown at rest in words and
// symbols; an open row shows the path under it, on a rail (AR(1) process, held
// constant, or a call to a path function of the function file).

import { useState } from 'react'
import type { Variable, ExogProcess } from '../../types/model'
import { helixToHtml } from '../../lib/helixToHtml'
import { SymbolInput, UiInput, Switch, CellExpr, useActiveRow, doneKeys } from './kit'
import FormTable, { RestRow, OpenRow, C1, C2, C3 } from './FormTable'

interface Props {
  variables: Variable[]
  exogProcesses: ExogProcess[]
  onChange: (variables: Variable[]) => void
  onExogChange: (processes: ExogProcess[]) => void
  // The value a variable is fixed at in the steady state its path ends at
  // ('' when none): an AR(1) path with an empty z₀ takes it.
  fixedValue?: (name: string) => string
}

function uid() { return crypto.randomUUID() }

function emptyVar(): Variable {
  return { id: uid(), name: '', description: '' }
}

// ── The path of an exogenous variable ────────────────────────────────────────
// A path is a number, or one function call (decision 13, rule 8): the
// built-in `ar1_path(z_0 = …, z_1 = …, σ_e = …)`, or a call to a path function
// of the function file.

type PathKind = 'AR1' | 'constant' | 'custom'

const X = ({ expr }: { expr: string }) => <span className="helix-expr" dangerouslySetInnerHTML={{ __html: helixToHtml(expr) }} />

/** The path at rest (§5.9): "AR(1) path: z₀ = 0, ρ = 0.61, σ = −0.0025";
    "held constant at 0"; "path function my_path()". An empty z₀ is the value
    the variable is fixed at in the steady state (`fixed`). */
export function pathAtRest(p: ExogProcess | undefined, fixed = ''): React.ReactNode {
  if (!p) return null
  const arg = (v: string | undefined) => v?.trim() || '?'
  if (p.process_type === 'AR1') {
    return <>AR(1) path: <X expr={`z_0 = ${arg(p.z0?.trim() || fixed)}`} />, <X expr={`ρ = ${arg(p.rho)}`} />, <X expr={`σ = ${arg(p.sigma)}`} /></>
  }
  if (p.process_type === 'constant') return <>held constant at <X expr={String(p.level ?? 0)} /></>
  return p.call?.trim() ? <>path function <X expr={p.call.trim()} /></> : <span className="req">path function: required</span>
}

/** One argument of the AR(1) path, with its label above: a number, or an
    expression in parameters. The field keeps its own text, so that a z₀
    cleared by hand stays empty while it is being typed. */
function ArgField({ label, ariaLabel, value, placeholder, onChange }: {
  label: React.ReactNode; ariaLabel: string; value: string | undefined; placeholder?: string; onChange: (v: string) => void
}) {
  const [text, setText] = useState(value ?? '')
  return (
    <label>
      <span className="ws-lbl">{label}</span>
      <input type="text" className="field-mono" aria-label={ariaLabel} placeholder={placeholder} value={text}
        onChange={e => { setText(e.target.value); onChange(e.target.value) }} />
    </label>
  )
}

function ParamField({ label, ariaLabel, value, placeholder, onChange, width = 'w-[250px]' }: {
  label: string; ariaLabel?: string; value: string | number | undefined; placeholder?: string; onChange: (v: string) => void; width?: string
}) {
  // A mono field with its symbol inside, at the left: "z₀ 1.0".
  const [text, setText] = useState(value == null ? '' : String(value))
  return (
    <label className={`field-mono inline-flex items-center gap-[10px] ${width} focus-within:border-oxblood focus-within:border-[1.5px] focus-within:px-[8.5px] focus-within:py-[5.5px]`}>
      <span className="text-ink-muted shrink-0">{label}</span>
      <input
        type="text"
        aria-label={ariaLabel ?? label}
        placeholder={placeholder}
        className="w-full min-w-0 bg-paper font-plexmono text-[15px] text-ink focus:outline-none"
        value={text}
        onChange={e => { setText(e.target.value); onChange(e.target.value) }}
      />
    </label>
  )
}

function PathRail({ varName, process, fixed, onChange }: {
  varName: string
  process: ExogProcess | undefined
  fixed: string            // the value the variable is fixed at in the steady state, '' when none
  onChange: (p: ExogProcess) => void
}) {
  const kind: PathKind =
    process?.process_type === 'custom'   ? 'custom' :
    process?.process_type === 'constant' ? 'constant' : 'AR1'

  const setKind = (k: PathKind) => {
    if (k === 'AR1')      onChange({ variable_name: varName, process_type: 'AR1', z0: '', rho: '', sigma: '' })
    if (k === 'constant') onChange({ variable_name: varName, process_type: 'constant', level: Number.isFinite(parseFloat(fixed)) ? parseFloat(fixed) : 0.0 })
    if (k === 'custom')   onChange({ variable_name: varName, process_type: 'custom', call: '' })
  }
  const ar1 = (patch: Partial<ExogProcess>) =>
    onChange({ variable_name: varName, process_type: 'AR1', z0: process?.z0 ?? '', rho: process?.rho ?? '', sigma: process?.sigma ?? '', ...patch })

  return (
    <div className="st-fields">
      <div className="st-choice" role="group" aria-label="Path">
        <span className="ws-lbl">Path</span>
        <Switch value={kind} onChange={setKind}
          options={[
            { value: 'AR1', label: 'AR(1) process' },
            { value: 'constant', label: 'Held constant' },
            { value: 'custom', label: 'Path function' },
          ]} />
      </div>
      {kind === 'AR1' && (
        // z₀ is shown with the value the variable is fixed at until another is typed
        <div className="three">
          <ArgField label={<><span className="nc">z₀</span> (steady state)</>} ariaLabel="z₀" value={process?.z0?.trim() || fixed} placeholder="0.0" onChange={s => ar1({ z0: s })} />
          <ArgField label={<><span className="nc">ρ</span> (persistence)</>} ariaLabel="ρ" value={process?.rho} placeholder="0.9" onChange={s => ar1({ rho: s })} />
          <ArgField label={<><span className="nc">σ</span> (impact size)</>} ariaLabel="σ" value={process?.sigma} placeholder="0.01" onChange={s => ar1({ sigma: s })} />
        </div>
      )}
      {kind === 'constant' && (
        <ParamField label="level" value={process?.level ?? 0.0} width="w-[188px]"
          onChange={s => { const v = parseFloat(s); onChange({ variable_name: varName, process_type: 'constant', level: Number.isFinite(v) ? v : 0.0 }) }} />
      )}
      {kind === 'custom' && (
        <SymbolInput value={process?.call ?? ''} ariaLabel="Path function" className="max-w-[520px]"
          placeholder="my_path(level = 0.2)"
          onChange={v => onChange({ variable_name: varName, process_type: 'custom', call: v })} />
      )}
    </div>
  )
}

// ── Main section ─────────────────────────────────────────────────────────────

export default function VariablesSection({ variables, exogProcesses, onChange, onExogChange, fixedValue = () => '' }: Props) {
  const { activeId, setActiveId, onBlur } = useActiveRow()

  const update = (id: string, updated: Variable) => {
    const old = variables.find(v => v.id === id)
    onChange(variables.map(v => v.id === id ? updated : v))
    // the path belongs to the variable's name
    if (old && old.name !== updated.name) {
      onExogChange(exogProcesses.map(p => p.variable_name === old.name ? { ...p, variable_name: updated.name } : p))
    }
  }

  const remove = (id: string) => {
    const v = variables.find(v => v.id === id)
    onChange(variables.filter(v => v.id !== id))
    if (v) onExogChange(exogProcesses.filter(p => p.variable_name !== v.name))
    if (activeId === id) setActiveId(null)
  }

  const setProcess = (varName: string, p: ExogProcess) => {
    const has = exogProcesses.some(e => e.variable_name === varName)
    onExogChange(has ? exogProcesses.map(e => e.variable_name === varName ? p : e) : [...exogProcesses, p])
  }

  const add = () => {
    const v = emptyVar()
    onChange([...variables, v])
    setActiveId(v.id)
  }

  const kind = 'exogenous variable'
  return (
    <FormTable label="Exogenous variables" first
      headings={['Variable', 'Description', 'Path']}
      cols="112px minmax(0,1fr) minmax(0,1.2fr)"
      help="exogenous"
      addLabel={kind} onAdd={add} onBlur={onBlur}
      isEmpty={variables.length === 0} empty="No exogenous variables yet.">
      {variables.map(v => {
        const name = v.name || 'unnamed'
        const process = exogProcesses.find(p => p.variable_name === v.name)
        if (v.id === activeId) {
          const keys = doneKeys(() => setActiveId(null))
          return (
            <OpenRow key={v.id} onRemove={() => remove(v.id)} removeLabel={`Delete ${kind} ${name}`}
              rail={<PathRail varName={v.name} process={process} fixed={fixedValue(v.name)} onChange={p => setProcess(v.name, p)} />}>
              <div className={C1}>
                <SymbolInput value={v.name} onChange={n => update(v.id, { ...v, name: n })} autoFocus onKeyDown={keys} ariaLabel="Variable" />
              </div>
              <div className={C2}>
                <UiInput value={v.description} onChange={d => update(v.id, { ...v, description: d })} onKeyDown={keys} placeholder="Description" />
              </div>
              <div className={C3} />
            </OpenRow>
          )
        }
        return (
          <RestRow key={v.id} label={`Edit ${kind} ${name}`} onOpen={() => setActiveId(v.id)}
            onRemove={() => remove(v.id)} removeLabel={`Delete ${kind} ${name}`}>
            <div className={`${C1} ft-sym`}><CellExpr expr={v.name} empty="unnamed" /></div>
            <div className={`${C2} ft-ds`}>{v.description}</div>
            <div className={`${C3} ft-spec`}>{pathAtRest(process, fixedValue(v.name))}</div>
          </RestRow>
        )
      })}
    </FormTable>
  )
}
