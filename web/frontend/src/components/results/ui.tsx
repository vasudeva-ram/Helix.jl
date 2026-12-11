// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// Shared Working-Paper UI bits for the Results views (14a/15a–c).

import type { ReactNode } from 'react'
import { Switch } from '../build/kit'

export const fmtClock = (t: number) => {
  const s = Math.max(0, Math.floor(t))
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`
}

export function downloadText(filename: string, text: string, type: string) {
  const blob = new Blob([text], { type })
  const url = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = url
  a.download = filename
  a.click()
  URL.revokeObjectURL(url)
}

export function downloadSvgAsPng(svg: SVGSVGElement, filename: string, w: number, h: number) {
  const xml = new XMLSerializer().serializeToString(svg)
  const img = new Image()
  img.onload = () => {
    const canvas = document.createElement('canvas')
    canvas.width = w * 2
    canvas.height = h * 2
    const ctx = canvas.getContext('2d')
    if (!ctx) return
    ctx.fillStyle = '#fffdf8'
    ctx.fillRect(0, 0, canvas.width, canvas.height)
    ctx.drawImage(img, 0, 0, canvas.width, canvas.height)
    canvas.toBlob(blob => {
      if (!blob) return
      const url = URL.createObjectURL(blob)
      const a = document.createElement('a')
      a.href = url
      a.download = filename
      a.click()
      URL.revokeObjectURL(url)
    })
  }
  img.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(xml)}`
}

// ── Axis ticks ───────────────────────────────────────────────────────────────
// Every figure prints real axes (user ruling 2026-08-18: axes are correctness,
// not look-and-feel). niceTicks picks round values on a continuous range;
// thinGridTicks picks actual grid values, all of them when the grid is small
// (≤ max), evenly thinned otherwise — so a 7-state productivity grid shows all
// seven values and a 100-point asset grid shows ~10.

export function niceTicks(lo: number, hi: number, n = 4): number[] {
  const span = hi - lo || 1
  const step = Math.pow(10, Math.floor(Math.log10(span / n)))
  const err = span / n / step
  const mult = err >= 7.5 ? 10 : err >= 3.5 ? 5 : err >= 1.5 ? 2 : 1
  const s = mult * step
  const first = Math.ceil(lo / s) * s
  const out: number[] = []
  for (let v = first; v <= hi + 1e-12; v += s) out.push(v)
  return out
}

// Grid ticks by pixel gap, not index: on a non-linear grid (double-exponential
// assets) evenly-indexed points cluster in VALUE near zero — labels overlap.
// Greedily keep grid values at least minGap viewBox units apart instead. A
// small near-even grid (7 productivity states) keeps every value.
export function gridTicksByGap(
  xs: number[],
  px: (v: number) => number,
  minGap = 54,
): number[] {
  if (xs.length === 0) return []
  const out = [xs[0]]
  let last = px(xs[0])
  for (const v of xs.slice(1)) {
    if (px(v) - last >= minGap) {
      out.push(v)
      last = px(v)
    }
  }
  return out
}

export const fmtTick = (v: number) => {
  if (v === 0) return '0'
  const a = Math.abs(v)
  if (a >= 1e4 || a < 1e-3) return v.toExponential(0)
  return String(Number(v.toPrecision(3)))
}

// Tick labels sized to the tick STEP, so ticks around 1.0015 print enough
// decimals to differ instead of collapsing to "1 1 1 1".
export function fmtTickStep(v: number, step: number): string {
  if (step > 0 && Math.abs(v) < step * 1e-9) return '0'
  if (step < 1e-4 || Math.abs(v) >= 1e6) return v.toExponential(1)
  const decimals = Math.max(0, Math.ceil(-Math.log10(step) - 1e-9))
  return v.toFixed(decimals)
}

// Segmented control (the %-deviation / level and per-row pickers): the
// workspace's one switch (build/kit Switch), a step smaller.
export function Segmented<T extends string | number>({
  options,
  value,
  onChange,
}: {
  options: { value: T; label: string }[]
  value: T
  onChange: (v: T) => void
}) {
  return <Switch<T> value={value} onChange={onChange} options={options} size="text-[12.5px]" pad="px-2.5 py-1" />
}

