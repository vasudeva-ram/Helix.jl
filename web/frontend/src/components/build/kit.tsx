// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// kit.tsx — the shared pieces of the workspace form (design sheet
// 2026-09-19; form redesign 2026-11-14). The tables themselves are
// FormTable.tsx.
//
//   useActiveRow — which row is open; leaving the table puts it to rest
//   doneKeys     — Enter and Escape put the open row to rest
//   Switch       — a segmented switch; the chosen option is tinted AND bold
//   SymbolInput  — a mono field for a symbol or expression (\sigma + Tab → σ)
//   UiInput      — a field for the user's English (descriptions), in Literata
//   Select       — the form's one dropdown (.field-select)
//   Note, Code   — a line of helper text; a key set as code inside it
//   ReadsAs      — the line under an expression being edited, when it rests
//                  differently from how it was typed
//   CellExpr     — an expression at rest in a table cell (lib/helixToHtml.ts)
//   SummaryText  — a section's summary, broken only after its dots
//   IssueList    — the issues of lib/hetValidation under a part of an agent

import React, { createContext, useContext, useState } from 'react'
import LatexInput from '../shared/LatexInput'
import { helixToHtml } from '../../lib/helixToHtml'
import type { HetIssue } from '../../lib/hetValidation'

/** A message in the words of the Julia parser marks code with backticks
    ("The `entry:` section: …"); the parts between them are set as code. */
function withCode(message: string): React.ReactNode {
  const parts = message.split('`')
  if (parts.length < 3 || parts.length % 2 === 0) return message
  return parts.map((p, i) => i % 2 ? <code key={i} className="font-plexmono text-[13.5px]">{p}</code> : p)
}

/** Whether the checks have been run on this model (the Build page sets it).
    Until then the form shows neither its ✕ marks nor its ⚠ cautions: a state
    that was just added has every field empty, and a list of mistakes before
    anything is typed reads as alarm, not as help (Vasudeva, 2026-12-03; the
    cautions wait too since the evening of that day). The word "required"
    beside a field stays in view. */
export const ChecksRunContext = createContext(false)

/** The issues of lib/hetValidation under a part of an agent (their wording is
    the checker's). Both the errors (✕) and the cautions (⚠) show once the
    checks have been run. */
export function IssueList({ issues: all }: { issues: HetIssue[] }) {
  const checksRun = useContext(ChecksRunContext)
  const issues = checksRun ? all : []
  if (issues.length === 0) return null
  return (
    <div className="space-y-[6px] mt-[10px]">
      {issues.map((iss, i) => (
        <div key={i} className={`font-ui text-[14.5px] leading-[1.6] rounded-wp px-[12px] py-[6px] border ${
          iss.level === 'error'
            ? 'bg-oxblood-tint border-oxblood-border text-status-blocks'
            : 'bg-status-lookbg border-status-lookrule text-status-looktext'
        }`}>
          {iss.level === 'error' ? '✕ ' : '⚠ '}{withCode(iss.message)}
        </div>
      ))}
    </div>
  )
}

export function useActiveRow(initial: string | null = null) {
  const [activeId, setActiveId] = useState<string | null>(initial)
  const onBlur = (e: React.FocusEvent<HTMLDivElement>) => {
    if (!e.currentTarget.contains(e.relatedTarget as Node | null)) setActiveId(null)
  }
  return { activeId, setActiveId, onBlur }
}

export function doneKeys(onDone: () => void) {
  return (e: React.KeyboardEvent) => {
    if (e.key === 'Enter' || e.key === 'Escape') { e.preventDefault(); onDone() }
  }
}

/** A segmented switch: the one look for every switch on the workspace page
    (Find / Load steady state, Automatic / Choose, Form / YAML, the Results
    pickers). Ruling 2026-09-20: the chosen option is set in bold as well as
    tinted. Vasudeva, 2026-11-02: each option carries a radio dot, filled on
    the chosen one, so that the switch reads as a choice. */
export function Switch<T extends string | number>({ value, onChange, options, disabled, className = '', size = 'text-[13px]', pad = 'px-[12px] py-[5px]' }: {
  value: T
  onChange: (v: T) => void
  options: { value: T; label: string }[]
  disabled?: boolean
  className?: string
  size?: string   // text size; the Results pickers are a step smaller
  pad?: string    // padding of each option
}) {
  return (
    <div role="radiogroup" className={`inline-flex border border-paper-field rounded-wp overflow-hidden font-plexmono ${size} ${className}`}>
      {options.map(o => {
        const on = value === o.value
        return (
          <button key={String(o.value)} type="button" role="radio" aria-checked={on} disabled={disabled} onClick={() => onChange(o.value)}
            className={`inline-flex items-center gap-[7px] ${pad} disabled:cursor-not-allowed ${
              on ? 'bg-oxblood-tint text-oxblood font-semibold' : disabled ? 'bg-paper text-paper-mute' : 'bg-paper text-ink-muted hover:text-ink'}`}>
            <RadioDot on={on} muted={disabled && !on} />
            {o.label}
          </button>
        )
      })}
    </div>
  )
}

