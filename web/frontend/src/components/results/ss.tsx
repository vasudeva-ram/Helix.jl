// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// Shared pieces of the steady-state views (Results tab redesign, 2026-11-22;
// Docs/results_redesign_spec.md §4–§5): the data hooks, the one chart every
// steady-state figure draws with, the colour rules, the keys, the panel's
// controls and the downloads.

import { createContext, useContext, useEffect, useLayoutEffect, useRef, useState, type ReactNode } from 'react'
import { ChartCallout } from './hover'
import { downloadText } from './ui'
import { Switch } from '../build/kit'

// ── The options of a solved model (/api/figure/options) ─────────────────────

export interface DimOption {
  name: string
  type: 'endogenous' | 'exogenous'
  n: number
  description: string
}

export interface SSOptions {
  dimensions: DimOption[]
  policies: string[]
  ending_same: boolean
  /** An agent on a grid, or one without (TANK): the steady-state figures exist. */
  has_distribution: boolean
  gridless: boolean
  descriptions: Record<string, string>
  order: string[]
  role: Record<string, string>
  one_plus: string[]
  /** Below this a steady-state value is zero: the steady-state search's tolerance. */
  zero_tol: number
}

export type Which = 'initial' | 'ending' | 'both'
export type SSName = 'initial' | 'ending'

/** The choices the steady-state views share, kept when the view changes. */
export interface SSChoices {
  which: Which
  across: string
  range: 'grid' | 'support'
  sep: boolean
}

export const whichList = (o: SSOptions, w: Which): SSName[] =>
  o.ending_same ? ['initial'] : w === 'both' ? ['initial', 'ending'] : [w]

export const whichWords = (W: SSName[]) =>
  W.length === 2 ? 'Initial and ending steady states' : W[0] === 'initial' ? 'Initial steady state' : 'Ending steady state'

/** The `steady_state=` argument of a call line, or nothing for the default. */
export const ssArg = (W: SSName[]) => (W.length === 2 ? 'steady_state=:both' : W[0] === 'ending' ? 'steady_state=:ending' : '')

// ── Fetching ────────────────────────────────────────────────────────────────

export function useJson<T>(url: string | null): { data: T | null; error: string | null } {
  const [data, setData] = useState<T | null>(null)
  const [error, setError] = useState<string | null>(null)
  useEffect(() => {
    if (!url) return
    let dead = false
    setError(null)
    fetch(url)
      .then(async r => {
        if (!r.ok) throw new Error((await r.json().catch(() => ({}))).error ?? `HTTP ${r.status}`)
        return r.json()
      })
      .then((d: T) => !dead && setData(d))
      .catch(e => !dead && setError(String(e.message ?? e)))
    return () => {
      dead = true
    }
  }, [url])
  return { data: url ? data : null, error }
}

export const apiUrl = (path: string, params: Record<string, string | undefined | null>) => {
  const q = new URLSearchParams()
  Object.entries(params).forEach(([k, v]) => v != null && v !== '' && q.set(k, v))
  return `/api/figure/${path}?${q}`
}

// ── Numbers ─────────────────────────────────────────────────────────────────

/** Below this size a number in a figure or a table of Results is shown as 0
    (Vasudeva 2026-12-16): such values are what is left of the solver's
    tolerance, such as an inflation rate of 1.26 × 10⁻¹¹ in a steady state with
    no inflation. The downloads keep the numbers as Helix computed them. */
export const NEAR_ZERO = 1e-9
export const snap = (v: number) => (Math.abs(v) < NEAR_ZERO ? 0 : v)

export const pct = (v: number, d = 1) => `${(100 * v).toFixed(d)}%`
/** A share: one decimal, or two significant digits when it is below 0.1%. */
export const share = (v: number, d = 1) => (v >= NEAR_ZERO && v < 0.001 ? `${(100 * v).toPrecision(2)}%` : pct(v, d))
/** A tick in percent with as many decimals as the step needs (0.5%, 1.0%, 1.5%). */
export const pctTick = (t: number, step: number) =>
  `${(t * 100).toFixed(Math.max(0, Math.ceil(-Math.log10(step * 100) - 1e-9)))}%`
export const fmtTick = (v: number) => {
  if (v === 0) return '0'
  const a = Math.abs(v)
  if (a >= 1e4 || a < 1e-3) return v.toExponential(0).replace('-', '−')
  return String(Number(v.toPrecision(3))).replace('-', '−')
}
const upFirst = (s: string) => s.charAt(0).toUpperCase() + s.slice(1)
export function fmtStep(v: number, step: number) {
  if (step > 0 && Math.abs(v) < step * 1e-9) return '0'
  if (step < 1e-4 || Math.abs(v) >= 1e6) return v.toExponential(1).replace('-', '−')
  return v.toFixed(Math.max(0, Math.ceil(-Math.log10(step) - 1e-9))).replace('-', '−')
}
/** A value to four significant digits (Vasudeva 2026-12-14; six before); very
    small or very large ones with a power of ten. The downloads keep every digit. */
