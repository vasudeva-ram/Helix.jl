// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// Results · Steady state · Inequality (spec §4.6): Lorenz curves of the
// agent's policies over the whole population, the table below the figure
// (Gini, bottom 50%, top 10%, top 1%). The data are ss_lorenz's.

import { useEffect, useRef, useState } from 'react'
import { CallLine, VIEW_GRID, VIEW_PANEL, downloadText } from './ui'
import {
  BandKey, Chart, Downloads, Failure, FigHead, KeyLine, Legend, Missing, Note, RailHead, SERIES, Waiting, WhichControl,
  apiUrl, downloadPngOf, downloadSvgOf, lowerFirst, pct, plain, ssArg, styleOf, toCsv, toLatex, useJson,
  whichList, whichWords, type SSChoices, type SSName, type SSOptions,
} from './ss'

interface LorenzCurve {
  p: number[]
  L: number[]
  gini: number | null
  mean: number | null
  bottom50: number | null
  top10: number | null
  top1: number | null
  share_negative: number | null
  share_zero: number | null
  constant: boolean
}
interface LorenzResult {
  steady_state: SSName
  curves: Record<string, LorenzCurve>
  order: string[]
}

// Two names are joined by "and"; three or more take the serial comma ("A, B, and C").
const listJoin = (a: string[]) =>
  a.length <= 1 ? a[0] ?? '' :
  a.length === 2 ? `${a[0]} and ${a[1]}` :
  `${a.slice(0, -1).join(', ')}, and ${a[a.length - 1]}`
const at = (d: LorenzCurve, q: number) => {
  const i = d.p.findIndex(x => x >= q)
  if (i <= 0) return d.L[0]
  return d.L[i - 1] + ((d.L[i] - d.L[i - 1]) * (q - d.p[i - 1])) / (d.p[i] - d.p[i - 1] || 1)
}
const gfmt = (v: number | null) => (v == null ? '—' : Math.abs(v) < 5e-4 ? '0' : v.toFixed(3))
const pfmt = (v: number | null) => (v == null ? '—' : pct(v))

