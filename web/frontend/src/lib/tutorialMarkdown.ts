// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// tutorialMarkdown.ts — renders a tutorial's Markdown file, verbatim, for the
// tutorial reader (design notes §4, "The tutorial Markdown stays
// authoritative"). The file is the only copy of the text; this module only
// decides how it looks:
//
// - $…$ and $$…$$ are tokenized before emphasis, so _ and * inside math are
//   never read as Markdown; code spans and fenced code keep their dollars.
//   Math is set by KaTeX, tags in the equation's own serif.
// - HTML comments render as nothing (the files carry <!-- … --> notes, and
//   will carry <!-- helix:section … --> anchors).
// - Heading ids follow GitHub's slugs, so the files' cross-links
//   (../nk/NK-Tutorial.md#3-accounting-the-model-is-square) resolve here too.
// - The # H1 is lifted out as the page title.
// - Links are rewritten for the site: another tutorial → its page, a model
//   file → the workspace, anything else in the repository → GitHub.
//
// No Vite features here: the KaTeX check script bundles this file with
// esbuild and tokenizes the files exactly as the site does.

import markdownit from 'markdown-it'
import type { MarkdownIt, StateBlock, StateInline, Token } from 'markdown-it'
import GithubSlugger from 'github-slugger'
// KaTeX's CommonJS build — the file react-katex loads — so the site carries
// one copy of KaTeX, not two.
import katex from 'katex/dist/katex.js'
import { GITHUB_URL } from '../site/ia'
import { helixToHtml } from './helixToHtml'

// ── Math ──────────────────────────────────────────────────────────────────────

const DOLLAR = 0x24
const BACKSLASH = 0x5c

function isWhite(code: number): boolean {
  return code === 0x20 || code === 0x09 || code === 0x0a || code === 0x0d
}

function isDigit(code: number): boolean {
  return code >= 0x30 && code <= 0x39
}

/** A dollar at `pos` that is not escaped by an odd run of backslashes. */
function unescaped(src: string, pos: number, floor: number): boolean {
  let n = 0
  for (let k = pos - 1; k >= floor && src.charCodeAt(k) === BACKSLASH; k--) n++
  return n % 2 === 0
}

/** Where a dollar opened no math and was left as text (the check script
    passes an env with this list; the site does not). */
interface StrayEnv {
  strays?: Array<{ src: string; pos: number }>
}

/** Inline math. `$$…$$` inside a paragraph is display math (as on GitHub);
    `$…$` follows Pandoc's rule: no space inside either delimiter, and the
    closing dollar is not followed by a digit. An escaped `\$` never gets
    here (the escape rule runs first), nor does a dollar in a code span. */
function mathInline(state: StateInline, silent: boolean): boolean {
  if (state.src.charCodeAt(state.pos) !== DOLLAR) return false
  const ok = mathInlineAt(state, silent)
  if (!ok && !silent) (state.env as StrayEnv).strays?.push({ src: state.src, pos: state.pos })
  return ok
}

function mathInlineAt(state: StateInline, silent: boolean): boolean {
  const { src, posMax: max } = state
  const start = state.pos

  if (src.charCodeAt(start + 1) === DOLLAR) {
    let from = start + 2
    for (;;) {
      const close = src.indexOf('$$', from)
      if (close < 0 || close + 2 > max) return false
      if (!unescaped(src, close, start + 2)) { from = close + 1; continue }
      const tex = src.slice(start + 2, close)
      if (!tex.trim()) return false
      if (!silent) {
        const token = state.push('math_inline_display', 'math', 0)
        token.content = tex.trim()
        token.markup = '$$'
        token.meta = { pos: start }
      }
      state.pos = close + 2
      return true
    }
  }

  if (start + 1 >= max || isWhite(src.charCodeAt(start + 1))) return false
  let from = start + 1
  for (;;) {
    const close = src.indexOf('$', from)
    if (close < 0 || close >= max) return false
    if (
      !unescaped(src, close, start + 1) ||
      isWhite(src.charCodeAt(close - 1)) ||
      (close + 1 < max && isDigit(src.charCodeAt(close + 1)))
    ) {
      from = close + 1
      continue
    }
    if (!silent) {
      const token = state.push('math_inline', 'math', 0)
      token.content = src.slice(start + 1, close)
      token.markup = '$'
      token.meta = { pos: start }
    }
    state.pos = close + 1
    return true
  }
}

// ── Citations (Reference pages, design notes §2.6) ───────────────────────────
//
// `[@key]` and `[@a; @b]` set a parenthetical author–year, `@key` in running
// text sets "Author (Year)"; each links to the entry on The literature. Only
// a render that passes a CiteContext has citations — the tutorials pass none,
// so an @ in a tutorial is only ever text. In a bracket every key must exist
// (a missing one throws, which fails the build); a bare @word that is not a
// key is left as text.

export interface CiteContext {
  /** Author part and year for a key, or undefined if the key is unknown. */
  lookup: (key: string) => { authors: string; year: string } | undefined
  /** Where a key's entry lives. */
  href: (key: string) => string
  /** Keys in order of first use — the page's Works cited. */
  used: string[]
}