export function Num({ v }: { v: number | null | undefined }) {
  if (v == null || !isFinite(v)) return <>—</>
  const a = Math.abs(v)
  if (a < NEAR_ZERO) return <>0<span className="fp" /></>
  if (a < 1e-4 || a >= 1e7) {
    const [m, e] = v.toExponential(2).split('e')
    return (
      <>
        {m.replace('-', '−')} × 10<sup>{String(+e).replace('-', '−')}</sup>
      </>
    )
  }
  // The whole part and the decimals apart, so that a column of values lines
  // up on the decimal point (workspace review 3.6; index.css, .ss-t .fp).
  const [whole, dec] = String(Number(v.toPrecision(4))).replace('-', '−').split('.')
  return <>{whole}<span className="fp">{dec ? `.${dec}` : ''}</span></>
}
export const num6 = (v: number | null | undefined) => {
  if (v == null || !isFinite(v)) return ''
  return String(Number(v.toPrecision(6)))
}
export function niceTicks(lo: number, hi: number, n = 4): number[] {
  const span = hi - lo || 1
  const step = Math.pow(10, Math.floor(Math.log10(span / n)))
  const err = span / n / step
  const s = (err >= 7.5 ? 10 : err >= 3.5 ? 5 : err >= 1.5 ? 2 : 1) * step
  const out: number[] = []
  for (let v = Math.ceil(lo / s - 1e-9) * s; v <= hi + 1e-9 * s; v += s) out.push(+v.toPrecision(12))
  return out
}

// ── Colour ──────────────────────────────────────────────────────────────────
// Colour marks the variable (series colours) or the group of a split (one hue,
// light to dark in the order of the grid, even steps in OKLab); it never marks
// the steady state. The ramp passes the dataviz ordinal check at 7 steps.

// The data palette (round 2 of the look, approved 2026-12-14; PORTING.md
// 6.3): oxblood marks what can be clicked, so it is not a colour of data. A
// single line is blue-green; unordered series are blue-green, ochre, deep
// blue, then ink; a histogram is ochre; the groups of a split run from ochre
// through blue-green to deep blue (seven even steps in OKLCh, interpolated
// for other counts).
export const SERIES = ['#1f5c58', '#b07d1a', '#33517a', '#23201c']
/** One series of bars (a histogram) with its edge, and the ending steady state drawn over it. */
export const BAR = '#d9ab55', BAR_EDGE = '#b88a35', OVER = '#23201c'
const RAMP_A = ['#dcb55e', '#a3a854', '#69985a', '#2f8364', '#006a67', '#004f62', '#033353']
const lin = (c: number) => ((c /= 255) <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4)
const srgb = (c: number) => {
  c = c <= 0.0031308 ? 12.92 * c : 1.055 * c ** (1 / 2.4) - 0.055
  return Math.round(Math.max(0, Math.min(1, c)) * 255)
}
function toLab(h: string): number[] {
  const [r, g, b] = [1, 3, 5].map(i => lin(parseInt(h.slice(i, i + 2), 16)))
  const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
  const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
  const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
  return [
    0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s,
  ]
}
function toHex([L, a, b]: number[]) {
  const l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3
  const m = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3
  const s = (L - 0.0894841775 * a - 1.291485548 * b) ** 3
  return (
    '#' +
    [
      4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
      -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
      -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s,
    ]
      .map(c => srgb(c).toString(16).padStart(2, '0'))
      .join('')
  )
}
const RAMP_LAB = RAMP_A.map(toLab)
export function ramp(j: number, n: number): string {
  if (n <= 1) return SERIES[0]
  const u = (j / (n - 1)) * (RAMP_LAB.length - 1)
  const k = Math.min(RAMP_LAB.length - 2, Math.floor(u))
  const f = u - k
  return toHex(RAMP_LAB[k].map((v, i) => v + (RAMP_LAB[k + 1][i] - v) * f))
}
/** Above this many groups: a colour bar for the key, and the hover names one group. */
export const MANY = 8

/** Both steady states: the initial one a pale band, the ending one dashed on top. */
export const styleOf = (w: SSName, both: boolean) =>
  !both ? { w: 2, op: 1, dash: '' } : w === 'initial' ? { w: 4.5, op: 0.32, dash: '' } : { w: 2, op: 1, dash: '6 4' }

// ── Keys ────────────────────────────────────────────────────────────────────

