// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import type { ResultVariable } from '../../types/model'
import { VIEW_GRID, VIEW_PANEL, downloadText, downloadSvgAsPng, niceTicks } from './ui'
import { fmtCallout } from './hover'
import { Chart, Downloads, SERIES, Seg, VarName, fmtStep, plain, snap, typeCopy, typeCopyDescription, type SSOptions, type TypeCopy } from './ss'

// Results · paths (canvas 14a — 13d's small multiples under the Results tab).
// Layout (Vasudeva, 2026-11-06): the panels at the left, two per row (one
// when the column is too narrow for two readable titles); the options in a
// panel at the right — "Add variables" (a menu with its own search and a
// scrolling list, AGGREGATES / DISTRIBUTIONAL AGGREGATES, select all · none),
// the period range, % deviation / level, Download all as PNG. No peak/trough
// caption and no note under the panels (Vasudeva, 2026-11-06). The browser
// draws from the solved vectors (design rule: page controls are moot when
// the client holds the data).

type Mode = 'dev' | 'level'

interface Series {
  name: string
  /** A copy of a variable, one per type of an agent without a grid (c__S). */
  copy: TypeCopy | null
  description: string
  values: number[]      // what is plotted, already in the chosen mode
  unit: '%' | 'pp' | '' // '' in level mode
  baseline: number      // the steady state
}

// Units (S3, accepted 2026-11-22): percentage points for a variable whose
// steady state is 0 or that the model file writes as 1 + x (a rate); percent
// deviation otherwise. The site used to guess from |steady state| < 0.05.
// "Zero" is zero to the accuracy of the steady-state search (its tolerance).
const isRate = (name: string, baseline: number, onePlus: string[], zeroTol: number) =>
  Math.abs(baseline) < Math.max(1e-12, zeroTol) || onePlus.includes(name)

// The options panel: a heading per group, and the period boxes.
const RAIL_HEAD = 'font-ui text-[13.5px] font-medium text-ink-label mb-2'
const NUM = 'w-16 rounded-sm border border-paper-rule bg-paper px-1.5 py-0.5 font-plexmono text-[13px] text-center'

/** What the reader sees for a variable: a copy of a variable of an agent
    without a grid (TANK's c__S) is drawn as its base name with the type label
    as a subscript, and described as the variable, then its type. */
function shownAs(v: ResultVariable, o: SSOptions | null): { copy: TypeCopy | null; description: string } {
  const d = o?.descriptions[v.name] ?? v.description
  const copy = typeCopy(v.name, d) ?? typeCopy(v.name, v.description)
  return { copy, description: copy ? typeCopyDescription(copy, o) : d }
}

function toSeries(
  name: string,
  copy: TypeCopy | null,
  description: string,
  raw: number[],
  mode: Mode,
  baseline: number,
  onePlus: string[],
  zeroTol: number,
): Series {
  if (mode === 'level') return { name, copy, description, values: raw, unit: '', baseline }
  const rate = isRate(name, baseline, onePlus, zeroTol)
  // Divide by |baseline| so a negative steady state keeps the deviation's sign.
  const values = rate
    ? raw.map(y => (y - baseline) * 100)
    : raw.map(y => ((y - baseline) / Math.abs(baseline)) * 100)
  return { name, copy, description, values, unit: rate ? 'pp' : '%', baseline }
}

