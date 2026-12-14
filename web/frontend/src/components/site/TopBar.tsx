// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useEffect, useState } from 'react'
import { Link, useLocation } from 'react-router-dom'
import { SECTIONS, GITHUB_URL, sectionFor, groupedPages, type SiteSection } from '../../site/ia'
import { useHelixVersion } from '../../hooks/useServerMode'

// The top bar (canvas 12a/32a): wordmark + version, the five sections, and
// the one dark object in the design — the workspace button. Below 760px the
// bar and the left rail merge into one menu sheet (30a): the sections in a
// list, the current section's pages nested in the rail's own words.

export default function TopBar() {
  const { pathname } = useLocation()
  const current = sectionFor(pathname)
  const [open, setOpen] = useState(false)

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
      <div className="h-[62px] px-5 rail:px-10 flex items-center justify-between">
        <div className="flex items-center gap-3">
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
          {SECTIONS.map(s => {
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
          <Link to="/workspace" className="btn-workspace">Open the workspace</Link>
        </nav>
      </div>

      {open && <MenuSheet current={current} pathname={pathname} />}
    </header>
  )
}

// The version beside the wordmark is the one the server reports (/api/health):
// under `Helix.serve()` the installed package's, on our servers the deploy's.
// It was typed here by hand until 0.1.1, and three students could not cite
// the version that made their results. Nothing is shown until it is known.
export function Wordmark({ size = 23 }: { size?: number }) {
  const version = useHelixVersion()
  return (
    <Link to="/" className="flex items-baseline gap-2.5 shrink-0" aria-label="Helix — home">
      <span className="font-spectral font-semibold text-ink tracking-[-0.01em]" style={{ fontSize: size }}>Helix</span>
      {version && (
        <span className="font-plexmono text-[11px] uppercase tracking-[0.1em] text-oxblood">v{version}</span>
      )}
    </Link>
  )
}

function MenuSheet({ current, pathname }: { current: SiteSection; pathname: string }) {
  const [expanded, setExpanded] = useState<string | null>(current.id)

  return (
    <div className="rail:hidden fixed inset-x-0 top-[62px] bottom-0 bg-paper overflow-y-auto border-t border-paper-inner">
      {/* Reference-wide search sits here once it exists (28c, W5). */}
      {SECTIONS.map(s => {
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
      <div className="px-5 py-5 flex flex-col gap-4">
        <Link to="/workspace" className="btn-workspace w-full py-3 text-[16px]">Open the workspace</Link>
        <a href={GITHUB_URL} target="_blank" rel="noreferrer" className="text-[16px] text-ink-muted">Source code ↗</a>
      </div>
    </div>
  )
}
