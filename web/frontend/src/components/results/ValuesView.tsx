// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// Results · Steady state · Values (spec §4.3): every variable with its value,
// grouped by the agent or market that determines it, then the parameters the
// model file gives without a number. Initial, ending, or both with the change.
// The data are steady_state_values(solved)'s.

import { Fragment } from 'react'
import { CallLine, VIEW_GRID, VIEW_PANEL, downloadText } from './ui'
import {
  Downloads, Failure, FigHead, Num, VarName, Waiting, WhichControl, apiUrl, plain, ssArg, toCsv, toLatex,
  useJson, whichList, whichWords, type SSChoices, type SSOptions,
  NEAR_ZERO,
} from './ss'

interface ValueRow {
  name: string
  description: string
  group: string
  kind: 'variable' | 'parameter'
  type: string
  written: string
  fixed: 'none' | 'initial' | 'ending' | 'both'
  value?: number | null
  initial?: number | null
  ending?: number | null
  change?: number | null
  unit?: '%' | 'pp'
}

function Change({ r }: { r: ValueRow }) {
  const unit = r.unit === 'pp' ? ' pp' : '%'
  const x = r.change
  if (x == null || !isFinite(x)) return <>—</>
  const small = (r.initial ?? 0) === 0 ? Math.abs((r.ending ?? 0) - (r.initial ?? 0)) <= 1e-10 :
    Math.abs((r.ending ?? 0) - (r.initial ?? 0)) <= 1e-10 * Math.max(1, Math.abs(r.initial ?? 0))
  if (small || Math.abs(x) < NEAR_ZERO) return <>{r.unit === 'pp' ? '0 pp' : '0%'}</>
  const a = Math.abs(x)
  return (
    <span className={x < 0 ? 'neg' : ''}>
      {x > 0 ? '+' : '−'}
      {a < 0.01 ? a.toExponential(1) : a.toFixed(2)}
      {unit}
    </span>
  )
}

