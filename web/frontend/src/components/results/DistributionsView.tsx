// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useEffect, useMemo, useRef, useState } from 'react'
import {
  CallLine, NoDistribution, RailControl, RailRadios, RailSelect,
  downloadSvgAsPng, downloadText, niceTicks, gridTicksByGap, fmtTick, fmtTickStep,
} from './ui'
import { useChartHover, nearestIndex, ChartCallout, fmtCallout } from './hover'

// Results · Distributions (canvas 15c): the distribution through time as a
// ridgeline — one ridge per period, light (early) to dark (late), the first
// period picked out in oxblood — or a single period as bars. Controls are
// plot_dist_irfs' own arguments; the call line states what is being made.
// Weighting by a policy needs the policies the nonlinear solve stores; after
// a perturbation solve only probability mass is offered.

interface DimInfo {
  name: string
  type: string
  n: number
}

interface FigureOptions {
  dimensions: DimInfo[]
  y_values: string[]
  ending_same: boolean
  dist_periods: number
  path_y_values: string[]
}

interface DistData {
  x: number[]
  periods: number[]
  profiles: number[][]
  xlabel: string
}

const MASS = '__mass__'
type PeriodsMode = 'stacked' | 'bars'

// ── Ridgeline / bars SVG ─────────────────────────────────────────────────────

const W = 640
const PAD = { l: 56, r: 14, t: 12, b: 38 }

function ridgeColor(i: number, n: number): { fill: string; stroke: string } {
  if (i === 0) return { fill: '#8c2f28', stroke: '#8c2f28' } // t = first, oxblood
  const g = 0.82 - (0.64 * i) / Math.max(1, n - 1)
  const c = Math.round(g * 255)
  return { fill: `rgb(${c},${c},${c})`, stroke: '#3a352e' }
}

