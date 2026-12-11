// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// registry.ts — the message registry (src/message_registry.toml), read at
// build time and never copied: the Errors and messages page is generated
// from the same file Helix prints from, so the two cannot drift (design
// notes §2.5).
//
// The registry uses a small part of TOML: tables named by a quoted id
// (["HX-SS-NOCONV"]), sub-tables for phrase variants
// (["HX-SS-LM-FALLBACK".variants.reason]), and keys whose values are basic
// strings, multi-line basic strings, or arrays of strings. The parser below
// reads exactly that part and throws on anything else, so a registry edit
// that steps outside it fails the build instead of dropping text. The check
// script compares its output with Python's tomllib on the real file.

export type Stage = 'parse' | 'build' | 'steady_state' | 'jacobian' | 'transition' | 'results'
export type Severity = 'stops_solve' | 'result_not_usable' | 'advisory' | 'progress'

export interface RegistryEntry {
  id: string
  stage: Stage
  severity: Severity
  surface: 'print' | 'log'
  docs: 'full' | 'compact'
  title: string
  headline?: string
  message?: string
  means?: string
  do?: string[]
  see_also?: string[]
  /** Phrase tables per placeholder: variants[placeholder][key] = phrase. */
  variants?: Record<string, Record<string, string>>
}

type Value = string | string[] | Table
interface Table { [key: string]: Value }

// ── The TOML subset ──────────────────────────────────────────────────────────

const ESCAPES: Record<string, string> = { '"': '"', '\\': '\\', n: '\n', t: '\t', r: '\r', b: '\b', f: '\f' }

class Reader {
  pos = 0
  constructor(readonly src: string) {}
  fail(msg: string): never {
    const line = this.src.slice(0, this.pos).split('\n').length
    throw new Error(`message_registry.toml line ${line}: ${msg}`)
  }
  peek(s: string) { return this.src.startsWith(s, this.pos) }
  eof() { return this.pos >= this.src.length }
  /** Spaces, tabs, and (optionally) newlines and comments. */
  skip(newlines: boolean) {
    while (!this.eof()) {
      const c = this.src[this.pos]
      if (c === ' ' || c === '\t' || c === '\r') this.pos++
      else if (c === '#') { while (!this.eof() && this.src[this.pos] !== '\n') this.pos++ }
      else if (newlines && c === '\n') this.pos++
      else break
    }
  }
  /** A basic string "…" or a multi-line basic string """…""". */
  string(): string {
    const multi = this.peek('"""')
    this.pos += multi ? 3 : 1
    if (multi && this.src[this.pos] === '\n') this.pos++ // a newline right after """ is trimmed
    let out = ''
    for (;;) {
      if (this.eof()) this.fail('unterminated string')
      if (multi ? this.peek('"""') : this.src[this.pos] === '"') {
        // """"" (quotes before the closing delimiter) belong to the string
        if (multi) { while (this.src[this.pos + 3] === '"') { out += '"'; this.pos++ } this.pos += 3 } else this.pos++
        return out
      }
      const c = this.src[this.pos]
      if (c === '\n' && !multi) this.fail('newline in a single-line string')
      if (c === '\\') {
        const e = this.src[this.pos + 1]
        if (multi && (e === '\n' || e === ' ' || e === '\t' || e === '\r')) {
          // line-ending backslash: trim the newline and the whitespace after it
          this.pos++
          while (!this.eof() && /[ \t\r\n]/.test(this.src[this.pos])) this.pos++
          continue
        }
        if (e === 'u' || e === 'U') {
          const n = e === 'u' ? 4 : 8
          out += String.fromCodePoint(parseInt(this.src.slice(this.pos + 2, this.pos + 2 + n), 16))
          this.pos += 2 + n
          continue
        }
        if (!(e in ESCAPES)) this.fail(`unknown escape \\${e}`)
        out += ESCAPES[e]
        this.pos += 2
        continue
      }
      out += c
      this.pos++
    }
  }
  value(): string | string[] {
    if (this.peek('"')) return this.string()
    if (this.peek('[')) {
      this.pos++
      const items: string[] = []
      for (;;) {
        this.skip(true)
        if (this.peek(']')) { this.pos++; return items }
        if (!this.peek('"')) this.fail('arrays in the registry hold strings only')
        items.push(this.string())
        this.skip(true)
        if (this.peek(',')) this.pos++
        else if (!this.peek(']')) this.fail('expected , or ] in an array')
      }
    }
    return this.fail('values in the registry are strings or arrays of strings')
  }
  /** A dotted key: bare or quoted parts. */
  key(): string[] {
    const parts: string[] = []
    for (;;) {
      this.skip(false)
      if (this.peek('"')) parts.push(this.string())
      else {
        const m = /^[A-Za-z0-9_-]+/.exec(this.src.slice(this.pos))
        if (!m) this.fail('expected a key')
        parts.push(m[0])
        this.pos += m[0].length
      }
      this.skip(false)
      if (this.peek('.')) { this.pos++; continue }
      return parts
    }
  }
}

function tableAt(root: Table, path: string[]): Table {
  let t = root
  for (const p of path) {
    const next = t[p]
    if (next === undefined) t = (t[p] = {})
    else if (typeof next === 'object' && !Array.isArray(next)) t = next
    else throw new Error(`message_registry.toml: ${path.join('.')} is not a table`)
  }
  return t
}

/** Parse the registry's TOML subset into plain nested objects. */
export function parseRegistryToml(src: string): Record<string, unknown> {
  const r = new Reader(src)
  const root: Table = {}
  let current = root
  for (;;) {
    r.skip(true)
    if (r.eof()) return root
    if (r.peek('[')) {
      if (r.peek('[[')) r.fail('arrays of tables are not used in the registry')
      r.pos++
      const path = r.key()
      if (!r.peek(']')) r.fail('expected ]')
      r.pos++
      current = tableAt(root, path)
      continue
    }
    const path = r.key()
    if (!r.peek('=')) r.fail('expected =')
    r.pos++
    r.skip(false)
    const v = r.value()
    const owner = tableAt(current, path.slice(0, -1))
    const k = path[path.length - 1]
    if (k in owner) r.fail(`duplicate key ${path.join('.')}`)
    owner[k] = v
    r.skip(false)
    if (!r.eof() && !r.peek('\n')) r.fail('expected the end of the line')
  }
}

/** The registry's entries, in file order. An entry whose fields have the
    wrong shape throws — most often a field written below a variants header,
    which TOML files under the variants table. */
export function registryEntries(src: string): RegistryEntry[] {
  const raw = parseRegistryToml(src)
  return Object.entries(raw).map(([id, t]) => {
    const e = t as Record<string, unknown>
    const bad = (msg: string): never => { throw new Error(`message_registry.toml, ${id}: ${msg}`) }
    for (const f of ['stage', 'severity', 'surface', 'docs', 'title', 'headline', 'message', 'means']) {
      if (f in e && typeof e[f] !== 'string') bad(`${f} must be a string`)
    }
    for (const f of ['do', 'see_also']) {
      if (f in e && !Array.isArray(e[f])) bad(`${f} must be a list of strings`)
    }
    for (const [ph, table] of Object.entries((e.variants ?? {}) as Record<string, Record<string, unknown>>)) {
      for (const [k, v] of Object.entries(table)) {
        if (typeof v !== 'string') bad(`variants.${ph}.${k} must be a string (is a field misplaced below the variants header?)`)
      }
    }
    return { id, ...(e as Omit<RegistryEntry, 'id'>) }
  })
}