// The variables shown at first (S2, accepted 2026-11-22): the exogenous
// variables that move in this experiment, then the others in the order of the
// model file; not the envelope variables or an agent's own variables, not a
// variable that does not move, not one with exactly the path of one already
// shown; at most six.
function defaultPaths(
  variables: ResultVariable[], sequences: Record<string, number[]>, ssValues: Record<string, number>, o: SSOptions | null,
): string[] {
  const names = variables.map(v => v.name)
  const order = o ? [...o.order.filter(n => names.includes(n)), ...names.filter(n => !o.order.includes(n))] : names
  const role = o?.role ?? {}
  const cand = [...order.filter(n => role[n] === 'exogenous'), ...order.filter(n => role[n] !== 'exogenous')]
  const moves = (n: string) => {
    const y = sequences[n], b = ssValues[n] ?? y?.[0] ?? 0
    return !!y && y.some(v => Math.abs(v - b) > 1e-9 * Math.max(1, Math.abs(b)))
  }
  const out: string[] = []
  for (const n of cand) {
    if (out.length >= 6) break
    if (!sequences[n] || role[n] === 'envelope' || role[n] === 'agent' || !moves(n)) continue
    const y = sequences[n]
    if (out.some(k => sequences[k].every((v, i) => Math.abs(v - y[i]) <= 1e-10 * Math.max(1, Math.abs(v))))) continue
    out.push(n)
  }
  return out.length ? out : names.slice(0, 4)
}

// ── One panel ────────────────────────────────────────────────────────────────


// The line under a panel's title: what its numbers are (S3; level mode, v3).
const unitLine = (s: Series) =>
  s.unit === '' ? `level · steady state ${fmtCallout(s.baseline, 5)}` :
  s.unit === 'pp' ? 'percentage points from the steady state' : '% deviation from the steady state'

// A panel: the shared chart (ss.tsx), drawn at the width it is shown at so
// that its text is 12 px on screen (S4).
function Panel({
  s, mode, from, small, register, onRemove,
}: {
  s: Series
  mode: Mode
  from: number
  /** Three panels a row: a lower chart. */
  small: boolean
  register: (name: string, el: SVGSVGElement | null) => void
  onRemove: () => void
}) {
  const svgRef = useRef<SVGSVGElement | null>(null)
  const onSvg = useCallback((el: SVGSVGElement | null) => {
    svgRef.current = el
    register(s.name, el)
  }, [s.name, register])
  useEffect(() => () => register(s.name, null), [s.name, register])

  // What the panel draws: every value below NEAR_ZERO as 0, so that what is
  // left of the solver's tolerance is not scaled up into a line that moves.
  // The CSV keeps the values as they are.
  const shown = useMemo(() => s.values.map(snap), [s.values])
  const { lo, hi, base } = useMemo(() => {
    const base = mode === 'dev' ? 0 : snap(s.baseline)
    let lo = Math.min(base, ...shown)
    let hi = Math.max(base, ...shown)
    if (!(hi - lo > 1e-12 * Math.max(1, Math.abs(hi)))) {
      lo -= Math.max(1e-6, Math.abs(lo) * 0.01)
      hi += Math.max(1e-6, Math.abs(hi) * 0.01)
    }
    const margin = (hi - lo) * 0.08
    return { lo: lo - margin, hi: hi + margin, base }
  }, [shown, s.baseline, mode])

  const fmtHover = (v: number) =>
    mode === 'dev'
      ? `${v >= 0 ? '+' : '−'}${Math.abs(v).toFixed(Math.abs(v) >= 10 ? 1 : 2)}${s.unit === 'pp' ? ' pp' : '%'}`
      : fmtCallout(v)
  const last = from + Math.max(s.values.length - 1, 1)
  // The first period shown always has a tick with its number, so that the
  // response on impact stands on a labelled line (workspace review 3.3). A
  // round tick too near it is left out.
  const round = niceTicks(from, last, small ? 4 : 5).map(t => Math.round(t)).filter((t, i, arr) => t > from && t <= last && arr.indexOf(t) === i)
  const xticks = [from, ...round.filter(t => t - from >= (last - from) * 0.09)]

  const downloadCsv = () => {
    const header = `period,${s.name}${s.unit === 'pp' ? ' (percentage points from the steady state)' : s.unit ? ' (% deviation from the steady state)' : ''}`
    const rows = s.values.map((v, i) => `${from + i},${v}`)
    downloadText(`${s.name}.csv`, [header, ...rows].join('\n'), 'text/csv')
  }
  const downloadPng = () => {
    const el = svgRef.current
    if (el) downloadSvgAsPng(el, `${s.name}.png`, el.viewBox.baseVal.width, el.viewBox.baseVal.height)
  }

  return (
    <div className={`group relative rounded border border-paper-rule bg-paper ${small ? 'px-3' : 'px-4'} pt-3 pb-2 min-w-0`}>
      <div className="mb-1">
        <div className={`font-user text-[16px] text-ink truncate ${small ? '' : 'pr-[90px]'}`}
             title={s.description ? plain(s.description) : undefined}>
          <VarName name={s.name} copy={s.copy} />
          {s.description && <span className="text-ink-muted"> — {plain(s.description)}</span>}
        </div>
        <div className="font-plexmono text-[12px] text-ink-label mt-[2px]">{unitLine(s)}</div>
      </div>
      <Chart H={small ? 176 : 210} padL={mode === 'level' ? 64 : 52} xlim={[from, last]} ylim={[lo, hi]} xticks={xticks}
        xlabel="periods" yfmt={(t, step) => fmtStep(t, step)} onSvg={onSvg}
        refs={[{ a: [from, base], b: [last, base] }]}
        series={[{ pts: shown.map((v, i) => [from + i, v] as [number, number]), col: SERIES[0], w: 1.6 }]}
        hover={x => {
          const i = Math.max(0, Math.min(s.values.length - 1, Math.round(x) - from))
          return { x: from + i, body: <>t = {from + i} · {fmtHover(shown[i])}</> }
        }} />
      <div className="absolute top-2 right-3 hidden group-hover:flex gap-2 bg-paper/90 rounded px-1">
        <button onClick={downloadPng} className="font-plexmono text-[11.5px] text-oxblood hover:underline">
          PNG
        </button>
        <button onClick={downloadCsv} className="font-plexmono text-[11.5px] text-oxblood hover:underline">
          CSV
        </button>
        <button onClick={onRemove} title="Remove this panel" aria-label={`Remove ${s.name}`}
          className="ml-1 text-paper-cross hover:text-status-blocks text-[15px] leading-none">
          ×
        </button>
      </div>
    </div>
  )
}

