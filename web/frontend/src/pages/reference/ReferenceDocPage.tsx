// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useLayoutEffect, useMemo } from 'react'
import type { MouseEvent as ReactMouseEvent } from 'react'
import { useLocation, useNavigate } from 'react-router-dom'
import 'katex/dist/katex.min.css'
import SectionPage, { type PageHeading } from '../../components/site/SectionPage'
import { renderTutorial, renderInlineMarkdown, type CiteContext, type LinkContext } from '../../lib/tutorialMarkdown'
import {
  referenceDoc, BIB, BIB_SOURCE, bibEntry, citeLookup, citedOn, LITERATURE_PATH, REGISTRY,
} from '../../lib/referenceSources'
import { referenceHtml, entryLinks, bibText, type BibEntry } from '../../lib/bib'
import { referenceTemplate } from '../../lib/referenceTemplate'
import type { RegistryEntry, Stage, Severity } from '../../lib/registry'
import { TUTORIALS } from '../TutorialsPage'
import { exampleYaml, workspaceHref } from '../../lib/exampleModels'
import { SECTIONS } from '../../site/ia'

// A Reference page written as Markdown (design notes §2.6): the page's text,
// then a Works cited generated from the keys it used. Two pages carry more
// after their text — The literature (the whole bibliography, grouped, with
// what each paper contributed) and Errors and messages (every entry of the
// message registry, grouped by stage). Both are generated, so neither can
// drift from its source.
//
// The look round of 2026-12-12 (Helix-design/out/reference-writing-a-model.html):
// the type of the redesigned pages, and the shapes of lib/referenceTemplate.ts.
// Styles: pages/site.css (.ref-md).

const SLUG_FOR_DIR: Record<string, string> = Object.fromEntries(
  TUTORIALS.map(t => [t.source.split('/')[0], t.slug]),
)

function linkContext(slug: string): LinkContext {
  return {
    repoPath: `web/frontend/src/content/reference/${slug}.md`,
    slugForDir: SLUG_FOR_DIR,
    hasModel: (path: string) => exampleYaml(path) !== undefined,
    modelHref: workspaceHref,
  }
}

const REFERENCE = SECTIONS.find(s => s.id === 'reference')!

export default function ReferenceDocPage({ slug }: { slug: string }) {
  const doc = referenceDoc(slug)
  const page = REFERENCE.pages.find(p => p.path === `/reference/${slug}`)
  const eyebrow = page?.group ? `Reference · ${page.group}` : 'Reference'

  const rendered = useMemo(() => {
    if (!doc) return null
    const cite: CiteContext = { lookup: citeLookup, href: key => `${LITERATURE_PATH}#${key}`, used: [] }
    const out = renderTutorial(doc.body, linkContext(slug), cite)
    // The shapes of the page (the definition grid, the notes beside a code
    // block, the closing band) are read from the rendered Markdown.
    return { ...out, ...referenceTemplate(out.html), used: cite.used }
  }, [doc, slug])

  const navigate = useNavigate()
  const location = useLocation()

  // Arriving from a link lands on the key's own anchor (§2.9, 28d), tinted
  // briefly so the eye finds it.
  useLayoutEffect(() => {
    const id = decodeURIComponent(location.hash.slice(1))
    const el = id ? document.getElementById(id) : null
    if (!el) { window.scrollTo({ top: 0 }); return }
    el.scrollIntoView({ block: 'start' })
    // Web fonts arriving after the first layout move the anchor; land again.
    let live = true
    document.fonts?.ready.then(() => { if (live) el.scrollIntoView({ block: 'start' }) })
    el.classList.add('ref-arrived')
    const t = window.setTimeout(() => el.classList.remove('ref-arrived'), 1600)
    return () => { live = false; window.clearTimeout(t) }
  }, [slug, location.hash])

  if (!doc || !rendered) return null

  const headings: PageHeading[] = rendered.headings.map(h => ({ id: h.id, label: h.text, sub: h.level === 3 }))
  if (doc.front.bibliography) headings.push(...bibliographyGroups().map(g => ({ id: g.id, label: g.title })))
  if (doc.front.registry) headings.push(...STAGES.map(s => ({ id: `stage-${s.id}`, label: s.title })))
  const cited = rendered.used.map(k => bibEntry(k)).filter((e): e is BibEntry => !!e)
  if (cited.length && !doc.front.bibliography) headings.push({ id: 'works-cited', label: 'Works cited' })

  const onBodyClick = (e: ReactMouseEvent<HTMLElement>) => {
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return
    const a = (e.target as HTMLElement).closest('a')
    if (!a || a.dataset.internal !== 'true') return
    e.preventDefault()
    const url = new URL(a.href)
    navigate(url.pathname + url.search + url.hash)
  }

  return (
    <SectionPage eyebrow={eyebrow} title={doc.front.title} standfirst={doc.front.standfirst} headings={headings}>
      <div onClick={onBodyClick}>
        <article className="tut-md ref-md" dangerouslySetInnerHTML={{ __html: rendered.html }} />
        {doc.front.bibliography && <Bibliography />}
        {doc.front.registry && <Registry />}
        {cited.length > 0 && !doc.front.bibliography && <WorksCited entries={cited} />}
        {rendered.band && <div className="sp" dangerouslySetInnerHTML={{ __html: rendered.band }} />}
      </div>
    </SectionPage>
  )
}

