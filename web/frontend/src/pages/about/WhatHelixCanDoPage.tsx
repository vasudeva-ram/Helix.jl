// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { Fragment, type ReactNode } from 'react'
import { Link } from 'react-router-dom'
import SectionPage from '../../components/site/SectionPage'

// What Helix can do (canvas 29a, design notes §2.10). Rewritten 2026-11-07
// at Vasudeva's request, in the register of How to contribute: the models
// Helix solves (three kinds of agents and their combinations), the five kinds
// of transition, the agent problem, the solution methods; then what needs
// testing, and what comes next (one list since 2026-12-16: the next steps
// and the open problems together, Vasudeva), which lead to How to
// contribute. Content outline: Vasudeva 2026-11-07 (REVIEW.md §13).
// Time-varying demographics is now named under "What comes next" (it was
// kept off the page by an earlier ruling, OPEN-ITEMS #9; Vasudeva asked for
// the missing OLG features to be noted; preview decisions, 22).

// The look round of 2026-12-14: the page in the look of the redesigned pages
// (the oxblood tick over each section, the named items as a definition grid,
// the way to How to contribute as the closing band). No mockup was drawn for
// this page; the text is unchanged. Styles: pages/site.css (.sp, .deflist).

const SECTIONS = [
  { id: 'models', label: 'The models Helix solves' },
  { id: 'transitions', label: 'Transitions between states' },
  { id: 'problem', label: 'The problem of the agent' },
  { id: 'methods', label: 'Solution methods' },
  { id: 'next', label: 'What comes next' },
]

function Section({ id, children }: { id: string; children: ReactNode }) {
  const label = SECTIONS.find(s => s.id === id)!.label
  return (
    <section id={id} className="sec">
      <div className="rulebar" />
      <h2>{label}</h2>
      {children}
    </section>
  )
}

/** A short list of named items: a name, then a few sentences. */
function Items({ rows }: { rows: { title: string; body: ReactNode }[] }) {
  return (
    <dl className="deflist">
      {rows.map(r => (
        <Fragment key={r.title}>
          <dt>{r.title}</dt>
          <dd>{r.body}</dd>
        </Fragment>
      ))}
    </dl>
  )
}

const See = ({ id, children }: { id: string; children: ReactNode }) =>
  <a href={`#${id}`}>{children}</a>

