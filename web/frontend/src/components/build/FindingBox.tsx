// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// FindingBox.tsx — the one box in which the Build page shows what stopped a
// model from being solved (Vasudeva, 2026-12-03: one way and one place for
// every such error). It stands under the row of the Solve button, as wide as
// the form. Its eyebrow says where the error is ("Error in Agents", pressed to
// open that section; "Error in the model" when it concerns no one section).
// Under it:
//   - a finding of Helix's parser, which stops at the first problem it finds:
//     its title and its message, and behind "Show the whole message" what it
//     means, what to do and its code (linked to the Errors page);
//   - or the form's own marks, which stopped the model before it was sent:
//     the same sentences that stand beside the fields.

import { useState } from 'react'
import { Link } from 'react-router-dom'

/** The one message of a failed check (/api/precheck; Helix's `check_model`). */
export interface Finding {
  id: string | null          // "HX-PARSE-DIM-BOUNDS"; null for an error with no code
  title: string
  message: string
  means?: string | null
  do?: string[]
}

/** Text in the words of the parser marks code with backticks. */
function withCode(text: string): React.ReactNode {
  const parts = text.split('`')
  if (parts.length < 3 || parts.length % 2 === 0) return text
  return parts.map((p, i) => i % 2 ? <code key={i} className="font-plexmono text-[13.5px]">{p}</code> : p)
}

export default function FindingBox({ section, onOpenSection, finding, own }: {
  /** The name of the section the error is in ("Agents"), or null for none. */
  section: string | null
  onOpenSection?: () => void
  /** A finding of Helix's parser … */
  finding?: Finding
  /** … or the sentences of the form's own marks. */
  own?: string[]
}) {
  const [open, setOpen] = useState(false)
  const more = !!finding && !!(finding.means || finding.do?.length || finding.id)
  return (
    <div className="ws-finding" role="alert">
      <div className="eyebrow">
        {section
          ? <button type="button" onClick={onOpenSection}>Error in {section}</button>
          : 'Error in the model'}
      </div>
      {finding && (
        <>
          <p className="lead">{withCode(finding.title)}</p>
          <p>{withCode(finding.message)}</p>
        </>
      )}
      {own && (
        <>
          <p className="lead">{own.length === 1 ? 'The form has marked a problem' : `The form has marked ${own.length} problems`}</p>
          <ul>{own.map((m, i) => <li key={i}>{withCode(m)}</li>)}</ul>
        </>
      )}
      {more && (
        <button type="button" className="link-ox" aria-expanded={open} onClick={() => setOpen(o => !o)}>
          {open ? 'Hide the rest of the message' : 'Show the whole message'}
        </button>
      )}
      {open && finding && (
        <div className="ws-finding-more">
          {finding.means && (<><h4>What this means</h4><p>{withCode(finding.means)}</p></>)}
          {!!finding.do?.length && (
            <>
              <h4>What to do</h4>
              <ul>{finding.do.map((d, i) => <li key={i}>{withCode(d)}</li>)}</ul>
            </>
          )}
          {finding.id && (
            <p className="foot">
              <Link to={`/reference/errors#${finding.id}`} target="_blank" rel="noreferrer" className="ref">{finding.id}</Link>
            </p>
          )}
        </div>
      )}
    </div>
  )
}