export const KeyLine = ({ col, dash = '', w = 22, sw = 2, op = 1 }: { col: string; dash?: string; w?: number; sw?: number; op?: number }) => (
  <svg width={w} height={8} aria-hidden="true" className="shrink-0">
    <line x1={1} x2={w - 1} y1={4} y2={4} stroke={col} strokeWidth={sw} strokeOpacity={op} strokeDasharray={dash || undefined} />
  </svg>
)
export const KeyBox = ({ col, op = 1 }: { col: string; op?: number }) => (
  <svg width={14} height={10} aria-hidden="true" className="shrink-0">
    <rect x={0} y={0} width={14} height={10} rx={1.5} fill={col} fillOpacity={op} />
  </svg>
)
export const KeyItem = ({ mark, children }: { mark: ReactNode; children: ReactNode }) => (
  <span className="inline-flex items-center gap-[7px]">
    {mark}
    {children}
  </span>
)
export const BandKey = ({ col = '#6b6459' }: { col?: string }) => (
  <>
    <KeyItem mark={<KeyLine col={col} sw={4.5} op={0.32} />}>initial</KeyItem>
    <KeyItem mark={<KeyLine col={col} dash="6 4" />}>ending</KeyItem>
  </>
)
export const Legend = ({ children, className = '' }: { children: ReactNode; className?: string }) => (
  <div className={`flex flex-wrap gap-x-[18px] gap-y-[6px] items-center font-plexmono text-[12.5px] text-ink-body mt-[10px] ${className}`}>
    {children}
  </div>
)
/** The key for the groups of a split: one entry per group, or a colour bar when there are many. */
export function GroupKey({
  split, description, values, items,
}: { split: string; description: string; values: number[]; items: ReactNode[] }) {
  const n = values.length
  if (n > MANY) {
    const stops = [0, 0.25, 0.5, 0.75, 1].map(t => ramp(Math.round(t * (n - 1)), n)).join(', ')
    return (
      <span className="inline-flex items-center gap-[8px]">
        <span className="inline-block w-[120px] h-[8px] rounded-[2px]" style={{ background: `linear-gradient(to right, ${stops})` }} />
        <span>
          <span className="font-user">{split} — {lowerFirst(description)}</span>, from {fmtTick(values[0])} (light) to{' '}
          {fmtTick(values[n - 1])} (dark), {n} values
        </span>
      </span>
    )
  }
  return <>{items}</>
}

export const lowerFirst = (s: string) =>
  s.length > 1 && s[1] === s[1].toUpperCase() && s[1] !== s[1].toLowerCase() ? s : s.charAt(0).toLowerCase() + s.slice(1)
/** A description without its equation tag: "Consumption (TANK-4)" → "Consumption". */
export const plain = (d: string) => String(d || '').replace(/\s*\([A-Za-z0-9]+-[A-Za-z0-9]+\)\s*$/, '').trim()

// ── The copies of a variable, one per type of an agent without a grid ───────
// Helix gives an agent without a grid (TANK's households) one copy of each of
// its variables per type: the copy of `c` for the type labelled `R` is
// `c__S`, and its description begins "[Household · S]", the agent's name
// and the label (src/ModelParser.jl, the expansion of an agent without a
// grid). The label is the one written under `labels:`, or s1, s2, … when the
// file gives none; an agent with two or more exogenous dimensions has types
// labelled by the parts joined with "_" (C_young). The prefix gives the label
// exactly, so a label that itself contains "_" is still read right.
// (Vasudeva, 2026-11-29: the site-only version; a fuller one, with the parts
// of a joined label and the defaults shown as numbers, needs src.)

export interface TypeCopy { base: string; label: string; agent: string }

const COPY_PREFIX = /^\[(.+?) · ([^\]]+)\]/

export function typeCopy(name: string, description: string | undefined): TypeCopy | null {
  const m = COPY_PREFIX.exec(description ?? '')
  if (!m) return null
  const [, agent, label] = m
  const sfx = `__${label}`
  if (!name.endsWith(sfx) || name.length === sfx.length) return null
  return { base: name.slice(0, -sfx.length), label, agent }
}

/** The description of a copy: the variable's own description, then its type
    ("Consumption, type S"), the same for every model (Vasudeva, 2026-11-29:
    the subscript already names the type, so the description stays short).
    The equation tag goes at the end, where `plain` takes it off for a panel
    title: "Consumption, type S (TANK-4)". */
export function typeCopyDescription(c: TypeCopy, o: SSOptions | null): string {
  const raw = o?.descriptions[c.base] ?? ''
  const own = plain(raw)
  const tag = raw.slice(raw.indexOf(own) + own.length).trim()
  return (own ? `${own}, type ${c.label}` : `Type ${c.label}`) + (tag ? ` ${tag}` : '')
}

/** A variable's name as drawn: a copy's base name with its type label as a subscript. */
export function VarName({ name, copy }: { name: string; copy?: TypeCopy | null }) {
  if (copy) return <>{copy.base}<sub className="text-[0.72em]">{copy.label}</sub></>
  // A name written with one underscore (ε_m, tau_L) is drawn with a
  // subscript, as the form draws it. The name itself is not changed: the
  // downloads and the Julia calls use it as written.
  const m = /^([^_]+)_([^_]+)$/.exec(name)
  if (!m) return <>{name}</>
  return <>{m[1]}<sub className="text-[0.72em]">{m[2]}</sub></>
}

// ── The chart ───────────────────────────────────────────────────────────────
// One SVG drawn at the width it is shown at, so its text is 12 px on screen
// (S4). The hover reads the nearest point; with many curves it picks out the
// curve nearest the pointer and fades the rest.