// ── Works cited ──────────────────────────────────────────────────────────────

function WorksCited({ entries }: { entries: BibEntry[] }) {
  const sorted = [...entries].sort((a, b) => referenceHtml(a).localeCompare(referenceHtml(b)))
  return (
    <section className="tut-md ref-md mt-14">
      <h2 id="works-cited">Works cited</h2>
      <ul className="ref-works">
        {sorted.map(e => (
          <li key={e.key}>
            <span dangerouslySetInnerHTML={{ __html: referenceHtml(e) }} />{' '}
            <a href={`${LITERATURE_PATH}#${e.key}`} data-internal="true">Entry →</a>
          </li>
        ))}
      </ul>
      <p className="text-ink-muted">
        The full entries, with what each paper contributed to Helix, are on the page{' '}
        <a href={LITERATURE_PATH} data-internal="true">The literature</a>.
      </p>
    </section>
  )
}

// ── The literature ───────────────────────────────────────────────────────────

/** Groups in the order they are listed; an entry names its group in helixgroup. */
const GROUPS: Array<{ id: string; title: string }> = [
  { id: 'sequence-space', title: 'Sequence-space methods' },
  { id: 'household', title: 'The household problem' },
  { id: 'distribution', title: 'The distribution' },
  { id: 'numerical', title: 'Numerical methods' },
  { id: 'software', title: 'Software that Helix is built with' },
  { id: 'models', title: 'Models in the tutorials' },
]

function bibliographyGroups() {
  return GROUPS.filter(g => BIB.some(e => e.fields.helixgroup === g.id))
}

function Bibliography() {
  const href = useMemo(() => URL.createObjectURL(new Blob([BIB_SOURCE], { type: 'application/x-bibtex' })), [])
  const orphans = BIB.filter(e => !GROUPS.some(g => g.id === e.fields.helixgroup))
  if (orphans.length) throw new Error(`helix.bib: no helixgroup for ${orphans.map(e => e.key).join(', ')}`)
  return (
    <div className="tut-md ref-md">
      {bibliographyGroups().map(g => (
        <section key={g.id}>
          <h2 id={g.id}>{g.title}</h2>
          {BIB.filter(e => e.fields.helixgroup === g.id)
            .sort((a, b) => referenceHtml(a).localeCompare(referenceHtml(b)))
            .map(e => <BibItem key={e.key} entry={e} />)}
        </section>
      ))}
      <p className="mt-10">
        <a href={href} download="helix.bib">Download the bibliography as helix.bib</a>
      </p>
    </div>
  )
}

function BibItem({ entry }: { entry: BibEntry }) {
  const links = entryLinks(entry)
  const pages = citedOn(entry.key).filter(d => !d.front.bibliography)
  const note = entry.fields.helixnote
  const departs = entry.fields.helixdeparts
  return (
    <div id={entry.key} className="ref-entry">
      <p dangerouslySetInnerHTML={{ __html: referenceHtml(entry) }} />
      {links.length > 0 && (
        <p className="ref-entry-links">
          {links.map(l => <a key={l.href} href={l.href} target="_blank" rel="noreferrer">{l.label}</a>)}
        </p>
      )}
      {note && <p className="ref-entry-note"><span className="ref-entry-label">In Helix</span> <span dangerouslySetInnerHTML={{ __html: renderInlineMarkdown(bibText(note)) }} /></p>}
      {departs && <p className="ref-entry-note"><span className="ref-entry-label">Departs</span> <span dangerouslySetInnerHTML={{ __html: renderInlineMarkdown(bibText(departs)) }} /></p>}
      {pages.length > 0 && (
        <p className="ref-entry-cited">
          Cited on{' '}
          {pages.map((d, i) => (
            <span key={d.slug}>{i > 0 && ', '}<a href={`/reference/${d.slug}`} data-internal="true">{d.front.title}</a></span>
          ))}
        </p>
      )}
    </div>
  )
}

// ── Errors and messages ──────────────────────────────────────────────────────

const STAGES: Array<{ id: Stage; title: string }> = [
  { id: 'parse', title: 'Reading the model file' },
  { id: 'build', title: 'Building the model' },
  { id: 'steady_state', title: 'Steady state' },
  { id: 'jacobian', title: 'Jacobian' },
  { id: 'transition', title: 'Transition' },
  { id: 'results', title: 'Results' },
]

