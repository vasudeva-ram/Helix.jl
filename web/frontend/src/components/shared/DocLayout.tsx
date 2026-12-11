// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import React from 'react'
import SectionPage, { type PageHeading } from '../site/SectionPage'

export interface SidebarSection {
  id: string
  label: string
}

interface DocLayoutProps {
  title: string
  subtitle?: React.ReactNode
  eyebrow?: string
  sections: SidebarSection[]
  children: React.ReactNode
}

/** A long documentation page on the section frame: left rail (the section),
    right rail (this page's headings, §3.1). */
export default function DocLayout({ title, subtitle, eyebrow, sections, children }: DocLayoutProps) {
  const headings: PageHeading[] = sections.map(s => {
    const nested = s.label.startsWith('↳ ')
    return { id: s.id, label: nested ? s.label.slice(2) : s.label, sub: nested }
  })
  return (
    <SectionPage eyebrow={eyebrow} title={title} standfirst={subtitle} headings={headings}>
      {children}
    </SectionPage>
  )
}

export function Section({ id, title, children }: { id: string; title: string; children: React.ReactNode }) {
  return (
    <section id={id} className="mb-12 scroll-mt-24">
      <h2 className="wp-h2 mb-3.5">{title}</h2>
      <div className="wp-prose space-y-3.5 [&_ul]:list-disc [&_ul]:pl-5 [&_ol]:list-decimal [&_ol]:pl-5 [&_li]:my-1 [&_a]:text-oxblood [&_strong]:text-ink [&_strong]:font-semibold">
        {children}
      </div>
    </section>
  )
}

export function SubSection({ id, title, children }: { id: string; title: string; children: React.ReactNode }) {
  return (
    <div id={id} className="mb-7 scroll-mt-24">
      <h3 className="wp-h3 mb-2.5">{title}</h3>
      <div className="space-y-3">{children}</div>
    </div>
  )
}

/** Inline verbatim (§2.13): one surface, no highlighting. */
export function Code({ children }: { children: React.ReactNode }) {
  return <code className="code-inline">{children}</code>
}

/** A block of verbatim text (§2.13 case 2). `lang` is a quiet mono label at
    the right; there is no window chrome, no filename tab, no copy button.
    Use `printed` for what Helix prints — it gets the 34b header strip. */
export function CodeBlock({ lang, printed, children }: { lang?: string; printed?: string; children: string }) {
  if (printed !== undefined) {
    return (
      <div className="print-surface">
        <div className="print-strip">{printed || 'Helix prints'}</div>
        <pre className="print-body">{children}</pre>
      </div>
    )
  }
  return (
    <div className="relative">
      {lang && <span className="absolute top-2 right-3 eyebrow select-none">{lang}</span>}
      <pre className="code-surface">{children}</pre>
    </div>
  )
}

/** A note in the reading column: oxblood tint for a note or tip, "worth a
    look" amber for a warning (§3 status colours). */
export function Callout({ type = 'info', children }: { type?: 'info' | 'tip' | 'warning'; children: React.ReactNode }) {
  const styles = {
    info:    'bg-oxblood-tint border-oxblood-border text-ink-body',
    tip:     'bg-oxblood-tint border-oxblood-border text-ink-body',
    warning: 'bg-status-lookbg border-status-lookrule text-status-looktext',
  }
  const labels = { info: 'Note', tip: 'Tip', warning: 'Worth a look' }
  return (
    <div className={`border rounded-wp-lg px-4 py-3 text-[15px] leading-[1.65] ${styles[type]}`}>
      <span className="eyebrow mr-2 align-middle">{labels[type]}</span>
      {children}
    </div>
  )
}