export default function ValuesView({
  sessionId, o, ch, setCh,
}: {
  sessionId: string
  o: SSOptions
  ch: SSChoices
  setCh: (c: Partial<SSChoices>) => void
}) {
  const W = whichList(o, ch.which)
  const both = W.length === 2
  const ss = both ? 'both' : W[0]
  const { data, error } = useJson<{ rows: ValueRow[] }>(apiUrl('ss_values', { id: sessionId, steady_state: ss }))
  const rows = data?.rows ?? []
  const differ = !o.ending_same

  const vars = rows.filter(r => r.kind === 'variable')
  const params = rows.filter(r => r.kind === 'parameter')
  // One steady state: the copies of a gridless agent's variables, one column per type.
  const typed = !both ? vars.filter(r => r.type !== '') : []
  const rest = vars.filter(r => !typed.includes(r))
  const groups: { g: string; rs: ValueRow[] }[] = []
  rest.forEach(r => {
    let G = groups.find(x => x.g === r.group)
    if (!G) groups.push((G = { g: r.group, rs: [] }))
    G.rs.push(r)
  })
  const types = [...new Set(typed.map(r => r.type))]
  const bases = [...new Set(typed.map(r => r.name.slice(0, r.name.length - r.type.length - 2)))]
  const ncol = both ? 5 : 3

  const tag = (r: ValueRow) => {
    const i = r.fixed === 'initial' || r.fixed === 'both', e = r.fixed === 'ending' || r.fixed === 'both'
    const t = both ? (i && e ? 'fixed' : i ? 'fixed in the initial steady state' : e ? 'fixed in the ending steady state' : '')
      : (W[0] === 'initial' ? i : e) ? 'fixed' : ''
    return t ? <span className="ss-tag">{t}</span> : null
  }
  const held = { className: 'num held', title: 'Held at its value in the initial steady state' }
  const pHead = !differ || (W[0] === 'initial' && !both) ? 'Parameters found in the steady state' : 'Parameters found in the initial steady state'

  const varRow = (r: ValueRow) => (
    <tr key={r.name}>
      <td className="nm"><VarName name={r.name} /></td>
      <td className="ds">{plain(r.description)}{tag(r)}</td>
      {both ? (
        <>
          <td className="num"><Num v={r.initial} /></td>
          <td className="num"><Num v={r.ending} /></td>
          <td className="num"><Change r={r} /></td>
        </>
      ) : (
        <td className="num"><Num v={r.value} /></td>
      )}
    </tr>
  )
  const parRow = (r: ValueRow) => (
    <tr key={r.name}>
      <td className="nm"><VarName name={r.name} /></td>
      <td className="ds">{plain(r.description)}<span className="ss-tag">{r.written}</span></td>
      {both ? (
        <>
          <td className="num"><Num v={r.initial} /></td>
          <td {...held}><Num v={r.ending} /></td>
          <td {...held}>{r.unit === 'pp' ? '0 pp' : '0%'}</td>
        </>
      ) : (
        <td {...(W[0] === 'ending' && differ ? held : { className: 'num' })}><Num v={r.value} /></td>
      )}
    </tr>
  )

  // Downloads: the table as CSV or LaTeX, every row as shown.
  const header = both ? ['name', 'description', 'group', 'initial', 'ending', 'change', 'unit'] : ['name', 'description', 'group', 'value']
  const flat = rows.map(r =>
    both ? [r.name, plain(r.description), r.group, r.initial, r.ending, r.change, r.unit] : [r.name, plain(r.description), r.group, r.value],
  )
  const call = `steady_state_values(solved${ssArg(W) ? `; ${ssArg(W)}` : ''})`

  return (
    <div className={VIEW_GRID}>
      <section className="min-w-0">
        <FigHead title="Steady-state values" sub={`${whichWords(W)}.`} />
        {error ? <Failure error={error} /> : !data ? <Waiting /> : (
          <div className="overflow-x-auto">
            <table className="ss-t">
              <thead>
                <tr>
                  <th>Variable</th>
                  <th>Description</th>
                  {both ? (<><th className="num">Initial</th><th className="num">Ending</th><th className="num">Change</th></>) : <th className="num">Value</th>}
                </tr>
              </thead>
              <tbody>
                {groups.map(G => (
                  <Fragment key={G.g}>
                    <tr className="grp"><td colSpan={ncol}>{G.g}</td></tr>
                    {G.rs.map(varRow)}
                  </Fragment>
                ))}
                {typed.length > 0 && (
                  <>
                    <tr className="grp"><td colSpan={ncol}>Variables of each type of agent</td></tr>
                    <tr>
                      <td colSpan={ncol} style={{ padding: 0, border: 0 }}>
                        <table className="ss-t" style={{ margin: '2px 0 4px' }}>
                          <thead>
                            <tr>
                              <th>Variable</th><th>Description</th>
                              {types.map(t => <th key={t} className="num">Type {t}</th>)}
                            </tr>
                          </thead>
                          <tbody>
                            {bases.map(b => {
                              const first = typed.find(r => r.name.startsWith(`${b}__`))
                              return (
                                <tr key={b}>
                                  <td className="nm">{b}</td>
                                  <td className="ds">{plain(first?.description ?? '')}</td>
                                  {types.map(t => {
                                    const v = typed.find(r => r.name === `${b}__${t}`)
                                    return <td key={t} className="num"><Num v={v?.value} /></td>
                                  })}
                                </tr>
                              )
                            })}
                          </tbody>
                        </table>
                      </td>
                    </tr>
                  </>
                )}
                {params.length > 0 && (
                  <>
                    <tr className="grp"><td colSpan={ncol}>{pHead}</td></tr>
                    {params.map(parRow)}
                  </>
                )}
              </tbody>
            </table>
          </div>
        )}
        <CallLine call={call} />
      </section>
      <aside className={VIEW_PANEL}>
        <WhichControl o={o} value={ch.which} onChange={w => setCh({ which: w })} />
        <Downloads items={[
          { label: 'CSV', onClick: () => downloadText('steady_state_values.csv', toCsv(header, flat), 'text/csv') },
          { label: 'LaTeX', onClick: () => downloadText('steady_state_values.tex', toLatex(header, flat, both ? 'lllrrrl' : 'lllr'), 'text/x-tex') },
        ]} />
      </aside>
    </div>
  )
}