const AT = 0x40
const LBRACKET = 0x5b
const CITE_BRACKET = /^\[(@[A-Za-z][\w:-]*(?:\s*;\s*@[A-Za-z][\w:-]*)*)\]/
const CITE_BARE = /^@([A-Za-z][\w:-]*[A-Za-z0-9])/

function citeLink(ctx: CiteContext, key: string, text: string): string {
  if (!ctx.used.includes(key)) ctx.used.push(key)
  return `<a href="${ctx.href(key)}" data-internal="true" class="cite">${esc(text)}</a>`
}

function citeBracket(state: StateInline, silent: boolean): boolean {
  const ctx = (state.env as { cite?: CiteContext }).cite
  if (!ctx || state.src.charCodeAt(state.pos) !== LBRACKET) return false
  const m = CITE_BRACKET.exec(state.src.slice(state.pos, state.posMax))
  if (!m) return false
  if (!silent) {
    const parts = m[1].split(';').map(s => s.trim().slice(1)).map(key => {
      const e = ctx.lookup(key)
      if (!e) throw new Error(`citation [@${key}]: no entry with this key in helix.bib`)
      return citeLink(ctx, key, `${e.authors} ${e.year}`)
    })
    const token = state.push('cite', '', 0)
    token.meta = { html: `(${parts.join('; ')})` }
  }
  state.pos += m[0].length
  return true
}

function citeBare(state: StateInline, silent: boolean): boolean {
  const ctx = (state.env as { cite?: CiteContext }).cite
  if (!ctx || state.src.charCodeAt(state.pos) !== AT) return false
  if (state.pos > 0 && /[\w.]/.test(state.src[state.pos - 1])) return false
  const m = CITE_BARE.exec(state.src.slice(state.pos, state.posMax))
  const e = m ? ctx.lookup(m[1]) : undefined
  if (!m || !e) return false
  if (!silent) {
    const token = state.push('cite', '', 0)
    token.meta = { html: `${citeLink(ctx, m[1], e.authors)} (${citeLink(ctx, m[1], e.year)})` }
  }
  state.pos += m[0].length
  return true
}

/** Display math starting a line: `$$ … $$` on one line, or `$$` (optionally
    followed by the first line of TeX) through a line that ends in `$$`. It
    may interrupt a paragraph, and it works inside blockquotes and lists. A
    blank line or the end of the container before the closing `$$` means it is
    not math, and the text is left to the paragraph. */
function mathBlock(state: StateBlock, startLine: number, endLine: number, silent: boolean): boolean {
  const { src } = state
  if (state.sCount[startLine] - state.blkIndent >= 4) return false
  const begin = state.bMarks[startLine] + state.tShift[startLine]
  const end = state.eMarks[startLine]
  if (begin + 2 > end || src.charCodeAt(begin) !== DOLLAR || src.charCodeAt(begin + 1) !== DOLLAR) return false

  const first = src.slice(begin + 2, end)
  const firstTrim = first.trimEnd()
  let tex: string
  let last = startLine

  if (firstTrim.endsWith('$$') && firstTrim.length > 2) {
    // One line: $$ … $$
    tex = firstTrim.slice(0, -2)
    if (tex.includes('$$')) return false
  } else {
    if (first.includes('$$')) return false          // $$a$$ and more text: inline
    const lines = [first]
    let closed = false
    for (let line = startLine + 1; line < endLine; line++) {
      const s = state.bMarks[line] + state.tShift[line]
      const e = state.eMarks[line]
      if (s >= e) return false                       // blank line
      if (state.sCount[line] < state.blkIndent) return false
      const text = src.slice(s, e).trimEnd()
      if (text.endsWith('$$')) {
        lines.push(text.slice(0, -2))
        last = line
        closed = true
        break
      }
      if (text.includes('$$')) return false
      lines.push(text)
    }
    if (!closed) return false
    tex = lines.join('\n')
  }
  if (!tex.trim()) return false
  if (silent) return true

  state.line = last + 1
  const token = state.push('math_block', 'math', 0)
  token.block = true
  token.content = tex.trim()
  token.markup = '$$'
  token.map = [startLine, state.line]
  return true
}

/** KaTeX for the site: a bad equation shows its source in red rather than
    breaking the page (the check script renders with throwOnError). */
export function renderMath(tex: string, display: boolean): string {
  return katex.renderToString(tex, { displayMode: display, throwOnError: false, strict: 'ignore' })
}

// ── Verbatim text (§2.13): oxblood for a YAML key, mute for a comment ─────────

function esc(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
}

/** Where a `#` comment starts on a line (outside quotes), or -1. */
function commentStart(line: string): number {
  let single = false
  let double = false
  for (let i = 0; i < line.length; i++) {
    const c = line[i]
    if (c === "'" && !double) single = !single
    else if (c === '"' && !single) double = !double
    else if (c === '#' && !single && !double && (i === 0 || /\s/.test(line[i - 1]))) return i
  }
  return -1
}

