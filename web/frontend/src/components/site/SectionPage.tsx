// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import React, { useEffect, useState } from 'react'
import { Link, useLocation } from 'react-router-dom'
import { sectionFor, groupedPages, type SiteSection } from '../../site/ia'

// The section frame (design notes §3.1, changed 2026-12-03): one rail, on
// the left. It lists the section's pages in reading order, with the current
// one marked, and under the current page its headings in document order, the
// one being read marked (Vasudeva 2026-12-03: no right rail, "On this page"
// moves under the page in the left rail). Tutorials and the Workspace do not
// use this frame.
//
// Widths (§2.11): ≥760px the rail and the page · <760px one column, the rail
// lives in the menu sheet, and a long page's contents are one collapsed line
// under the standfirst.

export interface PageHeading {
  id: string
  label: string
  /** Nested under the previous top-level heading (the Errors page nests ids under their stage). */
  sub?: boolean
  muted?: boolean
}

interface SectionPageProps {
  /** Eyebrow above the title, e.g. "Reference · Writing a model". Defaults to the section name;
      null leaves it out (About Helix, where it would repeat the title). */
  eyebrow?: string | null
  title: string
  standfirst?: React.ReactNode
  headings?: PageHeading[]
  children: React.ReactNode
  /** Override the section (defaults to the one the path belongs to). */
  section?: SiteSection
}

/** Headings are listed in the rail from two; the collapsed line on a phone from four. */
const RAIL_HEADINGS_MIN = 2
const CONTENTS_LINE_MIN = 4

export default function SectionPage({ eyebrow, title, standfirst, headings = [], children, section }: SectionPageProps) {
  const { pathname, hash } = useLocation()
  const sec = section ?? sectionFor(pathname)
  // A link to a section of a page (e.g. /about#testing) lands on that
  // section; the router alone leaves the page at the top. Pages whose
  // content arrives later (Reference) scroll again once it is in.
  useEffect(() => {
    if (!hash) return
    document.getElementById(decodeURIComponent(hash.slice(1)))?.scrollIntoView()
  }, [pathname, hash])
  const railHeadings = headings.length >= RAIL_HEADINGS_MIN ? headings : []
  const active = useActiveHeading(railHeadings)

  return (
    <div className="rail:grid rail:grid-cols-[236px_minmax(0,1fr)] items-stretch rail:min-h-[calc(100vh-62px)]">
      {sec.rail && <LeftRail section={sec} pathname={pathname} headings={railHeadings} active={active} />}

      {/* The left rail sits on the darker page ground and the page itself on
          the lighter surface, as the Monitor's Stages rail and feed do
          (Vasudeva, 2026-11-07). */}
      <article className={`min-w-0 bg-paper px-5 py-8 rail:px-[56px] rail:py-[46px] xl:px-[76px] ${sec.rail ? 'rail:border-l rail:border-paper-rule' : 'rail:col-span-2'}`}>
        {eyebrow !== null && <div className="eyebrow mb-2.5">{eyebrow ?? sec.label}</div>}
        <h1 className="wp-title mb-[22px]">{title}</h1>
        {standfirst && <div className="wp-standfirst mb-8">{standfirst}</div>}
        {headings.length >= CONTENTS_LINE_MIN && <ContentsLine headings={headings} />}
        {children}
      </article>

    </div>
  )
}

function LeftRail({ section, pathname, headings, active }: { section: SiteSection; pathname: string; headings: PageHeading[]; active: string | null }) {
  const groups = groupedPages(section)
  return (
    <aside className="hidden rail:block self-start sticky top-[62px] max-h-[calc(100vh-62px)] overflow-y-auto pt-[46px] pb-[46px] pl-10 pr-6">
      <nav className="flex flex-col gap-2.5 text-[14.5px] text-ink-muted">
        <div className="eyebrow-accent mb-1">{section.label}</div>
        {groups.map((g, gi) => (
          <React.Fragment key={g.group ?? gi}>
            {g.group && <div className={`eyebrow ${gi === 0 ? '' : 'mt-3'}`}>{g.group}</div>}
            {g.pages.map(p => {
              const here = p.path === pathname
              return (
                <Link
                  key={p.path}
                  to={p.path}
                  className={`block leading-snug ${
                    here ? 'text-ink border-l-2 border-oxblood -ml-[14px] pl-3' : 'hover:text-ink'
                  } ${p.stub && !here ? 'text-paper-mute' : ''}`}
                >
                  {p.label}
                </Link>
              )
            }).flatMap(link => [link, ...(link.key === pathname && headings.length ? [<PageContents key={`${pathname}#`} headings={headings} active={active} />] : [])])}
          </React.Fragment>
        ))}
      </nav>
    </aside>
  )
}

/** The current page's headings, under its name in the rail. */
function PageContents({ headings, active }: { headings: PageHeading[]; active: string | null }) {
  return (
    <nav aria-label="On this page" className="flex flex-col gap-2 -mt-0.5 mb-1 ml-0.5 pl-3 border-l border-paper-rule text-[13.5px]">
      {headings.map(h => {
        const here = h.id === active
        return (
          <a
            key={h.id}
            href={`#${h.id}`}
            className={`block leading-snug -ml-[13px] pl-[11px] border-l-2 ${
              here ? 'text-ink border-oxblood' : 'border-transparent hover:text-ink'
            } ${h.sub ? 'pl-[22px] text-[13px]' : ''} ${h.muted ? 'text-paper-mute' : ''}`}
          >
            {h.label}
          </a>
        )
      })}
    </nav>
  )
}

/** §2.11: below 760px, where the rail is in the menu sheet, a long page's
    contents are one collapsed line under the standfirst, closed by default,
    stating the count. */
function ContentsLine({ headings }: { headings: PageHeading[] }) {
  const top = headings.filter(h => !h.sub)
  return (
    <details className="rail:hidden mb-8 border border-paper-rule rounded-wp-lg bg-paper">
      <summary className="flex items-center px-4 py-2.5 cursor-pointer list-none min-h-[44px] select-none">
        <span className="eyebrow">On this page</span>
        <span className="ml-auto font-plexmono text-[12px] text-paper-mute">{top.length} sections ▾</span>
      </summary>
      <nav className="px-4 pb-3 flex flex-col gap-2 text-[15px] text-ink-muted">
        {headings.map(h => (
          <a key={h.id} href={`#${h.id}`} className={`${h.sub ? 'pl-4 text-[14px]' : ''} ${h.muted ? 'text-paper-mute' : ''} min-h-[32px] flex items-center`}>{h.label}</a>
        ))}
      </nav>
    </details>
  )
}

/** Scroll spy for the right rail: the last heading whose top has passed the
    reading line is the current one. At the end of the page the last heading
    is current, since a short last section never reaches the reading line. */
function useActiveHeading(headings: PageHeading[]): string | null {
  const [active, setActive] = useState<string | null>(headings[0]?.id ?? null)
  const key = headings.map(h => h.id).join('|')
  useEffect(() => {
    if (!headings.length) return
    const els = headings.map(h => document.getElementById(h.id)).filter((e): e is HTMLElement => !!e)
    if (!els.length) return
    const onScroll = () => {
      const line = 120
      let cur = els[0].id
      for (const el of els) {
        if (el.getBoundingClientRect().top <= line) cur = el.id
        else break
      }
      const root = document.documentElement
      if (window.innerHeight + window.scrollY >= root.scrollHeight - 4) cur = els[els.length - 1].id
      setActive(cur)
    }
    onScroll()
    window.addEventListener('scroll', onScroll, { passive: true })
    return () => window.removeEventListener('scroll', onScroll)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key])
  return active
}
