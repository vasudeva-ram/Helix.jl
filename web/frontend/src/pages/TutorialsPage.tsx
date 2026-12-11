// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { Link } from 'react-router-dom'

// The Tutorials index (design notes §2.12; redesigned 2026-11-17 from the
// mockup Docs/lookfeel/mockups/tutorials-index.html). The ten models in four
// sections, in series order; each section opens with a rule above its heading
// and one sentence. One badge only — the agent type. Each entry names the
// tutorials it builds on (each tutorial's "Associated Models" line). The right
// column is "New in this tutorial", as on the tutorial pages. The title is the
// link and covers the row. Styles: the .tix block in index.css.
// Version A (Docs/lookfeel/LOOK_AND_FEEL.md, 2026-12-03): blue-green marks a
// heterogeneous agent, in the badge and in the "New in this tutorial" box.
//
// TUTORIALS is shared: `desc` is each tutorial page's standfirst, `focus` its
// "New in this tutorial" line, and the order and titles drive "Tutorial n of
// 10" and the previous and next links. Changing them changes those pages too.

export interface TutorialEntry {
  slug: string
  title: string
  het: boolean
  desc: string
  focus: string
  /** The tutorial's Markdown file, relative to tutorials/. Its model file
      is the .yaml of the same name beside it. */
  source: string
  /** Slugs of the tutorials this one assumes (its "Associated Models" line). */
  builds: string[]
}

export const TUTORIALS: TutorialEntry[] = [
  { slug: 'rbc',           title: 'RBC, nonlinear',    het: false, source: 'rbc/RBC-Tutorial.md',                        desc: 'Baseline model with a representative agent. It shows how a model is written in Helix: with explicit equations, named multipliers, envelope conditions, and a clearing equation for each market.', focus: 'How a model is written in Helix', builds: [] },
  { slug: 'krusell-smith', title: 'Krusell–Smith',     het: true,  source: 'krusell_smith/KrusellSmith-Tutorial.md',     desc: 'The RBC model with one change. The representative household is replaced by a distribution of households that face uninsurable idiosyncratic risk and a borrowing constraint. It introduces the heterogeneous agent.', focus: 'The heterogeneous agent, and calibration with STEADY()', builds: ['rbc'] },
  { slug: 'nonlinear-nk',  title: 'Nonlinear RANK',      het: false, source: 'nk/NK-Tutorial.md',                          desc: 'A simple RANK (Representative Agent New Keynesian) model with nominal rigidities and a Taylor rule. Dividends are transferred lump-sum to the household sector.', focus: 'Steady states with more equations than unknowns', builds: ['rbc'] },
  { slug: 'one-asset',     title: 'One-asset HANK',    het: true,  source: 'one-asset-hank/OneAssetHANK-Tutorial.md',    desc: 'A simple New Keynesian model with heterogeneous households, where labor choice is optimal.', focus: 'Labor supply as a choice of the heterogeneous household, the division of dividends and taxes among households, and calibration without closed forms', builds: ['krusell-smith', 'nonlinear-nk'] },
  { slug: 'two-beta',      title: 'Two-beta HANK',     het: true,  source: 'two-beta/TwoBeta-Tutorial.md',               desc: 'The one-asset HANK model with two types of households that differ in patience. A household\'s type never changes, so the type is a dimension of the distribution with no transitions.', focus: 'The identity transition matrix, and multiple states sharing a transition matrix', builds: ['krusell-smith', 'one-asset'] },
  { slug: 'tank',          title: 'TANK',              het: true,  source: 'tank/TANK-Tutorial.md',                      desc: 'Two household types in fixed proportions. They are written as a heterogeneous agent without a grid, whose distribution has mass at two points only.', focus: 'A heterogeneous agent without a grid', builds: ['nonlinear-nk', 'two-beta'] },
  { slug: 'olg',           title: 'OLG HANK',               het: true,  source: 'olg/OLG-Tutorial.md',                        desc: 'A Krusell–Smith model with an overlapping-generations household structure. Several generations are alive at the same time, and each household moves from one generation to the next as it ages.', focus: 'Heterogeneity dimensions with sub-stochastic transition matrices', builds: ['krusell-smith', 'two-beta'] },
  { slug: 'labor-search',  title: 'Labor-search HANK', het: true,  source: 'labor-search-hank/LaborSearch-Tutorial.md',  desc: 'The one-asset HANK model in which a household can also lose its job. The probabilities of moving between employment states change with the economy.', focus: 'Transition matrices containing endogenous variables', builds: ['one-asset'] },
  { slug: 'two-asset-nk',  title: 'Two-asset RANK',      het: false, source: 'nk2/NK2-Tutorial.md',                        desc: 'A New Keynesian economy with capital, equity, and sticky wages, in which a representative household holds two assets. It prepares for the two-asset HANK model that follows.', focus: 'Calibration from aggregate targets: the steady state is given as targets, and the parameters are computed from them', builds: ['nonlinear-nk'] },
  { slug: 'two-asset',     title: 'Two-asset HANK',    het: true,  source: 'two-asset-hank/TwoAssetHANK-Tutorial.md',    desc: 'Households hold a liquid and an illiquid asset, so the distribution is on a two-dimensional grid.', focus: 'Extending to two endogenous states', builds: ['one-asset', 'two-asset-nk'] },
]

