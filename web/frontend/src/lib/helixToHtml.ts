// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// helixToHtml.ts — a Helix expression set as text (Vasudeva, 2026-11-13).
//
// What the user enters in the form is drawn in Literata, upright, without
// KaTeX (open item I): each name is one word (`Va`, `Ktil`), a time index or
// an underscore becomes a subscript (`Va(+1)` → Va₊₁, `G_ss` → G_ss,
// `n_pop(-1)` → n_pop,−1), `^` a superscript (a parenthesised exponent loses
// its parentheses), `*` a centred dot, `>=` / `<=` the signs ≥ / ≤. A LaTeX
// command left untranslated (`\alpha`, no Tab pressed) is shown as its letter.
// The proposal on Docs/lookfeel/fonts.html, carried over unchanged.
//
// Returns HTML; every piece of the user's text in it is escaped. The look
// (sizes, spacing) is the `.helix-expr` rule in index.css.

import { ACCENT_BRACED, LATEX_ACCENTS, LATEX_TO_UNICODE, accentedLetter } from './helixToLatex'

type Tok =
  | { t: 'num'; v: string }
  | { t: 'id'; v: string; time?: string }
  | { t: 'fn'; v: string }
  | { t: 'op'; v: string }

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')

const RE = {
  ws: /^\s+/,
  num: /^\d+(\.\d+)?([eE][+-]?\d+)?/,
  id: /^[\p{L}][\p{L}\p{M}\p{N}_]*/u,
  op: /^(>=|<=|==|[-+*/^=,;()[\]<>])/,
}

function tokenize(raw: string): Tok[] {
  // \tilde{K} or K\tilde typed without Tab: read as K̃; \alpha: read as α.
  // NFC, as Julia reads a name.
  const src = raw
    .replace(new RegExp(ACCENT_BRACED.source, 'gu'), (m, c: string, b: string) => accentedLetter(c, b) ?? m)
    .replace(/(\p{L}\p{M}*)\\(tilde|hat|bar)(?![A-Za-z])/gu, (_m, l: string, c: string) => l + LATEX_ACCENTS[c])
    .replace(/\\([A-Za-z]+)/g, (m, c: string) => LATEX_TO_UNICODE[c] ?? m)
    .normalize('NFC')
  const out: Tok[] = []
  let i = 0
  while (i < src.length) {
    const s = src.slice(i)
    let m: RegExpExecArray | null
    if ((m = RE.ws.exec(s))) { i += m[0].length; continue }
    if ((m = RE.num.exec(s))) { out.push({ t: 'num', v: m[0] }); i += m[0].length; continue }
    if ((m = RE.id.exec(s))) {
      const name = m[0]; i += m[0].length
      const lag = /^\(([+-]\d+)\)/.exec(src.slice(i))
      if (lag) { out.push({ t: 'id', v: name, time: lag[1] }); i += lag[0].length; continue }
      out.push(src[i] === '(' ? { t: 'fn', v: name } : { t: 'id', v: name })
      continue
    }
    if ((m = RE.op.exec(s))) { out.push({ t: 'op', v: m[0] }); i += m[0].length; continue }
    out.push({ t: 'op', v: s[0] }); i += 1
  }
  return out
}

function idHtml(tok: { v: string; time?: string }): string {
  const [base, ...subs] = tok.v.split('_')
  const parts = subs.filter(Boolean)
  if (tok.time) parts.push(tok.time.replace('-', '−'))
  return esc(base) + (parts.length ? `<sub>${esc(parts.join(','))}</sub>` : '')
}

const SYM: Record<string, string> = { '*': '·', '-': '−', '>=': '≥', '<=': '≤', '==': '=' }
const REL = ['=', '>=', '<=', '==', '<', '>']
const BIN = ['+', '-', '*', '/']

function render(tokens: Tok[]): string {
  let html = ''
  let prev: Tok | null = null
  for (let k = 0; k < tokens.length; k++) {
    const t = tokens[k]
    if (t.t === 'num') html += esc(t.v)
    else if (t.t === 'id') html += idHtml(t)
    else if (t.t === 'fn') html += `<span class="fn">${esc(t.v)}</span>`
    else if (t.v === '^') {
      // the exponent: a parenthesised group (set without its parentheses) or one atom
      let j = k + 1
      let group: Tok[]
      if (tokens[j]?.v === '(') {
        let depth = 0, end = j
        for (; end < tokens.length; end++) {
          if (tokens[end].v === '(') depth++
          else if (tokens[end].v === ')' && --depth === 0) break
        }
        group = tokens.slice(j + 1, end); j = end
      } else {
        group = []
        if (tokens[j]?.v === '-') { group.push(tokens[j]); j++ }
        if (tokens[j]) group.push(tokens[j])
      }
      html += `<sup>${render(group)}</sup>`
      k = j
    } else {
      const unary = (t.v === '-' || t.v === '+') && (!prev || (prev.t === 'op' && prev.v !== ')'))
      const sym = SYM[t.v] ?? t.v
      if (unary) html += esc(sym)
      else if (REL.includes(t.v)) html += `<span class="rel">${esc(sym)}</span>`
      else if (BIN.includes(t.v)) html += `<span class="op">${esc(sym)}</span>`
      else if (t.v === ',') html += ', '   // a full space: a thin one crowds Literata's "(0.0,Inf)"
      else html += esc(sym)
    }
    prev = t
  }
  return html
}

export function helixToHtml(expr: string): string {
  return render(tokenize(expr))
}
