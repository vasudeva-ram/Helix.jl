// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// Results · Steady state · Distribution (spec §4.4): how a share of something
// is spread over one dimension of the agent's state — the agents (the
// default), or the total of a policy. Histogram, cumulative, or the mass at
// each grid point; the mass at the lower bound printed under the figure, never
// marked in it. The data are ss_distribution's.

import { useRef, useState } from 'react'
import { CallLine, VIEW_GRID, VIEW_PANEL, downloadText } from './ui'
import {
  AcrossControl, BAR, BandKey, Chart, Check, Downloads, Failure, FigHead, GroupKey, KeyBox, KeyItem, KeyLine,
  Legend, MANY, Missing, OVER, RailHead, Radios, RangeControl, SERIES, Seg, SplitControl, Strip, Waiting, WhichControl,
  apiUrl, downloadPngOf, downloadSvgOf, fmtTick, lowerFirst, nearest, nearestGroup, pct, pctTick, plain, ramp,
  share, ssArg, styleOf, toCsv, useJson, whichList, whichWords, type SSChoices, type SSName, type SSOptions,
  type Series, type Stems,
} from './ss'

interface DistResult {
  steady_state: SSName
  x: number[]
  curves: (number | null)[][]
  split_values: number[] | null
  split_labels: string[] | null
  gridless: boolean
}
type ShowAs = 'hist' | 'cum' | 'grid'

/** An agent without a grid has one point for each type. Points at the same
    value are one point of the axis, with their masses added: the two household
    types of the TANK model both hold b = 0, and all of the households are
    there (2026-12-16). */
function mergeSameX(rs: DistResult[] | undefined): DistResult[] | undefined {
  return rs?.map(r => {
    if (!r.gridless) return r
    const ux = [...new Set(r.x)].sort((a, b) => a - b)
    if (ux.length === r.x.length) return r
    const at = new Map(ux.map((v, i) => [v, i]))
    const curves = r.curves.map(c => {
      const y: (number | null)[] = new Array(ux.length).fill(null)
      c.forEach((v, i) => { if (v != null) { const k = at.get(r.x[i])!; y[k] = (y[k] ?? 0) + v } })
      return y
    })
    return { ...r, x: ux, curves }
  })
}

interface Curve {
  y: number[]
  w: SSName
  j: number
  n: number
  tot: number
  col: string
}

// Mass at grid points as shares in even bins: each grid point's mass is spread
// evenly over its cell (half-way to its neighbours). With the lower bound
// separated, the lowest grid point is kept out of the bins.
function binned(xs: number[], y: number[], iEnd: number, nb: number, sep: boolean) {
  const tot = y.reduce((a, v) => a + (v || 0), 0) || 1
  const x0 = xs[0], x1 = xs[iEnd], wd = (x1 - x0) / nb
  const v = new Array(nb).fill(0)
  for (let i = sep ? 1 : 0; i <= iEnd; i++) {
    const lo = i === 0 ? xs[0] : (xs[i - 1] + xs[i]) / 2
    const hi = i === xs.length - 1 ? xs[i] : Math.min(x1, (xs[i] + xs[i + 1]) / 2)
    const m = y[i] || 0
    if (hi <= lo) { v[Math.min(nb - 1, Math.max(0, Math.floor((xs[i] - x0) / wd)))] += m; continue }
    for (let b = Math.max(0, Math.floor((lo - x0) / wd)); b < nb && x0 + b * wd < hi; b++) {
      const a = Math.max(lo, x0 + b * wd), c = Math.min(hi, x0 + (b + 1) * wd)
      if (c > a) v[b] += (m * (c - a)) / (hi - lo)
    }
  }
  return { x0, wd, v: v.map(z => z / tot), nb }
}