/** The radio dot of a switch option: a ring, with a dot inside when chosen. */
function RadioDot({ on, muted }: { on: boolean; muted?: boolean }) {
  return (
    <span aria-hidden="true"
      className={`inline-flex items-center justify-center shrink-0 w-[12px] h-[12px] rounded-full border bg-paper ${
        on ? 'border-oxblood' : muted ? 'border-paper-inner2' : 'border-paper-mute'}`}>
      {on && <span className="w-[6px] h-[6px] rounded-full bg-oxblood" />}
    </span>
  )
}

export function SymbolInput({ value, onChange, placeholder, autoFocus, onKeyDown, disabled, className = '', ariaLabel }: {
  value: string
  onChange: (v: string) => void
  placeholder?: string
  autoFocus?: boolean
  onKeyDown?: (e: React.KeyboardEvent<HTMLInputElement>) => void
  disabled?: boolean
  className?: string
  ariaLabel?: string
}) {
  return (
    <LatexInput
      ariaLabel={ariaLabel}
      value={value}
      onChange={onChange}
      placeholder={placeholder}
      keyboard={false}
      autoFocus={autoFocus}
      inputClassName={`field-mono ${className}`}
      onKeyDownExtra={onKeyDown}
      disabled={disabled}
    />
  )
}

export function UiInput({ value, onChange, placeholder, onKeyDown, disabled, autoFocus, ariaLabel = 'Description' }: {
  value: string
  onChange: (v: string) => void
  placeholder?: string
  onKeyDown?: (e: React.KeyboardEvent<HTMLInputElement>) => void
  disabled?: boolean
  autoFocus?: boolean
  ariaLabel?: string
}) {
  return (
    <input className="field-user" placeholder={placeholder} value={value} disabled={disabled} autoFocus={autoFocus} aria-label={ariaLabel}
      onChange={e => onChange(e.target.value)} onKeyDown={onKeyDown} />
  )
}

export function Select<T extends string>({ value, onChange, options, className = '', disabled, ariaLabel, id }: {
  value: T
  onChange: (v: T) => void
  options: { value: T; label: string }[]
  className?: string
  disabled?: boolean
  ariaLabel?: string
  id?: string
}) {
  return (
    <select className={`field-select ${className}`} value={value} disabled={disabled} aria-label={ariaLabel} id={id}
      onChange={e => onChange(e.target.value as T)}>
      {options.map(o => <option key={o.value} value={o.value}>{o.label}</option>)}
    </select>
  )
}

export function Note({ children, className = '' }: { children: React.ReactNode; className?: string }) {
  return <p className={`font-ui text-[14.5px] leading-[1.6] text-ink-muted mt-[6px] ${className}`}>{children}</p>
}

export function Code({ children }: { children: React.ReactNode }) {
  return <code className="font-plexmono text-[13.5px] text-ink-body">{children}</code>
}

/** Whether lib/helixToHtml.ts draws the expression differently from how it
    was typed (§5.5): a LaTeX command, ^, _, *, a time shift such as (-1) or
    (+1), >=, <= or ==. A minus sign alone does not count: helixToHtml only
    changes its glyph, and a "reads as" line under every subtraction would say
    nothing new. */
export function readsDifferently(expr: string): boolean {
  return /\\[A-Za-z]|[\^_*]|\([+-]\d+\)|>=|<=|==/.test(expr)
}

/** The "reads as" line under an expression being edited, shown only when the
    expression rests differently from how it was typed. */
export function ReadsAs({ expr, className = '' }: { expr: string; className?: string }) {
  if (!expr.trim() || !readsDifferently(expr)) return null
  return (
    <p className={`ws-reads ${className}`}>
      Reads as<span className="helix-expr" dangerouslySetInnerHTML={{ __html: helixToHtml(expr) }} />
    </p>
  )
}

/** An expression in a table cell at rest: Literata, in ink (§5.5). */
export function CellExpr({ expr, empty = 'empty' }: { expr: string; empty?: React.ReactNode }) {
  if (!expr.trim()) return <span className="ft-muted">{empty}</span>
  return <span className="helix-expr" dangerouslySetInnerHTML={{ __html: helixToHtml(expr) }} />
}

/** A section summary ("perturbation · T = 150"): each part unbroken, the dot
    kept with the part before it, so a narrow screen breaks the line only
    after a dot. */
export function SummaryText({ text }: { text: string }) {
  const parts = text.split(' · ')
  return <>{parts.map((p, i) => (
    <React.Fragment key={i}>
      <span className="whitespace-nowrap">{p}{i < parts.length - 1 ? ' ·' : ''}</span>
      {i < parts.length - 1 ? ' ' : ''}
    </React.Fragment>
  ))}</>
}
