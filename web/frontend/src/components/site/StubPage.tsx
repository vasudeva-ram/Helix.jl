// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { Link } from 'react-router-dom'
import SectionPage from './SectionPage'

// A page that is not written yet (canvas 21b). Rather than hide the gap, the
// page is here with an outline of what it will contain and pointers to what
// exists in the meantime. The rail marks it in faint ink; the mark retires
// itself when the page is written (OPEN-ITEMS §G).

export interface StubPointer {
  label: string
  to: string
  note?: string
}

export default function StubPage({
  eyebrow,
  title,
  outline = [],
  meanwhile = [],
}: {
  eyebrow?: string
  title: string
  outline?: string[]
  meanwhile?: StubPointer[]
}) {
  return (
    <SectionPage eyebrow={eyebrow} title={title}>
      <div className="border-l-2 border-status-look pl-[18px] py-0.5 mb-[30px] max-w-[68ch]">
        <p className="font-spectral text-[18px] leading-[1.65] text-ink-body mb-2.5">This page has not been written yet.</p>
        <p className="text-[15.5px] leading-[1.7] text-ink-muted">
          The documentation of Helix is not complete yet.
          This page gives an outline of what it will contain, and points to related pages that exist now.
        </p>
      </div>

      {outline.length > 0 && (
        <>
          <h2 className="wp-h2 mb-3">What this page will cover</h2>
          <div className="flex flex-col gap-[9px] max-w-[68ch] mb-8 text-[15.5px] leading-[1.65] text-ink-muted">
            {outline.map((line, i) => (
              <div key={i} className="flex gap-3">
                <span className="font-plexmono text-[13px] text-paper-mute shrink-0 pt-0.5">{String(i + 1).padStart(2, '0')}</span>
                <span>{line}</span>
              </div>
            ))}
          </div>
        </>
      )}

      {meanwhile.length > 0 && (
        <>
          <h2 className="wp-h2 mb-3">In the meantime</h2>
          <div className="flex flex-col gap-2.5 max-w-[68ch] text-[15.5px] leading-[1.65] text-ink-muted">
            {meanwhile.map(m => (
              <div key={m.to}>
                {m.to.startsWith('http')
                  ? <a href={m.to} target="_blank" rel="noreferrer" className="wp-link">{m.label} →</a>
                  : <Link to={m.to} className="wp-link">{m.label} →</Link>}
                {m.note && <span> — {m.note}</span>}
              </div>
            ))}
          </div>
        </>
      )}
    </SectionPage>
  )
}
