// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// MarketsSection.tsx — the Markets section of the agents layout (form
// redesign 2026-11-14, §5.9): one table, the clearing condition first, then
// the variable it clears in (the member of its triad no agent has spoken
// for), then the description.

import type { Market } from '../../types/model'
import { SymbolInput, UiInput, ReadsAs, CellExpr, useActiveRow, doneKeys } from './kit'
import FormTable, { RestRow, OpenRow, C1, C2, C3 } from './FormTable'

interface Props {
  markets: Market[]
  onChange: (markets: Market[]) => void
}

function uid() { return crypto.randomUUID() }
function emptyMarket(): Market { return { id: uid(), description: '', clearing_var: '', expression: '' } }

export default function MarketsSection({ markets, onChange }: Props) {
  const { activeId, setActiveId, onBlur } = useActiveRow()

  const set = (id: string, patch: Partial<Market>) => onChange(markets.map(m => m.id === id ? { ...m, ...patch } : m))
  const remove = (id: string) => { onChange(markets.filter(m => m.id !== id)); if (activeId === id) setActiveId(null) }
  const add = () => { const m = emptyMarket(); onChange([...markets, m]); setActiveId(m.id) }

  return (
    <FormTable label="Markets" first headings={['Clearing condition', 'Clears in', 'Description']}
      cols="minmax(0,1fr) 110px minmax(0,1fr)" colsNarrow="minmax(0,2fr) minmax(0,1fr)" narrow="full"
      help="market" addLabel="market" onAdd={add} onBlur={onBlur}
      isEmpty={markets.length === 0} empty="No markets yet.">
      {markets.map(m => {
        const name = m.clearing_var || m.expression || 'unnamed'
        if (m.id === activeId) {
          const keys = doneKeys(() => setActiveId(null))
          return (
            <OpenRow key={m.id} onRemove={() => remove(m.id)} removeLabel={`Delete market ${name}`}>
              <div className={C1}>
                <SymbolInput value={m.expression} onChange={v => set(m.id, { expression: v })} autoFocus onKeyDown={keys}
                  placeholder="Ld = Ls" ariaLabel="Clearing condition" />
                <ReadsAs expr={m.expression} />
              </div>
              <div className={C2}>
                <SymbolInput value={m.clearing_var} onChange={v => set(m.id, { clearing_var: v })} onKeyDown={keys}
                  placeholder="w" ariaLabel="Clears in" />
              </div>
              <div className={C3}>
                <UiInput value={m.description} onChange={v => set(m.id, { description: v })} onKeyDown={keys} placeholder="Description" />
              </div>
            </OpenRow>
          )
        }
        return (
          <RestRow key={m.id} label={`Edit market ${name}`} onOpen={() => setActiveId(m.id)}
            onRemove={() => remove(m.id)} removeLabel={`Delete market ${name}`}>
            <div className={`${C1} ft-ex`}><CellExpr expr={m.expression} /></div>
            <div className={`${C2} ft-sym`}><CellExpr expr={m.clearing_var} empty="unnamed" /></div>
            <div className={`${C3} ft-ds`}>{m.description}</div>
          </RestRow>
        )
      })}
    </FormTable>
  )
}
