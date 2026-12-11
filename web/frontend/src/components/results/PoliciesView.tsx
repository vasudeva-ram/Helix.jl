// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// Results · Steady state · Policies (spec §4.5): the value of each policy over
// one dimension of the agent's state, one panel per policy; averaged over the
// dimensions not shown, or one curve per state of a split. The data are
// ss_policies's.

import { useRef, useState } from 'react'
import { AboutPlotsLink, CallLine, VIEW_GRID, VIEW_PANEL, downloadText } from './ui'
import {
  AcrossControl, BandKey, Chart, Failure, FigHead, GroupKey, KeyItem, KeyLine, Legend, MANY, Missing, RailHead,
  RangeControl, SERIES, SplitControl, Waiting, WhichControl, apiUrl, downloadPngOf, downloadSvgOf, fmtTick,
  lowerFirst, nearest, nearestGroup, plain, ramp, ssArg, styleOf, toCsv, useJson, useWidth, whichList,
  whichWords, type SSChoices, type SSName, type SSOptions, type Series,
} from './ss'

interface PolResult {
  steady_state: SSName
  x: number[]
  policies: Record<string, (number | null)[][]>
  split_values: number[] | null
  split_labels: string[] | null
  gridless: boolean
}

const show6 = (v: number | null | undefined) => (v == null || !isFinite(v) ? '—' : String(Number(v.toPrecision(6))).replace('-', '−'))