// ── Add variables: a menu with a search and a scrolling list ─────────────────

// Styled as the agent's "Add to this agent" menu (build/HetBlockSection.tsx
// AddMenu). Each row ticks or unticks a variable; the menu stays open, so
// several can be chosen in one go. Escape or a click outside closes it.
function VariablePicker({
  groups, selected, onToggle, onAll, onNone, options,
}: {
  groups: { label: string; vars: ResultVariable[] }[]
  options: SSOptions | null
  selected: Set<string>
  onToggle: (name: string) => void
  onAll: () => void
  onNone: () => void
}) {
  const [open, setOpen] = useState(false)
  const [q, setQ] = useState('')
  const ref = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (!open) return
    const onDown = (e: MouseEvent) => { if (!ref.current?.contains(e.target as Node)) setOpen(false) }
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setOpen(false) }
    document.addEventListener('mousedown', onDown)
    document.addEventListener('keydown', onKey)
    return () => { document.removeEventListener('mousedown', onDown); document.removeEventListener('keydown', onKey) }
  }, [open])
  const query = q.trim().toLowerCase()
  const match = (v: ResultVariable) => {
    if (!query) return true
    const { copy, description } = shownAs(v, options)
    return [v.name, copy ? `${copy.base} ${copy.label}` : '', description].some(t => t.toLowerCase().includes(query))
  }
  const shown = groups.map(g => ({ ...g, vars: g.vars.filter(match) })).filter(g => g.vars.length > 0)
  return (
    <div ref={ref} className="relative">
      <button type="button" onClick={() => setOpen(o => !o)} aria-haspopup="menu" aria-expanded={open}
        className="font-plexmono text-[13.5px] text-oxblood underline underline-offset-[5px] decoration-oxblood-underline whitespace-nowrap">
        + Add variables <span aria-hidden="true">▾</span>
      </button>
      {open && (
        <div role="menu" className="absolute right-0 top-full mt-[6px] z-20 w-[340px] max-w-[calc(100vw-32px)] bg-paper border border-paper-rule rounded-wp shadow-sm">
          <div className="p-[8px] border-b border-paper-rule">
            <input autoFocus value={q} onChange={e => setQ(e.target.value)} placeholder="Search variables"
              className="field-ui w-full" />
          </div>
          <div className="max-h-[320px] overflow-y-auto py-[4px]">
            {shown.length === 0 && (
              <div className="px-[14px] py-[7px] font-ui text-[14.5px] text-paper-mute">No variable matches.</div>
            )}
            {shown.map(g => (
              <div key={g.label}>
                <div className="px-[14px] pt-[8px] pb-[2px] font-plexmono text-[11px] uppercase tracking-[0.1em] text-paper-mute">{g.label}</div>
                {g.vars.map(v => {
                  const on = selected.has(v.name)
                  const { copy, description } = shownAs(v, options)
                  return (
                    <button key={v.name} type="button" role="menuitemcheckbox" aria-checked={on}
                      onClick={() => onToggle(v.name)}
                      className="w-full flex items-baseline gap-[10px] text-left px-[14px] py-[6px] text-ink hover:bg-paper-2 hover:text-oxblood">
                      <input type="checkbox" checked={on} readOnly tabIndex={-1} className="accent-oxblood translate-y-[1px] pointer-events-none" />
                      <span className="min-w-0 font-spectral text-[15px] leading-snug">
                        <VarName name={v.name} copy={copy} />
                        {description && <span className="text-ink-muted"> — {description}</span>}
                      </span>
                    </button>
                  )
                })}
              </div>
            ))}
          </div>
          <div className="px-[14px] py-[7px] border-t border-paper-rule font-plexmono text-[12.5px]">
            <button type="button" onClick={onAll} className="text-oxblood hover:underline">Select all</button>
            <span className="text-paper-mute"> · </span>
            <button type="button" onClick={onNone} className="text-oxblood hover:underline">none</button>
          </div>
        </div>
      )}
    </div>
  )
}