const SEVERITY: Record<Severity, string> = {
  stops_solve: 'Stops the solve',
  result_not_usable: 'Result not usable',
  advisory: 'Advisory',
  progress: 'Progress',
}

/** The headings of a Reference page, id → rendered heading, for labelling links into it. */
const HEADINGS = new Map<string, Map<string, string>>()
function headingHtml(slug: string, id: string): string | undefined {
  let m = HEADINGS.get(slug)
  if (!m) {
    const doc = referenceDoc(slug)
    m = new Map(doc ? renderTutorial(doc.body, linkContext(slug)).headings.map(h => [h.id, h.html]) : [])
    HEADINGS.set(slug, m)
  }
  return m.get(id)
}

/** A see_also item: another message (`HX-…`), or a page of the site (`/reference/…#section`). */
function seeAlso(item: string): { href: string; html: string; internal: boolean } {
  if (/^HX-[A-Z0-9-]+$/.test(item)) return { href: `#${item}`, html: `<code>${item}</code>`, internal: false }
  const [path, hash] = item.split('#')
  const tutorial = /^\/tutorials\/(.+)$/.exec(path)
  if (tutorial) {
    const t = TUTORIALS.find(x => x.slug === tutorial[1])
    return { href: item, html: `The ${t?.title ?? tutorial[1]} tutorial`, internal: true }
  }
  const page = SECTIONS.flatMap(s => s.pages).find(p => p.path === path)
  const slug = path.replace(/^\/reference\//, '')
  const heading = hash && path.startsWith('/reference/') ? headingHtml(slug, hash) : undefined
  const name = page?.label ?? path
  return { href: item, html: heading ? `${name} › ${heading}` : name, internal: true }
}

/** Message ids named in an entry's text link to their own entries. */
function linkIds(text: string): string {
  return text.replace(/(^|[^`\w-])(HX-[A-Z0-9]+(?:-[A-Z0-9]+)*)/g, (_, pre, id) => `${pre}[\`${id}\`](#${id})`)
}

/** A template with its {placeholders} marked. */
function Template({ text }: { text: string }) {
  const parts = text.split(/(\{[A-Za-z_][\w]*\})/)
  return (
    <pre className="code-surface ref-template">
      {parts.map((p, i) => (/^\{[A-Za-z_]\w*\}$/.test(p) ? <span key={i} className="code-mute">{p}</span> : p))}
    </pre>
  )
}

function Registry() {
  return (
    <div className="tut-md ref-md">
      {STAGES.map(s => {
        const entries = REGISTRY.filter(e => e.stage === s.id)
        if (!entries.length) return null
        return (
          <section key={s.id}>
            <h2 id={`stage-${s.id}`}>{s.title}</h2>
            {entries.map(e => <RegistryItem key={e.id} entry={e} />)}
          </section>
        )
      })}
    </div>
  )
}

function RegistryItem({ entry: e }: { entry: RegistryEntry }) {
  const variants = e.variants ? Object.entries(e.variants) : []
  return (
    <div id={e.id} className="ref-message">
      <h3>
        <code>{e.id}</code> <span className="ref-message-title">{e.title}</span>
      </h3>
      <p className="ref-message-meta">
        <span className={`ref-sev ref-sev-${e.severity}`}>{SEVERITY[e.severity]}</span>
        {e.surface === 'log' && <span> · Written to the log file only</span>}
      </p>
      {e.headline && <Template text={e.headline} />}
      {e.message && <Template text={e.message} />}
      {variants.map(([ph, table]) => (
        <div key={ph} className="ref-variants">
          <p><code>{`{${ph}}`}</code> is one of:</p>
          <ul>{Object.values(table).map((v, i) => <li key={i}><Template text={v} /></li>)}</ul>
        </div>
      ))}
      {e.means && <p><strong>What it means.</strong> <span dangerouslySetInnerHTML={{ __html: renderInlineMarkdown(linkIds(e.means)) }} /></p>}
      {e.do && e.do.length > 0 && (
        <>
          <p><strong>What to do.</strong></p>
          <ol>{e.do.map((d, i) => <li key={i} dangerouslySetInnerHTML={{ __html: renderInlineMarkdown(linkIds(d)) }} />)}</ol>
        </>
      )}
      {e.see_also && e.see_also.length > 0 && (
        <p className="ref-message-see">
          See also:{' '}
          {e.see_also.map((s, i) => {
            const l = seeAlso(s)
            return (
              <span key={s}>
                {i > 0 && ' · '}
                <a href={l.href} data-internal={l.internal ? 'true' : undefined} dangerouslySetInnerHTML={{ __html: l.html }} />
              </span>
            )
          })}
        </p>
      )}
    </div>
  )
}