function DistChart({ data, mode }: { data: DistData; mode: PeriodsMode }) {
  const svgRef = useRef<SVGSVGElement>(null)
  const xs = data.x
  const xlo = xs[0]
  const xhi = xs[xs.length - 1]

  const n = data.profiles.length
  const maxY = Math.max(...data.profiles.flat(), 1e-12)
  const step = maxY * 0.85
  const H = mode === 'bars' ? 300 : Math.max(260, 120 + 26 * n)
  const px = (v: number) => PAD.l + ((v - xlo) / (xhi - xlo || 1)) * (W - PAD.l - PAD.r)
  // Ridge geometry (shared by the drawing and the hover test): period 1 at
  // the bottom, latest at the top; SVG y runs down, so baseline i sits at
  // H - PAD.b - i*rowStep.
  const totalLogical = (n - 1) * step + maxY
  const scale = (H - PAD.t - PAD.b) / totalLogical
  const baseY = (i: number) => H - PAD.b - i * step * scale
  const barY = (v: number) => PAD.t + (1 - v / maxY) * (H - PAD.t - PAD.b)

  // Hover callout. Bars: the bar under the pointer. Ridgeline: the ridge whose
  // band holds the pointer (topmost drawn wins, as on screen), highlighted.
  const { pt, handlers } = useChartHover(svgRef, W, H)
  const hover = useMemo(() => {
    if (!pt || xs.length === 0 || n === 0) return null
    const k = nearestIndex(xs.map(px), pt.vx)
    if (mode === 'bars') {
      const v = data.profiles[0]?.[k]
      if (v == null) return null
      return { ridge: 0, k, x: px(xs[k]) * pt.sx, v }
    }
    for (let i = n - 1; i >= 0; i--) {
      const b = baseY(i)
      const top = b - data.profiles[i][k] * scale
      if (pt.vy <= b && pt.vy >= top) return { ridge: i, k, x: px(xs[k]) * pt.sx, v: data.profiles[i][k] }
    }
    return null
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pt, data, mode])

  const body =
    mode === 'bars' ? (
      (() => {
        const prof = data.profiles[0] ?? []
        const py = barY
        return (
          <g>
            {prof.map((v, i) => {
              const x0 = i === 0 ? px(xs[0]) : (px(xs[i - 1]) + px(xs[i])) / 2
              const x1 = i === xs.length - 1 ? px(xs[i]) : (px(xs[i]) + px(xs[i + 1])) / 2
              return (
                <rect
                  key={i}
                  x={x0}
                  width={Math.max(0.5, x1 - x0 - 0.5)}
                  y={py(Math.max(v, 0))}
                  height={Math.max(0, py(0) - py(Math.max(v, 0)))}
                  fill="#6b6259"
                  fillOpacity="0.75"
                />
              )
            })}
            {(() => {
              const ts = niceTicks(0, maxY, 4)
              const step = ts.length > 1 ? ts[1] - ts[0] : maxY
              return ts.map(t => (
                <text
                  key={`y${t}`} x={PAD.l - 8} y={py(t) + 3} textAnchor="end" fontSize="10.5"
                  fontFamily="IBM Plex Mono, monospace" fill="#a09484"
                >
                  {fmtTickStep(t, step)}
                </text>
              ))
            })()}
            <text
              x={W - PAD.r}
              y={PAD.t + 10}
              textAnchor="end"
              fontSize="11"
              fontFamily="IBM Plex Mono, monospace"
              fill="#a09484"
            >
              t = {data.periods[0]}
            </text>
          </g>
        )
      })()
    ) : (
      (() => {
        return (
          <g>
            {data.profiles.map((prof, i) => {
              const { fill, stroke } = ridgeColor(i, n)
              const b = baseY(i)
              const top = prof
                .map((v, k) => `${k === 0 ? 'M' : 'L'}${px(xs[k]).toFixed(1)},${(b - v * scale).toFixed(1)}`)
                .join('')
              const area = `${top}L${px(xs[xs.length - 1]).toFixed(1)},${b.toFixed(1)}L${px(xs[0]).toFixed(1)},${b.toFixed(1)}Z`
              return (
                <g key={i}>
                  <path d={area} fill={fill} fillOpacity={hover?.ridge === i ? 0.85 : i === 0 ? 0.5 : 0.6} />
                  <path d={top} fill="none" stroke={stroke} strokeWidth={hover?.ridge === i ? 2 : i === 0 ? 1.4 : 1} />
                  <text
                    x={PAD.l - 8}
                    y={b + 3}
                    textAnchor="end"
                    fontSize="10.5"
                    fontFamily="IBM Plex Mono, monospace"
                    fill={i === 0 ? '#8c2f28' : '#a09484'}
                  >
                    t = {data.periods[i]}
                  </text>
                </g>
              )
            })}
          </g>
        )
      })()
    )

  return (
    <div>
      <div className="relative" {...handlers}>
      <svg ref={svgRef} viewBox={`0 0 ${W} ${H}`} className="w-full h-auto block">
        <line x1={PAD.l} x2={W - PAD.r} y1={H - PAD.b} y2={H - PAD.b} stroke="#e3dccd" strokeWidth="1" />
        {/* x-axis: actual grid values, picked by pixel gap (non-linear grids
            are dense near zero — even-index ticks would overlap there) */}
        {gridTicksByGap(xs, px).map(v => (
          <g key={`x${v}`}>
            <line x1={px(v)} x2={px(v)} y1={H - PAD.b} y2={H - PAD.b + 4} stroke="#e3dccd" strokeWidth="1" />
            <text
              x={px(v)} y={H - PAD.b + 14} textAnchor="middle" fontSize="10.5"
              fontFamily="IBM Plex Mono, monospace" fill="#a09484"
            >
              {fmtTick(v)}
            </text>
          </g>
        ))}
        <text
          x={(PAD.l + W - PAD.r) / 2}
          y={H - 4}
          textAnchor="middle"
          fontSize="11"
          fontFamily="IBM Plex Mono, monospace"
          fill="#a09484"
        >
          {data.xlabel}
        </text>
        {body}
      </svg>
      {pt && hover && (
        <ChartCallout
          x={hover.x}
          y={pt.cy}
          cw={pt.cw}
          top={mode === 'bars' ? PAD.t * pt.sy : (baseY(hover.ridge) - data.profiles[hover.ridge][hover.k] * scale) * pt.sy}
          bottom={mode === 'bars' ? (H - PAD.b) * pt.sy : baseY(hover.ridge) * pt.sy}
        >
          <div className="text-paper-mute">t = {data.periods[hover.ridge]}</div>
          <div>{data.xlabel} = {fmtTick(xs[hover.k])}</div>
          <div>mass {fmtCallout(hover.v)}</div>
        </ChartCallout>
      )}
      </div>
      <div className="flex justify-end gap-3 mt-1">
        <button
          onClick={() => svgRef.current && downloadSvgAsPng(svgRef.current, 'distribution.png', W, H)}
          className="font-plexmono text-[12px] text-oxblood hover:underline"
        >
          PNG
        </button>
        <button
          onClick={() => {
            const header = ['x', ...data.periods.map(t => `t=${t}`)].join(',')
            const rows = data.x.map((x, i) => [x, ...data.profiles.map(p => p[i])].join(','))
            downloadText('distribution.csv', [header, ...rows].join('\n'), 'text/csv')
          }}
          className="font-plexmono text-[12px] text-oxblood hover:underline"
        >
          CSV
        </button>
      </div>
    </div>
  )
}