// ── The view ─────────────────────────────────────────────────────────────────

export default function PathsView({
  sequences,
  variables,
  ssValues,
  options,
  method,
}: {
  sequences: Record<string, number[]>
  variables: ResultVariable[]
  ssValues: Record<string, number>
  options: SSOptions | null
  method?: string
}) {
  const T = useMemo(() => {
    const first = Object.values(sequences)[0]
    return first ? first.length : 0
  }, [sequences])

  const isCopy = (v: ResultVariable) => shownAs(v, options).copy !== null
  const aggregates = variables.filter(v => !v.distributional && !isCopy(v))
  const distributional = variables.filter(v => v.distributional && !isCopy(v))
  const copies = variables.filter(isCopy)

  const [selected, setSelected] = useState<Set<string>>(() => new Set(defaultPaths(variables, sequences, ssValues, options)))
  // The model's record arrives with the figure options: pick the first
  // variables again then, unless the reader has already changed them.
  const touched = useRef(false)
  useEffect(() => {
    if (options && !touched.current) setSelected(new Set(defaultPaths(variables, sequences, ssValues, options)))
  }, [options, variables, sequences, ssValues])
  const [from, setFrom] = useState(1)
  const [to, setTo] = useState(Math.min(50, T))
  const [mode, setMode] = useState<Mode>('dev')
  // Panels per row: two, or one when the panels' column is too narrow for two
  // readable titles (a tutorial's pane, a small window). No chooser
  // (Vasudeva, 2026-11-06).
  const panelsRef = useRef<HTMLElement>(null)
  // Three a row when the column is wide enough (workspace review 3.3).
  const [colW, setColW] = useState(900)
  useEffect(() => {
    const el = panelsRef.current
    if (!el) return
    const ro = new ResizeObserver(([e]) => setColW(e.contentRect.width))
    ro.observe(el)
    return () => ro.disconnect()
  }, [])
  const perRow = colW < 680 ? 1 : colW < 790 ? 2 : 3

  const clampFrom = (v: number) => Math.max(1, Math.min(v, to))
  const clampTo = (v: number) => Math.max(from, Math.min(v, T))

  const toggle = (name: string) => {
    touched.current = true
    setSelected(prev => {
      const next = new Set(prev)
      if (next.has(name)) next.delete(name)
      else next.add(name)
      return next
    })
  }

  const plotted: Series[] = useMemo(
    () =>
      [...variables]
        .sort((a, b) => {
          // The exogenous variables first, then the order of the model file (S2).
          const ord = options?.order ?? [], role = options?.role ?? {}
          const rank = (n: string) => (role[n] === 'exogenous' ? 0 : 1e6) + (ord.indexOf(n) < 0 ? 1e5 : ord.indexOf(n))
          return rank(a.name) - rank(b.name)
        })
        .filter(v => selected.has(v.name))
        .map(v => {
          const raw = (sequences[v.name] ?? []).slice(from - 1, to)
          const baseline = ssValues[v.name] ?? sequences[v.name]?.[0] ?? 0
          const { copy, description } = shownAs(v, options ?? null)
          return toSeries(v.name, copy, description, raw, mode, baseline, options?.one_plus ?? [], options?.zero_tol ?? 1e-12)
        }),
    [variables, selected, sequences, ssValues, from, to, mode, options],
  )

  const gridCols = perRow === 1 ? 'grid-cols-1' : perRow === 2 ? 'paths-two' : 'paths-two paths-three'

  // "Download all as PNG" (13d): every plotted panel composited into one
  // raster, laid out as on screen (perRow columns), each with its name drawn
  // above it — the panel titles live in HTML, not the SVG.
  const svgs = useRef(new Map<string, SVGSVGElement>())
  const register = useCallback((name: string, el: SVGSVGElement | null) => {
    if (el) svgs.current.set(name, el)
    else svgs.current.delete(name)
  }, [])
  const downloadAllPng = async () => {
    const series = plotted.filter(s => svgs.current.has(s.name))
    if (series.length === 0) return
    // Each chart is drawn at the width it is shown at: the largest sets the cell.
    const boxes = series.map(x => svgs.current.get(x.name)!.viewBox.baseVal)
    const W = Math.max(...boxes.map(b => b.width)), H = Math.max(...boxes.map(b => b.height))
    const cols = Math.min(perRow, series.length)
    const rows = Math.ceil(series.length / cols)
    const SCALE = 2, TITLE = 26, GAP = 18
    const canvas = document.createElement('canvas')
    canvas.width = (cols * W + (cols + 1) * GAP) * SCALE
    canvas.height = (rows * (H + TITLE) + (rows + 1) * GAP) * SCALE
    const ctx = canvas.getContext('2d')
    if (!ctx) return
    ctx.scale(SCALE, SCALE)
    ctx.fillStyle = '#fffdf8'
    ctx.fillRect(0, 0, canvas.width, canvas.height)
    const load = (svg: SVGSVGElement) =>
      new Promise<HTMLImageElement>((resolve, reject) => {
        const img = new Image()
        img.onload = () => resolve(img)
        img.onerror = reject
        img.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(new XMLSerializer().serializeToString(svg))}`
      })
    const imgs = await Promise.all(series.map(s => load(svgs.current.get(s.name)!)))
    imgs.forEach((img, k) => {
      const s = series[k]
      const c = k % cols, r = Math.floor(k / cols)
      const x = GAP + c * (W + GAP)
      const y = GAP + r * (H + TITLE + GAP)
      ctx.fillStyle = '#1f1b17'
      ctx.font = '15px Spectral, Georgia, serif'
      // A copy's type label is drawn as a subscript, as on the page.
      let tx = x + 4
      const base = s.copy ? s.copy.base : s.name
      ctx.fillText(base, tx, y + 17); tx += ctx.measureText(base).width
      if (s.copy) {
        ctx.font = '11px Spectral, Georgia, serif'
        ctx.fillText(s.copy.label, tx, y + 21); tx += ctx.measureText(s.copy.label).width
        ctx.font = '15px Spectral, Georgia, serif'
      }
      if (s.description) ctx.fillText(` — ${s.description}`, tx, y + 17)
      ctx.drawImage(img, x, y + TITLE, W, H)
    })
    canvas.toBlob(blob => {
      if (!blob) return
      const url = URL.createObjectURL(blob)
      const a = document.createElement('a')
      a.href = url
      a.download = `paths_${mode === 'dev' ? 'deviation' : 'level'}.png`
      a.click()
      URL.revokeObjectURL(url)
    })
  }

  return (
    <div className={VIEW_GRID}>
      {/* Panels */}
      <section ref={panelsRef} className="min-w-0">
        {(() => {
          const shocks = variables.filter(v => options?.role[v.name] === 'exogenous' && selected.has(v.name))
          return (
            <div className="font-plexmono text-[12.5px] text-ink-label mb-[14px]">
              {(method ?? 'perfect_foresight').replace(/_/g, ' ')} · {T} periods
              {shocks.length > 0 && (
                <> · shock to {shocks.map((v, i) => (
                  <span key={v.name}>{i ? ', ' : ''}<span className="font-user text-[13.5px]"><VarName name={v.name} /></span> <span className="font-user text-[13.5px] text-ink-muted">({plain(options?.descriptions[v.name] ?? v.description)})</span></span>
                ))}</>
              )}
            </div>
          )
        })()}
        {plotted.length === 0 ? (
          <p className="font-spectral text-[15px] italic text-paper-mute py-6">
            No variables are selected. Choose some with Add variables, on the right.
          </p>
        ) : (
          <div className={`grid grid-cols-1 ${gridCols} gap-4`}>
            {plotted.map(s => (
              <Panel key={s.name} s={s} mode={mode} from={from} small={perRow === 3} register={register} onRemove={() => toggle(s.name)} />
            ))}
          </div>
        )}
      </section>

      {/* Options */}
      <aside className={`space-y-5 ${VIEW_PANEL}`}>

        <div>
          <div className={RAIL_HEAD}>Variables</div>
          <VariablePicker
            groups={[
              { label: 'Aggregates', vars: aggregates },
              { label: 'Distributional aggregates', vars: distributional },
              { label: 'Variables of each type of agent', vars: copies },
            ]}
            options={options}
            selected={selected}
            onToggle={toggle}
            onAll={() => { touched.current = true; setSelected(new Set(variables.map(v => v.name))) }}
            onNone={() => { touched.current = true; setSelected(new Set()) }}
          />
        </div>

        <div>
          <div className={RAIL_HEAD}>Periods</div>
          <div className="flex items-center gap-2">
            <input type="number" value={from} min={1} max={to}
              onChange={e => setFrom(clampFrom(Number(e.target.value)))} className={NUM} />
            <span className="text-paper-mute">–</span>
            <input type="number" value={to} min={from} max={T}
              onChange={e => setTo(clampTo(Number(e.target.value)))} className={NUM} />
            <span className="font-plexmono text-[12.5px] text-ink-muted">of {T}</span>
          </div>
        </div>

        <div>
          <div className={RAIL_HEAD}>Show as</div>
          <Seg<Mode> value={mode} onChange={setMode}
            options={[
              { value: 'dev', label: 'Deviation' },
              { value: 'level', label: 'Level' },
            ]} />
        </div>

        <Downloads items={[
          { label: 'Every panel, as one PNG', onClick: downloadAllPng, disabled: plotted.length === 0 },
        ]} />
      </aside>
    </div>
  )
}