/** The four sections of the index, in series order; `slugs` are consecutive in TUTORIALS. */
const SECTIONS: { name: string; sentence: string; slugs: string[] }[] = [
  { name: 'Real business cycle models',
    sentence: 'Implement a real business cycle model in Helix, first with a representative household and then with heterogeneous households.',
    slugs: ['rbc', 'krusell-smith'] },
  { name: 'New Keynesian models',
    sentence: 'Implement a basic New Keynesian model in Helix, first with a representative household and then with heterogeneous households.',
    slugs: ['nonlinear-nk', 'one-asset'] },
  { name: 'Other dimensions of heterogeneity',
    sentence: 'Explore how different types of heterogeneity can be implemented flexibly in Helix.',
    slugs: ['two-beta', 'tank', 'olg', 'labor-search'] },
  { name: 'Two-asset models',
    sentence: 'See how agents choosing multiple assets can be implemented in Helix with a New Keynesian economy in which households hold two assets, first with a representative household and then with heterogeneous households.',
    slugs: ['two-asset-nk', 'two-asset'] },
]

export function AgentChip({ het }: { het: boolean }) {
  return het ? (
    <span className="font-plexmono text-[11px] uppercase tracking-[0.1em] text-sea border border-sea-border bg-sea-tint rounded-wp px-[7px] py-[2px] whitespace-nowrap">Heterogeneous agent</span>
  ) : (
    <span className="font-plexmono text-[11px] uppercase tracking-[0.1em] text-sea border border-sea-border bg-sea-tint rounded-wp px-[7px] py-[2px] whitespace-nowrap">Representative agent</span>
  )
}

const bySlug = (slug: string) => TUTORIALS.find(t => t.slug === slug)!
const number = (t: TutorialEntry) => String(TUTORIALS.indexOf(t) + 1).padStart(2, '0')
const href = (t: TutorialEntry) => `/tutorials/${t.slug}`

/** The text with each FUNCTION() set as code, as on the tutorial pages. */
function withCode(s: string) {
  return s.split(/\b([A-Z][A-Z_]*\(\))/g).map((part, i) => (i % 2 ? <code key={i}>{part}</code> : part))
}

function TutorialRow({ t }: { t: TutorialEntry }) {
  return (
    <li className="tix-row">
      <span className="tix-num" aria-hidden="true">{number(t)}</span>
      <div>
        <div className="tix-th">
          <h3 className="tix-ttl">
            <Link className="tix-t" to={href(t)} aria-describedby={`tix-d-${t.slug}`}>{t.title}</Link>
          </h3>
          <AgentChip het={t.het} />
        </div>
        <p className="tix-desc" id={`tix-d-${t.slug}`}>{withCode(t.desc)}</p>
        <p className="tix-builds">
          <span className="tix-lbl">Builds on:</span>
          {t.builds.length ? (
            t.builds.map(bySlug).map(b => (
              <Link key={b.slug} to={href(b)}>
                <span className="n">{number(b)}</span>
                <span className="nm">{b.title}</span>
              </Link>
            ))
          ) : (
            <><span className="none" aria-hidden="true">–</span><span className="sr-only">none</span></>
          )}
        </p>
      </div>
      <p className={`tix-focus ${t.het ? 'het' : 'rep'}`}><span className="tix-lbl">New in this tutorial</span>{withCode(t.focus)}</p>
    </li>
  )
}

export default function TutorialsPage() {
  return (
    // The page is read, so it is on paper (LOOK_AND_FEEL.md, backgrounds).
    <div className="bg-paper min-h-[calc(100vh-62px)]">
    <div className="tix px-5 rail:px-[76px] pt-10 pb-16 rail:pt-[46px] rail:pb-[72px] max-w-[1400px]">
      <div className="eyebrow !text-ink-label mb-2.5">Tutorials</div>
      <h1 className="wp-title mb-4">Example tutorial models</h1>
      <p className="tix-stand">
        Each tutorial covers the economics of one model, derives its equations, and solves the model in Helix step by step.
        Reading the tutorials in order is a good way to learn how a model is written and solved in Helix.
        A reader who needs help with a specific feature can go directly to the model that covers it; each entry identifies the tutorials the model builds on.
        A reader who is new to Helix can first read the page <Link to="/reference/writing-a-model" className="wp-link">Writing a model in Helix</Link>, which explains the ideas behind every model on this page.
      </p>

      {SECTIONS.map((s, si) => {
        const entries = s.slugs.map(bySlug)
        return (
          <section key={s.name} className="tix-sec" aria-labelledby={`tix-s${si}`}>
            <div className="tix-sec-head">
              <h2 className="tix-sec-name" id={`tix-s${si}`}>{s.name}</h2>
              <p className="tix-sec-sent">{s.sentence}</p>
              <span className="tix-ch" aria-hidden="true">New in this tutorial</span>
            </div>
            <ol start={TUTORIALS.indexOf(entries[0]) + 1}>
              {entries.map(t => <TutorialRow key={t.slug} t={t} />)}
            </ol>
          </section>
        )
      })}
    </div>
    </div>
  )
}
