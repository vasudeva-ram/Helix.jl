// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// LatexInput.tsx — text input with Greek keyboard popover and \cmd→Unicode Tab completion

import { useState, useRef, useEffect, useId } from 'react'
import { detectLatexCommand, LATEX_TO_UNICODE } from '../../lib/helixToLatex'

// ── Greek keyboard symbols (most common in economic models) ───────────────────

const GREEK_SYMBOLS = [
  // Lowercase
  'α','β','γ','δ','ε','ζ','η','θ',
  'ι','κ','λ','μ','ν','ξ','ο','π',
  'ρ','σ','τ','υ','φ','χ','ψ','ω',
  // Variants
  'ϑ','ϰ','ϱ','ς','ϕ',
  // Uppercase (those with distinct glyphs)
  'Γ','Δ','Θ','Λ','Ξ','Π','Σ','Υ','Φ','Ψ','Ω',
]

// ── GreekKeyboard popover ─────────────────────────────────────────────────────

function GreekKeyboard({ onInsert, onClose }: { onInsert: (s: string) => void; onClose: () => void }) {
  const ref = useRef<HTMLDivElement>(null)

  useEffect(() => {
    function handleClick(e: MouseEvent) {
      if (ref.current && !ref.current.contains(e.target as Node)) onClose()
    }
    document.addEventListener('mousedown', handleClick)
    return () => document.removeEventListener('mousedown', handleClick)
  }, [onClose])

  return (
    <div
      ref={ref}
      className="absolute z-50 top-full right-0 mt-1 bg-paper border border-paper-rule rounded-wp-lg p-2"
      style={{ minWidth: 220 }}
    >
      <div className="text-[13px] text-paper-mute mb-1.5 px-1">Click to insert · Tab to convert \beta → β</div>
      <div className="grid grid-cols-8 gap-0.5">
        {GREEK_SYMBOLS.map(s => (
          <button
            key={s}
            onMouseDown={e => { e.preventDefault(); onInsert(s) }}
            className="w-7 h-7 flex items-center justify-center rounded text-[15px] hover:bg-oxblood-tint hover:text-oxblood transition-colors font-serif"
            title={Object.entries(LATEX_TO_UNICODE).find(([, v]) => v === s)?.[0] ?? s}
          >
            {s}
          </button>
        ))}
      </div>
    </div>
  )
}

// ── LatexInput component ──────────────────────────────────────────────────────

interface LatexInputProps {
  value: string
  onChange: (val: string) => void
  placeholder?: string
  className?: string
  id?: string
  onFocus?: () => void
  onBlur?: () => void
  disabled?: boolean
  /** Builder fields: no Ω button, the class names of the input itself. */
  keyboard?: boolean
  inputClassName?: string
  autoFocus?: boolean
  onKeyDownExtra?: (e: React.KeyboardEvent<HTMLInputElement>) => void
  /** The field's accessible name (the column or label it sits under). */
  ariaLabel?: string
}

/**
 * A controlled text input that adds:
 * 1. A Ω button that opens a Greek symbol keyboard popover.
 * 2. Conversion by Tab: typing `\beta` then Tab inserts β.
 */
export default function LatexInput({
  value,
  onChange,
  placeholder,
  className = '',
  id,
  onFocus,
  onBlur,
  disabled = false,
  keyboard = true,
  inputClassName,
  autoFocus = false,
  onKeyDownExtra,
  ariaLabel,
}: LatexInputProps) {
  const [showKeyboard, setShowKeyboard] = useState(false)
  const inputRef  = useRef<HTMLInputElement>(null)
  const wrapId    = useId()
  const inputId   = id ?? wrapId

  const insertAtCursor = (text: string) => {
    const input = inputRef.current
    if (!input) { onChange(value + text); return }
    const start = input.selectionStart ?? value.length
    const end   = input.selectionEnd   ?? value.length
    const newVal = value.slice(0, start) + text + value.slice(end)
    onChange(newVal)
    requestAnimationFrame(() => {
      input.setSelectionRange(start + text.length, start + text.length)
      input.focus()
    })
  }

  const handleKeyDown = (e: React.KeyboardEvent<HTMLInputElement>) => {
    onKeyDownExtra?.(e)
    // Tab converts only when the caret follows a backslash command, and
    // moves to the next field otherwise. Only Tab converts (Vasudeva
    // 2026-12-14: the conversion is the user's deliberate act).
    if (e.key !== 'Tab') return
    if (e.currentTarget.selectionStart !== e.currentTarget.selectionEnd) return
    const pos    = e.currentTarget.selectionStart ?? value.length
    const result = detectLatexCommand(value, pos)
    if (!result) return
    e.preventDefault()
    const put = result.replacement
    const newVal = value.slice(0, result.start) + put + value.slice(result.end)
    onChange(newVal)
    requestAnimationFrame(() => {
      const newPos = result.start + put.length
      inputRef.current?.setSelectionRange(newPos, newPos)
    })
  }

  return (
    <div className={`relative flex items-center gap-1 ${className}`}>
      <input
        ref={inputRef}
        id={inputId}
        type="text"
        value={value}
        onChange={e => onChange(e.target.value.normalize('NFC'))}
        onKeyDown={handleKeyDown}
        onFocus={onFocus}
        onBlur={onBlur}
        placeholder={placeholder}
        disabled={disabled}
        autoFocus={autoFocus}
        aria-label={ariaLabel}
        className={inputClassName ?? 'input flex-1'}
      />
      {keyboard && <div className="relative shrink-0">
        <button
          type="button"
          onClick={() => setShowKeyboard(v => !v)}
          disabled={disabled}
          className="disabled:cursor-not-allowed disabled:text-paper-mute w-8 h-8 flex items-center justify-center rounded-wp border border-paper-rule bg-paper hover:bg-paper-2 text-ink-muted hover:text-oxblood text-[15px] font-serif transition-colors"
          title="Insert a Greek letter (or type \beta and press Tab)"
          tabIndex={-1}
        >
          Ω
        </button>
        {showKeyboard && (
          <GreekKeyboard
            onInsert={s => { insertAtCursor(s); setShowKeyboard(false) }}
            onClose={() => setShowKeyboard(false)}
          />
        )}
      </div>}
    </div>
  )
}
