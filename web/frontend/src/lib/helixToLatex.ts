// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// helixToLatex.ts — converts Helix expression syntax to LaTeX for KaTeX preview

/**
 * Translates a Helix/Julia expression string to a LaTeX string renderable by KaTeX.
 *
 * Conversions applied (in order):
 *   n_pop(-1)    →  n_{pop,-1}       (underscored name + time index merge into
 *                                     one subscript — LaTeX forbids x_{a}_{b})
 *   Var(-1)      →  Var_{-1}         (lagged aggregate variables)
 *   Var(+1)      →  Var_{+1}         (lead aggregate variables)
 *   n_pop        →  n_{pop}          (multi-character subscripts brace-grouped)
 *   x^(expr)     →  x^{expr}         (parenthesised exponents → brace groups)
 *   Σ(x)         →  \Sigma(x)        (aggregation notation)
 *   >=           →  \geq
 *   <=           →  \leq
 *   *            →  \cdot            (multiplication dot)
 *
 * Greek letters (α β γ …) pass through unchanged — KaTeX renders Unicode.
 */
export function helixToLatex(expr: string): string {
  return expr
    // Underscored name with a time index: n_pop(-1) → n_{pop,-1}
    .replace(/(\p{L}[\p{L}\p{M}\p{N}]*)_([\p{L}\p{M}\p{N}_]+)\(([+-]\d+)\)/gu, '$1_{$2,$3}')
    // Time subscripts: e.g. KS(-1) → KS_{-1}, r(+1) → r_{+1}
    .replace(/([\p{L}\p{M}\p{N}]+)\(([+-]\d+)\)/gu, '$1_{$2}')
    // Multi-character subscripts: n_pop → n_{pop} (single chars gain harmless braces)
    .replace(/(\p{L}[\p{L}\p{M}\p{N}]*)_([\p{L}\p{M}\p{N}_]+)/gu, '$1_{$2}')
    // Parenthesised exponents: x^(expr) → x^{expr}
    .replace(/\^\(([^)]+)\)/g, '^{$1}')
    // Aggregation: Σ(x) → \Sigma(x)
    .replace(/Σ\(([^)]+)\)/g, '\\Sigma($1)')
    // Comparison operators
    .replace(/>=/g, '\\geq ')
    .replace(/<=/g, '\\leq ')
    // Multiplication asterisk → \cdot (KaTeX renders * as a literal character)
    .replace(/\*/g, '\\cdot ')
}

/** LaTeX command → Unicode map for Tab-completion in name/expression fields.
 *  Complete Greek alphabet — all lowercase and uppercase letters. */
export const LATEX_TO_UNICODE: Record<string, string> = {
  // ── Lowercase ──────────────────────────────────────────────────────────────
  alpha:   'α', beta:    'β', gamma:   'γ', delta:   'δ',
  epsilon: 'ε', zeta:    'ζ', eta:     'η', theta:   'θ',
  iota:    'ι', kappa:   'κ', lambda:  'λ', mu:      'μ',
  nu:      'ν', xi:      'ξ', omicron: 'ο', pi:      'π',
  rho:     'ρ', sigma:   'σ', tau:     'τ', upsilon: 'υ',
  phi:     'φ', chi:     'χ', psi:     'ψ', omega:   'ω',
  // Variants
  varepsilon: 'ε', vartheta: 'ϑ', varkappa: 'ϰ',
  varrho:     'ϱ', varsigma: 'ς', varphi:   'ϕ',
  // ── Uppercase ──────────────────────────────────────────────────────────────
  // (Alpha, Beta, Epsilon, Zeta, Eta, Iota, Kappa, Mu, Nu, Omicron, Rho, Tau
  //  have no distinct uppercase glyph in Unicode beyond plain Latin — omitted)
  Gamma:   'Γ', Delta:   'Δ', Theta:   'Θ', Lambda:  'Λ',
  Xi:      'Ξ', Pi:      'Π', Sigma:   'Σ', Upsilon: 'Υ',
  Phi:     'Φ', Psi:     'Ψ', Omega:   'Ω',
}

/** A LaTeX accent → the combining mark that Julia gives it (`\tilde`, `\hat`,
 *  `\bar` in the Julia REPL; Vasudeva, 2026-12-07). K̃ is K followed by U+0303,
 *  and Julia reads it as a name of its own, distinct from K. */
export const LATEX_ACCENTS: Record<string, string> = { tilde: '\u0303', hat: '\u0302', bar: '\u0304' }

/** `\tilde{K}`, `\hat{\beta}`: an accent, and a letter or a Greek command in braces. */
export const ACCENT_BRACED = /\\(tilde|hat|bar)\{(\\[A-Za-z]+|\p{L}\p{M}*)\}/u

/** The letter `base` (a letter, or a command such as `\beta`) with the accent
 *  `cmd`, in the composed form (NFC) that Julia gives the name: `ã` is one
 *  character, `K̃` two. Null when `base` is no letter. */
export function accentedLetter(cmd: string, base: string): string | null {
  const letter = base.startsWith('\\') ? LATEX_TO_UNICODE[base.slice(1)] : base
  const mark = LATEX_ACCENTS[cmd]
  return letter && mark ? (letter + mark).normalize('NFC') : null
}

/**
 * If the text immediately before `cursorPos` ends in a `\command` that maps
 * to a Unicode character, returns the replacement info. Otherwise null.
 * An accent is written `\tilde{K}`, or after its letter as in Julia, `K\tilde`.
 */
export function detectLatexCommand(
  value: string,
  cursorPos: number,
): { start: number; end: number; replacement: string } | null {
  const before = value.slice(0, cursorPos)
  const braced = new RegExp(ACCENT_BRACED.source + '$', 'u').exec(before)
  if (braced) {
    const letter = accentedLetter(braced[1], braced[2])
    if (letter) return { start: cursorPos - braced[0].length, end: cursorPos, replacement: letter }
  }
  const backslashIdx = before.lastIndexOf('\\')
  if (backslashIdx === -1) return null
  const cmd = before.slice(backslashIdx + 1)
  if (cmd in LATEX_ACCENTS) {
    const prev = /(\p{L}\p{M}*)$/u.exec(before.slice(0, backslashIdx))
    if (!prev) return null
    return { start: backslashIdx - prev[1].length, end: cursorPos, replacement: (prev[1] + LATEX_ACCENTS[cmd]).normalize('NFC') }
  }
  const unicode = LATEX_TO_UNICODE[cmd]
  if (!unicode) return null
  return { start: backslashIdx, end: cursorPos, replacement: unicode }
}