const YAML_KEY = /^(\s*(?:-\s+)*)([^\s:#'"-][^:#]*?|"[^"]*"|'[^']*')(\s*:)(?=\s|$)/u

function markLine(line: string, yaml: boolean): string {
  const cut = commentStart(line)
  const code = cut >= 0 ? line.slice(0, cut) : line
  const comment = cut >= 0 ? `<span class="code-mute">${esc(line.slice(cut))}</span>` : ''
  const m = yaml ? YAML_KEY.exec(code) : null
  const body = m
    ? `${esc(m[1])}<span class="code-key">${esc(m[2])}</span>${esc(m[3])}${esc(code.slice(m[0].length))}`
    : esc(code)
  return body + comment
}

function codeBlock(content: string, lang: string): string {
  const text = content.replace(/\n$/, '')
  const yaml = lang === 'yaml' || lang === 'yml'
  const marked = yaml || lang === 'julia' || lang === 'jl'
    ? text.split('\n').map(l => markLine(l, yaml)).join('\n')
    : esc(text)
  const label = lang ? `<span class="tut-code-lang">${esc(lang)}</span>` : ''
  return `<div class="tut-code">${label}<pre class="code-surface">${marked}</pre></div>\n`
}

// ── Links ─────────────────────────────────────────────────────────────────────

export interface LinkContext {
  /** The Markdown file's path from the repository root,
      e.g. "tutorials/rbc/RBC-Tutorial.md". */
  repoPath: string
  /** A folder under tutorials/ → the slug of its tutorial. */
  slugForDir: Record<string, string>
  /** Is there a bundled model file at this path (relative to tutorials/)? */
  hasModel: (path: string) => boolean
  /** The in-app address that opens a model file in the workspace. */
  modelHref: (path: string) => string
  /** A figure bundled with the site, by its path from the repository root
      ("tutorials/krusell_smith/figures/ks-form-states.png"): the address
      of a picture, or the text of an SVG drawing, which is set into the page
      so that it takes the page's fonts. Undefined when it is not bundled;
      the picture is then taken from GitHub. */
  asset?: (path: string) => { url?: string; svg?: string } | undefined
}

interface Rewritten {
  href: string
  kind: 'anchor' | 'internal' | 'external'
}

function resolvePath(fromFile: string, rel: string): string {
  const parts = rel.startsWith('/') ? [] : fromFile.split('/').slice(0, -1)
  for (const p of rel.split('/')) {
    if (p === '..') parts.pop()
    else if (p !== '.' && p !== '') parts.push(p)
  }
  return parts.join('/')
}

/** A page of the site, written as its address (/reference/steady-state#fixed). */
const SITE_ROUTE = /^\/(reference|tutorials|workspace|about|about-helix|ways-to-run|troubleshooting)(?=[/#]|$)/

export function rewriteHref(href: string, ctx: LinkContext): Rewritten {
  if (href.startsWith('#')) return { href, kind: 'anchor' }
  if (SITE_ROUTE.test(href)) return { href, kind: 'internal' }
  if (/^[a-z][a-z0-9+.-]*:/i.test(href) || href.startsWith('//')) return { href, kind: 'external' }

  const hashAt = href.indexOf('#')
  const pathPart = hashAt >= 0 ? href.slice(0, hashAt) : href
  const hash = hashAt >= 0 ? href.slice(hashAt) : ''
  let decoded = pathPart
  try { decoded = decodeURI(pathPart) } catch { /* keep as written */ }
  const target = resolvePath(ctx.repoPath, decoded)

  const m = /^tutorials\/([^/]+)(?:\/([^/]+))?$/.exec(target)
  if (m) {
    const [, dir, file] = m
    // Another tutorial (its Markdown file, or its folder) → that tutorial's page.
    const slug = ctx.slugForDir[dir]
    if (slug && (!file || /-Tutorial\.md$/.test(file))) return { href: `/tutorials/${slug}${hash}`, kind: 'internal' }
    // A model file on the site → the workspace, with that file open.
    if (file && /\.ya?ml$/i.test(file) && ctx.hasModel(`${dir}/${file}`)) {
      return { href: ctx.modelHref(`${dir}/${file}`), kind: 'internal' }
    }
  }
  const tree = pathPart.endsWith('/') ? 'tree' : 'blob'
  return { href: `${GITHUB_URL}/${tree}/main/${encodeURI(target)}${hash}`, kind: 'external' }
}

// ── Figures ───────────────────────────────────────────────────────────────────
//
// `![what it shows](figures/name.png)` next to the tutorial, as on GitHub. On
// the site a picture is served from the bundle, and an SVG drawing is set
// into the page itself (its text then takes the page's fonts; on GitHub the
// same file shows as a picture). Anything not bundled is taken from GitHub.

function image(tokens: Token[], idx: number, env: unknown, renderAlt: (t: Token[]) => string, renderToken: () => string): string {
  const token = tokens[idx]
  const alt = renderAlt(token.children ?? [])
  token.attrSet('alt', alt)
  const ctx = (env as { links?: LinkContext }).links
  const src = String(token.attrGet('src') ?? '')
  if (ctx && !/^[a-z][a-z0-9+.-]*:/i.test(src) && !src.startsWith('//')) {
    let decoded = src
    try { decoded = decodeURI(src) } catch { /* keep as written */ }
    const target = resolvePath(ctx.repoPath, decoded)
    const found = ctx.asset?.(target)
    if (found?.svg) return `<span class="tut-svg" role="img" aria-label="${esc(alt)}">${found.svg}</span>`
    token.attrSet('src', found?.url ?? `${GITHUB_URL}/raw/main/${encodeURI(target)}`)
  }
  token.attrSet('loading', 'lazy')
  return renderToken()
}

// ── The tutorial reader's extras (Docs/tutorial_redesign_spec.md) ─────────────
//
// Only a render with `reader` set has these; the Reference pages pass none.
//
// - Front matter (T13): the paragraphs between the # H1 and the first rule —
//   "**Files:** …", "**Associated Models:** …" and an italic note — are taken
//   out of the body and returned as data, for the reader to set as a list.
// - Form lines (T1): `<!-- helix:opens [file=<name>.yaml] <path> [| more] -->`
//   on a line of its own becomes a button that opens that part of the form.
// - Cross-references (T2): §4 and §4.1, and the tags of this file's equations
//   (KS-12), become links; each tagged equation gets an anchor per tag.
// - Small typesetting (T10): code of one or two characters loses its box, and
//   inline math keeps the punctuation after it on its line.

/** A model file named at the top of a tutorial. */
export interface FrontMatterFile {
  /** Under tutorials/, e.g. "krusell_smith/KrusellSmith-Tutorial.yaml". */
  path: string
  /** As written in the link ("KrusellSmith-Tutorial.yaml"). */
  name: string
  href: string
  /** The words in its parentheses, as inline HTML ('' when none). */
  descHtml: string
}

export interface FrontMatter {
  files: FrontMatterFile[]
  /** The "Associated Model(s):" line without its label, as inline HTML. */
  relatedHtml: string
  /** The italic note, without the italics, as inline HTML. */
  notesHtml: string
}

/** The pane sign: two panes, an arrow into the right one. */
export const PANE_ICON =
  '<svg class="ic-pane" width="18" height="12" viewBox="0 0 18 12" aria-hidden="true">' +
  '<rect x=".75" y=".75" width="16.5" height="10.5" rx="1.5" fill="none" stroke="currentColor" stroke-width="1.3"/>' +
  '<path d="M7 .75v10.5" stroke="currentColor" stroke-width="1.3"/>' +
  '<path d="M9.6 6h5M12.6 3.9 14.7 6l-2.1 2.1" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"/></svg>'

const PREAMBLE_LABEL = /^(Model Files?|Files?|Associated Models?)\s*:$/

/** Inline tokens without the empty text and line breaks at their ends. */
function trimmed(children: Token[] | null): Token[] {
  let kids = children ?? []
  const blank = (t?: Token) => !!t && ((t.type === 'text' && !t.content.trim()) || t.type === 'softbreak' || t.type === 'hardbreak')
  while (blank(kids[0])) kids = kids.slice(1)
  while (blank(kids[kids.length - 1])) kids = kids.slice(0, -1)
  return kids
}

function parseFiles(kids: Token[], env: Record<string, unknown>, links: LinkContext): FrontMatterFile[] {
  const out: FrontMatterFile[] = []
  let k = 0
  while (k < kids.length) {
    if (kids[k].type !== 'link_open') { k++; continue }
    const raw = String(kids[k].attrGet('href') ?? '')
    let j = k + 1
    let name = ''
    while (j < kids.length && kids[j].type !== 'link_close') name += kids[j++].content
    let n = j + 1
    while (n < kids.length && kids[n].type !== 'link_open') n++
    let desc = md.renderer.renderInline(kids.slice(j + 1, n), md.options, env).trim()
    desc = desc.replace(/^[·,;\s]+|[·,;\s]+$/g, '').trim()
    const paren = /^\(([\s\S]*)\)$/.exec(desc)
    if (paren) desc = paren[1].trim()
    let decoded = raw
    try { decoded = decodeURI(raw) } catch { /* keep as written */ }
    const path = resolvePath(links.repoPath, decoded).replace(/^tutorials\//, '')
    const href = links.hasModel(path) ? links.modelHref(path) : rewriteHref(raw, links).href
    out.push({ path, name: name.trim() || path.split('/').pop() || path, href, descHtml: desc })
    k = n
  }
  return out
}

/** Takes the front matter out of the tokens, or leaves them as they are and
    returns undefined when a paragraph there is not one it knows. */
function extractFrontMatter(tokens: Token[], env: Record<string, unknown>, links: LinkContext): FrontMatter | undefined {
  const h1 = tokens.findIndex(t => t.type === 'heading_open' && t.tag === 'h1')
  const start = h1 >= 0 ? h1 + 3 : 0
  const fm: FrontMatter = { files: [], relatedHtml: '', notesHtml: '' }
  let i = start
  let seen = 0
  while (tokens[i]?.type === 'paragraph_open') {
    const kids = trimmed(tokens[i + 1]?.children ?? null)
    if (tokens[i + 1]?.type !== 'inline' || tokens[i + 2]?.type !== 'paragraph_close') return undefined
    const label = kids[0]?.type === 'strong_open' && kids[2]?.type === 'strong_close' && kids[1]?.type === 'text'
      ? PREAMBLE_LABEL.exec(kids[1].content.trim()) : null
    if (label) {
      const rest = trimmed(kids.slice(3))
      if (/^Associated/.test(label[1])) fm.relatedHtml = md.renderer.renderInline(rest, md.options, env).trim()
      else fm.files = parseFiles(rest, env, links)
    } else if (kids[0]?.type === 'em_open' && kids[kids.length - 1]?.type === 'em_close') {
      fm.notesHtml = md.renderer.renderInline(kids.slice(1, -1), md.options, env).trim()
    } else {
      return undefined
    }
    seen++
    i += 3
  }
  if (!seen) return undefined
  if (tokens[i]?.type === 'hr') i++
  tokens.splice(start, i - start)
  return fm
}

const OPENS = /^\s*<!--\s*helix:opens\s+([\s\S]*?)\s*-->\s*$/
const FORM_TABLES: Record<string, string> = {
  states: 'States', policies: 'Policies', constraints: 'Constraints', definitions: 'Definitions', aggregates: 'Aggregates',
}
const FORM_SECTIONS: Record<string, string> = {
  agents: 'Agents', markets: 'Markets', exogenous: 'Exogenous variables', parameters: 'Parameters',
  'steady-state': 'Steady state', solution: 'Solution settings',
}

/** The button a `helix:opens` comment becomes. `modelPath` is the tutorial's
    own model file, under tutorials/. */
export function formLine(spec: string, modelPath: string): string {
  let rest = spec.trim()
  let file = ''
  const f = /^file=(\S+)\s+/.exec(rest)
  if (f) { file = f[1]; rest = rest.slice(f[0].length) }
  let addition = ''
  const bar = rest.indexOf('|')
  if (bar >= 0) { addition = rest.slice(bar + 1).trim(); rest = rest.slice(0, bar).trim() }
  const path = rest.trim()
  const parts = path.split('/')
  const name = (s: string) => `<span class="helix-expr">${helixToHtml(s)}</span>`
  const shown: string[] = []
  if (parts[0] === 'agents') {
    if (parts.length === 1) shown.push('Agents')
    else {
      shown.push(esc(parts[1]))
      if (parts[2]) shown.push(FORM_TABLES[parts[2]] ?? esc(parts[2]))
      if (parts[3]) shown.push(name(parts.slice(3).join('/')))
    }
  } else if (parts[0] === 'steady-state') {
    shown.push('Steady state')
    const guesses = parts[1] === 'guesses'
    if (parts[1] && parts[2]) shown.push(guesses ? `Guess for ${name(parts.slice(2).join('/'))}` : `Fixed value of ${name(parts.slice(2).join('/'))}`)
    else if (parts[1]) shown.push(guesses ? 'Guesses' : 'Fixed values')
  } else if (parts[0] !== 'solve') {
    shown.push(FORM_SECTIONS[parts[0]] ?? esc(parts[0]))
    if (parts[1]) shown.push(name(parts.slice(1).join('/')))
  }
  let pathHtml = shown.join('<span class="fl-sep"> › </span>')
  if (addition) pathHtml += `, ${esc(addition)}`
  const dir = modelPath.split('/').slice(0, -1).join('/')
  const filePath = file ? (dir ? `${dir}/${file}` : file) : ''
  const own = !file || filePath === modelPath
  const verb = parts[0] === 'solve'
    ? 'Solve this model in the form'
    : own ? 'Show in the form'
      : /-Calibration\.ya?ml$/i.test(file) ? 'Open the calibrated file in the form' : `Open ${esc(file)} in the form`
  return `<div class="fl-line"><button type="button" class="formlink" data-opens="${esc(path)}"${own ? '' : ` data-file="${esc(filePath)}"`}>` +
    `${PANE_ICON}<span class="fl-verb">${verb}</span>${pathHtml ? `<span class="fl-path">${pathHtml}</span>` : ''}</button></div>\n`
}

const TAG = /\\tag\*?\{([^}]*)\}/g
/** The anchor id of an equation tag: "KS-A1" → "eq-ks-a1". */
export const tagId = (tag: string) => 'eq-' + tag.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '')

/** The anchors of a display equation's tags, set just before it. */
function eqAnchors(t: Token): string {
  const ids = (t.meta as { eqIds?: string[] } | null)?.eqIds ?? []
  return ids.map(id => `<span class="eq-anchor" id="${id}"></span>`).join('')
}

const escRe = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')

/** Gives each tagged display equation its anchors; returns tag → id. */
function anchorEquations(tokens: Token[]): Map<string, string> {
  const ids = new Map<string, string>()
  const take = (t: Token) => {
    const mine: string[] = []
    for (const m of t.content.matchAll(TAG)) {
      const tag = m[1].trim()
      if (!tag || ids.has(tag)) continue
      ids.set(tag, tagId(tag))
      mine.push(tagId(tag))
    }
    if (mine.length) t.meta = { ...(t.meta ?? {}), eqIds: mine }
  }
  for (const t of tokens) {
    if (t.type === 'math_block') take(t)
    else if (t.type === 'inline') for (const c of t.children ?? []) if (c.type === 'math_inline_display') take(c)
  }
  return ids
}

/** § references and equation tags as links; short code and math followed by
    punctuation set as T10 asks. Headings are left alone. */
function typesetText(tokens: Token[], secIds: Map<string, string>, tagIds: Map<string, string>): void {
  const Tok = tokens[0].constructor as new (type: string, tag: string, nesting: number) => Token
  const html = (content: string) => { const h = new Tok('html_inline', '', 0); h.content = content; return h }
  const text = (content: string) => { const t = new Tok('text', '', 0); t.content = content; return t }
  const tags = [...tagIds.keys()].sort((a, b) => b.length - a.length).map(escRe)
  const source = '§\\s?(\\d+(?:\\.\\d+)*)' + (tags.length ? `|(?<![A-Za-z0-9-])(${tags.join('|')})(?![A-Za-z0-9])` : '')
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i]
    if (t.type !== 'inline' || !t.children || tokens[i - 1]?.type === 'heading_open') continue
    const kids = t.children
    const out: Token[] = []
    let inLink = 0
    for (let k = 0; k < kids.length; k++) {
      const c = kids[k]
      if (c.type === 'link_open') inLink++
      else if (c.type === 'link_close') inLink--
      if (!inLink && c.type === 'math_inline') {
        const next = kids[k + 1]
        const p = next?.type === 'text' ? /^[.,;:)]+/.exec(next.content) : null
        if (p) {
          out.push(html(`<span class="nw">${renderMath(c.content, false)}${esc(p[0])}</span>`))
          next.content = next.content.slice(p[0].length)
          continue
        }
      }
      if (!inLink && c.type === 'code_inline' && [...c.content].length <= 2) {
        out.push(html(`<code class="glyph">${esc(c.content)}</code>`))
        continue
      }
      if (!inLink && c.type === 'text' && c.content) {
        const re = new RegExp(source, 'g')
        let last = 0
        let m: RegExpExecArray | null
        let any = false
        while ((m = re.exec(c.content))) {
          const id = m[1] ? secIds.get(m[1]) : tagIds.get(m[2])
          if (!id) continue
          any = true
          if (m.index > last) out.push(text(c.content.slice(last, m.index)))
          out.push(html(`<a href="#${id}" class="xref${m[2] ? ' xref-eq' : ''}">${esc(m[0])}</a>`))
          last = m.index + m[0].length
        }
        if (any) {
          if (last < c.content.length) out.push(text(c.content.slice(last)))
          continue
        }
      }
      out.push(c)
    }
    t.children = out
  }
}