export default function WhatHelixCanDoPage() {
  return (
    <SectionPage
      eyebrow={null}
      title="What Helix can do"
      standfirst="This page describes the models that Helix can solve today, and the work that remains."
      headings={SECTIONS}
    >
      <div className="sp whcd2">
      <div className="measure">
        <p>
          In Helix, a model is a set of agents who interact in markets.
          An agent is described by its states, by how it moves between them, and by the problem it solves.
          Helix uses the same kind of description for every agent, from a representative household to a
          population of households that differ in their assets and their age.
        </p>
      </div>

      <Section id="models">
        <div className="measure">
          <p>Helix solves models built from three kinds of agents, and models that combine them.</p>
        </div>
        <Items rows={[
          { title: 'Representative agents', body: <>
            <p>
              A representative agent stands in for a whole group of identical agents, such as all households or all firms.
              Its problem is solved once, and there is no distribution to keep track of.
              The real business cycle (RBC) model and the New Keynesian model are built from representative agents.
            </p>
            <p>
              This kind also covers reduced forms of heterogeneity, in which a few groups each behave as one agent.
              The two-agent (TANK) model is an example.
              One group of households saves, and the other spends all of its income each period.
              In Helix, the households of such a model are written as one agent whose population sits at a few points,
              and whose type never changes.
              No grid is needed.
            </p>
          </> },
          { title: 'Heterogeneous agents', body: <>
            <p>
              A heterogeneous agent is a large population of agents of the same kind who differ in their states.
              For example, households can differ in their assets and in their productivity.
              Helix places the agent on a grid, and keeps track of how the population is distributed over that grid.
              The Krusell–Smith model, the one-asset and two-asset HANK models, and the HANK model with labor search are examples.
            </p>
            <p>
              An agent can have at most two endogenous states, such as holdings of two different assets.
              An agent can have several exogenous states, such as productivity or employment status.
              Support for more than two endogenous states is planned for a later version of Helix
              (see <See id="next">What comes next</See>).
            </p>
          </> },
          { title: 'Overlapping generations', body: <>
            <p>
              In an overlapping-generations (OLG) model, age is one more state of the agent.
              Each period, agents move to the next age, and some of them leave the economy, for example at death.
              The mass that leaves enters again as newborn agents.
              The model file says where newborns enter: at which age, in which exogenous states, and at which point
              of the asset grid.
              Helix handles the accounting of this exit and entry.
            </p>
            <p>
              The OLG HANK tutorial, which adds a life cycle to the Krusell–Smith model, is an example.
              Demographics that change over time are not supported yet (see <See id="next">What comes next</See>).
            </p>
          </> },
          { title: 'Combinations', body: <>
            <p>
              Since every agent is described in the same way, the three kinds can be combined in one model.
              For example, a HANK model can have a life cycle.
              A model can also have heterogeneous households and two types of firms, or a representative household
              and two types of firms.
            </p>
            <p>
              At present, one agent in a model can be on a grid.
              The other agents are representative agents, or agents with a few types and no grid.
              The tutorials cover some of these combinations.
              Others have been tested only on small test models.
            </p>
          </> },
        ]} />
      </Section>

      <Section id="transitions">
        <div className="measure">
          <p>
            A transition describes how an agent moves from one state to another between periods.
            Helix handles five kinds of transition.
            One agent can combine several of them, one for each of its states.
            The first four are the kinds of transition matrix described in{' '}
            <Link to="/reference/agent-blocks#kinds-of-transition">Agent blocks</Link>.
          </p>
        </div>
        <Items rows={[
          { title: 'Ergodic', body: <>The agent moves between states with fixed probabilities, and every state can be reached from every other. Productivity is the usual example. In the long run, the share of agents in each state does not depend on where they started.</> },
          { title: 'Frozen', body: <>The agent never changes state. A permanent type is the usual example, such as the two groups of households in the TANK model. The shares of the types are given in the model file.</> },
          { title: 'Leaky', body: <>Some of the population leaves each period, so the probabilities of moving to the next states sum to less than one. Age is the usual example: agents move to the next age, and some of them die. Helix returns the mass that leaves as newborns.</> },
          { title: 'Dynamic', body: <>The probabilities depend on aggregate variables of the model. In the HANK model with labor search, the probability that an unemployed household finds a job depends on the job-finding rate, which changes with the state of the economy. Helix rebuilds the transition in every period, and includes it in the sequence-space Jacobian.</> },
          { title: 'Chosen by the agent', body: <>The agent chooses its next state. The choice of how much to save is the usual example: the household chooses its assets for the next period. The chosen value usually lies between two points of the grid, so Helix divides the mass between the nearest points (the method of Young, 2010). This version of Helix does this for one or two such states.</> },
        ]} />
      </Section>

      <Section id="problem">
        <div className="measure">
          <p>
            The problem of an agent is written in economic terms: its states, its first-order conditions, its
            constraints with their multipliers, its envelope conditions, and the aggregates it contributes to.
            Helix builds the solution method from these equations, so no solver code needs to be written.
          </p>
          <p>
            Helix inverts the first-order conditions to build the endogenous grid method.
            Each occasionally binding constraint is written as an inequality with a named multiplier. In this version, the inequality is a lower bound on a state that the agent chooses, such as a borrowing limit.
            At every point of the grid, Helix checks every combination of binding and slack constraints.
            The policies are interpolated over the grid of the states of the agent.
            The distribution of agents is then moved forward period by period, and every aggregate is computed from it.
          </p>
        </div>
      </Section>

      <Section id="methods">
        <div className="measure">
          <p>
            Helix offers two solution methods.
            Both start from the same model file, and both use the sequence-space Jacobian.
          </p>
        </div>
        <Items rows={[
          { title: 'Perturbation', body: <>A first-order approximation of the model around its steady state. The impulse responses are linear in the size of the shock.</> },
          { title: 'Perfect foresight', body: <>The full nonlinear transition path after a shock. Agents learn of the shock when it happens, and know the path of the economy from then on. The responses are not linear in the size of the shock.</> },
        ]} />
        <div className="measure">
          <p>
            The models of the <Link to="/tutorials">tutorials</Link> are solved with these methods.
          </p>
        </div>
      </Section>

      <Section id="next">
        <div className="measure">
          <p>
            The following problems are the next steps in the development of Helix.
            None of them is part of this version.
          </p>
        </div>
        <Items rows={[
          { title: 'More than two endogenous states', body: <>At present, an agent can have at most two endogenous states, as in the two-asset HANK model. An agent with three or more endogenous states, such as holdings of three different assets, is not supported yet.</> },
          { title: 'A second agent on a grid', body: <>At present, one agent in a model can be on a grid. A model with both heterogeneous households and heterogeneous firms needs two.</> },
          { title: 'Demographics that change over time', body: <>Helix solves OLG models whose population structure is constant. Paths of mortality or fertility rates, and shocks to them, are not supported yet.</> },
          { title: 'Aggregate occasionally binding constraints', body: <>These are constraints that bind for the economy as a whole, such as a lower bound on the nominal interest rate. Helix handles occasionally binding constraints in the problem of an agent. The aggregate case is a different problem.</> },
          { title: 'Discrete choice', body: <>Some household problems, such as problems with discrete choices, cannot be solved directly with the endogenous grid method.</> },
          { title: 'Global solutions', body: <>These are solutions that do not rely on the economy staying near a steady state. How to compute them in the sequence space is an open question.</> },
          { title: 'Bayesian estimation', body: <>The estimation of the parameters of a model from data, by Bayesian methods.</> },
        ]} />
      </Section>

      <div className="band">
        <h2 className="h2">Contributing</h2>
        <p className="measure">
          At this stage, the most useful contribution to Helix is a published model replicated in Helix.
          Work on one of the problems under <See id="next">What comes next</See> is welcome once it has been
          agreed on GitHub. The page <Link to="/about/work-with-us">How to contribute</Link> describes both.
        </p>
      </div>
      </div>
    </SectionPage>
  )
}