// ── The view ─────────────────────────────────────────────────────────────────

export default function DistributionsView({
  sessionId,
}: {
  sessionId: string
}) {
  const [options, setOptions] = useState<FigureOptions | null>(null)
  const [optionsError, setOptionsError] = useState<string | null>(null)

  const [dimension, setDimension] = useState('')
  const [yValue, setYValue] = useState(MASS)
  const [mode, setMode] = useState<PeriodsMode>('stacked')
  const [from, setFrom] = useState(1)
  const [to, setTo] = useState(0) // 0 = whole path until options arrive
  const [every, setEvery] = useState(0) // 0 = the 25-spread default

  const [data, setData] = useState<DistData | null>(null)
  const [figError, setFigError] = useState<string | null>(null)

  useEffect(() => {
    let dead = false
    fetch(`/api/figure/options?id=${sessionId}`)
      .then(async r => {
        if (!r.ok) throw new Error((await r.json()).error ?? `HTTP ${r.status}`)
        return r.json()
      })
      .then((o: FigureOptions) => {
        if (dead) return
        setOptions(o)
        if (o.dimensions.length > 0) setDimension(prev => prev || o.dimensions[0].name)
        setTo(prev => (prev === 0 ? o.dist_periods : prev))
      })
      .catch(e => !dead && setOptionsError(String(e.message ?? e)))
    return () => {
      dead = true
    }
  }, [sessionId])

  useEffect(() => {
    if (!dimension || to === 0) return
    let dead = false
    setFigError(null)
    const q = new URLSearchParams({ id: sessionId, dimension })
    if (yValue !== MASS) q.set('y_value', yValue)
    if (mode === 'bars') {
      q.set('from', String(from))
      q.set('to', String(from))
    } else {
      q.set('from', String(from))
      q.set('to', String(to))
      if (every > 0) q.set('every', String(every))
    }
    fetch(`/api/figure/dist_irfs?${q}`)
      .then(async r => {
        if (!r.ok) throw new Error((await r.json()).error ?? `HTTP ${r.status}`)
        return r.json()
      })
      .then((d: DistData) => !dead && setData(d))
      .catch(e => !dead && setFigError(String(e.message ?? e)))
    return () => {
      dead = true
    }
  }, [sessionId, dimension, yValue, mode, from, to, every])

  const call = useMemo(() => {
    const args = [`dimension=:${dimension || '?'}`]
    if (yValue !== MASS) args.push(`y_value=:${yValue}`)
    if (mode === 'bars') args.push(`periods=${from}`)
    else if (every > 0) args.push(`periods=${from}:${every}:${to}`)
    return `plot_dist_irfs(solved; ${args.join(', ')})`
  }, [dimension, yValue, mode, from, to, every])

  const title = useMemo(() => {
    const what = yValue === MASS ? 'Distribution' : `${yValue}, weighted by the distribution,`
    if (mode === 'bars') return `${what} over ${dimension}, period ${from}`
    const nShown = data?.periods.length
    return `${what} over ${dimension}${nShown ? `, ${nShown} periods` : ''}`
  }, [yValue, dimension, mode, from, data])

  const dimOptions = options?.dimensions ?? []
  const noDist = options !== null && dimOptions.length === 0
  const pathY = options?.path_y_values ?? []
  const maxT = options?.dist_periods ?? 0

  return (
    <div className="grid md:grid-cols-[230px,1fr] gap-8">
      <aside>
        <div className="font-plexmono text-[12px] uppercase tracking-[0.08em] text-oxblood mb-2">
          Figure
        </div>
        <RailSelect
          value="dist"
          onChange={() => undefined}
          options={[{ value: 'dist', label: 'Distribution through time' }]}
        />
        {options && !noDist && (
          <>
            <RailControl
              label="Across"
              kwarg="dimension"
              note="The x-axis uses the grid of this dimension, so a grid with many points near zero is drawn with many points near zero."
            >
              <RailSelect
                value={dimension}
                onChange={setDimension}
                options={dimOptions.map(d => ({ value: d.name, label: d.name }))}
              />
            </RailControl>
            <RailControl
              label="Showing"
              kwarg="y_value"
              note={
                pathY.length === 0
                  ? 'Weighting by a policy needs the policies that the nonlinear solve stores. After a perturbation solve, only probability mass is available.'
                  : undefined
              }
            >
              <RailSelect
                value={yValue}
                onChange={setYValue}
                options={[
                  { value: MASS, label: 'probability mass' },
                  ...pathY.map(v => ({ value: v, label: `${v}, weighted` })),
                ]}
              />
            </RailControl>
            <RailControl label="Periods" kwarg="periods">
              <RailRadios<PeriodsMode>
                value={mode}
                onChange={setMode}
                options={[
                  { value: 'stacked', label: 'several, stacked' },
                  { value: 'bars', label: 'one period, as bars' },
                ]}
              />
              <div className="flex items-center gap-1.5 mt-2 font-spectral text-[14px] text-ink/80">
                <input
                  type="number"
                  value={from}
                  min={1}
                  max={maxT}
                  onChange={e => setFrom(Math.max(1, Math.min(Number(e.target.value), maxT)))}
                  className="w-12 rounded-sm border border-paper-rule bg-paper px-1 py-0.5 font-plexmono text-[12.5px] text-center"
                />
                {mode === 'stacked' && (
                  <>
                    –
                    <input
                      type="number"
                      value={to}
                      min={from}
                      max={maxT}
                      onChange={e => setTo(Math.max(from, Math.min(Number(e.target.value), maxT)))}
                      className="w-12 rounded-sm border border-paper-rule bg-paper px-1 py-0.5 font-plexmono text-[12.5px] text-center"
                    />
                    <span className="font-plexmono text-[11.5px] text-paper-mute">every</span>
                    <input
                      type="number"
                      value={every}
                      min={0}
                      max={maxT}
                      onChange={e => setEvery(Math.max(0, Number(e.target.value)))}
                      className="w-12 rounded-sm border border-paper-rule bg-paper px-1 py-0.5 font-plexmono text-[12.5px] text-center"
                    />
                  </>
                )}
              </div>
              {mode === 'stacked' && (
                <p className="font-spectral text-[13px] leading-[1.45] text-paper-mute mt-1">
                  Left alone (every = 0), Helix draws up to 25 spread across the range.
                </p>
              )}
            </RailControl>
          </>
        )}
      </aside>

      <section className="min-w-0">
        {optionsError && (
          <p className="font-spectral text-[14.5px] text-oxblood py-3">{optionsError}</p>
        )}
        {noDist ? (
          <NoDistribution>The Paths view draws every variable.</NoDistribution>
        ) : (
          <>
            <div className="font-spectral text-[17px] text-ink mb-3">{title}</div>
            {figError ? (
              <p className="font-plexmono text-[13px] text-oxblood py-3 whitespace-pre-wrap">{figError}</p>
            ) : data ? (
              <DistChart data={data} mode={mode} />
            ) : (
              <p className="font-spectral text-[14.5px] italic text-paper-mute py-3">loading…</p>
            )}
            <CallLine call={call} />
          </>
        )}
      </section>
    </div>
  )
}