// ── The parser ────────────────────────────────────────────────────────────────

const stripComments = (s: string) => s.replace(/<!--[\s\S]*?(?:-->|$)/g, '')

function createMd(): MarkdownIt {
  const md = markdownit({ html: true, linkify: false, typographer: false })
  md.inline.ruler.before('escape', 'math_inline', mathInline)
  md.inline.ruler.before('link', 'cite_bracket', citeBracket)
  md.inline.ruler.before('link', 'cite_bare', citeBare)
  md.block.ruler.before('table', 'math_block', mathBlock, { alt: ['paragraph', 'reference', 'blockquote', 'list'] })

  const r = md.renderer.rules
  r.cite = (tokens, idx) => (tokens[idx].meta as { html: string }).html
  r.math_inline = (tokens, idx) => renderMath(tokens[idx].content, false)
  r.math_inline_display = (tokens, idx) => eqAnchors(tokens[idx]) + renderMath(tokens[idx].content, true)
  r.math_block = (tokens, idx) => `<div class="tut-math">${eqAnchors(tokens[idx])}${renderMath(tokens[idx].content, true)}</div>\n`
  r.html_block = (tokens, idx) => stripComments(tokens[idx].content)
  r.html_inline = (tokens, idx) => stripComments(tokens[idx].content)
  r.fence = (tokens, idx) => codeBlock(tokens[idx].content, tokens[idx].info.trim().split(/\s+/)[0] ?? '')
  r.code_block = (tokens, idx) => codeBlock(tokens[idx].content, '')
  r.image = (tokens, idx, options, env, self) =>
    image(tokens, idx, env, children => self.renderInlineAsText(children, options, env), () => self.renderToken(tokens, idx, options))
  r.table_open = () => '<div class="tut-table"><table>\n'
  r.table_close = () => '</table></div>\n'
  r.link_open = (tokens, idx, options, env, self) => {
    const token = tokens[idx]
    const ctx = (env as { links?: LinkContext }).links
    const href = token.attrGet('href')
    if (ctx && typeof href === 'string') {
      const out = rewriteHref(href, ctx)
      token.attrSet('href', out.href)
      if (out.kind === 'internal') token.attrSet('data-internal', 'true')
      if (out.kind === 'external') { token.attrSet('target', '_blank'); token.attrSet('rel', 'noreferrer') }
    }
    return self.renderToken(tokens, idx, options)
  }
  return md
}