export interface Series {
  pts: [number, number | null][]
  col: string
  w?: number
  op?: number
  dash?: string
  step?: boolean
  /** The group of a split: the hover highlight picks one. */
  g?: number
  /** Draw a dot at each point (the types of an agent without a grid). */
  dots?: boolean
}
export interface Bars {
  x0: number
  wd: number
  v: number[]
  col: string
  op?: number
}
export interface Stems {
  x: number[]
  y: (number | null)[]
  col: string
  w?: number
  op?: number
  dash?: string
  g?: number
}
export interface HoverRead {
  x: number
  hi?: number
  body: ReactNode
}
export interface ChartProps {
  H: number
  padL?: number
  padR?: number
  xlim: [number, number]
  ylim: [number, number]
  xticks?: number[]
  yticks?: number[]
  xfmt?: (t: number) => string
  yfmt?: (t: number, step: number) => string
  xlabel?: string
  ylabel?: string
  series?: Series[]
  bars?: Bars[]
  stems?: Stems[]
  refs?: { a: [number, number]; b: [number, number]; label?: string }[]
  /** Reference labels drawn by the caller, given the scales. */
  marks?: (px: (x: number) => number, py: (y: number) => number) => ReactNode
  hover?: (x: number, y: number) => HoverRead | null
  /** Fade the curves the hover does not pick (many groups). */
  highlight?: boolean
  onSvg?: (el: SVGSVGElement | null) => void
}

const TICK = '#6b6459', GRIDC = '#efe9db', AXIS = '#d6cdbb'
const T = (p: { x: number; y: number; a?: 'start' | 'middle' | 'end'; children: ReactNode; tr?: string; fs?: number; fill?: string; it?: boolean; ff?: string }) => (
  <text x={p.x.toFixed(1)} y={p.y.toFixed(1)} fontSize={p.fs ?? 12} fontFamily={p.ff ?? 'IBM Plex Mono, monospace'}
    fill={p.fill ?? TICK} textAnchor={p.a ?? 'middle'} transform={p.tr} fontStyle={p.it ? 'italic' : undefined}>
    {p.children}
  </text>
)

export function useWidth<T extends HTMLElement>(): [React.RefObject<T>, number] {
  const ref = useRef<T>(null)
  const [w, setW] = useState(0)
  // Measured before the first paint, so a chart is never drawn at a guessed width.
  useLayoutEffect(() => {
    const el = ref.current
    if (!el) return
    setW(Math.round(el.getBoundingClientRect().width))
    const ro = new ResizeObserver(([e]) => setW(Math.round(e.contentRect.width)))
    ro.observe(el)
    return () => ro.disconnect()
  }, [])
  // And after every render, before paint: a parent that changes its layout in
  // the same render (one column to two) is caught without waiting a frame.
  useLayoutEffect(() => {
    const el = ref.current
    if (!el) return
    // A chart's height never depends on its width (it is drawn at a fixed
    // height), so this cannot feed back through the page's scrollbar.
    const now = Math.round(el.getBoundingClientRect().width)
    if (Math.abs(now - w) > 1) setW(now)
  })
  return [ref, w]
}

