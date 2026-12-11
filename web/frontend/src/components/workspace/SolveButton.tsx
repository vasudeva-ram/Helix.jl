// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// The split Solve button (Vasudeva's redesign, 2026-11-02; form redesign
// 2026-11-14, §5.2): Solve itself, and beside it a small arrow that opens a
// menu with "Check form for errors". Solve runs the same check first. The workspace shows it twice — at the right of the tab row, and at
// the foot of the form, where its menu opens upward — and both do the same.

import { useEffect, useRef, useState } from 'react'

export default function SolveButton({
  onSolve,
  solveDisabled,
  solveTitle,
  onRunChecks,
  checking,
  up = false,
  label = 'Solve',
}: {
  onSolve: () => void
  solveDisabled: boolean
  solveTitle: string
  onRunChecks: () => void
  checking: boolean
  /** The menu opens upward (the button at the foot of the form). */
  up?: boolean
  /** Names the pair for assistive technology ("Solve, at the top"). */
  label?: string
}) {
  const [open, setOpen] = useState(false)
  const ref = useRef<HTMLDivElement>(null)
  const menu = useRef<HTMLDivElement>(null)

  // A click anywhere else, or Escape, closes the menu.
  useEffect(() => {
    if (!open) return
    menu.current?.querySelector('button')?.focus()
    const onDown = (e: MouseEvent) => { if (!ref.current?.contains(e.target as Node)) setOpen(false) }
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setOpen(false) }
    document.addEventListener('mousedown', onDown)
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('mousedown', onDown)
      document.removeEventListener('keydown', onKey)
    }
  }, [open])

  return (
    <div ref={ref} className="relative inline-flex ws-solve" role="group" aria-label={label}>
      <button
        type="button"
        onClick={onSolve}
        disabled={solveDisabled}
        title={solveTitle}
        className="inline-flex items-center font-spectral text-[15.5px] text-paper bg-oxblood rounded-l-wp px-[26px] py-[8px] hover:bg-oxblood-deep transition-colors disabled:bg-paper-disabled disabled:cursor-not-allowed"
      >
        {checking ? 'Checking…' : 'Solve'}
      </button>
      <button
        type="button"
        onClick={() => setOpen(o => !o)}
        aria-label="More solve options"
        aria-haspopup="menu"
        aria-expanded={open}
        className={`inline-flex items-center justify-center text-paper rounded-r-wp px-[10px] border-l border-[#a65049] transition-colors ${open ? 'bg-oxblood-deep' : 'bg-oxblood hover:bg-oxblood-deep'}`}
      >
        <svg width="9" height="6" viewBox="0 0 9 6" aria-hidden="true">
          <path d="M0 0h9L4.5 6z" fill="currentColor" />
        </svg>
      </button>
      {open && (
        <div ref={menu} role="menu" className={`ws-menu right-0 min-w-[210px] ${up ? 'bottom-[calc(100%+6px)]' : 'top-[calc(100%+6px)]'}`}>
          <button
            type="button"
            role="menuitem"
            disabled={checking}
            onClick={() => { setOpen(false); onRunChecks() }}
          >
            Check form for errors
          </button>
        </div>
      )}
    </div>
  )
}