// Rail control: label row (Spectral) with a mono kwarg tag at the right —
// the 15a controls are the figure's own arguments, named as such.
export function RailControl({
  label,
  kwarg,
  children,
  note,
}: {
  label: string
  kwarg?: string
  children: React.ReactNode
  note?: string
}) {
  return (
    <div className="mt-4">
      <div className="flex items-baseline justify-between mb-1">
        <span className="font-spectral text-[14.5px] text-ink/85">{label}</span>
        {kwarg && <span className="font-plexmono text-[11px] text-paper-mute">{kwarg}</span>}
      </div>
      {children}
      {note && (
        <p className="font-spectral text-[13px] leading-[1.45] text-paper-mute mt-1">{note}</p>
      )}
    </div>
  )
}

// The 15a select: full-width, paper chrome.
export function RailSelect({
  value,
  onChange,
  options,
}: {
  value: string
  onChange: (v: string) => void
  options: { value: string; label: string }[]
}) {
  return (
    <select
      value={value}
      onChange={e => onChange(e.target.value)}
      className="w-full rounded-sm border border-paper-rule bg-paper px-2 py-1.5 font-plexmono text-[13px] text-ink focus:outline-none focus:border-oxblood-border"
    >
      {options.map(o => (
        <option key={o.value} value={o.value}>
          {o.label}
        </option>
      ))}
    </select>
  )
}

// Stacked radio rows (the 15a "As" / "Periods" pickers): tinted active row.
export function RailRadios<T extends string>({
  value,
  onChange,
  options,
}: {
  value: T
  onChange: (v: T) => void
  options: { value: T; label: string }[]
}) {
  return (
    <div className="border border-paper-rule rounded-sm divide-y divide-paper-inner overflow-hidden">
      {options.map(o => (
        <button
          key={o.value}
          onClick={() => onChange(o.value)}
          className={`block w-full text-left px-2.5 py-1.5 font-spectral text-[14px] transition-colors ${
            o.value === value ? 'bg-oxblood-tint text-oxblood' : 'bg-paper text-ink/75 hover:text-ink'
          }`}
        >
          {o.label}
        </button>
      ))}
    </div>
  )
}

// A model whose agents carry no grid (a representative agent, or a gridless
// block like TANK's) has no distribution: the figure views say so plainly
// rather than wait on a figure that cannot come.
export function NoDistribution({ children }: { children?: ReactNode }) {
  return (
    <p className="font-spectral text-[15px] leading-[1.6] text-ink-body py-2 max-w-[60ch]">
      This model has no distribution to draw: none of its agents carries a grid. {children}
    </p>
  )
}

// "THE CALL THIS MAKES" footer (15a–16a): the honest line under every figure.
export function CallLine({ call }: { call: string }) {
  const copy = () => navigator.clipboard?.writeText(call)
  return (
    <div className="flex items-center gap-3 border-t border-paper-rule mt-4 pt-3">
      <span className="font-plexmono text-[12px] text-paper-mute whitespace-nowrap">
        Helix Julia function call:
      </span>
      <code className="font-plexmono text-[13px] text-ink overflow-x-auto whitespace-nowrap min-w-0">{call}</code>
      <button
        onClick={copy}
        className="ml-auto font-plexmono text-[12px] text-oxblood hover:underline"
      >
        copy
      </button>
    </div>
  )
}

// The Results views' layout (Vasudeva, 2026-11-06): the figure at the left,
// the options in a panel at the right, the same width on every tab so that
// switching tabs keeps the page's orientation.
// The figure and its controls side by side when the Results panel (not the
// window) is wide enough: the panel may sit in a 600 px workspace on a wide
// screen (the landing page, a narrow tutorial split). index.css, .view-grid.
export const VIEW_GRID = 'view-grid'
// The panel takes the Monitor's Stages rail shade (MonitorTab: bg-paper-ground),
// for continuity between the tabs (Vasudeva, 2026-11-06).
export const VIEW_PANEL = 'bg-paper-ground rounded-wp-lg px-[18px] pt-[18px] pb-[22px] self-start'

// "About Helix plots →" at the top of every view's panel (Vasudeva,
// 2026-11-06): the Figures page of the Reference, in a new tab so the
// results stay open.
export function AboutPlotsLink() {
  return (
    <div className="pb-[14px] border-b border-paper-rule">
      <a href="/reference/figures" target="_blank" rel="noreferrer"
        className="font-spectral text-[15px] text-oxblood hover:underline whitespace-nowrap">
        About Helix plots →
      </a>
    </div>
  )
}