export default function DistributionView({
  sessionId, o, ch, setCh,
}: {
  sessionId: string
  o: SSOptions
  ch: SSChoices
  setCh: (c: Partial<SSChoices>) => void
}) {
  const [of, setOf] = useState('pop')
  const [showAs, setShowAs] = useState<ShowAs>(o.gridless ? 'grid' : 'hist')
  const [split, setSplit] = useState('')
  const svgs = useRef(new Map<string, SVGSVGElement>())

  const W = whichList(o, ch.which)
  const both = W.length === 2
  const ssq = both ? 'both' : W[0]
  const d = ch.across
  const sp = split && split !== d ? split : ''
  const ofName = of === 'pop' ? 'agents' : lowerFirst(plain(o.descriptions[of] ?? of))
  const ofWords = of === 'pop' ? 'agents' : `total ${of}`
  const sepOn = ch.sep && showAs !== 'cum'

  const main = useJson<{ results: DistResult[] }>(
    d ? apiUrl('ss_distribution', { id: sessionId, dimension: d, y_value: of === 'pop' ? '' : of, split_by: sp, steady_state: ssq }) : null,
  )
  // The agents over the same dimension: where 99.9% of them are.
  const mass = useJson<{ results: DistResult[] }>(
    d ? apiUrl('ss_distribution', { id: sessionId, dimension: d, steady_state: ssq }) : null,
  )

  const res = mergeSameX(main.data?.results)
  const massRes = mergeSameX(mass.data?.results)
  const gridless = res?.[0]?.gridless ?? o.gridless
  const dimDesc = (n: string) => plain(o.dimensions.find(x => x.name === n)?.description ?? '') || n
  const title = `Distribution of ${ofName} over ${lowerFirst(dimDesc(d))}`

  let body: React.ReactNode = null
  let sub = ''
  let csv: { header: string[]; rows: unknown[][] } = { header: [], rows: [] }
  if (res && mass.data) {
    const xs = res[0].x
    // The end of the axis.
    let iEnd = xs.length - 1
    if (!gridless && ch.range === 'support') {
      iEnd = 0
      for (const r of massRes!) {
        const m = r.curves[0]
        let c = 0
        for (let i = 0; i < m.length; i++) {
          c += m[i] || 0
          if (c >= 0.999) { iEnd = Math.max(iEnd, i); break }
        }
      }
      iEnd = Math.min(xs.length - 1, iEnd + 1)
    }
    const curves: Curve[] = []
    res.forEach(r =>
      r.curves.forEach((c, j) => {
        const y = c.map(v => v ?? 0)
        curves.push({ y, w: r.steady_state, j, n: r.curves.length, tot: y.reduce((a, v) => a + v, 0), col: sp ? ramp(j, r.curves.length) : SERIES[0] })
      }),
    )
    const labels = res[0].split_labels ?? []
    const groupShare = (c: Curve) => c.tot / (curves.filter(k => k.w === c.w).reduce((a, k) => a + k.tot, 0) || 1)
    // Gridless: the points, with room at both ends.
    const span = xs[xs.length - 1] - xs[0]
    const xlim: [number, number] = gridless
      ? [xs[0] - (span || 1) * 0.12, xs[xs.length - 1] + (span || 1) * 0.12]
      : [xs[0], xs[iEnd]]
    const xlab = (small: boolean) => (small ? d : `${d} — ${lowerFirst(dimDesc(d))}`)
    const sep = sepOn && xs.length > 1

    const chartOf = (cs: Curve[], opt: { H: number; small?: boolean; col?: string; top?: number; splitOn: boolean; key: string }) => {
      const many = cs.length > 4
      const lab = (c: Curve) => (opt.splitOn ? labels[c.j] ?? '' : '')
      const tip = (c: Curve, txt: string) => (
        <div key={`${c.w}${c.j}`}>
          {(opt.splitOn || both) && (
            <span className="text-paper-mute">{lab(c)}{opt.splitOn && both ? ' · ' : ''}{both ? c.w : ''} </span>
          )}
          {txt}
        </div>
      )
      const pick = (y: number, val: (c: Curve) => number | null) => {
        if (!many) return { list: cs, g: undefined as number | undefined }
        const g = nearestGroup(cs.filter(c => c.w === cs[0].w).map(c => [c.j, val(c)]), y)
        return { g, list: cs.length > MANY ? cs.filter(c => c.j === g) : cs }
      }
      const onSvg = (el: SVGSVGElement | null) => { if (el) svgs.current.set(opt.key, el); else svgs.current.delete(opt.key) }
      const base = { H: opt.H, xlim, xlabel: xlab(!!opt.small), highlight: many, onSvg, padL: 58 }
      if (showAs === 'hist' && !gridless) {
        const nb = opt.splitOn || opt.small ? 30 : 40
        const Hs = cs.map(c => ({ c, b: binned(xs, c.y, iEnd, nb, sep) }))
        const top = opt.top ?? (Math.max(...Hs.flatMap(h => h.b.v)) * 1.08 || 1)
        const asBars = (c: Curve) => (!opt.splitOn || !!opt.small) && (!both || c.w === 'initial')
        const bars = Hs.filter(h => asBars(h.c)).map(h => ({
          x0: h.b.x0, wd: h.b.wd, v: h.b.v, col: opt.col || (opt.splitOn ? h.c.col : BAR), op: opt.col || opt.splitOn ? 0.45 : 1,
        }))
        const series: Series[] = Hs.filter(h => !asBars(h.c)).map(h => ({
          g: h.c.j,
          pts: [...h.b.v.map((v, i) => [h.b.x0 + i * h.b.wd, v] as [number, number]), [h.b.x0 + h.b.nb * h.b.wd, h.b.v[h.b.nb - 1]] as [number, number]],
          col: opt.col || (both && !opt.splitOn ? OVER : h.c.col), dash: both ? '6 4' : '', step: true, w: both ? 2 : 1.8,
        }))
        return {
          top, nb, wd: Hs[0].b.wd,
          el: (
            <Chart {...base} ylim={[0, top]} yfmt={pctTick} ylabel={opt.small ? '' : `share of ${ofWords}`} bars={bars} series={series}
              hover={(x, y) => {
                const b = Hs[0].b, i = Math.max(0, Math.min(b.nb - 1, Math.floor((x - b.x0) / b.wd)))
                const p = pick(y, c => Hs.find(h => h.c === c)?.b.v[i] ?? null)
                return {
                  x: b.x0 + (i + 0.5) * b.wd, hi: p.g,
                  body: (<><div className="text-paper-mute">{d} from {fmtTick(b.x0 + i * b.wd)} to {fmtTick(b.x0 + (i + 1) * b.wd)}</div>
                    {Hs.filter(h => p.list.includes(h.c)).map(h => tip(h.c, share(h.b.v[i], 2)))}</>),
                }
              }} />
          ),
        }
      }
      if (showAs === 'cum') {
        const C = cs.map(c => { let s = 0; return { c, cdf: c.y.map(v => (s += v) / (c.tot || 1)) } })
        const series: Series[] = C.map(k => {
          const st = styleOf(k.c.w, both)
          return { g: k.c.j, pts: k.cdf.slice(0, iEnd + 1).map((v, i) => [xs[i], v] as [number, number]), col: opt.col || k.c.col, w: st.w, op: st.op, dash: st.dash, step: gridless, dots: gridless }
        })
        return {
          el: (
            <Chart {...base} ylim={[0, 1]} yticks={[0, 0.25, 0.5, 0.75, 1]} yfmt={t => `${Math.round(t * 100)}%`}
              ylabel={opt.small ? '' : 'share at or below'} series={series}
              hover={(x, y) => {
                const i = nearest(xs.slice(0, iEnd + 1), x)
                const p = pick(y, c => C.find(k => k.c === c)?.cdf[i] ?? null)
                return {
                  x: xs[i], hi: p.g,
                  body: (<><div className="text-paper-mute">{d} ≤ {fmtTick(xs[i])}</div>
                    {C.filter(k => p.list.includes(k.c)).map(k => tip(k.c, pct(k.cdf[i])))}</>),
                }
              }} />
          ),
        }
      }
      // Mass at grid points: the exact view. The lower bound is left out when separated.
      const i0 = sep ? 1 : 0
      const N = cs.map(c => ({ c, q: c.y.map(v => v / (c.tot || 1)) }))
      const top = opt.top ?? (Math.max(...N.flatMap(k => k.q.slice(i0, iEnd + 1))) * 1.05 || 1)
      const stems: Stems[] = N.filter(k => !both || k.c.w === 'initial').map(k => ({
        g: k.c.j, x: xs.slice(0, iEnd + 1), y: k.q.slice(0, iEnd + 1).map((v, i) => (i >= i0 ? v : null)),
        col: opt.col || (opt.splitOn || !both ? k.c.col : BAR), w: gridless ? 7 : N.length > 1 ? 1 : 1.4, op: both ? 0.5 : 1,
      }))
      const tops: Series[] = both
        ? N.filter(k => k.c.w === 'ending').map(k => ({
            g: k.c.j, pts: k.q.slice(0, iEnd + 1).map((v, i) => [xs[i], i >= i0 ? v : null] as [number, number | null]),
            col: opt.col || (opt.splitOn ? k.c.col : OVER), dash: '6 4', w: 1.4, dots: gridless,
          }))
        : []
      return {
        top,
        el: (
          <Chart {...base} padL={68} ylim={[0, top]} yfmt={of === 'pop' ? undefined : pctTick}
            ylabel={opt.small ? '' : of === 'pop' ? 'probability mass' : `share of ${ofWords}`} stems={stems} series={tops}
            xticks={gridless ? xs : undefined}
            hover={(x, y) => {
              const i = nearest(xs.slice(i0, iEnd + 1), x) + i0
              const p = pick(y, c => N.find(k => k.c === c)?.q[i] ?? null)
              return {
                x: xs[i], hi: p.g,
                body: (<><div className="text-paper-mute">{d} = {fmtTick(xs[i])}{gridless ? '' : ` (grid point ${i + 1})`}</div>
                  {N.filter(k => p.list.includes(k.c)).map(k => tip(k.c, of === 'pop' ? String(Number(k.q[i].toPrecision(4))) : share(k.q[i], 2)))}</>),
              }
            }} />
        ),
      }
    }

    // Under the figure: the share at the lower bound (Vasudeva, 2026-11-22: never a mark in the plot).
    const pop = of === 'pop'
    const LEAD = pop ? 'Mass at lower bound' : 'Share at lower bound'
    const OF = pop ? 'of agents' : `of ${ofWords}`
    const at = `${d} = ${fmtTick(xs[0])}`
    const pt = (c: Curve) => (c.y[0] || 0) / (c.tot || 1)
    const mark = (c: Curve, panelCol?: string, splitOn = !!sp) =>
      both ? (
        c.w === 'initial' ? (
          showAs !== 'cum' && !splitOn ? <KeyBox col={panelCol || BAR} op={panelCol ? 0.45 : 1} /> : <KeyLine col={c.col} w={18} sw={4.5} op={0.32} />
        ) : (
          <KeyLine col={panelCol || (splitOn ? c.col : OVER)} dash="6 4" w={18} />
        )
      ) : splitOn ? <KeyLine col={c.col} w={18} /> : null
    const boundStrip = (cs: Curve[], panel?: string) => {
      if (!sep) return null
      if (panel)
        return <Strip lead={`${LEAD}:`}>{cs.map(c => <KeyItem key={c.w} mark={mark(c, panel, false)}>{share(pt(c))}</KeyItem>)}</Strip>
      if (!sp)
        return <Strip lead={`${LEAD}, ${at}:`}>{cs.map(c => <KeyItem key={c.w} mark={mark(c)}>{both ? `${c.w} ` : ''}{share(pt(c))} {OF}</KeyItem>)}</Strip>
      if (cs.length > MANY * (both ? 2 : 1)) {
        const all = W.map(w => {
          const k = cs.filter(c => c.w === w), T = k.reduce((a, c) => a + c.tot, 0) || 1
          return { w, v: k.reduce((a, c) => a + (c.y[0] || 0), 0) / T }
        })
        return <Strip lead={`${LEAD}, ${at}:`}>{all.map(a => <span key={a.w}>{both ? `${a.w} ` : ''}{share(a.v)} {pop ? 'of all agents' : OF}</span>)}</Strip>
      }
      return (
        <Strip lead={`${LEAD}, ${at}, within each group:`}>
          {cs.map(c => <KeyItem key={`${c.w}${c.j}`} mark={mark(c)}>{labels[c.j]} {share(pt(c))}</KeyItem>)}
        </Strip>
      )
    }

    const subOf = (nbWd?: number) => {
      const within = sp ? (pop ? 'Within each group, the share of agents' : `Within each group, the share of the group’s ${ofWords}`) : `Share of ${ofWords}`
      if (showAs === 'hist' && !gridless) return `${within} in each bin of width ${fmtTick(nbWd ?? 0)}`
      if (showAs === 'cum') return `${within} at or below each value`
      if (pop) return gridless ? `${sp ? 'Within each group, the share' : 'Share'} of agents at each point` : `${sp ? 'Within each group, the probability' : 'Probability'} mass at each grid point`
      return `${within} at each ${gridless ? 'point' : 'grid point'}`
    }

    const ofShare = (c: Curve) => `${pct(groupShare(c), 0)} of ${ofWords}`
    if (both && sp) {
      // One panel for each group, on shared axes, so the change in each group can be read.
      const n = curves.length / 2
      const first = chartOf(curves, { H: 170, small: true, splitOn: true, key: 'all' })
      sub = subOf(first.wd)
      body = (
        <>
          <Legend className="mt-0 mb-[10px]">
            <KeyItem mark={<KeyBox col="#6b6459" op={0.45} />}>initial</KeyItem>
            <KeyItem mark={<KeyLine col="#6b6459" dash="6 4" />}>ending</KeyItem>
          </Legend>
          <div className="ss-facets">
            {Array.from({ length: n }, (_, j) => {
              const cs = curves.filter(c => c.j === j)
              const f = chartOf(cs, { H: 170, small: true, top: first.top, splitOn: false, col: cs[0].col, key: `p${j}` })
              return (
                <div key={j} className="border border-paper-rule rounded px-3 pt-[10px] pb-[6px] min-w-0">
                  <div className="font-user text-[14.5px] text-ink">
                    {labels[j]} <span className="font-plexmono text-[12px] text-ink-label">{ofShare(cs[0])}</span>
                  </div>
                  {f.el}
                  {boundStrip(cs, cs[0].col)}
                </div>
              )
            })}
          </div>
        </>
      )
    } else {
      const f = chartOf(curves, { H: 400, splitOn: !!sp, key: 'main' })
      sub = subOf(f.wd)
      const shown = curves.filter(c => c.w === W[0])
      const keySS = both ? (
        showAs === 'cum' ? <BandKey /> : sp ? (
          <><KeyItem mark={<KeyBox col="#6b6459" op={0.45} />}>initial</KeyItem><KeyItem mark={<KeyLine col="#6b6459" dash="6 4" />}>ending</KeyItem></>
        ) : (
          <><KeyItem mark={<KeyBox col={BAR} />}>initial</KeyItem><KeyItem mark={<KeyLine col={OVER} dash="6 4" />}>ending</KeyItem></>
        )
      ) : null
      body = (
        <>
          {f.el}
          {(sp || both) && (
            <Legend>
              {sp && (
                <GroupKey split={sp} description={dimDesc(sp)} values={res[0].split_values ?? []}
                  items={shown.map(c => (
                    <KeyItem key={c.j} mark={<KeyLine col={c.col} />}>
                      <span>{labels[c.j]} <span className="text-ink-muted">{ofShare(c)}</span></span>
                    </KeyItem>
                  ))} />
              )}
              {keySS}
            </Legend>
          )}
          {boundStrip(curves)}
        </>
      )
    }
    // The CSV holds the shares as drawn, on the whole grid.
    csv = {
      header: [d, ...curves.map(c => [sp ? labels[c.j] : '', both ? c.w : ''].filter(Boolean).join(' ') || `share of ${ofWords}`)],
      rows: xs.map((x, i) => [x, ...curves.map(c => c.y[i] / (c.tot || 1))]),
    }
  }

  const call = `plot_ss_distribution(ss; ${[
    `dimension=:${d}`,
    of !== 'pop' ? `y_value=:${of}` : '',
    sp ? `split_by=:${sp}` : '',
    ssArg(W),
    showAs === 'hist' && !gridless ? `bins=${sp ? 30 : 40}` : '',
    showAs === 'cum' ? 'cumulative=true' : '',
    ch.range === 'support' && !gridless ? 'xrange=:support' : '',
  ].filter(Boolean).join(', ')})`

  const figs = () => [...svgs.current.values()]
  return (
    <div className={VIEW_GRID}>
      <section className="min-w-0">
        {!d ? <Missing what="state" /> : (
          <>
            <FigHead title={title} sub={`${whichWords(W)}${sp ? `, by ${lowerFirst(dimDesc(sp))}` : ''}.${sub ? ` ${sub}.` : ''}`} />
            {main.error ? <Failure error={main.error} /> : mass.error ? <Failure error={mass.error} /> : body ?? <Waiting />}
            <CallLine call={call} />
          </>
        )}
      </section>
      <aside className={VIEW_PANEL}>
        <WhichControl o={o} value={ch.which} onChange={w => setCh({ which: w })} />
        <AcrossControl o={o} value={d} onChange={v => setCh({ across: v })} />
        <RailHead>Share of</RailHead>
        <Radios name="ss-of" value={of} onChange={setOf}
          options={[
            { value: 'pop', label: 'Agents' },
            ...o.policies.map(p => ({
              value: p,
              label: <span className="font-user">Total {p} <span className="text-ink-muted">— {plain(o.descriptions[p] ?? '')}</span></span>,
            })),
          ]} />
        <RailHead>Show as</RailHead>
        <Seg<ShowAs> value={showAs} onChange={setShowAs}
          options={[
            { value: 'hist', label: 'Histogram', disabled: gridless },
            { value: 'cum', label: 'Cumulative' },
            { value: 'grid', label: gridless ? 'Each point' : 'Grid' },
          ]} />
        <Check checked={ch.sep} onChange={v => setCh({ sep: v })} disabled={showAs === 'cum'}>Separate mass at lower bound</Check>
        <SplitControl o={o} across={d} value={split} onChange={setSplit} />
        {!gridless && <RangeControl value={ch.range} onChange={v => setCh({ range: v })} />}
        <Downloads items={[
          { label: 'PNG', onClick: () => downloadPngOf(figs(), 'ss_distribution.png') },
          { label: 'SVG', onClick: () => downloadSvgOf(figs(), 'ss_distribution.svg') },
          { label: 'CSV', onClick: () => downloadText('ss_distribution.csv', toCsv(csv.header, csv.rows), 'text/csv') },
        ]} />
      </aside>
    </div>
  )
}

