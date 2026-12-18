// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// FormTable.tsx — every list of the workspace form is one of these tables
// (form redesign 2026-11-14, Docs/form_redesign_spec.md §5.5). The column
// headings are the only headings: a darker rule above the heading row, the
// first heading naming the kind of row, a "?" beside it, and "+ Add a …" as
// the last line under the rows (look round, 2026-12-13; before it, at the
// right end of the heading row). Rows at rest are plain lines; one row at a time
// is open for editing (useActiveRow in kit.tsx), with its cells as fields.
//
// The column widths are CSS variables (--cols, and --cols-narrow below 960px
// of form width, a container query in index.css), so the heading row and the
// rows share one grid.

import type { CSSProperties, ReactNode, FocusEvent, KeyboardEvent } from 'react'
import HelpButton from './HelpButton'
import type { HelpTopic } from './helpTexts'

export interface FormTableProps {
  /** The table's accessible name ("Policies of Household"). */
  label: string
  /** The column headings; the first names the kind of row. '' for none. */
  headings: [ReactNode, ReactNode, ReactNode]
  cols: string
  colsNarrow?: string
  /** Narrow layout: the third column goes under the second ('under', the
      default), takes the row's whole width ('full'), or stays ('keep'). */
  narrow?: 'under' | 'full' | 'keep'
  help?: HelpTopic
  /** "+ Add a policy": the words after the article. */
  addLabel?: string
  onAdd?: () => void
  /** An add control of its own (the guess picker), in place of addLabel. */
  addSlot?: ReactNode
  /** Leaving the table puts the open row to rest (useActiveRow). */
  onBlur?: (e: FocusEvent<HTMLDivElement>) => void
  /** Shown as the only row when there are none. */
  empty?: ReactNode
  isEmpty?: boolean
  first?: boolean
  children?: ReactNode
}

export default function FormTable({
  label, headings, cols, colsNarrow, narrow = 'under', help, addLabel, onAdd, addSlot,
  onBlur, empty, isEmpty, first, children,
}: FormTableProps) {
  const style = { '--cols': cols, ...(colsNarrow ? { '--cols-narrow': colsNarrow } : {}) } as CSSProperties
  const add = addSlot ?? (addLabel && onAdd
    ? <button type="button" className="link-ox ft-add" onClick={onAdd}>+ Add {/^[aeiou]/i.test(addLabel) ? 'an' : 'a'} {addLabel}</button>
    : null)
  return (
    <div className={`ft ${first ? 'first' : ''} ${narrow === 'keep' ? 'keep3' : narrow === 'full' ? 'full3' : ''}`}
      style={style} role="group" aria-label={label}>
      <div className="ft-head">
        <span className="ft-h">{headings[0]}{help && <HelpButton topic={help} />}</span>
        <span className="ft-h">{headings[1]}</span>
        <span className="ft-h ft-h3">{headings[2]}</span>
      </div>
      {/* The body takes focus itself (never by Tab), so a click on its blank
          space keeps focus inside and the open row stays open. */}
      <div className="ft-body outline-none" onBlur={onBlur} tabIndex={onBlur ? -1 : undefined}>
        {children}
        {isEmpty && empty != null && (
          <div className="ft-row-wrap"><div className="ft-row"><span className="ft-empty">{empty}</span></div></div>
        )}
      </div>
      {add && <div className="ft-addline">{add}</div>}
    </div>
  )
}

const X = (
  <svg viewBox="0 0 10 10" aria-hidden="true"><path d="M1 1l8 8M9 1L1 9" stroke="currentColor" strokeWidth="1.4" /></svg>
)

/** A row at rest: a plain line; clicking it (or Enter / Space on it) opens
    it. The delete × shows on hover and on keyboard focus. */
export function RestRow({ label, onOpen, onRemove, removeLabel, flag, children, disabled }: {
  label: string             // "Edit policy c"
  onOpen: () => void
  onRemove?: () => void
  removeLabel?: string      // "Delete policy c"
  flag?: boolean            // marked by a failed check
  disabled?: boolean        // a row that cannot be edited rests as text
  children: ReactNode
}) {
  if (disabled) {
    return <div className="ft-row-wrap"><div className="ft-row">{children}</div></div>
  }
  const keys = (e: KeyboardEvent<HTMLDivElement>) => {
    if (e.target !== e.currentTarget) return
    if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); onOpen() }
  }
  return (
    <div className={`ft-row-wrap rest ${flag ? 'flag' : ''}`}>
      <div className="ft-row" role="button" tabIndex={0} aria-label={label} onClick={onOpen} onKeyDown={keys}>
        {children}
      </div>
      {onRemove && (
        <button type="button" className="ft-del" aria-label={removeLabel ?? 'Delete'} title={removeLabel ?? 'Delete'} onClick={onRemove}>{X}</button>
      )}
    </div>
  )
}

/** The open row: its cells are fields; `rail` opens under them (the state
    editor, an exogenous variable's path). */
export function OpenRow({ onRemove, removeLabel, rail, children }: {
  onRemove?: () => void
  removeLabel?: string
  rail?: ReactNode
  children: ReactNode
}) {
  return (
    <div className="ft-row-wrap open">
      <div className="ft-row">
        {children}
        {rail && <div className="ft-rail">{rail}</div>}
      </div>
      {onRemove && (
        <button type="button" className="ft-del" aria-label={removeLabel ?? 'Delete'} title={removeLabel ?? 'Delete'} onClick={onRemove}>{X}</button>
      )}
    </div>
  )
}

/** The class of each cell: the first and second columns, and the third (which
    moves under the second in the narrow layout). */
export const C1 = 'ft-c'
export const C2 = 'ft-c'
export const C3 = 'ft-c ft-c3'
