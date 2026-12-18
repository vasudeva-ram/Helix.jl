// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { Link } from 'react-router-dom'
import SectionPage from '../components/site/SectionPage'
import { SECTIONS, groupedPages } from '../site/ia'

// The Reference index. The look round of 2026-12-12
// (Helix-design/out/reference.html, PORTING.md section 4; new text in
// REVIEW.md §77): two cards first, the page a new reader reads first and the
// page that says how Helix solves a model, then every page of the rail in its
// group, the name as a link and its summary under it. The summaries are
// unchanged (Vasudeva's language pass, 2026-11-02, REVIEW.md §8). An unwritten
// page is greyed. Styles: pages/site.css (.refidx).

const SUMMARY: Record<string, string> = {
  '/reference/the-method':     'How Helix solves DSGE models: the sequence space, the reduction, the heterogeneous agent problem, the steady state, the Jacobian, and the two solution methods.',
  '/reference/the-literature': 'Short review of papers and methods that Helix draws from.',
  '/reference/writing-a-model': 'The ideas behind a Helix model: what you write and what Helix does, agents who interact in markets, and how heterogeneity is described.',
  '/reference/yaml':           'The model file: layout, options, and general guidance.',
  '/reference/parameters':     'How parameters are declared, and how Helix can find parameters to match target steady-state values.',
  '/reference/aggregates':     'Aggregate variables, markets, aggregate equations, leads and lags, and the paths of exogenous variables.',
  '/reference/agent-blocks':   'How an agent is written: its states, transitions, policies, constraints, definitions, and aggregates, where new agents enter, and the limits of this version.',
  '/reference/grids-and-distributions': 'How Helix builds the grids, the transition matrices, and the distribution of a heterogeneous agent.',
  '/reference/population-and-scaling': 'How Helix counts agents when some of them leave and new ones enter: the number of entrants, the growth factor, and what the aggregates measure.',
  '/reference/steady-state':   'The initial and ending steady states: pinning variables, searching for variables and parameters, and reusing saved steady states.',
  '/reference/solution':       'Solution methods, solvers, solution horizon, and options to turn features of the solve on or off.',
  '/reference/user-functions': 'How parts of a model can be written as Julia functions, and how to use them.',
  '/reference/solved-object':  'What a solve returns, and how to save and load it.',
  '/reference/figures':        'Standard Helix figures, options, interpretation, and Julia functions to generate them.',
  '/reference/julia-api':      'Helix Julia package functions to build, solve, save, plot, and diagnose models.',
  '/reference/errors':         'Messages that Helix prints, interpretation and resolution guidance.',
}

export default function ReferenceIndexPage() {
  const ref = SECTIONS.find(s => s.id === 'reference')!
  return (
    <SectionPage
      title="Reference"
      standfirst="The Reference describes how a model is written and how its results are read, the Julia package, and every message that Helix prints. The last group of pages describes how Helix solves a model, with the papers it draws on."
    >
      <div className="sp refidx">
        <div className="entry grid2 wide">
          <Link className="card go" to="/reference/writing-a-model">
            <p className="lab">Read this first</p>
            <h3>Writing a model in Helix</h3>
            <p>The ideas behind a Helix model. A model is a set of agents who interact in markets, and heterogeneity is one more state of an agent.</p>
            <pre className="code mini"><span className="k">agents</span>:{'\n'}  - <span className="k">agent_name</span>: "Firm"{'\n'}    <span className="k">policies</span>:{'\n'}      - <span className="k">policy</span>: "Ld"{'\n'}        <span className="k">expression</span>: "w = (1-α) * Z * K̃^α * Ld^(-α)"</pre>
            <div className="pair"><span>You write</span><span>the agents, their first-order conditions, the markets</span><span>Helix does</span><span>simplification of the model, the steady state, the Jacobians, the paths</span></div>
          </Link>
          <Link className="card go" to="/reference/the-method">
            <p className="lab">How Helix works</p>
            <h3>How Helix solves a model</h3>
            <p>Each stage of a solve, the method used at that stage, and the papers that the method comes from.</p>
            <ul className="algs">
              <li><b>Model reduction</b><span>The equations that must be solved together, found with the algorithm of Tarjan (1972)</span></li>
              <li><b>The heterogeneous agent problem</b><span>The endogenous grid method, with Anderson acceleration of the iteration</span></li>
              <li><b>The steady state</b><span>Newton's method on the reduced system, and the Levenberg–Marquardt method if Newton's method fails</span></li>
              <li><b>The Jacobian</b><span>Forward-mode automatic differentiation, and a backward pass over the distribution</span></li>
              <li><b>Perturbation</b><span>One linear solve for each shock</span></li>
              <li><b>Perfect foresight</b><span>Newton's method on the whole path, with GMRES for each step by default</span></li>
              <li><b>Distribution dynamics</b><span>The lottery method of Young (2010)</span></li>
            </ul>
          </Link>
        </div>

        <div className="ridx wide">
          {groupedPages(ref).map(g => (
            <section key={g.group} className="rg">
              <h2>{g.group}</h2>
              <ul>
                {g.pages.map(p => (
                  <li key={p.path}>
                    <Link to={p.path} className={p.stub ? 'stub' : undefined}>{p.label}</Link>
                    <p>{SUMMARY[p.path]}{p.stub && ' Not yet written.'}</p>
                  </li>
                ))}
              </ul>
            </section>
          ))}
        </div>
      </div>
    </SectionPage>
  )
}
