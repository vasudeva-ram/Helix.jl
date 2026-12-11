// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// referenceSources.ts — the Reference pages written as Markdown (design notes
// §2.6: "every Reference page is a Markdown file with front matter … the
// text lives in the repo"), the site's bibliography, and the message
// registry. All three are read at build time and never copied.
//
// A page is src/content/reference/<slug>.md, served at /reference/<slug>.
// Front matter keys:
//   title         the page title (required)
//   standfirst    one or two sentences under the title
//   bibliography  true on The literature: the whole bibliography follows the text
//   registry      true on Errors and messages: every registry entry follows the text

import yaml from 'js-yaml'
import { parseBib, shortAuthors, year, type BibEntry } from './bib'
import { registryEntries, type RegistryEntry } from './registry'
import bibSource from '../content/helix.bib?raw'
import registrySource from '../../../../src/message_registry.toml?raw'

const FILES = import.meta.glob('../content/reference/*.md', {
  query: '?raw',
  import: 'default',
  eager: true,
}) as Record<string, string>

export interface ReferenceFront {
  title: string
  standfirst?: string
  bibliography?: boolean
  registry?: boolean
}

export interface ReferenceDoc {
  slug: string
  front: ReferenceFront
  body: string
}

function splitFront(slug: string, text: string): ReferenceDoc {
  const m = /^---\n([\s\S]*?)\n---\n?/.exec(text)
  if (!m) throw new Error(`reference/${slug}.md: missing front matter`)
  const front = yaml.load(m[1]) as ReferenceFront
  if (!front?.title) throw new Error(`reference/${slug}.md: front matter has no title`)
  return { slug, front, body: text.slice(m[0].length) }
}

const DOCS: Record<string, ReferenceDoc> = Object.fromEntries(
  Object.entries(FILES).map(([path, text]) => {
    const slug = path.replace(/^.*\/(.*)\.md$/, '$1')
    return [slug, splitFront(slug, text)]
  }),
)

export function referenceDoc(slug: string): ReferenceDoc | undefined {
  return Object.prototype.hasOwnProperty.call(DOCS, slug) ? DOCS[slug] : undefined
}

export function allReferenceDocs(): ReferenceDoc[] {
  return Object.values(DOCS)
}

// ── The bibliography ─────────────────────────────────────────────────────────

export const BIB_SOURCE: string = bibSource
export const BIB: BibEntry[] = parseBib(bibSource)
const BIB_BY_KEY = new Map(BIB.map(e => [e.key, e]))

export function bibEntry(key: string): BibEntry | undefined {
  return BIB_BY_KEY.get(key)
}

export function citeLookup(key: string): { authors: string; year: string } | undefined {
  const e = BIB_BY_KEY.get(key)
  return e && { authors: shortAuthors(e), year: year(e) }
}

export const LITERATURE_PATH = '/reference/the-literature'

/** Keys each page cites, found the same way the renderer finds them. */
export function citedOn(key: string): ReferenceDoc[] {
  const bracket = /\[(@[A-Za-z][\w:-]*(?:\s*;\s*@[A-Za-z][\w:-]*)*)\]/g
  const bare = /(^|[^\w.[;])@([A-Za-z][\w:-]*[A-Za-z0-9])/g
  return allReferenceDocs().filter(d => {
    for (const m of d.body.matchAll(bracket)) if (m[1].split(';').some(s => s.trim().slice(1) === key)) return true
    for (const m of d.body.matchAll(bare)) if (m[2] === key) return true
    return false
  })
}

// ── The message registry ─────────────────────────────────────────────────────

export const REGISTRY: RegistryEntry[] = registryEntries(registrySource)