export function Chart(p: ChartProps) {
  const [box, width] = useWidth<HTMLDivElement>()
  const svgRef = useRef<SVGSVGElement>(null)
  const [hov, setHov] = useState<{ r: HoverRead; cy: number } | null>(null)
  const W = Math.max(200, width || 600), H = p.H
  const PAD = { l: p.padL ?? 58, r: p.padR ?? 14, t: p.ylabel ? 30 : 12, b: 44 }
  const [xlo, xhi] = p.xlim, [ylo, yhi] = p.ylim
  const px = (x: number) => PAD.l + ((x - xlo) / (xhi - xlo || 1)) * (W - PAD.l - PAD.r)
  const py = (y: number) => PAD.t + (1 - (y - ylo) / (yhi - ylo || 1)) * (H - PAD.t - PAD.b)
  const yt = p.yticks ?? niceTicks(ylo, yhi, 4)
  const ys = yt.length > 1 ? yt[1] - yt[0] : yhi - ylo
  // Each tick once: the points of an agent without a grid may share a value
  // (the two household types of the TANK model both hold b = 0).
  const xt = [...new Set(p.xticks ?? niceTicks(xlo, xhi, Math.max(3, Math.floor((W - PAD.l) / 90))))].filter(
    t => t >= xlo - 1e-9 * Math.abs(xhi - xlo) && t <= xhi + 1e-9 * Math.abs(xhi - xlo),
  )
  useEffect(() => {
    p.onSvg?.(svgRef.current)
  })
  const hi = hov?.r.hi
  const fade = (g?: number) => (p.highlight && hi != null && hi >= 0 && g != null ? (g === hi ? 1 : 0.16) : 1)

  const onMove = (e: React.MouseEvent) => {
    if (!p.hover || !svgRef.current) return
    const r = svgRef.current.getBoundingClientRect()
    const vx = e.clientX - r.left, vy = e.clientY - r.top
    if (vx < PAD.l - 4 || vx > W - PAD.r + 4) return setHov(null)
    const x = xlo + ((vx - PAD.l) / (W - PAD.l - PAD.r)) * (xhi - xlo)
    const y = ylo + (1 - (vy - PAD.t) / (H - PAD.t - PAD.b)) * (yhi - ylo)
    const read = p.hover(x, y)
    setHov(read ? { r: read, cy: vy } : null)
  }

  const path = (se: Series) => {
    let d = '', pen = false
    se.pts.forEach(([x, y], i) => {
      if (y == null || !isFinite(y)) return void (pen = false)
      if (se.step && i > 0 && pen) d += `L${px(x).toFixed(1)},${py(se.pts[i - 1][1] as number).toFixed(1)}`
      d += `${pen ? 'L' : 'M'}${px(x).toFixed(1)},${py(y).toFixed(1)}`
      pen = true
    })
    return d
  }
  // A point with no neighbour on either side gets a dot, so a curve that exists
  // at one grid point only (or a type of an agent without a grid) is seen.
  const lone = (se: Series) =>
    se.pts.filter(([, y], i) => y != null && isFinite(y) && (se.dots || ((se.pts[i - 1]?.[1] == null) && (se.pts[i + 1]?.[1] == null))))

  return (
    <div ref={box} className="relative" onMouseMove={onMove} onMouseLeave={() => setHov(null)}>
      <svg ref={svgRef} viewBox={`0 0 ${W} ${H}`} width={W} height={H} className="block" xmlns="http://www.w3.org/2000/svg">
        <rect x={0} y={0} width={W} height={H} fill="#fffdf8" />
        {yt.map(t => (
          <g key={`y${t}`}>
            <line x1={PAD.l} x2={W - PAD.r} y1={py(t)} y2={py(t)} stroke={GRIDC} />
            <T x={PAD.l - 7} y={py(t) + 4} a="end">{p.yfmt ? p.yfmt(t, ys) : fmtStep(t, ys)}</T>
          </g>
        ))}
        <line x1={PAD.l} x2={W - PAD.r} y1={H - PAD.b} y2={H - PAD.b} stroke={AXIS} />
        {xt.map(t => (
          <g key={`x${t}`}>
            <line x1={px(t)} x2={px(t)} y1={H - PAD.b} y2={H - PAD.b + 4} stroke={AXIS} />
            <T x={px(t)} y={H - PAD.b + 17}>{p.xfmt ? p.xfmt(t) : fmtTick(t)}</T>
          </g>
        ))}
        {p.xlabel && <T x={(PAD.l + W - PAD.r) / 2} y={H - 6}>{p.xlabel}</T>}
        {/* The title of the y axis: horizontal, above the axis (workspace review 3.5). */}
        {p.ylabel && <T x={4} y={13} a="start" ff="Public Sans, system-ui, sans-serif" fs={12.5}>↑ {upFirst(p.ylabel)}</T>}
        {(p.bars ?? []).map((b, k) =>
          b.v.map((v, i) => {
            if (!(v > 0)) return null
            const x = px(b.x0 + i * b.wd), x2 = px(b.x0 + (i + 1) * b.wd)
            return (
              <rect key={`b${k}-${i}`} x={(x + 1).toFixed(1)} width={Math.max(0.5, x2 - x - 2).toFixed(1)}
                y={py(v).toFixed(1)} height={(py(ylo) - py(v)).toFixed(1)} rx={1.5} fill={b.col} fillOpacity={b.op ?? 1} stroke={b.col === BAR ? BAR_EDGE : undefined} strokeWidth={b.col === BAR ? 1 : undefined} />
            )
          }),
        )}
        {(p.refs ?? []).map((r, k) => (
          <line key={`r${k}`} x1={px(r.a[0])} y1={py(r.a[1])} x2={px(r.b[0])} y2={py(r.b[1])} stroke="#a09484" strokeDasharray="4 3" />
        ))}
        {(p.stems ?? []).map((s, k) => (
          <g key={`s${k}`} opacity={fade(s.g)}>
            {s.x.map((x, i) =>
              s.y[i] != null && (s.y[i] as number) > 0 ? (
                <line key={i} x1={px(x).toFixed(1)} x2={px(x).toFixed(1)} y1={py(0)} y2={py(s.y[i] as number).toFixed(1)}
                  stroke={s.col} strokeWidth={s.w ?? 1.4} strokeOpacity={s.op ?? 1} strokeDasharray={s.dash || undefined} />
              ) : null,
            )}
          </g>
        ))}
        {(p.series ?? []).map((se, k) => (
          <g key={`l${k}`} opacity={fade(se.g)}>
            <path d={path(se)} fill="none" stroke={se.col} strokeWidth={se.w ?? 2} strokeOpacity={se.op ?? 1}
              strokeLinejoin="round" strokeDasharray={se.dash || undefined} />
            {lone(se).map(([x, y], i) => (
              <circle key={i} cx={px(x)} cy={py(y as number)} r={se.dots ? 4.5 : 2.6} fill={se.col} fillOpacity={se.op ?? 1} />
            ))}
          </g>
        ))}
        {p.marks?.(px, py)}
      </svg>
      {hov && (
        <ChartCallout x={px(hov.r.x)} y={hov.cy} cw={W} top={PAD.t} bottom={H - PAD.b}>
          {hov.r.body}
        </ChartCallout>
      )}
    </div>
  )
}