const md = createMd()

// ── Rendering a tutorial ──────────────────────────────────────────────────────

export interface TutorialHeading {
  level: 2 | 3
  id: string
  /** Plain text, math as its TeX. */
  text: string
  /** The heading's inline HTML (code and math rendered). */
  html: string
}

export interface RenderedTutorial {
  /** The file's # H1, as inline HTML (empty if the file has none). */
  titleHtml: string
  titleText: string
  /** The body, without the H1. */
  html: string
  /** ## and ### headings, in document order. */
  headings: TutorialHeading[]
  /** The tutorial reader only: the front matter taken out of the body. */
  frontMatter?: FrontMatter
}

function plainText(tokens: Token[] | null): string {
  let s = ''
  for (const t of tokens ?? []) {
    if (t.type === 'text' || t.type === 'code_inline' || t.type === 'math_inline' || t.type === 'math_inline_display') s += t.content
    else if (t.type === 'softbreak' || t.type === 'hardbreak') s += ' '
    else if (t.type === 'image') s += plainText(t.children)
  }
  return s
}

/** The first inline token inside a blockquote, for recognising the asides. */
function asideKind(tokens: Token[], openIdx: number): string {
  for (let i = openIdx + 1; i < tokens.length && tokens[i].type !== 'blockquote_close'; i++) {
    if (tokens[i].type !== 'inline') continue
    const c = tokens[i].content
    if (/^\*\*Helix note\b/.test(c)) return 'tut-aside tut-aside-helix'
    if (/^\*\*Economics aside\b/.test(c)) return 'tut-aside tut-aside-econ'
    return 'tut-aside'
  }
  return 'tut-aside'
}