export default function InequalityView({
  sessionId, o, ch, setCh,
}: {
  sessionId: string
  o: SSOptions
  ch: SSChoices
  setCh: (c: Partial<SSChoices>) => void
}) {
  const W = whichList(o, ch.which)
  const both = W.length === 2
  const ssq = both ? 'both' : W[0]
  const { data, error } = useJson<{ results: LorenzResult[] }>(
    o.policies.length ? apiUrl('ss_lorenz', { id: sessionId, steady_state: ssq }) : null)
  const [sel, setSel] = useState<Set<string> | null>(null)
  const svgs = useRef(new Map<string, SVGSVGElement>())

  const res = data?.results
  const first = res?.[0]
  const names = first?.order ?? o.policies
  // Shown at first: every policy whose values differ across agents (at most four).
  useEffect(() => {
    if (!sel && first) setSel(new Set(first.order.filter(k => !first.curves[k].constant).slice(0, 4)))
  }, [first, sel])
  const shown = names.filter(k => sel?.has(k))
  const colorOf = (k: string) => SERIES[names.indexOf(k) % SERIES.length]
  const desc = (k: string) => plain(o.descriptions[k] ?? '')

  let body: React.ReactNode = null
  if (res && sel) {
    const curves = res.flatMap(r => shown.map(k => ({ k, w: r.steady_state, d: r.curves[k] })))
    const ymin = Math.min(0, ...curves.flatMap(c => c.d.L))
    const series = curves.map(c => {
      const st = styleOf(c.w, both)
      return { pts: c.d.p.map((p, i) => [p, c.d.L[i]] as [number, number]), col: colorOf(c.k), w: st.w, op: st.op, dash: st.dash }
    })
    const rows = names.flatMap(k => res.map(r => ({ k, w: r.steady_state, d: r.curves[k] })))
    const notes: string[] = []
    const L0 = first!.curves
    names.filter(k => L0[k].constant).forEach(k =>
      notes.push(`Every agent has the same ${k}, so its curve is the line of equal shares.`))
    names.filter(k => (L0[k].share_negative ?? 0) > 0).forEach(k =>
      notes.push(`Some agents hold negative ${k}, so its Gini coefficient can exceed 1.`))
    body = (
      <>
        <Chart H={420} padL={54} xlim={[0, 1]} ylim={[ymin, 1]} xticks={[0, 0.25, 0.5, 0.75, 1]}
          yticks={[0, 0.25, 0.5, 0.75, 1].filter(t => t >= ymin)} xfmt={t => `${Math.round(t * 100)}%`}
          yfmt={t => `${Math.round(t * 100)}%`} xlabel="share of agents, from the lowest value" ylabel="share of the total"
          refs={[{ a: [0, 0], b: [1, 1] }]} series={series}
          onSvg={el => { if (el) svgs.current.set('lz', el); else svgs.current.delete('lz') }}
          marks={(px, py) => {
            const ang = (-Math.atan((py(0) - py(1)) / (px(1) - px(0))) * 180) / Math.PI
            return (
              <>
                <text x={px(0.3)} y={py(0.3) - 8} fontSize={13} fontFamily="Spectral, Georgia, serif" fontStyle="italic"
                  fill="#8f8879" textAnchor="middle" transform={`rotate(${ang.toFixed(1)} ${px(0.3).toFixed(1)} ${(py(0.3) - 8).toFixed(1)})`}>
                  equal shares
                </text>
                {/* Each curve's name where it has room: away from the other curves,
                    the diagonal and the other names (the mockup's rule). */}
                {(() => {
                  const used: [number, number, number][] = [[px(0.3), py(0.3) - 8, 70]]
                  return shown.map(k => {
                    let best: { room: number; q: number; ly: number } | null = null
                    for (let q = 0.3; q <= 0.93; q += 0.01) {
                      const y = py(at(res[0].curves[k], q))
                      const others = shown.filter(o2 => o2 !== k).map(o2 => py(at(res[0].curves[o2], q)))
                      const dY = py(q)
                      const room = (f: (v: number) => boolean) => {
                        const c = others.filter(f).map(v => Math.abs(v - y))
                        const dg = f(dY) ? Math.abs(dY - y) : 999
                        return Math.min(Math.min(...c, 999) - 30, dg - 18, 120)
                      }
                      const above = room(v => v < y - 0.5)
                      const below = room(v => v > y + 0.5) - (y > py(ymin) - 30 ? 999 : 0)
                      const clash = (u: number) => used.some(([ux, uy, uw]) => Math.abs(ux - px(q)) < (uw || 40) && Math.abs(uy - u) < 18)
                      for (const [r0, ly] of [[above, y - 7], [below, y + 17]] as [number, number][]) {
                        const r = Math.min(r0, 60)
                        if (r0 >= 0 && !clash(ly) && (!best || r > best.room)) best = { room: r, q, ly }
                      }
                    }
                    if (!best) return null
                    used.push([px(best.q), best.ly, 40])
                    return (
                      <text key={k} x={px(best.q) + 4} y={best.ly} fontSize={14} fontFamily="Literata, Georgia, serif" fill={colorOf(k)}>{k}</text>
                    )
                  })
                })()}
              </>
            )
          }}
          hover={x => {
            const p = Math.max(0, Math.min(1, x))
            return {
              x: p,
              body: (<><div className="text-paper-mute">the {Math.round(p * 100)}% with the lowest values hold</div>
                {curves.map(c => (
                  <div key={`${c.k}${c.w}`}><span className="text-paper-mute">{c.k}{both ? ` ${c.w}` : ''}</span> {pct(at(c.d, p))}</div>
                ))}</>),
            }
          }} />
        {both && <Legend><BandKey /></Legend>}
        <div className="overflow-x-auto mt-[14px]">
          <table className="ss-t">
            <thead>
              <tr>
                <th>Variable</th><th>Description</th>{both && <th>Steady state</th>}
                <th className="num">Gini</th><th className="num">Bottom 50%</th><th className="num">Top 10%</th><th className="num">Top 1%</th>
              </tr>
            </thead>
            <tbody>
              {rows.map(r => {
                const st = styleOf(r.w, both)
                return (
                  <tr key={`${r.k}${r.w}`} style={sel.has(r.k) ? undefined : { color: '#6b6459' }}>
                    <td className="nm"><span className="inline-flex items-center gap-[6px]"><KeyLine col={colorOf(r.k)} w={20} sw={st.w} op={st.op} dash={st.dash} />{r.k}</span></td>
                    <td className="ds">{both && r.w === 'ending' ? '' : desc(r.k)}</td>
                    {both && <td className="font-ui text-[13.5px] whitespace-nowrap pr-[6px]">{r.w}</td>}
                    <td className="num">{gfmt(r.d.gini)}</td>
                    <td className="num">{pfmt(r.d.bottom50)}</td>
                    <td className="num">{pfmt(r.d.top10)}</td>
                    <td className="num">{pfmt(r.d.top1)}</td>
                  </tr>
                )
              })}
            </tbody>
          </table>
        </div>
        {notes.length > 0 && <Note>{notes.join(' ')}</Note>}
      </>
    )
  }

  const title = shown.length ? `Lorenz curves of ${listJoin(shown.map(k => lowerFirst(desc(k) || k)))}` : 'Lorenz curves'
  const call = `plot_ss_lorenz(ss; y_values=[${shown.map(k => `:${k}`).join(', ')}]${ssArg(W) ? `, ${ssArg(W)}` : ''})`
  const header = ['variable', 'steady_state', 'gini', 'bottom50', 'top10', 'top1']
  const flat = res ? names.flatMap(k => res.map(r => [k, r.steady_state, r.curves[k].gini, r.curves[k].bottom50, r.curves[k].top10, r.curves[k].top1])) : []

  return (
    <div className={VIEW_GRID}>
      <section className="min-w-0">
        {o.policies.length === 0 ? <Missing what="policies" /> : (<>
          <FigHead title={title} sub={`${whichWords(W)}, all agents.`} />
          {error ? <Failure error={error} /> : body ?? <Waiting />}
          <CallLine call={call} />
        </>)}
      </section>
      <aside className={VIEW_PANEL}>
        <WhichControl o={o} value={ch.which} onChange={w => setCh({ which: w })} />
        <RailHead>Variables</RailHead>
        <div className="space-y-[5px]">
          {names.map(k => (
            <label key={k} className="flex items-baseline gap-2 font-user text-[14px] text-ink cursor-pointer">
              <input type="checkbox" className="accent-oxblood translate-y-[1px]" checked={!!sel?.has(k)}
                onChange={() => setSel(prev => { const n = new Set(prev ?? []); if (n.has(k)) n.delete(k); else n.add(k); return n })} />
              <span>{k} <span className="text-ink-muted">— {desc(k)}</span></span>
            </label>
          ))}
        </div>
        <Downloads items={[
          { label: 'PNG', onClick: () => downloadPngOf([...svgs.current.values()], 'ss_lorenz.png') },
          { label: 'SVG', onClick: () => downloadSvgOf([...svgs.current.values()], 'ss_lorenz.svg') },
          { label: 'CSV', onClick: () => downloadText('ss_lorenz.csv', toCsv(header, flat), 'text/csv') },
          { label: 'LaTeX', onClick: () => downloadText('ss_lorenz.tex', toLatex(header, flat, 'llrrrr'), 'text/x-tex') },
        ]} />
      </aside>
    </div>
  )
}
