// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// The site's information architecture — design notes §2.2 (fixed, turn 20)
// and §3.1 (the rails). Five sections, one job each. The left rail lists a
// section's pages in reading order; it is identical on every page of the
// section, which is what makes it navigation.

export type SectionId = 'get-started' | 'tutorials' | 'workspace' | 'reference' | 'about'

export interface SitePage {
  path: string
  label: string
  /** Rail group heading (Reference only). */
  group?: string
  /** Not written yet — rendered as a stub (canvas 21b) until it is. */
  stub?: boolean
  /** Written as Markdown: src/content/reference/<slug>.md (Reference only). */
  doc?: boolean
}

export interface SiteSection {
  id: SectionId
  label: string
  /** Where the top-bar link lands. */
  path: string
  /** Left rail per §3.1: Get started / Reference / About have one; Tutorials
      and the Workspace own their frame. */
  rail: boolean
  pages: SitePage[]
}

export const SECTIONS: SiteSection[] = [
  {
    id: 'get-started',
    label: 'Get started',
    // The top-bar link lands on the ways to run (Vasudeva 2026-11-07: the
    // install pages were reachable only from links on the home page). The
    // home page itself is the wordmark.
    path: '/ways-to-run',
    rail: true,
    pages: [
      { path: '/ways-to-run',     label: 'Ways to run Helix' },
      { path: '/troubleshooting', label: 'Troubleshooting and FAQ' },
    ],
  },
  {
    id: 'tutorials',
    label: 'Tutorials',
    path: '/tutorials',
    rail: false,
    pages: [{ path: '/tutorials', label: 'Example tutorial models' }],
  },
  {
    id: 'workspace',
    label: 'Workspace',
    path: '/workspace',
    rail: false,
    pages: [{ path: '/workspace', label: 'Build · Monitor · Results' }],
  },
  {
    id: 'reference',
    label: 'Reference',
    path: '/reference',
    rail: true,
    pages: [
      { path: '/reference/writing-a-model', label: 'Writing a model in Helix',   group: 'Writing a model', doc: true },
      { path: '/reference/yaml',           label: 'YAML reference',                group: 'Writing a model', doc: true },
      { path: '/reference/parameters',     label: 'Parameters',                    group: 'Writing a model', doc: true },
      { path: '/reference/aggregates',     label: 'Aggregate variables and equations', group: 'Writing a model', doc: true },
      { path: '/reference/agent-blocks',   label: 'Agent blocks',                  group: 'Writing a model', doc: true },
      { path: '/reference/population-and-scaling', label: 'Population and scaling', group: 'Writing a model', doc: true },
      { path: '/reference/steady-state',   label: 'Steady state',                  group: 'Writing a model', doc: true },
      { path: '/reference/solution',       label: 'Solution and solver options',     group: 'Writing a model', doc: true },
      { path: '/reference/user-functions', label: 'Custom functions',            group: 'Writing a model', doc: true },
      { path: '/reference/solved-object',  label: 'The solved object',             group: 'Reading results', doc: true },
      { path: '/reference/figures',        label: 'Figures',                       group: 'Reading results', doc: true },
      { path: '/reference/julia-api',      label: 'Julia API',                     group: 'Julia API', doc: true },
      { path: '/reference/errors',         label: 'Errors and messages',           group: 'Debugging', doc: true },
      { path: '/reference/the-method',     label: 'Solution method',                    group: 'How Helix works', doc: true },
      { path: '/reference/grids-and-distributions', label: 'Grids and distributions', group: 'How Helix works', doc: true },
      { path: '/reference/the-literature', label: 'Literature',                group: 'How Helix works', doc: true },
    ],
  },
  {
    id: 'about',
    label: 'About',
    // The top-bar link lands on About Helix, the first page of the section
    // (moved here from Get started, Vasudeva 2026-11-07; its address kept).
    path: '/about-helix',
    rail: true,
    pages: [
      { path: '/about-helix',        label: 'About Helix' },
      { path: '/about',              label: 'What Helix can do' },
      { path: '/about/work-with-us', label: 'How to contribute' },
      { path: '/about/privacy',      label: 'Privacy and terms' },
    ],
  },
]

export const GITHUB_URL = 'https://github.com/vasudeva-ram/Helix.jl'

/** Which section a path belongs to. Tutorials pages nest under /tutorials;
    the workspace also answers to the legacy /build. */
export function sectionFor(pathname: string): SiteSection {
  if (pathname.startsWith('/tutorials')) return SECTIONS[1]
  if (pathname.startsWith('/workspace') || pathname.startsWith('/build')) return SECTIONS[2]
  if (pathname.startsWith('/reference')) return SECTIONS[3]
  if (pathname.startsWith('/about')) return SECTIONS[4]   // /about, /about/…, /about-helix
  return SECTIONS[0]
}

export function pageFor(pathname: string): { section: SiteSection; page?: SitePage } {
  const section = sectionFor(pathname)
  const page = section.pages.find(p => p.path === pathname)
  return { section, page }
}

/** Reference pages grouped in rail order, preserving first-seen group order. */
export function groupedPages(section: SiteSection): Array<{ group?: string; pages: SitePage[] }> {
  const out: Array<{ group?: string; pages: SitePage[] }> = []
  for (const p of section.pages) {
    const last = out[out.length - 1]
    if (last && last.group === p.group) last.pages.push(p)
    else out.push({ group: p.group, pages: [p] })
  }
  return out
}
