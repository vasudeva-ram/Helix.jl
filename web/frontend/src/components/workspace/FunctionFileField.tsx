// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// The function file, on the row under the model's name (form redesign
// 2026-11-14, §5.1; Vasudeva, 2026-11-02): chosen from the user's computer,
// not typed. The browser hands the page the file's contents, so the file is
// sent to the server that solves the model (lib/store.ts), which keeps it with
// the session and puts it beside the model at the solve; the model file names
// it by its own name (`function_file: MyModel.jl`). Our servers do not run
// Julia code from a model, so there the choice is greyed out and the note says
// why (HX-SITE-FUNCTION-FILE, user-functions.md).

import { useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import { sendStore } from '../../lib/store'

export default function FunctionFileField({ value, allowed, sessionId, onChange, children }: {
  value: string                 // the name in `function_file:`, or ''
  allowed: boolean              // the server runs function files (/api/health)
  sessionId: string
  onChange: (name: string) => void
  children?: React.ReactNode    // more on the same row
}) {
  const picker = useRef<HTMLInputElement>(null)
  const [sending, setSending] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const choose = async (file: File | undefined) => {
    if (!file) return
    setError(null)
    setSending(true)
    try {
      onChange(await sendStore(file, sessionId))
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    } finally {
      setSending(false)
      if (picker.current) picker.current.value = ''   // the same file can be chosen again
    }
  }

  const disabled = !allowed || sending
  const why = allowed ? undefined : 'Function files cannot be used on Helix servers.'
  return (
    <div className="pb-[10px] pt-[2px]">
      <div className="flex flex-wrap items-center gap-[8px_12px]">
        <span className="ws-lbl !mb-0" id="ws-ff-label">Function file</span>
        {/* The name, in a box at rest; clicking it also opens the chooser. */}
        <button type="button" disabled={disabled} onClick={() => picker.current?.click()} title={why}
          aria-labelledby="ws-ff-label ws-ff-value" className={`ws-ff-name ${value ? '' : 'none'}`}>
          <span id="ws-ff-value">{value || 'none'}</span>
        </button>
        <input ref={picker} type="file" accept=".jl" className="hidden" aria-label="Function file to send"
          onChange={e => choose(e.target.files?.[0])} />
        <button type="button" disabled={disabled} onClick={() => picker.current?.click()} title={why} className="btn-quiet">
          {sending ? 'Sending…' : value ? 'Choose another…' : 'Choose a file…'}
        </button>
        {value && (
          <button type="button" onClick={() => { setError(null); onChange('') }}
            className="link-ox !text-[13.5px]" aria-label="Remove the function file">
            Remove
          </button>
        )}
        <span className="font-ui text-[13.5px] text-ink-muted">
          {allowed
            ? 'A Julia file with functions that the model calls.'
            : <>Function files can be used only with Helix on your own computer.{' '}<Link to="/ways-to-run#local" className="link-ox !text-[13.5px]">Ways to run Helix →</Link></>}
        </span>
        {children}
      </div>
      {error && <p className="font-ui text-[14px] leading-[1.6] text-status-blocks mt-[6px]">{error}</p>}
    </div>
  )
}
