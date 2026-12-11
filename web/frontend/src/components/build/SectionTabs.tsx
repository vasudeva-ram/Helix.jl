// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// SectionTabs.tsx — tabs inside a section: the agents of the model (§5.7) and
// the two steady states (§5.11). One tab is shown at a time; the arrow keys
// move between tabs (role="tablist" / "tab"); `extra` sits at the right end of
// the row ("+ Add agent").

import { useRef } from 'react'
import type { ReactNode, KeyboardEvent } from 'react'

export interface TabItem { id: string; label: ReactNode; title?: string }

export function tabId(prefix: string, id: string) { return `${prefix}-tab-${id}` }
export function panelId(prefix: string) { return `${prefix}-panel` }

export default function SectionTabs({ label, prefix, items, selected, onSelect, prose = false, extra }: {
  label: string               // the tab list's accessible name ("Agents")
  prefix: string              // for the ids of the tabs and the panel
  items: TabItem[]
  selected: string | null
  onSelect: (id: string) => void
  prose?: boolean             // Spectral (the steady states) rather than Literata (agent names)
  extra?: ReactNode
}) {
  const refs = useRef<(HTMLButtonElement | null)[]>([])
  const keys = (i: number) => (e: KeyboardEvent<HTMLButtonElement>) => {
    const k = e.key === 'ArrowRight' ? 1 : e.key === 'ArrowLeft' ? -1 : e.key === 'Home' ? -i : e.key === 'End' ? items.length - 1 - i : 0
    if (!k) return
    e.preventDefault()
    const j = (i + k + items.length) % items.length
    onSelect(items[j].id)
    refs.current[j]?.focus()
  }
  return (
    <div className="ws-stabs" role="tablist" aria-label={label}>
      {items.map((it, i) => {
        const on = it.id === selected
        return (
          <button key={it.id} ref={el => { refs.current[i] = el }} type="button" role="tab"
            id={tabId(prefix, it.id)} aria-selected={on} aria-controls={panelId(prefix)} tabIndex={on ? 0 : -1}
            title={it.title} className={`ws-stab ${prose ? 'prose' : ''}`}
            onClick={() => onSelect(it.id)} onKeyDown={keys(i)}>
            {it.label}
          </button>
        )
      })}
      {extra}
    </div>
  )
}
