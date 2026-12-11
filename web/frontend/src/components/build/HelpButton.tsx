// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// HelpButton.tsx — the round "?" beside a table's first heading (§5.10): it
// opens two or three sentences under it and a link to the Reference. One
// popover is open at a time; a second click, a click outside or Escape closes
// it. The popover follows the button in the page, so Tab reaches its link.
// A button too close to the right edge of the form for the popover to fit
// opens it to the left (the "?" of mass and growth in the Entry section).

import { useEffect, useId, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import { HELP } from './helpTexts'
import type { HelpTopic } from './helpTexts'

// The one open popover's way to close, so that opening another closes it.
let closeOpen: (() => void) | null = null

export default function HelpButton({ topic }: { topic: HelpTopic }) {
  const h = HELP[topic]
  const [open, setOpen] = useState(false)
  const [toLeft, setToLeft] = useState(false)
  const id = useId()
  const wrap = useRef<HTMLSpanElement>(null)
  const button = useRef<HTMLButtonElement>(null)

  useEffect(() => {
    if (!open) return
    const close = () => setOpen(false)
    if (closeOpen && closeOpen !== close) closeOpen()
    closeOpen = close
    const onDown = (e: MouseEvent) => { if (!wrap.current?.contains(e.target as Node)) setOpen(false) }
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') { setOpen(false); button.current?.focus() }
    }
    document.addEventListener('mousedown', onDown)
    document.addEventListener('keydown', onKey)
    return () => {
      if (closeOpen === close) closeOpen = null
      document.removeEventListener('mousedown', onDown)
      document.removeEventListener('keydown', onKey)
    }
  }, [open])

  return (
    <span ref={wrap} className="relative inline-flex">
      <button ref={button} type="button" className="ft-help" aria-label={h.question} title={h.question}
        aria-expanded={open} aria-controls={open ? id : undefined} onClick={() => {
          if (!open && wrap.current) {
            // The popover is 360px wide at most; the form is the container.
            const r = wrap.current.getBoundingClientRect()
            const box = (wrap.current.closest('.ws-pad') ?? document.body).getBoundingClientRect()
            setToLeft(r.left + 360 > box.right && r.right - 360 >= box.left)
          }
          setOpen(o => !o)
        }}>
        ?
      </button>
      {open && (
        <span id={id} role="dialog" aria-label={h.question} className={`ws-pop ${toLeft ? 'to-left' : ''}`}>
          <span className="block">{h.text}</span>
          <Link to={h.href} target="_blank" rel="noreferrer">Read more in the Reference →</Link>
        </span>
      )}
    </span>
  )
}
