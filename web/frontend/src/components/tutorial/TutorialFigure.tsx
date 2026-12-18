// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useMemo } from 'react'
import { niceTicks } from '../results/ui'
import { Chart, KeyItem, KeyLine, Legend, SERIES, VarName, fmtStep, plain, useWidth } from '../results/ss'
import type { TutorialFigureData, TutorialFigurePanel } from '../../lib/tutorialFigures'

// The figure at the head of a tutorial (design of 2026-12-12, "the result of
// the tutorial near the top"; Vasudeva 2026-12-15: drawn by the page from the
// saved paths, with the figure code of the Results tab). The panels are those
// of the Paths view: the name and description of a variable, what its numbers
// are, the path in the first series colour over a zero line. The model that
// the tutorial builds on is drawn behind it in grey; a second one is dashed.

const GREY = '#a59d91'
const COMPARE = [{ dash: '' }, { dash: '5 4' }]

const sign = (v: number, unit: string) =>
  `${v >= 0 ? '+' : '−'}${Math.abs(v).toFixed(Math.abs(v) >= 10 ? 1 : Math.abs(v) >= 0.1 ? 2 : 3)}${unit === 'pp' ? ' pp' : '%'}`

function Panel({ p, fig, small }: { p: TutorialFigurePanel; fig: TutorialFigureData; small: boolean }) {
  const n = p.values.length
  const { lo, hi } = useMemo(() => {
    const all = [...p.values, ...p.compare.flatMap(c => c ?? [])]
    let lo = Math.min(0, ...all), hi = Math.max(0, ...all)
    if (!(hi - lo > 1e-12)) { lo -= 1e-6; hi += 1e-6 }
    const margin = (hi - lo) * 0.08
    return { lo: lo - margin, hi: hi + margin }
  }, [p])
  const round = niceTicks(1, n, small ? 3 : 4).map(t => Math.round(t)).filter((t, i, arr) => t > 1 && t <= n && arr.indexOf(t) === i)
  const xticks = [1, ...round.filter(t => t - 1 >= (n - 1) * 0.09)]
  const pts = (y: number[]) => y.map((v, i) => [i + 1, v] as [number, number])
  return (
    <div className={`rounded border border-paper-rule bg-paper ${small ? 'px-3' : 'px-4'} pt-3 pb-2 min-w-0`}>
      <div className="mb-1">
        <div className="font-user text-[16px] text-ink truncate" title={plain(p.description)}>
          <VarName name={p.name} copy={p.copy ? { ...p.copy, agent: '' } : null} />
          <span className="text-ink-muted"> — {plain(p.description)}</span>
        </div>
        <div className="font-plexmono text-[12px] text-ink-label mt-[2px]">
          {p.unit === 'pp' ? 'percentage points' : '% deviation'}{small ? '' : ' from the steady state'}
        </div>
      </div>
      <Chart H={small ? 158 : 190} padL={small ? 46 : 52} xlim={[1, n]} ylim={[lo, hi]} xticks={xticks}
        xlabel="periods" yfmt={(t, step) => fmtStep(t, step)}
        refs={[{ a: [1, 0], b: [n, 0] }]}
        series={[
          ...p.compare.flatMap((c, k) => c ? [{ pts: pts(c), col: GREY, w: 1.6, dash: COMPARE[k % 2].dash }] : []),
          { pts: pts(p.values), col: SERIES[0], w: 1.8 },
        ]}
        hover={x => {
          const i = Math.max(0, Math.min(n - 1, Math.round(x) - 1))
          return {
            x: i + 1,
            body: (
              <>
                t = {i + 1} · {fig.compare.length > 0 && p.compare.some(c => c) ? `${fig.model} ` : ''}{sign(p.values[i], p.unit)}
                {p.compare.map((c, k) => c ? <span key={k}> · {fig.compare[k]} {sign(c[i], p.unit)}</span> : null)}
              </>
            ),
          }
        }} />
    </div>
  )
}

export default function TutorialFigure({ fig }: { fig: TutorialFigureData }) {
  const [box, width] = useWidth<HTMLDivElement>()
  // Two panels a row, also in the column beside the form (about 590 px wide):
  // the panels are then lower and say less under their titles.
  const two = width >= 520 && fig.panels.length > 1
  const small = two && width < 700
  return (
    <figure className="tut-figure" aria-label={fig.alt}>
      <div ref={box} className={`grid ${small ? 'gap-3' : 'gap-4'} ${two ? 'grid-cols-2' : 'grid-cols-1'}`}>
        {fig.panels.map(p => <Panel key={p.name} p={p} fig={fig} small={small} />)}
      </div>
      {fig.compare.length > 0 && (
        <Legend>
          <KeyItem mark={<KeyLine col={SERIES[0]} />}>{fig.model}</KeyItem>
          {fig.compare.map((c, k) => (
            <KeyItem key={c} mark={<KeyLine col={GREY} dash={COMPARE[k % 2].dash} />}>{c}</KeyItem>
          ))}
        </Legend>
      )}
      <figcaption>{fig.caption}</figcaption>
    </figure>
  )
}