export const nearest = (xs: number[], x: number) => {
  let k = 0, b = Infinity
  xs.forEach((v, i) => {
    const d = Math.abs(v - x)
    if (d < b) { b = d; k = i }
  })
  return k
}
/** The group whose curve is nearest the pointer, at the pointer's x. */
export const nearestGroup = (vals: [number, number | null][], y: number) => {
  let k = -1, b = Infinity
  vals.forEach(([g, v]) => {
    if (v == null || !isFinite(v)) return
    const d = Math.abs(v - y)
    if (d < b) { b = d; k = g }
  })
  return k
}

// ── Figure head, notes, call line ───────────────────────────────────────────

export const FigHead = ({ title, sub }: { title: string; sub?: string }) => (
  <div className="mb-[12px]">
    <div className="font-spectral text-[18px] leading-[1.3] text-ink">{title}</div>
    {sub && <div className="font-spectral text-[14px] text-ink-muted mt-[2px]">{sub}</div>}
  </div>
)
export const Strip = ({ lead, children }: { lead: ReactNode; children: ReactNode }) => (
  <div className="flex flex-wrap gap-x-4 gap-y-1 items-center mt-2 font-plexmono text-[12.5px] text-ink-body">
    <span className="text-ink-label">{lead}</span>
    {children}
  </div>
)
export const Note = ({ children }: { children: ReactNode }) => (
  <p className="font-spectral text-[14px] leading-[1.5] text-ink-muted mt-3 max-w-[70ch]">{children}</p>
)
/** What a view says when the model gives it nothing to draw (no guessing at what was meant). */
export const Missing = ({ what }: { what: 'state' | 'policies' }) => (
  <p className="font-spectral text-[15px] leading-[1.6] text-ink-body py-2 max-w-[60ch]">
    {what === 'state'
      ? 'The agent in this model has no endogenous state, so there is nothing to draw this figure over.'
      : 'The agent in this model declares no policies, so there is nothing to draw in this figure.'}
  </p>
)
export const Waiting = () => <p className="font-spectral text-[14.5px] italic text-paper-mute py-3">loading…</p>
export const Failure = ({ error }: { error: string }) => (
  <p className="font-plexmono text-[13px] text-oxblood py-3 whitespace-pre-wrap">{error}</p>
)

// ── The options panel ───────────────────────────────────────────────────────

export const RailHead = ({ children, first }: { children: ReactNode; first?: boolean }) => (
  <div className={`font-ui text-[13.5px] font-medium text-ink-label ${first ? 'mt-0' : 'mt-[20px]'} mb-[8px]`}>
    {children}
  </div>
)

export function WhichControl({ o, value, onChange }: { o: SSOptions; value: Which; onChange: (w: Which) => void }) {
  return (
    <>
      <RailHead first>Steady state</RailHead>
      {o.ending_same ? (
        <p className="font-ui text-[13.5px] leading-[1.5] text-ink-muted">The initial and ending steady states are the same.</p>
      ) : (
        <Switch<Which>
          value={value}
          onChange={onChange}
          options={[
            { value: 'initial', label: 'Initial' },
            { value: 'ending', label: 'Ending' },
            { value: 'both', label: 'Both' },
          ]}
          size="text-[12.5px]"
          pad="px-2 py-1"
          className="flex w-full [&>button]:flex-1 [&>button]:justify-center"
        />
      )}
    </>
  )
}

export function Radios<V extends string>({
  name, value, onChange, options,
}: { name: string; value: V; onChange: (v: V) => void; options: { value: V; label: ReactNode; disabled?: boolean }[] }) {
  return (
    <div className="space-y-[5px]">
      {options.map(op => (
        <label key={op.value}
          className={`flex items-baseline gap-2 font-ui text-[14px] ${op.disabled ? 'text-paper-mute cursor-not-allowed' : 'text-ink cursor-pointer'}`}>
          <input type="radio" name={name} className="accent-oxblood translate-y-[1px]" checked={value === op.value}
            disabled={op.disabled} onChange={() => onChange(op.value)} />
          <span>{op.label}</span>
        </label>
      ))}
    </div>
  )
}

/** A choice among two or three, as one segmented control across the panel. */
export function Seg<V extends string>({ value, onChange, options, disabled }: {
  value: V; onChange: (v: V) => void; options: { value: V; label: string; disabled?: boolean }[]; disabled?: boolean
}) {
  return (
    <div className={`ss-seg ${disabled ? 'off' : ''}`} role="group">
      {options.map(op => (
        <button key={op.value} type="button" aria-pressed={value === op.value} disabled={disabled || op.disabled}
          onClick={() => onChange(op.value)}>{op.label}</button>
      ))}
    </div>
  )
}

