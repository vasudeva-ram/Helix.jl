// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import type { MouseEvent as ReactMouseEvent, ReactNode } from 'react'
import { createPortal } from 'react-dom'
import { Link, useLocation, useNavigate } from 'react-router-dom'
import 'katex/dist/katex.min.css'
import { TUTORIALS, type TutorialEntry } from '../../pages/TutorialsPage'
import { renderTutorial, formLine, PANE_ICON, type TutorialHeading } from '../../lib/tutorialMarkdown'
import { tutorialMarkdown } from '../../lib/tutorialSources'
import { tutorialAsset } from '../../lib/tutorialAssets'
import { exampleYaml, workspaceHref } from '../../lib/exampleModels'
import Menu, { type MenuItem } from './Menu'

// The tutorial reader (Docs/tutorial_redesign_spec.md): the tutorial's
// Markdown file, verbatim, under a header (T12) and the file's front matter
// (T13). The ## sections fold; an open section is a sheet whose heading is a
// band that stays at the top of the pane (T7). Lines in the text open parts of
// the form beside it (T1), § references and equation tags are links (T2), and
// the page prints whole (T4). It scrolls inside its pane (TutorialPage.tsx).

const SLUG_FOR_DIR: Record<string, string> = Object.fromEntries(
  TUTORIALS.map(t => [t.source.split('/')[0], t.slug]),
)

const hasModel = (path: string) => exampleYaml(path) !== undefined

const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
/** "calibration with STEADY()" with the keyword as code. */
const withCode = (s: string) => esc(s).replace(/\b([A-Z][A-Z_]*\(\))/g, '<code>$1</code>')

/** The column of a `wide` reader: 720px of text plus the pane's padding, centred. */
const WIDE_COLUMN = 'max-w-[784px] mx-auto'

/** What a form line in the text opens (T1). */
export interface FormLinkSpec {
  /** A helix:opens path ("agents/Household/states/e", "solve"). */
  opens: string
  /** Another model file to open first, under tutorials/. */
  file?: string
}

const svg = (w: number, h: number, d: string, extra = '') => (
  <svg width={w} height={h} viewBox={`0 0 ${w} ${h}`} fill="none" stroke="currentColor" strokeWidth="1.5"
    strokeLinecap="round" strokeLinejoin="round" aria-hidden="true" className={extra}>
    <path d={d} />
  </svg>
)
const CHEV_DOWN = svg(10, 6, 'M1 1l4 4 4-4')
const CHEV_UP = svg(10, 6, 'M1 5l4-4 4 4')
const CHEV_LEFT = svg(7, 12, 'M6 1 1 6l5 5')
const CHEV_RIGHT = svg(7, 12, 'M1 1l5 5-5 5')
const TO_TOP = svg(12, 12, 'M1.5 1.25h9M6 10.75V4.25M3.25 6.75 6 4l2.75 2.75')

