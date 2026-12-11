// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { Link } from 'react-router-dom'
import SectionPage from '../../components/site/SectionPage'

// About Helix (canvas 12a, design notes §4.10). Rewritten in chunk 4
// (2026-12-03, REVIEW.md §41c) from Vasudeva's own text: four paragraphs and
// the origin line, the two other About pages beside them, and the map of the
// site in a band below. The creator note, the methods links and the citation
// are on the landing page and are not repeated here (Vasudeva 2026-12-03).
// First page in the version A colours (cream, oxblood, and the blue-green
// `sea`); adopt site-wide if they hold.

const CARDS = [
  { title: 'The tutorials', rule: 'border-sea', body: 'Each tutorial works through one model, and introduces one new part of Helix. Most tutorials build on one or two earlier ones. Each tutorial opens beside the workspace, with its model file loaded.', link: 'Browse the tutorials →', to: '/tutorials' },
  { title: 'The workspace', rule: 'border-sea', body: 'The workspace has three tabs. In Build, a model is written with a form, or loaded from a YAML file. Monitor shows the progress of the solve, stage by stage. Results shows the paths of the variables and the steady state.', link: 'Open the workspace →', to: '/workspace' },
  { title: 'The Reference section', rule: 'border-sea', body: 'The Reference section describes each part of the model file, and the Julia package. It also lists every message that Helix prints, with what to do about it.', link: 'Reference →', to: '/reference' },
  { title: 'How Helix works', rule: 'border-sea', body: <>The page <Link to="/reference/the-method" className="wp-link">Solution method</Link> describes what Helix does with a model, stage by stage: the steady state, the Jacobians, and the two solution methods. The page <Link to="/reference/the-literature" className="wp-link">The literature</Link> lists the papers that Helix builds on.</>, link: 'Solution method →', to: '/reference/the-method' },
]

const MORE = [
  { title: 'What Helix can do', body: 'The page describes the models that Helix solves today, and planned features and capabilities.', to: '/about', tone: 'bg-sea-tint border-sea' },
  { title: 'How to contribute', body: 'The page describes two ways to help with Helix: contributing a model, and sending feedback.', to: '/about/work-with-us', tone: 'bg-sea-tint border-sea' },
]

export default function AboutHelixPage() {
  return (
    <SectionPage eyebrow={null} title="About Helix">
      {/* At full width the two cards float right and the text runs around them
          to the right margin (Vasudeva's trial, 2026-12-03). Narrower, the
          cards follow the text. */}
      <div className="flow-root mb-14">
        <More className="hidden rails:block float-right w-[360px] ml-12 mb-6 mt-1.5" />
        <p className="wp-standfirst max-w-none mb-5">
          Helix is a free, open-source platform for solving dynamic stochastic general equilibrium (DSGE)
          models with sequence-space methods.
          Its guiding philosophy is simple: <em className="refrain">focus on the economics</em> — the agents, their decisions, the constraints they face, and the markets in
          which they interact.
        </p>
        <p className="wp-prose max-w-none mb-4">
          Helix is built around a modular and composable architecture.
          Researchers can start with a simple model and add complexity one step at a time, without
          rebuilding the numerical machinery underneath.
          Helix brings modern advances in macroeconomic modeling together in one sequence-space framework,
          which accommodates a range of model structures, from representative-agent to
          overlapping-generations economies.
        </p>
        <p className="wp-prose max-w-none mb-4">
          Helix is written entirely in Julia, and combines flexibility with computational speed.
          Models can be built and solved in the browser, on this website or on a local computer, or
          programmatically through the Helix Julia package.
        </p>
        <p className="wp-prose max-w-none mb-7">
          Helix is designed for teaching as much as for research.
          An extensive collection of tutorials illustrates how different economic mechanisms and model
          structures are written in Helix, which makes modern macroeconomic modeling easier to learn, to
          experiment with, and to teach.
        </p>
        <p className="wp-prose max-w-none italic border-l-[3px] border-sea pl-5 overflow-hidden">
          Helix was conceived and developed by Vasudeva Ramaswamy during his postdoctoral fellowship at the
          Institute for Macroeconomic and Policy Analysis (IMPA) at American University, with financial and
          institutional support from the Institute.
        </p>
        <More className="rails:hidden mt-10" />
      </div>

      {/* The band runs to the edges of the page and down to the footer. */}
      <section className="bg-band-warm border-t border-band-warmrule -mx-5 rail:-mx-[56px] xl:-mx-[76px] -mb-8 rail:-mb-[46px] px-5 rail:px-[56px] xl:px-[76px] pt-11 pb-14">
        <h2 className="wp-title text-[27px] mb-2">How this site is organized</h2>
        <p className="wp-lede mb-7">Most readers start with a tutorial, and read the other sections as they need them.</p>
        <div className="grid gap-x-8 gap-y-8 rail:grid-cols-2 rails:grid-cols-4">
          {CARDS.map(c => (
            <div key={c.to} className={`border-t-2 ${c.rule} pt-4`}>
              <h3 className="wp-h3 mb-2">{c.title}</h3>
              <p className="text-[15px] leading-[1.7] text-ink-body mb-3">{c.body}</p>
              <Link to={c.to} className="wp-link text-[15px]">{c.link}</Link>
            </div>
          ))}
        </div>
      </section>
    </SectionPage>
  )
}

/** The two other About pages, as tinted cards. */
function More({ className = '' }: { className?: string }) {
  return (
    <aside className={className}>
      <div className="eyebrow mb-3.5">More about Helix</div>
      <div className="grid gap-4 rail:grid-cols-2 rails:grid-cols-1">
        {MORE.map(m => (
          <Link
            key={m.to}
            to={m.to}
            className={`group block border-t-[3px] ${m.tone} rounded-b-wp-lg px-5 pt-4 pb-5`}
          >
            <div className="font-spectral text-[19px] text-ink mb-1.5 group-hover:underline underline-offset-4">
              {m.title} →
            </div>
            <p className="text-[15px] leading-[1.6] text-ink-body">{m.body}</p>
          </Link>
        ))}
      </div>
    </aside>
  )
}
