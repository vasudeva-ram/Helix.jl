// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// Menu.tsx — a button that opens a list of places (Docs/tutorial_redesign_spec.md
// T7, T12): the ten tutorials in a tutorial's header, Contents in an open
// section's band. One component for both, as open item H asks of the site's
// drop-downs. A click elsewhere or Escape closes it; Escape gives focus back to
// the button.

import { useEffect, useRef, useState } from 'react'
import type { ReactNode } from 'react'

export interface MenuItem {
  key: string
  href: string
  /** The item's words, as HTML (a heading may hold math). */
  html: string
  /** A number set before the words. */
  num?: string
  /** A note set after the words, in italics. */
  note?: string
  /** A ### heading, set in under the ## ones. */
  sub?: boolean
  current?: boolean
}

export default function Menu({ button, buttonClass, label, items, align = 'left', onPick, title }: {
  button: ReactNode
  buttonClass: string
  /** The list's accessible name. */
  label: string
  items: MenuItem[]
  align?: 'left' | 'right'
  onPick: (item: MenuItem) => void
  title?: string
}) {
  const [open, setOpen] = useState(false)
  const ref = useRef<HTMLDivElement>(null)
  const btn = useRef<HTMLButtonElement>(null)

  useEffect(() => {
    if (!open) return
    const onDown = (e: MouseEvent) => { if (!ref.current?.contains(e.target as Node)) setOpen(false) }
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') { setOpen(false); btn.current?.focus() } }
    document.addEventListener('mousedown', onDown)
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('mousedown', onDown)
      document.removeEventListener('keydown', onKey)
    }
  }, [open])

  return (
    <div ref={ref} className="tut-menuwrap">
      <button ref={btn} type="button" className={buttonClass} aria-expanded={open} title={title}
        onClick={() => setOpen(o => !o)}>
        {button}
      </button>
      {open && (
        <nav className={`tut-menu ${align}`} aria-label={label}>
          {items.map(it => (
            <a key={it.key} href={it.href} className={`${it.sub ? 'sub' : ''} ${it.current ? 'here' : ''}`}
              aria-current={it.current ? 'page' : undefined}
              onClick={e => { e.preventDefault(); setOpen(false); onPick(it) }}>
              {it.num !== undefined && <span className="n">{it.num}</span>}
              <span className="w" dangerouslySetInnerHTML={{ __html: it.html }} />
              {it.note && <span className="k">{it.note}</span>}
            </a>
          ))}
        </nav>
      )}
    </div>
  )
}
