// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useEffect, useState } from 'react'
import { Link, useLocation } from 'react-router-dom'
import { SECTIONS, GITHUB_URL, sectionFor, groupedPages, type SiteSection } from '../../site/ia'

// The top bar (canvas 12a/32a; round 2 of the look, approved 2026-12-14,
// Helix-design/out/PORTING.md 6.1): the wordmark; the four reading sections;
// a hairline; GitHub with its mark; and one solid button, "Workspace", on
// every page. In the workspace the button shows that the reader is there
// (a pale fill). No version beside the wordmark (it is in the citation and
// in every Results download). Below 760px the button stays in the bar and the
// bar and the left rail merge into one menu sheet (30a): the sections in a
// list, the current section's pages nested in the rail's own words.

export default function TopBar() {
  const { pathname } = useLocation()
  const current = sectionFor(pathname)
  const [open, setOpen] = useState(false)
  const inWorkspace = current.id === 'workspace'

  // Close the sheet on navigation.
  useEffect(() => { setOpen(false) }, [pathname])

  // Lock page scroll while the sheet is open.
  useEffect(() => {
    if (!open) return
    const prev = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    return () => { document.body.style.overflow = prev }
  }, [open])

  return (
    <header className="sticky top-0 z-50 bg-paper border-b border-paper-rule">
      <div className="h-[62px] px-5 rail:px-10 flex items-center">
        <div className="flex items-center gap-3 mr-auto">
          {/* Menu control — its own three lines, not a logo that is secretly a menu (§2.11). */}
          <button
            className="rail:hidden -ml-1 w-11 h-11 flex flex-col items-center justify-center gap-[5px]"
            onClick={() => setOpen(o => !o)}
            aria-label={open ? 'Close menu' : 'Open menu'}
            aria-expanded={open}
          >
            {open ? (
              <span className="relative block w-5 h-5">
                <span className="absolute left-0 top-1/2 w-5 h-[1.5px] bg-ink rotate-45" />
                <span className="absolute left-0 top-1/2 w-5 h-[1.5px] bg-ink -rotate-45" />
              </span>
            ) : (
              <>
                <span className="block w-5 h-[1.5px] bg-ink" />
                <span className="block w-5 h-[1.5px] bg-ink" />
                <span className="block w-5 h-[1.5px] bg-ink" />
              </>
            )}
          </button>
          <Wordmark />
        </div>

        <nav className="hidden rail:flex items-center gap-7 text-[15px] text-ink-nav">
          {SECTIONS.filter(s => s.id !== 'workspace').map(s => {
            // The home page belongs to no tab (Get started now lands on /ways-to-run).
            const active = s.id === current.id && pathname !== '/'
            return (
              <Link
                key={s.id}
                to={s.path}
                className={`pb-[2px] border-b-2 transition-colors ${
                  active ? 'text-oxblood border-oxblood' : 'border-transparent hover:text-ink'
                }`}
              >
                {s.label}
              </Link>
            )
          })}
          <span className="w-px h-6 bg-paper-rule" aria-hidden="true" />
          <a href={GITHUB_URL} target="_blank" rel="noreferrer" className="inline-flex items-center gap-[7px] text-ink-body hover:text-oxblood transition-colors">
            {GITHUB_MARK}GitHub
          </a>
        </nav>
        <Link to="/workspace" className="btn-ws ml-4 rail:ml-[30px]" aria-current={inWorkspace ? 'page' : undefined}>Workspace</Link>
      </div>

      {open && <MenuSheet current={current} pathname={pathname} />}
    </header>
  )
}

const GITHUB_MARK = (
  <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true" fill="currentColor">
    <path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8z" />
  </svg>
)

// The logo (web/frontend/brand/README.md): the small-size mark left of
// the word, 10 px apart, centred on each other; the two are one link home, at
// every width. The mark is decorative here: the link's name is its label.
export function Wordmark({ size = 23 }: { size?: number }) {
  return (
    <Link to="/" className="flex items-center gap-[10px] shrink-0" aria-label="Helix — home">
      <img src="/logo/helix-favicon.svg" width={28} height={28} alt="" className="block shrink-0" />
      <span className="font-spectral font-semibold text-ink tracking-[-0.01em]" style={{ fontSize: size }}>Helix</span>
    </Link>
  )
}

function MenuSheet({ current, pathname }: { current: SiteSection; pathname: string }) {
  const [expanded, setExpanded] = useState<string | null>(current.id)

  return (
    <div className="rail:hidden fixed inset-x-0 top-[62px] bottom-0 bg-paper overflow-y-auto border-t border-paper-inner">
      {/* Reference-wide search sits here once it exists (28c, W5). */}
      {SECTIONS.filter(s => s.id !== 'workspace').map(s => {
        const isOpen = expanded === s.id
        const groups = groupedPages(s)
        const single = s.pages.length === 1
        return (
          <div key={s.id} className={`border-b border-paper-inner ${isOpen && !single ? 'bg-paper-ground' : ''}`}>
            {single ? (
              <Link
                to={s.path}
                className={`flex items-center px-5 py-[13px] text-[18px] min-h-[44px] ${
                  s.id === current.id ? 'text-oxblood' : 'text-ink'
                }`}
              >
                {s.label}
              </Link>
            ) : (
              <button
                className={`w-full flex items-center px-5 py-[13px] text-[18px] min-h-[44px] text-left ${
                  isOpen ? 'text-oxblood border-b border-paper-inner' : 'text-ink'
                }`}
                onClick={() => setExpanded(isOpen ? null : s.id)}
                aria-expanded={isOpen}
              >
                <span>{s.label}</span>
                <span className={`ml-auto text-[13px] ${isOpen ? 'text-oxblood' : 'text-paper-mute'}`}>{isOpen ? '▾' : '▸'}</span>
              </button>
            )}
            {isOpen && !single && (
              <div className="px-5 pt-3.5 pb-4">
                {groups.map((g, gi) => (
                  <div key={g.group ?? gi}>
                    {g.group && <div className={`eyebrow ${gi === 0 ? 'mb-2' : 'mt-3.5 mb-2'}`}>{g.group}</div>}
                    <div className="text-[16.5px] leading-[2] text-ink-body">
                      {g.pages.map(p => {
                        const here = p.path === pathname
                        return (
                          <Link
                            key={p.path}
                            to={p.path}
                            className={`block min-h-[44px] flex items-center ${
                              here ? 'text-ink border-l-2 border-oxblood -ml-[14px] pl-3' : ''
                            }`}
                          >
                            {p.label}
                          </Link>
                        )
                      })}
                    </div>
                  </div>
                ))}
              </div>
            )}
          </div>
        )
      })}
      <a href={GITHUB_URL} target="_blank" rel="noreferrer" className="flex items-center gap-[9px] px-5 py-[13px] min-h-[44px] text-[18px] text-ink">
        {GITHUB_MARK}GitHub
      </a>
    </div>
  )
}
