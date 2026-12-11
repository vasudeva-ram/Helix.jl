// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// The Download results button in the Results header (Vasudeva, 2026-11-06), drawn
// as the workspace's Solve button (workspace/SolveButton.tsx): the button
// itself downloads the three files one after another; the arrow beside it
// opens a menu with each file on its own. (A browser may ask once whether
// the site may download several files.)

import { useEffect, useRef, useState } from 'react'

export default function DownloadAllButton({ sessionId }: { sessionId: string }) {
  const [open, setOpen] = useState(false)
  const ref = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (!open) return
    const onDown = (e: MouseEvent) => { if (!ref.current?.contains(e.target as Node)) setOpen(false) }
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setOpen(false) }
    document.addEventListener('mousedown', onDown)
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('mousedown', onDown)
      document.removeEventListener('keydown', onKey)
    }
  }, [open])

  const files = [
    { format: 'csv',      label: 'Download CSV' },
    { format: 'json',     label: 'Download JSON' },
    { format: 'helixss',  label: 'Download steady state',
      title: 'The steady states of this solve, as a file that use: loads where Helix runs on your computer' },
  ]
  const href = (format: string) => `/api/download/results?id=${sessionId}&format=${format}`

  // One file after another, a moment apart, so the browser starts each.
  const downloadAll = () => {
    files.forEach((f, k) => setTimeout(() => {
      const a = document.createElement('a')
      a.href = href(f.format)
      a.download = ''
      document.body.appendChild(a)
      a.click()
      a.remove()
    }, k * 400))
  }

  return (
    <div ref={ref} className="relative inline-flex">
      <button
        type="button"
        onClick={downloadAll}
        className="inline-flex items-center font-spectral text-[15px] text-paper bg-oxblood rounded-l-wp px-[18px] sm:px-[22px] py-[6px] hover:bg-oxblood-deep transition-colors"
      >
        Download results
      </button>
      <button
        type="button"
        onClick={() => setOpen(o => !o)}
        aria-label="Download options"
        aria-haspopup="menu"
        aria-expanded={open}
        className={`inline-flex items-center justify-center text-paper rounded-r-wp px-[9px] border-l border-oxblood-underline transition-colors ${open ? 'bg-oxblood-deep' : 'bg-oxblood hover:bg-oxblood-deep'}`}
      >
        <svg width="10" height="10" viewBox="0 0 10 10" aria-hidden="true">
          <path d="M1.5 3.5h7L5 7.5z" fill="currentColor" />
        </svg>
      </button>
      {open && (
        <div role="menu" className="absolute right-0 top-full mt-[6px] z-20 min-w-[220px] bg-paper border border-paper-rule rounded-wp py-[4px]">
          {files.map(f => (
            <a
              key={f.format}
              role="menuitem"
              href={href(f.format)}
              title={f.title}
              onClick={() => setOpen(false)}
              className="block w-full text-left px-[14px] py-[8px] font-ui text-[14.5px] text-ink hover:bg-paper-2 hover:text-oxblood"
            >
              {f.label}
            </a>
          ))}
        </div>
      )}
    </div>
  )
}
