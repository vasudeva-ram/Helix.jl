// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// bib.ts — helix.bib, the one bibliography for the whole site (design notes
// §2.6). Pages cite by key ([@auclert2021]); the site sets the author–year,
// links it to the entry on The literature, and collects each page's keys
// into its Works cited. A key with no entry fails the build.
//
// The file is ordinary BibTeX written in UTF-8, so it downloads as a valid
// bibliography. Three fields are Helix's own, and BibTeX ignores them:
//   helixgroup    the heading the entry is listed under on The literature
//   helixnote     "In Helix": what the paper contributed
//   helixdeparts  "Departs": where Helix does something else

export interface BibEntry {
  key: string
  type: string
  fields: Record<string, string>
}

/** Parse BibTeX entries: @type{key, field = {…} | "…" | 123, …}. */
export function parseBib(src: string): BibEntry[] {
  const out: BibEntry[] = []
  let i = 0
  const fail: (msg: string) => never = (msg: string): never => {
    const line = src.slice(0, i).split('\n').length
    throw new Error(`helix.bib line ${line}: ${msg}`)
  }
  const ws = () => { while (i < src.length && /\s/.test(src[i])) i++ }
  // A line starting with % is a comment (as biber reads it); skip it so an @
  // in a comment is never taken for an entry.
  src = src.replace(/^[ \t]*%.*$/gm, m => ' '.repeat(m.length))
  while (i < src.length) {
    const at = src.indexOf('@', i)
    if (at < 0) break
    i = at + 1
    const type = /^[A-Za-z]+/.exec(src.slice(i))?.[0]
    if (!type) fail('expected an entry type after @')
    i += type.length
    ws()
    if (src[i] !== '{') fail('expected {')
    i++
    if (type.toLowerCase() === 'comment') { skipBraced(); continue }
    const key = /^[^,\s]+/.exec(src.slice(i))?.[0]
    if (!key) fail('expected a key')
    i += key.length
    const fields: Record<string, string> = {}
    for (;;) {
      ws()
      if (src[i] === ',') { i++; ws() }
      if (src[i] === '}') { i++; break }
      const name = /^[A-Za-z_-]+/.exec(src.slice(i))?.[0]
      if (!name) fail(`expected a field name in ${key}`)
      i += name.length
      ws()
      if (src[i] !== '=') fail(`expected = after ${name} in ${key}`)
      i++
      ws()
      let value: string
      if (src[i] === '{') { i++; value = readBraced() }
      else if (src[i] === '"') {
        const end = src.indexOf('"', i + 1)
        if (end < 0) fail('unterminated "')
        value = src.slice(i + 1, end)
        i = end + 1
      } else {
        const m = /^[A-Za-z0-9]+/.exec(src.slice(i))
        if (!m) fail(`bad value for ${name} in ${key}`)
        value = m[0]
        i += value.length
      }
      fields[name.toLowerCase()] = value.replace(/\s+/g, ' ').trim()
    }
    out.push({ key, type: type.toLowerCase(), fields })
  }
  return out

  function readBraced(): string {
    let depth = 1
    const start = i
    while (i < src.length && depth > 0) {
      if (src[i] === '{') depth++
      else if (src[i] === '}') depth--
      i++
    }
    if (depth) fail('unbalanced braces')
    return src.slice(start, i - 1)
  }
  function skipBraced() { readBraced() }
}

/** Strip the braces BibTeX uses to protect capitals, and turn the few
    commands the file uses into text. */
export function bibText(s: string): string {
  return s
    .replace(/\\&/g, '&')
    .replace(/--/g, '–')
    .replace(/\\textsuperscript\{([^}]*)\}/g, '$1')
    .replace(/[{}]/g, '')
}

interface Name { last: string; first: string }

function names(field: string | undefined): Name[] {
  if (!field) return []
  return field.split(/\s+and\s+/).map(n => {
    const t = bibText(n).trim()
    if (t.includes(',')) {
      const [last, first] = t.split(',', 2).map(x => x.trim())
      return { last, first }
    }
    const parts = t.split(/\s+/)
    return { last: parts.pop() ?? t, first: parts.join(' ') }
  })
}

const initials = (first: string) =>
  first.split(/\s+/).filter(Boolean).map(w => w.split('-').map(p => `${p[0]}.`).join('-')).join(' ')

/** "Auclert et al.", "Levenberg", "Walker and Ni" — the in-text author part. */
export function shortAuthors(e: BibEntry): string {
  const ns = names(e.fields.author ?? e.fields.editor)
  if (ns.length === 0) return bibText(e.fields.organization ?? e.fields.title ?? e.key)
  if (ns.length === 1) return ns[0].last
  if (ns.length === 2) return `${ns[0].last} and ${ns[1].last}`
  return `${ns[0].last} et al.`
}

export const year = (e: BibEntry) => e.fields.year ?? 'n.d.'

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')

/** The full reference, as HTML: Author, A., and Author, B. (2021). Title. *Venue*, 89(5), 1–2. */
export function referenceHtml(e: BibEntry): string {
  const f = e.fields
  const ns = names(f.author ?? f.editor)
  const people = ns.map((n, k) => (k === 0 ? `${n.last}, ${initials(n.first)}` : `${initials(n.first)} ${n.last}`))
  let who = people.length <= 1 ? (people[0] ?? '') : `${people.slice(0, -1).join(', ')}${people.length > 2 ? ',' : ''} and ${people[people.length - 1]}`
  if (!f.author && f.editor) who += ns.length > 1 ? ' (eds.)' : ' (ed.)'
  const title = esc(bibText(f.title ?? ''))
  const parts: string[] = [`${esc(who)} (${esc(year(e))}).`]
  const it = (s: string) => `<em>${esc(bibText(s))}</em>`
  if (e.type === 'book') {
    parts.push(`${it(f.title ?? '')}.`)
    if (f.edition) parts.push(`${esc(bibText(f.edition))} edition.`)
    if (f.publisher) parts.push(`${esc(bibText(f.publisher))}.`)
  } else {
    parts.push(`${title}.`)
    if (f.journal) {
      let v = it(f.journal)
      if (f.volume) v += `, ${esc(f.volume)}`
      if (f.number) v += `(${esc(f.number)})`
      if (f.pages) v += `, ${esc(bibText(f.pages))}`
      parts.push(`${v}.`)
    } else if (f.booktitle) {
      let v = `In ${f.editor ? `${esc(bibText(f.editor))} (ed.), ` : ''}${it(f.booktitle)}`
      if (f.pages) v += `, ${esc(bibText(f.pages))}`
      parts.push(`${v}.`)
      if (f.publisher) parts.push(`${esc(bibText(f.publisher))}.`)
    } else if (f.institution || f.howpublished || f.note) {
      parts.push(`${esc(bibText(f.howpublished ?? (f.number ? `${f.institution}, ${f.number}` : f.institution) ?? f.note ?? ''))}.`)
    }
  }
  return parts.join(' ')
}

/** The entry's links: DOI and working-paper URL, shown separately. */
export function entryLinks(e: BibEntry): Array<{ label: string; href: string }> {
  const out: Array<{ label: string; href: string }> = []
  if (e.fields.doi) out.push({ label: `doi:${e.fields.doi}`, href: `https://doi.org/${e.fields.doi}` })
  if (e.fields.url) out.push({ label: e.fields.doi ? 'Working paper' : 'Link', href: e.fields.url })
  return out
}