/** An id written at the end of a heading, `## The words {#the-id}`. A
    heading keeps the address that other pages and the message registry link
    to when its words change. The id is taken off the heading's text. */
const EXPLICIT_ID = /\s*\{#([A-Za-z0-9_-]+)\}\s*$/

function explicitId(inline: Token): string | undefined {
  const children = inline.children ?? []
  const last = children[children.length - 1]
  if (!last || last.type !== 'text') return undefined
  const m = EXPLICIT_ID.exec(last.content)
  if (!m) return undefined
  last.content = last.content.slice(0, m.index)
  return m[1]
}

/** How a tutorial is laid out on the site (the Reference pages pass none). */
export interface RenderOptions {
  /** Each ## section folds: its heading is a button, and its body starts
      closed (Vasudeva, 2026-11-12). */
  foldSections?: boolean
  /** Each aside ("> **Helix note — …**", "> **Economics aside — …**") folds
      to a line with its kind and its title. */
  foldAsides?: boolean
  /** The tutorial reader's extras (front matter, form lines, cross-references,
      small typesetting, the places for a section's actions and its end).
      `modelPath` is the tutorial's own model file, under tutorials/. */
  reader?: { modelPath: string }
}

/** A section's number, written at the start of its heading ("4. Building …"). */
const SECTION_NUMBER = /^(\d+)\.\s+/

/** Turn a token into raw HTML in place. */
function asHtml(t: Token, html: string): void {
  t.type = 'html_block'
  t.tag = ''
  t.nesting = 0
  t.content = html
  t.children = null
}

/** An aside as a fold: "<details><summary>kind · title</summary>…</details>".
    The title is the bold text that opens the aside, without its kind. */
function foldAside(tokens: Token[], openIdx: number, cls: string, env: Record<string, unknown>): void {
  let k = openIdx + 1
  while (k < tokens.length && tokens[k].type !== 'inline' && tokens[k].type !== 'blockquote_close') k++
  const inline = tokens[k]
  let children = inline?.type === 'inline' ? inline.children ?? [] : []
  // markdown-it may put an empty text token before the bold title
  while (children[0]?.type === 'text' && !children[0].content) children = children.slice(1)
  const close = children.findIndex(t => t.type === 'strong_close')
  if (children[0]?.type !== 'strong_open' || close < 0) return

  const title = children.slice(1, close)
  let kind = cls.includes('helix') ? 'Helix note' : 'Economics aside'
  const first = title[0]
  if (first?.type === 'text') {
    const m = /^(Helix note|Economics aside)\s*[—–-]?\s*/.exec(first.content)
    if (m) { kind = m[1]; first.content = first.content.slice(m[0].length) }
  }
  const last = title[title.length - 1]
  if (last?.type === 'text') last.content = last.content.replace(/[.:]\s*$/, '')
  const titleHtml = md.renderer.renderInline(title, md.options, env)

  let rest = children.slice(close + 1)
  while (rest[0]?.type === 'softbreak' || (rest[0]?.type === 'text' && !rest[0].content.trim())) rest = rest.slice(1)
  if (rest[0]?.type === 'text') rest[0].content = rest[0].content.replace(/^\s+/, '')
  inline.children = rest
  if (!rest.length) {
    if (tokens[k - 1]?.type === 'paragraph_open') tokens[k - 1].hidden = true
    if (tokens[k + 1]?.type === 'paragraph_close') tokens[k + 1].hidden = true
  }

  let depth = 0
  for (let j = openIdx; j < tokens.length; j++) {
    if (tokens[j].type === 'blockquote_open') depth++
    else if (tokens[j].type === 'blockquote_close' && --depth === 0) {
      asHtml(tokens[j], '</div></details>\n')
      break
    }
  }
  asHtml(tokens[openIdx],
    `<details class="${cls}"><summary><span class="tut-aside-kind">${esc(kind)}</span>` +
    `<span class="tut-aside-title">${titleHtml}</span></summary><div class="tut-aside-body">\n`)
}

export function renderTutorial(src: string, links: LinkContext, cite?: CiteContext, options: RenderOptions = {}): RenderedTutorial {
  const env = { links, cite }
  const tokens = md.parse(src, env)
  const reader = options.reader
  const frontMatter = reader ? extractFrontMatter(tokens, env, links) : undefined
  const slugger = new GithubSlugger()
  const headings: TutorialHeading[] = []
  let titleHtml = ''
  let titleText = ''
  let drop = -1
  const sectionAt = new Map<number, { id: string; html: string; text: string }>()

  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i]
    if (t.type === 'heading_open') {
      const inline = tokens[i + 1]
      const fixed = explicitId(inline)
      const text = plainText(inline.children).trim()
      const id = fixed ?? slugger.slug(text)
      t.attrSet('id', id)
      const level = Number(t.tag.slice(1))
      const html = md.renderer.renderInline(inline.children ?? [], md.options, env)
      if (level === 1 && drop < 0) {
        titleHtml = html
        titleText = text
        drop = i
      } else if (level === 2 || level === 3) {
        headings.push({ level, id, text, html })
        if (level === 2) sectionAt.set(i, { id, html, text })
      }
    } else if (t.type === 'blockquote_open') {
      const cls = asideKind(tokens, i)
      t.attrJoin('class', cls)
      if (options.foldAsides && cls !== 'tut-aside') foldAside(tokens, i, cls, env as Record<string, unknown>)
    } else if (reader && t.type === 'html_block') {
      const m = OPENS.exec(t.content)
      if (m) t.content = formLine(m[1], reader.modelPath)
    }
  }

  if (reader && tokens.length) {
    const secIds = new Map<string, string>()
    for (const h of headings) {
      const m = /^(\d+(?:\.\d+)*)\.?\s/.exec(h.text)
      if (m && !secIds.has(m[1])) secIds.set(m[1], h.id)
    }
    typesetText(tokens, secIds, anchorEquations(tokens))
  }

  // Each ## heading and what follows it, up to the next ##, as one section:
  // the heading is the button that opens it. In the reader, the heading has a
  // place for the section's actions and the body a place for its end (T7).
  if (options.foldSections && sectionAt.size) {
    const Tok = tokens[0].constructor as new (type: string, tag: string, nesting: number) => Token
    const indices = [...sectionAt.keys()].sort((x, y) => y - x)   // from the last: splicing keeps earlier indices
    const order = [...indices].reverse()
    const first = indices[indices.length - 1]
    const close = (id: string) => (reader ? `<div class="sec-end" data-sec="${id}"></div>` : '') + '</div></section>\n'
    for (const i of indices) {
      const sec = sectionAt.get(i)!
      const m = SECTION_NUMBER.exec(sec.text)
      const label = m ? sec.html.replace(SECTION_NUMBER, '') : sec.html
      const prev = order[order.indexOf(i) - 1]
      const before = i === first ? '' : close(sectionAt.get(prev)!.id)
      tokens.splice(i + 1, 2)                                        // the heading's inline and heading_close
      asHtml(tokens[i], before +
        `<section class="tut-sec" data-sec="${sec.id}"><h2 id="${sec.id}" class="tut-sec-head">` +
        `<button type="button" class="tut-sec-toggle" aria-expanded="false" aria-controls="${sec.id}--body">` +
        `<span class="tut-sec-num">${m ? m[1] : ''}</span><span class="tut-sec-title">${label}</span>` +
        `<span class="tut-sec-mark" aria-hidden="true"></span></button>` +
        (reader ? `<span class="sec-acts" data-sec="${sec.id}"></span>` : '') + `</h2>` +
        `<div class="tut-sec-body" id="${sec.id}--body" hidden="until-found">\n`)
    }
    const end = new Tok('html_block', '', 0)
    end.block = true
    end.content = close(sectionAt.get(order[order.length - 1])!.id)
    tokens.push(end)
  }
  if (drop >= 0) tokens.splice(drop, 3)

  return { titleHtml, titleText, html: md.renderer.render(tokens, md.options, env), headings, frontMatter }
}