export function Check({ checked, onChange, disabled, children }: { checked: boolean; onChange: (v: boolean) => void; disabled?: boolean; children: ReactNode }) {
  return (
    <label className={`flex items-baseline gap-2 mt-[10px] font-ui text-[14px] ${disabled ? 'text-paper-mute cursor-not-allowed' : 'text-ink cursor-pointer'}`}>
      <input type="checkbox" className="accent-oxblood translate-y-[1px]" checked={checked && !disabled} disabled={disabled}
        onChange={e => onChange(e.target.checked)} />
      <span>{children}</span>
    </label>
  )
}

export function Select({ value, onChange, options, disabled }: {
  value: string
  onChange: (v: string) => void
  options: { value: string; label: string; disabled?: boolean }[]
  disabled?: boolean
}) {
  return (
    <select value={value} onChange={e => onChange(e.target.value)} disabled={disabled}
      className="w-full rounded-sm border border-paper-rule bg-paper px-2 py-1.5 font-user text-[14px] text-ink focus:outline-none focus:border-oxblood-border disabled:text-ink-muted">
      {options.map(op => (
        <option key={op.value} value={op.value} disabled={op.disabled}>{op.label}</option>
      ))}
    </select>
  )
}

/** Name — description, as the selects and checkboxes show a name of the model. */
export const named = (o: SSOptions, name: string) => {
  const d = plain(o.descriptions[name] ?? '')
  return d ? `${name} — ${d}` : name
}

export function AcrossControl({ o, value, onChange }: { o: SSOptions; value: string; onChange: (v: string) => void }) {
  const E = o.dimensions.filter(d => d.type === 'endogenous')
  return (
    <>
      <RailHead>Across</RailHead>
      <Select value={value} onChange={onChange} disabled={E.length < 2}
        options={E.map(d => ({ value: d.name, label: `${d.name} — ${plain(d.description) || d.name}` }))} />
    </>
  )
}

export function SplitControl({ o, across, value, onChange }: { o: SSOptions; across: string; value: string; onChange: (v: string) => void }) {
  // Every other dimension of the agent; an agent without a grid splits by its types.
  const dims = o.dimensions.filter(d => d.name !== across && (!o.gridless || d.type === 'exogenous'))
  return (
    <>
      <RailHead>Split by</RailHead>
      <Select value={value} onChange={onChange}
        options={[
          { value: '', label: 'none' },
          ...dims.map(d => ({
            value: d.name,
            label: `${d.name} — ${plain(d.description) || d.name}${d.n > MANY ? ` (${d.n} values)` : ''}`,
          })),
        ]} />
    </>
  )
}

export function RangeControl({ value, onChange, disabled }: { value: 'grid' | 'support'; onChange: (v: 'grid' | 'support') => void; disabled?: boolean }) {
  return (
    <>
      <RailHead>Range</RailHead>
      <Seg<'grid' | 'support'> value={value} onChange={onChange} disabled={disabled}
        options={[
          { value: 'grid', label: 'Full grid' },
          { value: 'support', label: '99.9% support' },
        ]} />
    </>
  )
}

// ── Downloads ───────────────────────────────────────────────────────────────
// By kind (spec §5): a figure as PNG or SVG, with its numbers as CSV; a table
// as CSV or LaTeX.

