// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { Link } from 'react-router-dom'
import SectionPage from '../components/site/SectionPage'
import { SECTIONS, groupedPages } from '../site/ia'

// The Reference index (canvas 28a): every page on the settled rail, with a
// one-line summary and its state. Unwritten pages are greyed — the marks
// retire themselves as pages are written. Summaries from Vasudeva's language
// pass, 2026-11-02 (REVIEW.md §8); the search field arrives with W5.

const SUMMARY: Record<string, string> = {
  '/reference/the-method':     'How Helix solves DSGE models: the sequence space, the reduction, the heterogeneous agent problem, the steady state, the Jacobian, and the two solution methods.',
  '/reference/the-literature': 'Short review of papers and methods that Helix draws from.',
  '/reference/writing-a-model': 'The ideas behind a Helix model: what you write and what Helix does, agents who interact in markets, and how heterogeneity is described.',
  '/reference/yaml':           'The model file: layout, options, and general guidance.',
  '/reference/parameters':     'How parameters are declared, and how Helix can find parameters to match target steady-state values.',
  '/reference/aggregates':     'Aggregate variables, markets, aggregate equations, leads and lags, and the paths of exogenous variables.',
  '/reference/agent-blocks':   'How an agent is written: its states, transitions, policies, constraints, definitions, and aggregates, where new agents enter, and the limits of this version.',
  '/reference/grids-and-distributions': 'How Helix builds the grids, the transition matrices and the distribution of a heterogeneous agent.',
  '/reference/population-and-scaling': 'How Helix counts agents when some of them leave and new ones enter: the number of entrants, the growth factor, and what the aggregates measure.',
  '/reference/steady-state':   'The initial and ending steady states: pinning variables, searching for variables and parameters, and reusing saved steady states.',
  '/reference/solution':       'Solution methods, solvers, solution horizon, and options to turn features of the solve on or off.',
  '/reference/user-functions': 'How parts of a model can be written as Julia functions, and how to use them.',
  '/reference/solved-object':  'What a solve returns, and how to save and load it.',
  '/reference/figures':        'Standard Helix figures, options, interpretation, and Julia functions to generate them.',
  '/reference/julia-api':      'Helix Julia package functions to build, solve, save, plot, and diagnose models.',
  '/reference/errors':         'Messages that Helix prints, interpretation and resolution guidance.',
}

/** The page a reader new to Helix should read first. */
const READ_FIRST = '/reference/writing-a-model'

const TONES = [
  { rule: 'border-sea', text: '!text-sea', hover: 'hover:bg-sea-tint' },
  { rule: 'border-sea', text: '!text-sea', hover: 'hover:bg-sea-tint' },
  { rule: 'border-sea', text: '!text-sea', hover: 'hover:bg-sea-tint' },
]

export default function ReferenceIndexPage() {
  const ref = SECTIONS.find(s => s.id === 'reference')!
  const written = ref.pages.filter(p => !p.stub).length
  return (
    <SectionPage
      title="Reference"
      standfirst={
        written === ref.pages.length
          ? <>The Reference section describes how a model is written, and how to read the results. It also documents the Julia package, and every message that Helix prints. The last group of pages describes how Helix solves a model.</>
          : <>The reference documentation, in five groups. {written} of {ref.pages.length} pages are written;
            the rest are outlined and marked in the rail.</>
      }
    >
      {/* Version A (Docs/lookfeel/LOOK_AND_FEEL.md): each group in the colour
          order blue-green, oxblood, neutral; a row takes the group's tint on hover. */}
      {groupedPages(ref).map((g, gi) => {
        const tone = TONES[gi % TONES.length]
        return (
        <section key={g.group} className="mb-10">
          <div className={`eyebrow-accent pb-2.5 border-b-2 ${tone.rule} ${tone.text} mb-1`}>{g.group}</div>
          {g.pages.map(p => (
            <div key={p.path} className={`grid grid-cols-1 rail:grid-cols-[240px_1fr] gap-x-6 gap-y-1 py-3.5 px-3 -mx-3 rounded-wp border-b border-paper-inner items-baseline transition-colors ${tone.hover}`}>
              <div>
                <Link to={p.path} className={`font-spectral text-[18px] ${p.stub ? 'text-paper-mute' : 'text-ink hover:text-oxblood'}`}>
                  {p.label}
                </Link>
                {/* One page carries a tag (Vasudeva 2026-12-07). */}
                {READ_FIRST === p.path && (
                  <span className="block mt-1.5 w-fit font-plexmono text-[11px] uppercase tracking-[0.1em] text-sea bg-sea-tint border border-sea-border rounded-wp px-2 py-0.5">
                    Read this first
                  </span>
                )}
              </div>
              <div className={`text-[15.5px] leading-[1.65] ${p.stub ? 'text-paper-mute' : 'text-ink-body'}`}>
                {SUMMARY[p.path]}
                {p.stub && <span className="font-plexmono text-[11.5px] uppercase tracking-[0.1em] ml-2">not yet written</span>}
              </div>
            </div>
          ))}
        </section>
        )
      })}
    </SectionPage>
  )
}
