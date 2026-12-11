// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// ParametersSection.tsx — the Parameters section (form redesign 2026-11-14,
// §5.9): PARAMETER | VALUE | DESCRIPTION. The value is what the user typed: a
// number, an expression of other parameters, or a keyword (STEADY(),
// STEADY(var), HETERO(expr)), which rests in mono oxblood. The guess and
// bounds of a STEADY() parameter stay under Steady state (Vasudeva,
// 2026-11-14); an open STEADY() row only points there.

import type { ModelParam } from '../../types/model'
import { SymbolInput, UiInput, CellExpr, useActiveRow, doneKeys } from './kit'
import FormTable, { RestRow, OpenRow, C1, C2, C3 } from './FormTable'

interface Props {
  params: ModelParam[]
  onParamsChange: (params: ModelParam[]) => void
  /** Opens the Steady state section (the link under an open STEADY() row). */
  onOpenSteadyState?: () => void
}

function uid() { return crypto.randomUUID() }
function emptyParam(): ModelParam { return { id: uid(), name: '', value: '', description: '' } }

type Kind = 'number' | 'expression' | 'calibrated' | 'empty'
function kindOf(value: string | number): Kind {
  const s = String(value).trim()
  if (!s) return 'empty'
  if (/^(STEADY|HETERO)\(/.test(s)) return 'calibrated'
  if (/^-?[\d.]+(e-?\d+)?$/i.test(s)) return 'number'
  return 'expression'
}
// The note under the value being edited. A plain number has none (§5.9).
const KIND_NOTE: Record<Kind, string> = {
  empty:      'A number, an expression in other parameters, or STEADY(), which calibrates the parameter together with the steady state.',
  number:     '',
  expression: 'An expression in other parameters, evaluated before the solve.',
  calibrated: 'Calibrated. Helix solves for this value together with the steady state.',
}

/** Whether a value is the keyword STEADY() itself (found in the steady state). */
export const isSteady = (v: string | number) => /^STEADY\(\s*\)$/.test(String(v).trim())

export default function ParametersSection({ params, onParamsChange, onOpenSteadyState }: Props) {
  const { activeId, setActiveId, onBlur } = useActiveRow()

  const update = (id: string, updated: ModelParam) => onParamsChange(params.map(p => p.id === id ? updated : p))
  const remove = (id: string) => { onParamsChange(params.filter(p => p.id !== id)); if (activeId === id) setActiveId(null) }
  const add = () => { const p = emptyParam(); onParamsChange([...params, p]); setActiveId(p.id) }

  return (
    <FormTable label="Parameters" first headings={['Parameter', 'Value', 'Description']}
      cols="112px minmax(0,1fr) minmax(0,1.3fr)" help="parameter" addLabel="parameter" onAdd={add} onBlur={onBlur}
      isEmpty={params.length === 0} empty="No parameters yet.">
      {params.map(p => {
        const name = p.name || 'unnamed'
        if (p.id === activeId) {
          const keys = doneKeys(() => setActiveId(null))
          const kind = kindOf(p.value)
          return (
            <OpenRow key={p.id} onRemove={() => remove(p.id)} removeLabel={`Delete parameter ${name}`}>
              <div className={C1}>
                <SymbolInput value={p.name} onChange={n => update(p.id, { ...p, name: n })} autoFocus onKeyDown={keys}
                  placeholder="β" ariaLabel="Parameter" />
              </div>
              <div className={C2}>
                <SymbolInput value={String(p.value)} onChange={value => update(p.id, { ...p, value })} onKeyDown={keys}
                  placeholder="0.99" ariaLabel="Value" className={kind === 'calibrated' ? 'text-oxblood' : ''} />
                {isSteady(p.value) ? (
                  <p className="ws-note">
                    Found in the steady state. Its guess and bounds are under{' '}
                    <button type="button" className="link-ox !text-[13.5px]" onClick={onOpenSteadyState}>Steady state</button>.
                  </p>
                ) : KIND_NOTE[kind] && <p className="ws-note">{KIND_NOTE[kind]}</p>}
              </div>
              <div className={C3}>
                <UiInput value={p.description} onChange={description => update(p.id, { ...p, description })} onKeyDown={keys} placeholder="Description" />
              </div>
            </OpenRow>
          )
        }
        return (
          <RestRow key={p.id} label={`Edit parameter ${name}`} onOpen={() => setActiveId(p.id)}
            onRemove={() => remove(p.id)} removeLabel={`Delete parameter ${name}`}>
            <div className={`${C1} ft-sym`}><CellExpr expr={p.name} empty="unnamed" /></div>
            <div className={`${C2} ft-ex`}>
              {kindOf(p.value) === 'calibrated'
                ? <span className="ft-kw">{String(p.value)}</span>
                : <CellExpr expr={String(p.value)} />}
            </div>
            <div className={`${C3} ft-ds`}>{p.description}</div>
          </RestRow>
        )
      })}
    </FormTable>
  )
}