export default function TutorialReader({
  tutorial,
  scroller,
  onOpenModel,
  onFormLink,
  openFile,
  wide = false,
}: {
  tutorial: TutorialEntry
  /** The pane the reader scrolls in. */
  scroller: HTMLElement
  /** Open a model file (path under tutorials/) in the form. */
  onOpenModel: (path: string, from: HTMLElement) => void
  /** A form line was clicked. */
  onFormLink: (spec: FormLinkSpec, from: HTMLElement) => void
  /** The model file the form holds, under tutorials/. */
  openFile: string
  /** The model pane is hidden: the column is centred, and the prose is wider
      than the usual measure and fills it (Vasudeva, 2026-11-12). */
  wide?: boolean
}) {
  const index = TUTORIALS.indexOf(tutorial)
  const prev = index > 0 ? TUTORIALS[index - 1] : undefined
  const next = index < TUTORIALS.length - 1 ? TUTORIALS[index + 1] : undefined
  const modelPath = tutorial.source.replace(/\.md$/, '.yaml')

  const source = tutorialMarkdown(tutorial.source)
  const doc = useMemo(() => (source === undefined ? null : renderTutorial(source, {
    repoPath: `tutorials/${tutorial.source}`,
    slugForDir: SLUG_FOR_DIR,
    hasModel,
    modelHref: workspaceHref,
    asset: tutorialAsset,
  }, undefined, { foldSections: true, foldAsides: true, reader: { modelPath } })), [source, tutorial.source, modelPath])
  const headings = doc?.headings ?? []
  const fm = doc?.frontMatter

  const navigate = useNavigate()
  const location = useLocation()
  const articleRef = useRef<HTMLElement>(null)
  const popRef = useRef<HTMLDivElement>(null)

  // ── Sections (T6, T7) ──────────────────────────────────────────────────────
  // Which sections are open lives in the page itself, not in React state, so
  // it stays as it is when the model pane is hidden or shown.
  const [openCount, setOpenCount] = useState(0)
  const sectionCount = headings.filter(h => h.level === 2).length
  const toggles = () => [...(articleRef.current?.querySelectorAll<HTMLElement>('.tut-sec-toggle') ?? [])]
  const isOpen = (b: Element) => b.getAttribute('aria-expanded') === 'true'
  const countOpen = () => setOpenCount(toggles().filter(isOpen).length)
  const sectionEl = (id: string) => articleRef.current?.querySelector<HTMLElement>(`.tut-sec[data-sec="${CSS.escape(id)}"]`) ?? null
  const setSection = (button: Element, open: boolean) => {
    button.setAttribute('aria-expanded', String(open))
    button.closest('.tut-sec')?.classList.toggle('open', open)
    const body = document.getElementById(button.getAttribute('aria-controls') ?? '')
    if (!body) return
    if (open) body.removeAttribute('hidden')
    else body.setAttribute('hidden', 'until-found')
  }
  const setAll = (open: boolean) => { toggles().forEach(b => setSection(b, open)); countOpen(); onScroll() }

  /** Open whatever hides an element: its section, its asides and folds. */
  const reveal = (el: Element | null) => {
    if (!el) return null
    const body = el.closest('.tut-sec-body')
    const button = body ? articleRef.current?.querySelector(`[aria-controls="${CSS.escape(body.id)}"]`) : null
    if (button && !isOpen(button)) setSection(button, true)
    for (let d = el.closest('details'); d; d = d.parentElement?.closest('details') ?? null) d.open = true
    countOpen()
    return el
  }

  /** Scroll the pane so the element's top is `offset` below the pane's top. */
  const scrollPaneTo = (el: Element, offset: number, smooth = true) => {
    const top = el.getBoundingClientRect().top - scroller.getBoundingClientRect().top + scroller.scrollTop - offset
    scroller.scrollTo({ top, behavior: smooth ? 'smooth' : ('instant' as ScrollBehavior) })
  }
  const arrive = (el: Element) => {
    articleRef.current?.querySelectorAll('.tut-arrived').forEach(m => m.classList.remove('tut-arrived'))
    void (el as HTMLElement).offsetWidth
    el.classList.add('tut-arrived')
    el.addEventListener('animationend', () => el.classList.remove('tut-arrived'), { once: true })
  }

  const toStart = (id: string, smooth = true) => { const s = sectionEl(id); if (s) scrollPaneTo(s, 8, smooth) }
  const closeSection = (id: string) => {
    const s = sectionEl(id)
    const b = s?.querySelector('.tut-sec-toggle')
    if (!s || !b) return
    // Measured before the section closes: closing shortens the page.
    const above = s.getBoundingClientRect().top < scroller.getBoundingClientRect().top
    setSection(b, false)
    countOpen()
    if (above) toStart(id, false)
    onScroll()
  }

  // The band of an open section shows "Back to the start" once the reader is
  // past the start (T7).
  const onScroll = () => {
    const top = scroller.getBoundingClientRect().top
    articleRef.current?.querySelectorAll<HTMLElement>('.tut-sec.open').forEach(s => {
      const r = s.getBoundingClientRect()
      s.classList.toggle('stuck', r.top < top - 2 && r.bottom > top + 60)
    })
    articleRef.current?.querySelectorAll<HTMLElement>('.tut-sec.stuck:not(.open)').forEach(s => s.classList.remove('stuck'))
    popRef.current?.classList.remove('on')
  }
  useEffect(() => {
    scroller.addEventListener('scroll', onScroll, { passive: true })
    window.addEventListener('resize', onScroll)
    return () => { scroller.removeEventListener('scroll', onScroll); window.removeEventListener('resize', onScroll) }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [scroller, doc])

  // Find in page opens a closed section by itself (hidden="until-found"); the
  // button follows. An address with an anchor opens what hides it.
  useEffect(() => {
    const art = articleRef.current
    if (!art) return
    const onBeforeMatch = (e: Event) => {
      const body = (e.target as HTMLElement).closest('.tut-sec-body')
      const button = body ? art.querySelector(`[aria-controls="${CSS.escape(body.id)}"]`) : null
      if (button) { setSection(button, true); countOpen() }
    }
    const onHash = () => {
      const el = reveal(document.getElementById(decodeURIComponent(window.location.hash.slice(1))))
      if (el) requestAnimationFrame(() => scrollPaneTo(el, 64, false))
    }
    art.addEventListener('beforematch', onBeforeMatch, true)
    window.addEventListener('hashchange', onHash)
    return () => {
      art.removeEventListener('beforematch', onBeforeMatch, true)
      window.removeEventListener('hashchange', onHash)
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [doc])

  // Arriving: at the address's anchor, or at the top with §1 open (T6). The
  // page is keyed by slug, so this runs once per tutorial.
  useLayoutEffect(() => {
    const el = reveal(location.hash ? document.getElementById(decodeURIComponent(location.hash.slice(1))) : null)
    if (el) { requestAnimationFrame(() => scrollPaneTo(el, 64, false)); return }
    const first = toggles()[0]
    if (first) setSection(first, true)
    countOpen()
    scroller.scrollTo({ top: 0, behavior: 'instant' as ScrollBehavior })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  // On a phone (T9): a fade at the right of a table, or a drawing, while there
  // is more to see; it goes once the reader has scrolled to the end.
  useEffect(() => {
    const art = articleRef.current
    if (!art) return
    const edge = () => {
      art.querySelectorAll<HTMLElement>('.tut-table').forEach(t =>
        t.classList.toggle('more', t.scrollWidth - t.clientWidth - t.scrollLeft > 2))
      art.querySelectorAll<HTMLElement>('p').forEach(p => {
        if (p.querySelector(':scope > .tut-svg')) p.classList.toggle('end', p.scrollWidth - p.clientWidth - p.scrollLeft <= 2)
      })
    }
    edge()
    const ro = new ResizeObserver(edge)
    ro.observe(art)
    art.addEventListener('scroll', edge, true)
    return () => { ro.disconnect(); art.removeEventListener('scroll', edge, true) }
  }, [doc])

  // Print the whole tutorial (T4): every section and fold open while printing.
  useEffect(() => {
    let saved: { secs: boolean[]; folds: boolean[] } | null = null
    const folds = () => [...(articleRef.current?.querySelectorAll('details') ?? [])]
    const before = () => {
      saved = { secs: toggles().map(isOpen), folds: folds().map(d => d.open) }
      toggles().forEach(b => setSection(b, true))
      folds().forEach(d => { d.open = true })
    }
    const after = () => {
      if (!saved) return
      const { secs, folds: was } = saved
      toggles().forEach((b, i) => setSection(b, secs[i] ?? false))
      folds().forEach((d, i) => { d.open = was[i] ?? false })
      saved = null
      countOpen()
    }
    window.addEventListener('beforeprint', before)
    window.addEventListener('afterprint', after)
    return () => { window.removeEventListener('beforeprint', before); window.removeEventListener('afterprint', after) }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [doc])

  // ── The places for each section's actions and its end (T7) ─────────────────
  const [slots, setSlots] = useState<{ acts: HTMLElement[]; ends: HTMLElement[] }>({ acts: [], ends: [] })
  useLayoutEffect(() => {
    const art = articleRef.current
    setSlots({
      acts: [...(art?.querySelectorAll<HTMLElement>('.sec-acts') ?? [])],
      ends: [...(art?.querySelectorAll<HTMLElement>('.sec-end') ?? [])],
    })
  }, [doc])
  const sectionInfo = useMemo(() => new Map(headings.filter(h => h.level === 2).map(h => {
    const m = /^(\d+)\.\s+/.exec(h.text)
    return [h.id, { num: m?.[1] ?? '', html: m ? h.html.replace(/^(\d+)\.\s+/, '') : h.html }] as const
  })), [headings])

  const contents: MenuItem[] = useMemo(() => headings.map(h => {
    if (h.level === 3) return { key: h.id, href: `#${h.id}`, html: h.html, sub: true }
    const info = sectionInfo.get(h.id)
    return { key: h.id, href: `#${h.id}`, html: info?.html ?? h.html, num: info?.num }
  }), [headings, sectionInfo])
  const pickContents = (it: MenuItem) => {
    const el = reveal(document.getElementById(it.key))
    if (!el) return
    requestAnimationFrame(() => {
      if (sectionInfo.has(it.key)) toStart(it.key)
      else scrollPaneTo(el, 64)
      onScroll()
    })
  }

  // ── Cross-references (T2) ───────────────────────────────────────────────────
  /** The display equation an equation anchor stands before. */
  const displayOf = (anchor: Element): HTMLElement | null => {
    let d: Element | null = anchor
    while (d && !d.classList.contains('katex-display')) d = d.nextElementSibling
    return d as HTMLElement | null
  }
  const followXref = (a: HTMLAnchorElement) => {
    const id = decodeURIComponent(a.getAttribute('href')!.slice(1))
    const el = reveal(document.getElementById(id))
    if (!el) return
    requestAnimationFrame(() => {
      if (sectionInfo.has(id)) toStart(id)
      else if (el.classList.contains('eq-anchor')) {
        const box = el.closest('.tut-math') ?? displayOf(el)
        if (box) { scrollPaneTo(box, 130); arrive(box) }
      } else { scrollPaneTo(el, 64); arrive(el) }
      onScroll()
    })
  }
  const showPop = (a: HTMLAnchorElement) => {
    const pop = popRef.current
    const anchor = document.getElementById(decodeURIComponent(a.getAttribute('href')!.slice(1)))
    const disp = anchor ? displayOf(anchor) : null
    if (!pop || !disp) return
    pop.innerHTML = ''
    const c = disp.cloneNode(true) as HTMLElement
    c.querySelectorAll('[id]').forEach(n => n.removeAttribute('id'))
    pop.append(c)
    const r = a.getBoundingClientRect()
    pop.style.left = `${Math.max(16, Math.min(r.left - 20, window.innerWidth - pop.offsetWidth - 16))}px`
    const h = pop.offsetHeight
    pop.style.top = `${r.bottom + 8 + h > window.innerHeight - 8 ? r.top - h - 8 : r.bottom + 8}px`
    pop.classList.add('on')
  }
  const hidePop = () => popRef.current?.classList.remove('on')

  // ── Clicks in the reader ────────────────────────────────────────────────────
  const onClick = (e: ReactMouseEvent<HTMLElement>) => {
    const target = e.target as HTMLElement
    const toggle = target.closest('.tut-sec-toggle')
    if (toggle && articleRef.current?.contains(toggle)) {
      const id = toggle.closest<HTMLElement>('.tut-sec')?.dataset.sec ?? ''
      if (isOpen(toggle)) closeSection(id)
      else { setSection(toggle, true); countOpen(); onScroll() }
      return
    }
    const line = target.closest<HTMLButtonElement>('button.formlink')
    if (line) { onFormLink({ opens: line.dataset.opens ?? '', file: line.dataset.file }, line); return }
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return
    const a = target.closest('a')
    if (!a) return
    if (a.classList.contains('xref')) { e.preventDefault(); hidePop(); followXref(a); return }
    // A link within the page: open what hides its target, then let the browser follow it.
    if (a.getAttribute('href')?.startsWith('#')) { reveal(document.getElementById(decodeURIComponent(a.getAttribute('href')!.slice(1)))); return }
    if (a.dataset.internal !== 'true') return
    e.preventDefault()
    const url = new URL(a.href)
    const model = url.pathname === '/workspace' ? url.searchParams.get('open') : null
    if (model !== null) { onOpenModel(model, a); return }
    navigate(url.pathname + url.search + url.hash)
  }
  const onPointer = (e: { target: EventTarget }, on: boolean) => {
    const a = (e.target as HTMLElement).closest<HTMLAnchorElement>('a.xref-eq')
    if (!a) return
    if (on) showPop(a); else hidePop()
  }

  // ── The header (T12) and the front matter (T13) ─────────────────────────────
  const series: MenuItem[] = TUTORIALS.map((t, i) => ({
    key: t.slug, href: `/tutorials/${t.slug}`, html: esc(t.title), num: String(i + 1),
    note: t.het ? 'heterogeneous' : 'representative', current: t === tutorial,
  }))

  const column = wide ? WIDE_COLUMN : 'max-w-[912px]'
  return (
    <div className="tut-reader relative" style={wide ? { ['--tut-measure' as string]: 'none' } : undefined}
      onClick={onClick} onMouseOver={e => onPointer(e, true)} onMouseOut={e => onPointer(e, false)}
      onFocus={e => onPointer(e, true)} onBlur={e => onPointer(e, false)}>
      <div className={`${column} tut-col`}>
        <header className="tut-head">
          <nav className="tut-series" aria-label="Tutorials">
            <Link to="/tutorials" className="crumb">Tutorials</Link>
            <span className="sl" aria-hidden="true">/</span>
            <Menu button={<>Tutorial {index + 1} of {TUTORIALS.length}{CHEV_DOWN}</>} buttonClass="pos"
              label="The tutorials" items={series} onPick={it => navigate(it.href)} />
            <span className="steps">
              {prev
                ? <Link to={`/tutorials/${prev.slug}`} className="stepbtn" aria-label={`Previous tutorial: ${prev.title}`} title={`Previous: ${prev.title}`}>{CHEV_LEFT}</Link>
                : <span className="stepbtn off" aria-hidden="true">{CHEV_LEFT}</span>}
              {next
                ? <Link to={`/tutorials/${next.slug}`} className="stepbtn" aria-label={`Next tutorial: ${next.title}`} title={`Next: ${next.title}`}>{CHEV_RIGHT}</Link>
                : <span className="stepbtn off" aria-hidden="true">{CHEV_RIGHT}</span>}
            </span>
          </nav>
          {doc?.titleHtml
            ? <h1 className="tut-title" dangerouslySetInnerHTML={{ __html: doc.titleHtml }} />
            : <h1 className="tut-title">{tutorial.title}</h1>}
          <p className="tut-standfirst">{tutorial.desc}</p>
        </header>

        <dl className="tut-facts">
          {tutorial.focus && <Fact label="New in this tutorial"><span dangerouslySetInnerHTML={{ __html: withCode(tutorial.focus) }} /></Fact>}
          {fm?.relatedHtml && <Fact label="Related"><span dangerouslySetInnerHTML={{ __html: fm.relatedHtml }} /></Fact>}
          {fm && fm.files.length > 0 && (
            <Fact label={fm.files.length > 1 ? 'Model files' : 'Model file'}>
              {fm.files.map(f => {
                const inApp = f.href.startsWith('/workspace')
                return (
                  <div className="file" key={f.path}>
                    <a href={f.href} className={inApp ? 'filelink' : ''} {...(inApp ? { 'data-internal': 'true', title: 'Open in the form' } : { target: '_blank', rel: 'noreferrer' })}>
                      <code>{f.name}</code>{inApp && <span dangerouslySetInnerHTML={{ __html: PANE_ICON }} />}
                    </a>
                    <span className="fdesc">
                      {f.descHtml && <span dangerouslySetInnerHTML={{ __html: f.descHtml }} />}
                      {f.path === openFile && <span className="infm">in the form</span>}
                    </span>
                  </div>
                )
              })}
            </Fact>
          )}
          <Fact label="The form" className="usage">
            <span dangerouslySetInnerHTML={{ __html: formLine('agents', modelPath) }} />
            <span className="cap">
              <span className="wide-txt">The model is open in the form on the right.</span>
              <span className="narrow-txt">The model is open under Model, one swipe to the left.</span>
              {' '}Lines like this one, all through the text, open the part of the model that the text describes.
            </span>
          </Fact>
          {fm?.notesHtml && <Fact label="Notes"><span dangerouslySetInnerHTML={{ __html: fm.notesHtml }} /></Fact>}
        </dl>

        {sectionCount > 1 && (
          <div className="tut-sec-tools">
            <button type="button" className="tut-openall" onClick={() => setAll(openCount < sectionCount)}>
              {openCount < sectionCount ? 'Open all sections' : 'Close all sections'}
            </button>
          </div>
        )}

        {doc ? (
          <article ref={articleRef} className="tut-md tut-reader-md" dangerouslySetInnerHTML={{ __html: doc.html }} />
        ) : (
          <p className="wp-prose mt-8">The text of this tutorial is missing from this build of the site.</p>
        )}

        {slots.acts.map(el => createPortal(
          <>
            <button type="button" className="sa sa-top" title="Back to the start of this section" aria-label="Back to the start of this section"
              onClick={() => toStart(el.dataset.sec ?? '')}>{TO_TOP}<span className="lbl">Back to the start</span></button>
            <Menu button={<><span className="lbl">Contents</span>{CHEV_DOWN}</>} buttonClass="sa" title="Contents"
              label="Contents" items={contents} align="right" onPick={pickContents} />
            <button type="button" className="sa sa-close" title="Close this section" aria-label="Close this section"
              onClick={() => closeSection(el.dataset.sec ?? '')}><span className="lbl">Close</span>{CHEV_UP}</button>
          </>, el, `acts-${el.dataset.sec}`))}
        {slots.ends.map(el => {
          const id = el.dataset.sec ?? ''
          const info = sectionInfo.get(id)
          return createPortal(
            <>
              <span className="what">End of <b>{info?.num ? `${info.num}. ` : ''}<span dangerouslySetInnerHTML={{ __html: info?.html ?? '' }} /></b></span>
              <button type="button" className="sa" onClick={() => toStart(id)}>{TO_TOP}<span className="lbl">Back to the start</span></button>
              <button type="button" className="sa sa-close" onClick={() => closeSection(id)}>{CHEV_UP}<span className="lbl">Close section</span></button>
            </>, el, `end-${id}`)
        })}

        <PrevNextFoot prev={prev} next={next} />
      </div>
      <div ref={popRef} className="tut-eqpop" aria-hidden="true" />
    </div>
  )
}

function Fact({ label, className = '', children }: { label: string; className?: string; children: ReactNode }) {
  return (
    <div className={`row ${className}`}>
      <dt>{label}</dt>
      <dd>{children}</dd>
    </div>
  )
}

// ── Contents ──────────────────────────────────────────────────────────────────

/** A section's number, written at the start of its heading ("4. Building …"). */
const SECTION_NUMBER = /^(\d+)\.\s+/

/** A list of sections: each ## heading is a link, and one with subsections
    has a mark that opens them under it (Vasudeva, 2026-11-12). Not used by
    the tutorials since their sections fold; kept for other pages of the
    site (Vasudeva: "maybe we use that style for the other sections of the
    website"). */
export function SectionList({ headings }: { headings: TutorialHeading[] }) {
  const groups = useMemo(() => {
    const out: { h: TutorialHeading; subs: TutorialHeading[] }[] = []
    for (const h of headings) {
      if (h.level === 2) out.push({ h, subs: [] })
      else out[out.length - 1]?.subs.push(h)
    }
    return out
  }, [headings])
  const [open, setOpen] = useState<ReadonlySet<string>>(() => new Set())
  const toggle = (id: string) => setOpen(prev => {
    const next = new Set(prev)
    if (next.has(id)) next.delete(id)
    else next.add(id)
    return next
  })

  return (
    <nav aria-label="Contents" className="basis-full">
      <div className="eyebrow mb-2.5">Contents</div>
      <ol className="flex flex-col gap-1">
        {groups.map(({ h, subs }) => {
          const m = SECTION_NUMBER.exec(h.text)
          const html = m ? h.html.replace(SECTION_NUMBER, '') : h.html
          const isOpen = open.has(h.id)
          return (
            <li key={h.id}>
              <div className="flex items-baseline gap-2.5">
                <span className="w-[18px] shrink-0 text-right font-plexmono text-[12.5px] text-paper-mute">{m?.[1] ?? ''}</span>
                <a href={`#${h.id}`} className="font-spectral text-[16.5px] leading-snug text-ink hover:text-oxblood" dangerouslySetInnerHTML={{ __html: html }} />
                {subs.length > 0 && (
                  <button
                    type="button"
                    onClick={() => toggle(h.id)}
                    aria-expanded={isOpen}
                    aria-label={`${isOpen ? 'Hide' : 'Show'} the subsections of ${m ? m[1] + '. ' : ''}${h.text.replace(SECTION_NUMBER, '')}`}
                    title={isOpen ? 'Hide the subsections' : 'Show the subsections'}
                    className="self-center inline-flex items-center justify-center w-[22px] h-[22px] rounded-wp text-paper-mute hover:text-oxblood hover:bg-paper-2"
                  >
                    <svg width="10" height="6" viewBox="0 0 10 6" aria-hidden="true" className={`transition-transform ${isOpen ? 'rotate-180' : ''}`}>
                      <path d="M1 1l4 4 4-4" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" />
                    </svg>
                  </button>
                )}
              </div>
              {isOpen && (
                <ul className="mt-1 mb-2 ml-[28px] flex flex-col gap-0.5 border-l border-paper-rule pl-3.5">
                  {subs.map(sub => (
                    <li key={sub.id}>
                      <a href={`#${sub.id}`} className="text-[14.5px] leading-snug text-ink-muted hover:text-oxblood" dangerouslySetInnerHTML={{ __html: sub.html }} />
                    </li>
                  ))}
                </ul>
              )}
            </li>
          )
        })}
      </ol>
    </nav>
  )
}

// ── Previous / next, in site order ────────────────────────────────────────────

function PrevNextFoot({ prev, next }: { prev?: TutorialEntry; next?: TutorialEntry }) {
  const n = (t: TutorialEntry) => String(TUTORIALS.indexOf(t) + 1).padStart(2, '0')
  return (
    <nav className="tut-foot mt-16 pt-5 border-t border-ink">
      <div className="grid grid-cols-2 gap-6">
        <div>
          {prev && (
            <Link to={`/tutorials/${prev.slug}`} className="group block py-1">
              <div className="eyebrow mb-1">Previous · {n(prev)}</div>
              <div className="font-spectral text-[18px] leading-snug text-ink group-hover:text-oxblood">← {prev.title}</div>
            </Link>
          )}
        </div>
        <div className="text-right">
          {next && (
            <Link to={`/tutorials/${next.slug}`} className="group block py-1">
              <div className="eyebrow mb-1">Next · {n(next)}</div>
              <div className="font-spectral text-[18px] leading-snug text-ink group-hover:text-oxblood">{next.title} →</div>
            </Link>
          )}
        </div>
      </div>
      <Link to="/tutorials" className="wp-link inline-block mt-6 text-[15px]">All tutorials →</Link>
    </nav>
  )
}
