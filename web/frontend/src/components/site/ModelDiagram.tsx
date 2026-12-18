// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// The landing page's picture of a model (DRAFT, 2026-11-07, for Vasudeva to
// judge): one model drawn as Helix sees it — agents of three kinds, each
// written the same way, meeting in markets. It shows the fourth message of
// the opening (agents of different kinds combine in one model) without
// words. Drawn in the site's tokens; no data, no figure.

const CARD_X = 14, CARD_W = 226, CARD_H = 84
const PILL_X = 298, PILL_W = 108, PILL_H = 34

const AGENTS = [
  { y: 44,  title: 'Households', sub: 'heterogeneous · OLG', glyph: 'dist' as const },
  { y: 148, title: 'Firms',      sub: 'two types',                  glyph: 'two' as const },
  { y: 252, title: 'Government', sub: 'representative',             glyph: 'one' as const },
]
const MARKETS = [
  { y: 69,  label: 'Labor' },
  { y: 173, label: 'Assets' },
  { y: 277, label: 'Goods' },
]
// Which agent trades in which market (agent index → market indices).
const LINKS: [number, number][] = [[0, 0], [0, 1], [0, 2], [1, 0], [1, 1], [1, 2], [2, 1]]

// A wealth distribution in miniature: mass at the borrowing limit, then a hump.
const BARS = [26, 9, 14, 19, 21, 19, 16, 12, 9, 6, 4, 3, 2]

function Glyph({ kind, x, y }: { kind: 'dist' | 'two' | 'one'; x: number; y: number }) {
  if (kind === 'dist') {
    const base = y + 30
    return (
      <g className="fill-oxblood">
        {BARS.map((h, i) => <rect key={i} x={x + i * 4.4} y={base - h} width={3.4} height={h} />)}
        <line x1={x - 2} x2={x + BARS.length * 4.4} y1={base + 0.5} y2={base + 0.5} className="stroke-ink-faint" strokeWidth={1} />
      </g>
    )
  }
  if (kind === 'two') {
    return (
      <g className="fill-oxblood">
        <circle cx={x + 18} cy={y + 15} r={10} />
        <circle cx={x + 42} cy={y + 18} r={6.5} className="fill-oxblood-border" />
      </g>
    )
  }
  return <circle cx={x + 28} cy={y + 15} r={8.5} className="fill-ink-faint" />
}

export default function ModelDiagram() {
  return (
    <figure className="m-0">
      <svg viewBox="0 0 420 352" className="w-full h-auto" role="img"
           aria-label="A model drawn as agents and markets: heterogeneous households with a life cycle, firms of two types, and a representative government, connected to the labor, asset, and goods markets.">
        <text x={CARD_X} y={26} className="fill-paper-mute font-plexmono" fontSize={10.5} letterSpacing="0.12em">AGENTS</text>
        <text x={PILL_X} y={26} className="fill-paper-mute font-plexmono" fontSize={10.5} letterSpacing="0.12em">MARKETS</text>

        {LINKS.map(([a, m]) => {
          const y1 = AGENTS[a].y + CARD_H / 2, y2 = MARKETS[m].y + PILL_H / 2
          const x1 = CARD_X + CARD_W, x2 = PILL_X
          return <path key={`${a}-${m}`} d={`M${x1},${y1} C${x1 + 30},${y1} ${x2 - 30},${y2} ${x2},${y2}`}
                       className="stroke-paper-mute" strokeWidth={1} fill="none" />
        })}

        {AGENTS.map(a => (
          <g key={a.title}>
            <rect x={CARD_X} y={a.y} width={CARD_W} height={CARD_H} rx={6}
                  className="fill-paper-2 stroke-paper-rule" strokeWidth={1} />
            <Glyph kind={a.glyph} x={CARD_X + 16} y={a.y + 24} />
            <text x={CARD_X + 92} y={a.y + 38} className="fill-ink font-spectral" fontSize={17}>{a.title}</text>
            <text x={CARD_X + 92} y={a.y + 58} className="fill-ink-muted font-plexmono" fontSize={10.5}>{a.sub}</text>
          </g>
        ))}

        {MARKETS.map(m => (
          <g key={m.label}>
            <rect x={PILL_X} y={m.y} width={PILL_W} height={PILL_H} rx={PILL_H / 2}
                  className="fill-paper stroke-ink-faint" strokeWidth={1} />
            <text x={PILL_X + PILL_W / 2} y={m.y + 22} textAnchor="middle" className="fill-ink font-spectral" fontSize={15}>{m.label}</text>
          </g>
        ))}
      </svg>
      <figcaption className="text-[13.5px] leading-[1.6] text-ink-muted mt-2 max-w-[46ch]">
        One model in Helix: heterogeneous households with a life cycle, firms of two types, and a government,
        meeting in three markets. Each agent is written in the same way.
      </figcaption>
    </figure>
  )
}