const svgText = (svg: SVGSVGElement) => {
  const clone = svg.cloneNode(true) as SVGSVGElement
  clone.setAttribute('xmlns', 'http://www.w3.org/2000/svg')
  return new XMLSerializer().serializeToString(clone)
}
export function downloadSvg(svg: SVGSVGElement, filename: string) {
  downloadText(filename, svgText(svg), 'image/svg+xml')
}
/** Several charts as one SVG file, laid out as the PNG is. */
export function downloadSvgOf(svgs: SVGSVGElement[], filename: string) {
  if (svgs.length === 0) return
  if (svgs.length === 1) return downloadSvg(svgs[0], filename)
  const sizes = svgs.map(s => ({ w: s.viewBox.baseVal.width, h: s.viewBox.baseVal.height }))
  const cols = sizes[0].w < 560 ? 2 : 1, GAP = 16
  const cw = Math.max(...sizes.map(s => s.w)), ch = Math.max(...sizes.map(s => s.h))
  const rows = Math.ceil(svgs.length / cols)
  const W = cols * cw + (cols - 1) * GAP, H = rows * ch + (rows - 1) * GAP
  const inner = svgs.map((s, k) => {
    const c = k % cols, r = Math.floor(k / cols)
    const t = svgText(s).replace('<svg ', `<svg x="${c * (cw + GAP)}" y="${r * (ch + GAP)}" `)
    return t
  }).join('')
  downloadText(filename, `<svg xmlns="http://www.w3.org/2000/svg" width="${W}" height="${H}" viewBox="0 0 ${W} ${H}"><rect width="${W}" height="${H}" fill="#fffdf8"/>${inner}</svg>`, 'image/svg+xml')
}
export function downloadPngOf(svgs: SVGSVGElement[], filename: string) {
  if (svgs.length === 0) return
  const sizes = svgs.map(s => ({ w: s.viewBox.baseVal.width, h: s.viewBox.baseVal.height }))
  const cols = svgs.length > 1 && sizes[0].w < 560 ? 2 : 1
  const rows = Math.ceil(svgs.length / cols)
  const cw = Math.max(...sizes.map(s => s.w)), ch = Math.max(...sizes.map(s => s.h))
  const SCALE = 2, GAP = 16
  const canvas = document.createElement('canvas')
  canvas.width = (cols * cw + (cols - 1) * GAP) * SCALE
  canvas.height = (rows * ch + (rows - 1) * GAP) * SCALE
  const ctx = canvas.getContext('2d')
  if (!ctx) return
  ctx.scale(SCALE, SCALE)
  ctx.fillStyle = '#fffdf8'
  ctx.fillRect(0, 0, canvas.width, canvas.height)
  Promise.all(
    svgs.map(
      s =>
        new Promise<HTMLImageElement>((resolve, reject) => {
          const img = new Image()
          img.onload = () => resolve(img)
          img.onerror = reject
          img.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svgText(s))}`
        }),
    ),
  ).then(imgs => {
    imgs.forEach((img, k) => {
      const c = k % cols, r = Math.floor(k / cols)
      ctx.drawImage(img, c * (cw + GAP), r * (ch + GAP), sizes[k].w, sizes[k].h)
    })
    canvas.toBlob(blob => {
      if (!blob) return
      const url = URL.createObjectURL(blob)
      const a = document.createElement('a')
      a.href = url
      a.download = filename
      a.click()
      URL.revokeObjectURL(url)
    })
  })
}
export const csvCell = (v: unknown) => {
  if (v == null) return ''
  const s = typeof v === 'number' ? (isFinite(v) ? String(v) : '') : String(v)
  return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s
}
export const toCsv = (header: string[], rows: unknown[][]) =>
  [header.map(csvCell).join(','), ...rows.map(r => r.map(csvCell).join(','))].join('\n')
const latexEsc = (s: string) => s.replace(/([&%$#_{}])/g, '\\$1').replace(/~/g, '\\textasciitilde{}').replace(/\^/g, '\\textasciicircum{}')
export function toLatex(header: string[], rows: unknown[][], align: string) {
  const cell = (v: unknown) => (typeof v === 'number' ? (isFinite(v) ? String(Number(v.toPrecision(6))) : '') : latexEsc(String(v ?? '')))
  return [
    `\\begin{tabular}{${align}}`,
    '\\hline',
    header.map(cell).join(' & ') + ' \\\\',
    '\\hline',
    ...rows.map(r => r.map(cell).join(' & ') + ' \\\\'),
    '\\hline',
    '\\end{tabular}',
  ].join('\n')
}

/** The id of the solve, for the files of the whole result (ResultsTab provides it). */
export const SessionContext = createContext('')

/** The one place to download from (workspace review 3.2): a quiet menu at the
    foot of the options panel with the files of this view, then the files of
    the whole result; under it, the link to the Figures page. */
export function Downloads({ items }: { items: { label: string; onClick: () => void; disabled?: boolean }[] }) {
  const id = useContext(SessionContext)
  const [open, setOpen] = useState(false)
  const ref = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (!open) return
    const onDown = (e: MouseEvent) => { if (!ref.current?.contains(e.target as Node)) setOpen(false) }
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setOpen(false) }
    document.addEventListener('mousedown', onDown)
    document.addEventListener('keydown', onKey)
    return () => { document.removeEventListener('mousedown', onDown); document.removeEventListener('keydown', onKey) }
  }, [open])
  const all = [
    { format: 'csv', label: 'All results, CSV' },
    { format: 'json', label: 'All results, JSON' },
    { format: 'helixss', label: 'The steady states', title: 'The steady states of this solve, as a file that use: loads where Helix runs on your computer' },
  ]
  return (
    <div className="mt-[22px] pt-[14px] border-t border-paper-rule">
      <div ref={ref} className="relative">
        <button type="button" className="btn-quiet w-full justify-between" aria-haspopup="menu" aria-expanded={open} onClick={() => setOpen(v => !v)}>
          Download
          <svg width="9" height="6" viewBox="0 0 9 6" aria-hidden="true"><path d="M0 0h9L4.5 6z" fill="currentColor" /></svg>
        </button>
        {open && (
          <div role="menu" className="ws-menu ss-dl-menu left-0 right-0 bottom-[calc(100%+6px)]">
            {items.length > 0 && <div className="ss-menu-lab">This view</div>}
            {items.map(it => (
              <button key={it.label} type="button" role="menuitem" disabled={it.disabled} onClick={() => { setOpen(false); it.onClick() }}>{it.label}</button>
            ))}
            <div className="ss-menu-lab">The whole result</div>
            {all.map(f => (
              <a key={f.format} role="menuitem" href={`/api/download/results?id=${id}&format=${f.format}`} title={f.title} onClick={() => setOpen(false)}>{f.label}</a>
            ))}
          </div>
        )}
      </div>
      <a href="/reference/figures" target="_blank" rel="noreferrer"
        className="block mt-[14px] font-ui text-[13.5px] text-oxblood hover:underline whitespace-nowrap">
        About Helix plots →
      </a>
    </div>
  )
}
