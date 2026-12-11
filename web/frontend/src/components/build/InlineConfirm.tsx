// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// InlineConfirm.tsx — a question asked in place before something is
// discarded (§5.3 Reset form and Start over, §5.7 removing an agent). Focus
// moves into it when it opens; Escape cancels.

import { useEffect, useId, useRef } from 'react'
import type { ReactNode } from 'react'

export default function InlineConfirm({ message, confirmLabel, onConfirm, onCancel, onDownload, className = '' }: {
  message: ReactNode
  confirmLabel: string          // "Discard changes", "Remove"
  onConfirm: () => void
  onCancel: () => void
  /** Offers "Download YAML first" (quiet); the question stays open after it. */
  onDownload?: () => void
  className?: string
}) {
  const id = useId()
  const first = useRef<HTMLButtonElement>(null)
  useEffect(() => { first.current?.focus() }, [])
  return (
    <div role="alertdialog" aria-labelledby={id} className={`ws-confirm ${className}`}
      onKeyDown={e => { if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); onCancel() } }}>
      <span id={id}>{message}</span>
      <span className="acts">
        {onDownload && <button ref={first} type="button" className="btn-quiet" onClick={onDownload}>Download YAML first</button>}
        <button type="button" className="btn-discard" onClick={onConfirm}>{confirmLabel}</button>
        <button ref={onDownload ? undefined : first} type="button" className="btn-plain" onClick={onCancel}>Cancel</button>
      </span>
    </div>
  )
}
