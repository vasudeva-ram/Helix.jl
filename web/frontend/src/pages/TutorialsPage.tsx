// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { Link } from 'react-router-dom'
import './site.css'
import tutorialPane from '../assets/site/tutorial-pane.jpg'

// The Tutorials index. The look round of 2026-12-12
// (Helix-design/out/tutorials.html, PORTING.md section 4; text in REVIEW.md
// §57): the title "Tutorials" with a picture of a tutorial beside it, the ten
// models in four groups in series order, "New in this tutorial" as plain text
// beside a thin blue-green rule (labelled once for each group), and a closing
// band for instructors and contributors. No left rail. The title of a row is
// the link. Styles: pages/site.css (.tix2).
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
  { slug: 'rbc',           title: 'RBC, nonlinear',    het: false, source: 'rbc/RBC-Tutorial.md',                        desc: 'Baseline model with a representative agent. Demonstrates how a model is written in Helix: with explicit equations, named multipliers, envelope conditions, and a clearing equation for each market.', focus: 'How a model is written in Helix', builds: [] },
  { slug: 'krusell-smith', title: 'Krusell–Smith',     het: true,  source: 'krusell_smith/KrusellSmith-Tutorial.md',     desc: 'The RBC model with one change. The representative household is replaced by a distribution of households that face uninsurable idiosyncratic risk and a borrowing constraint. Introduces the heterogeneous agent.', focus: 'The heterogeneous agent, and calibration with STEADY()', builds: ['rbc'] },
  { slug: 'nonlinear-nk',  title: 'Nonlinear RANK',      het: false, source: 'nk/NK-Tutorial.md',                          desc: 'A simple RANK (Representative Agent New Keynesian) model with nominal rigidities and a Taylor rule. Dividends are transferred lump-sum to the household sector.', focus: 'Steady states with more equations than unknowns', builds: ['rbc'] },
  { slug: 'one-asset',     title: 'One-asset HANK',    het: true,  source: 'one-asset-hank/OneAssetHANK-Tutorial.md',    desc: 'A simple New Keynesian model with heterogeneous households, where labor choice is optimal.', focus: 'Labor supply as a choice of the heterogeneous household, the division of dividends and taxes among households, and calibration without closed forms', builds: ['krusell-smith', 'nonlinear-nk'] },
  { slug: 'two-asset-nk',  title: 'Two-asset RANK',      het: false, source: 'nk2/NK2-Tutorial.md',                        desc: 'A New Keynesian economy with capital, equity, and sticky wages, in which a representative household holds two assets. Prepares for the two-asset HANK model that follows.', focus: 'Calibration from aggregate targets: the steady state is given as targets, and the parameters are computed from them', builds: ['nonlinear-nk'] },
  { slug: 'two-asset',     title: 'Two-asset HANK',    het: true,  source: 'two-asset-hank/TwoAssetHANK-Tutorial.md',    desc: 'Households hold a liquid and an illiquid asset, so the distribution is on a two-dimensional grid.', focus: 'Extending to two endogenous states', builds: ['one-asset', 'two-asset-nk'] },
  { slug: 'two-beta',      title: 'Two-beta HANK',     het: true,  source: 'two-beta/TwoBeta-Tutorial.md',               desc: 'The one-asset HANK model with two types of households that differ in patience. A household\'s type never changes, so the type is a dimension of the distribution with no transitions.', focus: 'The identity transition matrix, and multiple states sharing a transition matrix', builds: ['krusell-smith', 'one-asset'] },
  { slug: 'tank',          title: 'TANK',              het: true,  source: 'tank/TANK-Tutorial.md',                      desc: 'Two household types in fixed proportions, written as a heterogeneous agent without a grid whose distribution has mass at two points only.', focus: 'A heterogeneous agent without a grid', builds: ['two-asset-nk', 'two-beta'] },
  { slug: 'olg',           title: 'OLG HANK',               het: true,  source: 'olg/OLG-Tutorial.md',                        desc: 'A Krusell–Smith model with an overlapping-generations household structure. Several generations are alive at the same time, and each household moves from one generation to the next as it ages.', focus: 'Heterogeneity dimensions with sub-stochastic transition matrices', builds: ['krusell-smith', 'two-beta'] },
  { slug: 'labor-search',  title: 'Labor-search HANK', het: true,  source: 'labor-search-hank/LaborSearch-Tutorial.md',  desc: 'The one-asset HANK model in which a household can also lose its job. The probabilities of moving between employment states change with the economy.', focus: 'Transition matrices containing endogenous variables', builds: ['one-asset'] },
]

