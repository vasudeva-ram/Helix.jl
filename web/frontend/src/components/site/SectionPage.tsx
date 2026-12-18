// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import React, { useEffect, useState } from 'react'
import { Link, useLocation } from 'react-router-dom'
import { sectionFor, groupedPages, type SiteSection } from '../../site/ia'
import '../../pages/site.css'

// The section frame (design notes §3.1, changed 2026-12-03; its look from the
// look round of 2026-12-12, Helix-design/out/PORTING.md section 4): one rail,
// on the left. It lists the pages of the section in reading order, with the
// current one marked in oxblood, and under the current page its headings in
// document order, the one being read marked in blue-green. No eyebrow above a
// page title; the group names of the rail are sentence case Spectral.
// Tutorials and the Workspace do not use this frame. Styles: pages/site.css
// (the .sf-* classes).
//
// Widths (§2.11): from 760px the rail and the page (the rail is 220px wide
// below 1180px) · below 760px one column, the rail lives in the menu sheet,
// and a long page's contents are one collapsed line under the standfirst.

export interface PageHeading {
  id: string
  label: string
  /** Nested under the previous top-level heading (the Errors page nests ids under their stage). */
  sub?: boolean
  muted?: boolean
}

interface SectionPageProps {
  /** No longer shown: no page has an eyebrow above its title (2026-12-12).
      Kept so that the pages which still pass one need no change. */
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

export default function SectionPage({ title, standfirst, headings = [], children, section }: SectionPageProps) {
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
    <div className={`sf ${sec.rail ? '' : 'no-rail'}`}>
      {sec.rail && <LeftRail section={sec} pathname={pathname} headings={railHeadings} active={active} />}

      {/* The left rail sits on the darker page ground and the page itself on
          the lighter surface, as the Monitor's Stages rail and feed do
          (Vasudeva, 2026-11-07). */}
      <article className="sf-article">
        <h1 className="sf-title">{title}</h1>
        {standfirst && <div className="sf-standfirst">{standfirst}</div>}
        {headings.length >= CONTENTS_LINE_MIN && <ContentsLine headings={headings} />}
        <div className="sf-body">{children}</div>
      </article>
    </div>
  )
}

function LeftRail({ section, pathname, headings, active }: { section: SiteSection; pathname: string; headings: PageHeading[]; active: string | null }) {
  const groups = groupedPages(section)
  // The section that holds the heading in view: the heading itself, or the
  // last section heading before it.
  let activeTop: string | null = null
  for (const h of headings) { if (!h.sub) activeTop = h.id; if (h.id === active) break }
  if (!headings.some(h => h.id === active)) activeTop = null
  return (
    <aside className="sf-rail">
      <nav className="sf-rail-in" aria-label={section.label}>
        {groups.map((g, gi) => (
          <React.Fragment key={g.group ?? gi}>
            {/* A section without groups is headed by its own name. */}
            <h2 className="sf-rail-group">{g.group ?? section.label}</h2>
            <ul>
              {g.pages.map(p => {
                const here = p.path === pathname
                return (
                  <li key={p.path}>
                    <Link to={p.path} aria-current={here ? 'page' : undefined} className={p.stub && !here ? 'stub' : undefined}>{p.label}</Link>
                    {here && headings.length > 0 && (
                      <ul aria-label="On this page">
                        {/* Two levels only: the page, then its sections (Vasudeva
                            2026-12-15). A heading below a section marks its section. */}
                        {headings.filter(h => !h.sub).map(h => (
                          <li key={h.id}>
                            <a href={`#${h.id}`} className={[h.id === activeTop && 'here', h.muted && 'muted'].filter(Boolean).join(' ') || undefined}>{h.label}</a>
                          </li>
                        ))}
                      </ul>
                    )}
                  </li>
                )
              })}
            </ul>
          </React.Fragment>
        ))}
      </nav>
    </aside>
  )
}

/** §2.11: below 760px, where the rail is in the menu sheet, a long page's
    contents are one collapsed line under the standfirst, closed by default. */
function ContentsLine({ headings }: { headings: PageHeading[] }) {
  return (
    <details className="sf-contents">
      <summary>On this page<span aria-hidden="true">▾</span></summary>
      <nav>
        {headings.filter(h => !h.sub).map(h => (
          <a key={h.id} href={`#${h.id}`}>{h.label}</a>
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