export default function PoliciesView({
  sessionId, o, ch, setCh,
}: {
  sessionId: string
  o: SSOptions
  ch: SSChoices
  setCh: (c: Partial<SSChoices>) => void
}) {
  // Split by default: the exogenous dimension with the fewest states.
  const [split, setSplit] = useState<string>(() => {
    const e = o.dimensions.filter(d => d.type === 'exogenous').sort((a, b) => a.n - b.n)
    return e[0]?.name ?? ''
  })
  const [sel, setSel] = useState<Set<string>>(() => new Set(o.policies))
  const svgs = useRef(new Map<string, SVGSVGElement>())
  const [colRef, colW] = useWidth<HTMLElement>()

  const W = whichList(o, ch.which)
  const both = W.length === 2
  const ssq = both ? 'both' : W[0]
  const d = ch.across
  const sp = split && split !== d ? split : ''
  const names = o.policies.filter(p => sel.has(p))

  const main = useJson<{ results: PolResult[] }>(
    d && names.length ? apiUrl('ss_policies', { id: sessionId, dimension: d, y_values: o.policies.join(','), split_by: sp, steady_state: ssq }) : null,
  )
  const mass = useJson<{ results: { x: number[]; curves: (number | null)[][] }[] }>(
    d ? apiUrl('ss_distribution', { id: sessionId, dimension: d, steady_state: ssq }) : null,
  )
  const dimDesc = (n: string) => plain(o.descriptions[n] ?? o.dimensions.find(x => x.name === n)?.description ?? '') || n

  const res = main.data?.results
  const gridless = res?.[0]?.gridless ?? o.gridless
  let body: React.ReactNode = null
  let csv: { header: string[]; rows: unknown[][] } = { header: [], rows: [] }
  if (res && mass.data && names.length) {
    const xs = res[0].x
    let iEnd = xs.length - 1
    if (!gridless && ch.range === 'support') {
      iEnd = 0
      for (const r of mass.data.results) {
        let c = 0
        for (let i = 0; i < r.curves[0].length; i++) {
          c += r.curves[0][i] || 0
          if (c >= 0.999) { iEnd = Math.max(iEnd, i); break }
        }
      }
      iEnd = Math.min(xs.length - 1, iEnd + 1)
    }
    const labels = res[0].split_labels ?? []
    const span = xs[xs.length - 1] - xs[0]
    const xlim: [number, number] = gridless ? [xs[0] - (span || 1) * 0.12, xs[xs.length - 1] + (span || 1) * 0.12] : [xs[0], xs[iEnd]]
    const two = colW >= 680 && names.length > 1

    const panel = (y: string) => {
      const lines = res.flatMap(r =>
        (r.policies[y] ?? []).map((c, j, P) => ({ c, w: r.steady_state, j, col: sp ? ramp(j, P.length) : SERIES[0], label: sp ? labels[j] ?? '' : '' })),
      )
      const many = lines.length > 4
      const series: Series[] = lines.map(l => {
        const st = styleOf(l.w, both)
        return {
          g: l.j, pts: l.c.slice(0, iEnd + 1).map((v, i) => [xs[i], v] as [number, number | null]),
          col: l.col, w: both ? st.w : 1.8, op: st.op, dash: st.dash, dots: gridless,
        }
      })
      const vals = lines.flatMap(l => l.c.slice(0, iEnd + 1)).filter((v): v is number => v != null && isFinite(v))
      let lo = Math.min(...vals), hi = Math.max(...vals)
      if (!(hi - lo > 1e-9 * Math.max(1, Math.abs(hi)))) { lo -= Math.max(1, Math.abs(lo) * 0.1); hi += Math.max(1, Math.abs(hi) * 0.1) }
      const mg = (hi - lo) * 0.06
      const ylim: [number, number] = [lo - mg, hi + mg]
      // The 45° line in the panel of the policy that is the dimension (savings).
      const refs = y === d && !gridless
        ? [{ a: [Math.max(xs[0], ylim[0]), Math.max(xs[0], ylim[0])] as [number, number], b: [Math.min(xs[iEnd], ylim[1]), Math.min(xs[iEnd], ylim[1])] as [number, number] }]
        : []
      const onSvg = (el: SVGSVGElement | null) => { if (el) svgs.current.set(y, el); else svgs.current.delete(y) }
      return (
        <div key={y} className="rounded border border-paper-rule bg-paper px-4 pt-3 pb-2 min-w-0">
          <div className="font-user text-[16px] text-ink truncate">
            {y}<span className="text-ink-muted"> — {plain(o.descriptions[y] ?? '')}</span>
          </div>
          <Chart H={230} padL={56} xlim={xlim} ylim={ylim} xlabel={`${d} — ${lowerFirst(dimDesc(d))}`} series={series}
            refs={refs} highlight={many} onSvg={onSvg} xticks={gridless ? xs : undefined}
            marks={(px, py) => refs.length ? (() => {
              const q = Math.min(xs[iEnd], ylim[1]) * 0.7
              return <text x={px(q) + 8} y={py(q) + 18} fontSize={13} fontFamily="Spectral, Georgia, serif" fontStyle="italic" fill="#8f8879">45° line</text>
            })() : null}
            hover={(x, yy) => {
              const i = nearest(xs.slice(0, iEnd + 1), x)
              const g = many ? nearestGroup(lines.filter(l => l.w === W[0]).map(l => [l.j, l.c[i]]), yy) : undefined
              const shown = lines.length > MANY ? lines.filter(l => l.j === g) : lines
              return {
                x: xs[i], hi: g,
                body: (<><div className="text-paper-mute">{d} = {fmtTick(xs[i])}</div>
                  {shown.map(l => (
                    <div key={`${l.w}${l.j}`}>
                      {(l.label || both) && <span className="text-paper-mute">{l.label}{l.label && both ? ' · ' : ''}{both ? l.w : ''} </span>}
                      {show6(l.c[i])}
                    </div>
                  ))}</>),
              }
            }} />
        </div>
      )
    }
    const items: React.ReactNode[] = []
    if (sp) {
      const sv = res[0].split_values ?? []
      items.push(
        <GroupKey key="g" split={sp} description={dimDesc(sp)} values={sv}
          items={labels.map((l, j) => <KeyItem key={j} mark={<KeyLine col={ramp(j, labels.length)} />}>{l}</KeyItem>)} />,
      )
    }
    if (both) items.push(<BandKey key="b" />)
    body = (
      <>
        {items.length > 0 && <Legend className="mt-0 mb-[10px]">{items}</Legend>}
        <div className={`ss-panels ${two ? 'two' : ''}`}>{names.map(panel)}</div>
      </>
    )
    // The CSV: every policy, group and steady state, on the whole grid.
    const cols: { h: string; v: (number | null)[] }[] = []
    res.forEach(r => names.forEach(y => (r.policies[y] ?? []).forEach((c, j) =>
      cols.push({ h: [y, sp ? labels[j] : '', both ? r.steady_state : ''].filter(Boolean).join(' '), v: c }))))
    csv = { header: [d, ...cols.map(c => c.h)], rows: xs.map((x, i) => [x, ...cols.map(c => c.v[i])]) }
  }

  const title = `Policies over ${lowerFirst(dimDesc(d))}`
  const subLine = `${whichWords(W)}${sp ? `, by ${lowerFirst(dimDesc(sp))}` : ''}. ${sp ? 'One curve for each group.' : 'Average over the other states.'}`
  const call = `plot_ss_policies(ss; ${[
    `dimension=:${d}`,
    names.length && names.length < o.policies.length ? `y_values=[${names.map(n => `:${n}`).join(', ')}]` : '',
    sp ? `split_by=:${sp}` : '',
    ssArg(W),
    ch.range === 'support' && !gridless ? 'xrange=:support' : '',
  ].filter(Boolean).join(', ')})`

  const figs = () => names.map(n => svgs.current.get(n)).filter((s): s is SVGSVGElement => !!s)
  return (
    <div className={VIEW_GRID}>
      <section ref={colRef} className="min-w-0">
        {!d ? <Missing what="state" /> : o.policies.length === 0 ? <Missing what="policies" /> : (<>
        <FigHead title={title} sub={subLine} />
        {names.length === 0 ? (
          <p className="font-spectral text-[15px] italic text-paper-mute py-6">No policy is ticked. Tick one under Policies, on the right.</p>
        ) : main.error ? <Failure error={main.error} /> : body ?? <Waiting />}
        <CallLine call={call} />
        </>)}
      </section>
      <aside className={VIEW_PANEL}>
        <AboutPlotsLink />
        <WhichControl o={o} value={ch.which} onChange={w => setCh({ which: w })} />
        <RailHead>Policies</RailHead>
        <div className="space-y-[5px]">
          {o.policies.map(p => (
            <label key={p} className="flex items-baseline gap-2 font-user text-[14px] text-ink cursor-pointer">
              <input type="checkbox" className="accent-oxblood translate-y-[1px]" checked={sel.has(p)}
                onChange={() => setSel(prev => { const n = new Set(prev); if (n.has(p)) n.delete(p); else n.add(p); return n })} />
              <span>{p} <span className="text-ink-muted">— {plain(o.descriptions[p] ?? '')}</span></span>
            </label>
          ))}
        </div>
        <AcrossControl o={o} value={d} onChange={v => setCh({ across: v })} />
        <SplitControl o={o} across={d} value={split} onChange={setSplit} />
        {!gridless && <RangeControl value={ch.range} onChange={v => setCh({ range: v })} />}
        <div className="flex gap-[14px] mt-[22px] pt-[14px] border-t border-paper-rule">
          <button type="button" onClick={() => downloadPngOf(figs(), 'ss_policies.png')} className="font-plexmono text-[12.5px] text-oxblood hover:underline">PNG</button>
          <button type="button" onClick={() => downloadSvgOf(figs(), 'ss_policies.svg')} className="font-plexmono text-[12.5px] text-oxblood hover:underline">SVG</button>
          <button type="button" onClick={() => downloadText('ss_policies.csv', toCsv(csv.header, csv.rows), 'text/csv')} className="font-plexmono text-[12.5px] text-oxblood hover:underline">CSV</button>
        </div>
      </aside>
    </div>
  )
}