/** The four sections of the index, in series order; `slugs` are consecutive in TUTORIALS. */
export const SECTIONS: { name: string; sentence: string; slugs: string[] }[] = [
  { name: 'Real business cycle models',
    sentence: 'These tutorials implement a real business cycle model in Helix, first with a representative household and then with heterogeneous households.',
    slugs: ['rbc', 'krusell-smith'] },
  { name: 'New Keynesian models',
    sentence: 'These tutorials implement a basic New Keynesian model in Helix, first with a representative household and then with heterogeneous households.',
    slugs: ['nonlinear-nk', 'one-asset'] },
  { name: 'Two-asset models',
    sentence: 'These tutorials show how agents who choose several assets are implemented in Helix, in a New Keynesian economy in which households hold two assets, first with a representative household and then with heterogeneous households.',
    slugs: ['two-asset-nk', 'two-asset'] },
  { name: 'Other dimensions of heterogeneity',
    sentence: 'These tutorials show how different kinds of heterogeneity can be implemented flexibly in Helix.',
    slugs: ['two-beta', 'tank', 'olg', 'labor-search'] },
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
    <li>
      <span className="num mono" aria-hidden="true">{number(t)}</span>
      <div className="main">
        <h3>
          <Link className="tt" to={href(t)}>{t.title}</Link>{' '}
          <span className={`chip ${t.het ? 'ha' : 'ra'}`}>{t.het ? 'heterogeneous agent' : 'representative agent'}</span>
        </h3>
        <p>{withCode(t.desc)}</p>
        <p className="bo">
          <span className="lab">Builds on</span>{' '}
          {t.builds.length
            ? t.builds.map(bySlug).map(b => (
                <span key={b.slug} className="b"><span className="mono">{number(b)}</span>&nbsp;<Link to={href(b)}>{b.title}</Link></span>
              ))
            : <span className="muted">The series starts here.</span>}
        </p>
      </div>
      <div className="new"><span className="lab">New in this tutorial</span>{withCode(t.focus)}</div>
    </li>
  )
}

export default function TutorialsPage() {
  return (
    <div className="sp tix2">
      <div className="wrap">
        <div className="tix-hero">
          <div>
            <h1>Tutorials</h1>
            <p className="standfirst">Each tutorial presents one model from the literature, derives its equations, and solves it in Helix.</p>
            <p className="lede">Every tutorial is presented with the Helix model beside it, so you can explore, change, and solve the model to understand it better. Each tutorial builds on previous tutorials, so this page can be used as a guide to DSGE modeling from the basics to the current frontier.</p>
            <p className="lede">If you are new to Helix, the page <Link to="/reference/writing-a-model">Writing a model in Helix</Link> provides a good introduction to the ideas behind modeling in Helix.</p>
          </div>
          <figure>
            {/* A stand-in: the tutorial page with the form as it was on 2026-12-11.
                Recorded again from the new form (PORTING.md, capture 6). */}
            <div className="shot">
              <div className="chrome"><i /><i /><i /><span>Tutorials · The one-asset HANK model</span></div>
              <img src={tutorialPane} alt="A tutorial page: the text of the one-asset HANK tutorial on the left, and the workspace with the model loaded on the right." />
            </div>
            <figcaption>The one-asset HANK tutorial, with its model open in the workspace beside the text.</figcaption>
          </figure>
        </div>

        {SECTIONS.map((s, si) => {
          const entries = s.slugs.map(bySlug)
          return (
            <section key={s.name} className="grp" aria-labelledby={`tix-s${si}`}>
              <div className="grp-head"><span className="grp-num" aria-hidden="true">{si + 1}</span><h2 id={`tix-s${si}`}>{s.name}</h2><p>{s.sentence}</p></div>
              <div className="tl-head" aria-hidden="true"><span /><span /><span className="lab">New in this tutorial</span></div>
              <ol className="tl" start={TUTORIALS.indexOf(entries[0]) + 1}>
                {entries.map(t => <TutorialRow key={t.slug} t={t} />)}
              </ol>
            </section>
          )
        })}
      </div>

      <div className="band full">
        <div className="wrap">
          <h2 className="h2">Teaching and contributing</h2>
          <div className="cols c2" style={{ marginTop: 28 }}>
            <div><h3>The tutorials in a course</h3><p>The tutorials explain the economics of each model rather than the numerical methods, which makes them suitable for a course in macroeconomics. The tutorial models are under the MIT License, and may be adapted and shared freely.</p></div>
            <div><h3>Contributing a model</h3><p>Models that Helix has not yet been tested on are very welcome. Where a model needs something new, Helix can be extended, and the model can be published as a tutorial under the name of its author.</p><p><Link to="/about/work-with-us">How to contribute</Link></p></div>
          </div>
        </div>
      </div>
    </div>
  )
}