// ── For the KaTeX check script ────────────────────────────────────────────────

export interface MathSpan {
  /** 1-based line of the file where the span starts. */
  line: number
  tex: string
  display: boolean
}

export interface StrayDollar {
  line: number
  /** The text around the dollar. */
  context: string
}

/** Every math span in a file, found by the same tokenizer the site uses, and
    every dollar that opened no math and was left in the text (usually an
    unmatched delimiter). */
export function extractMath(src: string): { spans: MathSpan[]; strays: StrayDollar[] } {
  const pending: NonNullable<StrayEnv['strays']> = []
  const tokens = md.parse(src, { strays: pending })
  const spans: MathSpan[] = []
  const strays: StrayDollar[] = []
  let line = 0
  for (const t of tokens) {
    if (t.map) line = t.map[0]
    if (t.type === 'math_block') {
      spans.push({ line: line + 1, tex: t.content, display: true })
    } else if (t.type === 'inline' && t.children) {
      const lineAt = (pos: number) => line + 1 + (t.content.slice(0, pos).match(/\n/g)?.length ?? 0)
      for (const c of t.children) {
        if (c.type === 'math_inline' || c.type === 'math_inline_display') {
          const pos = (c.meta?.pos as number | undefined) ?? 0
          spans.push({ line: lineAt(pos), tex: c.content, display: c.type === 'math_inline_display' })
        }
      }
      while (pending.length && pending[0].src === t.content) {
        const { pos } = pending.shift()!
        const context = t.content.slice(Math.max(0, pos - 50), pos + 50).replace(/\s+/g, ' ')
        strays.push({ line: lineAt(pos), context })
      }
    }
  }
  return { spans, strays }
}

// ── Short Markdown fragments (the registry's prose fields) ───────────────────

/** One paragraph of Markdown as inline HTML: code, emphasis, math, links. */
export function renderInlineMarkdown(src: string, links?: LinkContext): string {
  return md.renderInline(src, { links })
}
