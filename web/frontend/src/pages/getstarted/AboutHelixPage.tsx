// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { Link } from 'react-router-dom'
import SectionPage from '../../components/site/SectionPage'
import { GITHUB_URL } from '../../site/ia'
import { useHelixVersion } from '../../hooks/useServerMode'
import { bibtex, AUTHOR_SITE } from '../../lib/citation'
import authorPhoto from '../../assets/landing/author.webp'

// About Helix. The look round of 2026-12-12 (Helix-design/out/about.html,
// PORTING.md section 4; text in REVIEW.md §77): the refrain as the opening
// statement, what Helix is built for (one column for each reader), who builds
// Helix, the citation and the license, and the map of
// the site in the closing band. The acknowledgement of the Institute for
// Macroeconomic and Policy Analysis is on this page and on no other. Styles:
// pages/site.css (.about).

const HEADINGS = [
  { id: 'a-econ', label: 'Focus on the economics' },
  { id: 'a-for', label: 'What Helix is built for' },
  { id: 'a-who', label: 'Who builds Helix' },
  { id: 'a-cite', label: 'How to cite Helix' },
  { id: 'a-map', label: 'How this site is organized' },
]

export default function AboutHelixPage() {
  const BIBTEX = bibtex(useHelixVersion())
  return (
    <SectionPage
      title="About Helix"
      standfirst="Helix is a free, open-source solver for dynamic stochastic general equilibrium (DSGE) models, written in Julia. It solves every model in sequence space, from representative-agent models to heterogeneous-agent and overlapping-generations models."
      headings={HEADINGS}
    >
      <div className="sp about">
        <section className="sec" id="a-econ">
          <div className="refrain-grid">
            <p className="big">Focus on the economics.<br /><span>Let Helix handle the numerical work.</span></p>
            <div>
              <p>A model in Helix is described through its agents, their decisions, the constraints they face, and the markets in which they interact. Helix orders the equations, finds the steady state, computes the Jacobians, and solves for the paths.</p>
              <p>Helix is built so that a model can start simple and grow one step at a time, without rebuilding the numerical machinery underneath. A representative agent is the simplest case of the same description, and heterogeneity is one more state of an agent.</p>
            </div>
          </div>
        </section>

        <section className="sec" id="a-for">
          <div className="rulebar" />
          <h2>What Helix is built for</h2>
          <div className="cols c3">
            <div><h3>Research</h3><p>Helix makes it possible to try an idea in a heterogeneous-agent model without first writing the numerical methods. A model is a single file, which makes it easy to share with a coauthor or a referee.</p></div>
            <div><h3>Teaching</h3><p>An extensive collection of tutorials shows how economic mechanisms and model structures are written in Helix. Each tutorial explains the economics of one model, with the model open in the workspace beside it.</p></div>
            <div><h3>Central banks and policy institutions</h3><p>Helix solves models by perturbation, with the full nonlinear path available as a setting. An installed copy of Helix solves a confidential model entirely on your own computer.</p></div>
          </div>
        </section>

        <section className="sec" id="a-who">
          <div className="rulebar" />
          <h2>Who builds Helix</h2>
          <div className="who">
            <img className="ph-img" src={authorPhoto} width={140} height={140} alt="Vasudeva Ramaswamy" />
            <div>
              <p className="name">Vasudeva Ramaswamy</p>
              <p className="muted small" style={{ marginBottom: 14 }}><a href={AUTHOR_SITE}>vasudeva-ram.github.io</a></p>
              <p>Helix is written and maintained by Vasudeva Ramaswamy, Assistant Professor at Centro de Investigación y Docencia Económicas (CIDE) in Mexico City. He previously led the implementation and code development of the core macroeconomic model at the Institute for Macroeconomic and Policy Analysis in Washington, DC.</p>
              <p>Helix was conceived and developed by Vasudeva Ramaswamy during his postdoctoral fellowship at the Institute for Macroeconomic and Policy Analysis (IMPA) at American University, with financial and institutional support from the Institute.</p>
            </div>
          </div>
        </section>

        <section className="sec" id="a-cite">
          <div className="rulebar" />
          <h2>How to cite Helix</h2>
          <div className="cite-grid">
            <div>
              <p>Work that uses Helix should cite the software and the version used, so results can be reliably reproduced. An academic paper describing Helix is forthcoming.</p>
              <pre className="code"><span className="lang">BibTeX</span>{BIBTEX}</pre>
            </div>
            <div className="block lic">
              <h3>License</h3>
              <p>Helix is free software under the GNU Affero General Public License, version 3. The tutorial models are under the MIT License, so a model that starts from one of them can be used on any terms. Model files and results that users write are not covered by the license of Helix.</p>
              <p><a href={GITHUB_URL} target="_blank" rel="noreferrer">Source code on GitHub</a></p>
            </div>
          </div>
        </section>

        <div className="band" id="a-map">
          <h2 className="h2">How this site is organized</h2>
          <p className="muted" style={{ maxWidth: '60ch' }}>Most readers start with a tutorial, and read the other sections as they need them.</p>
          <div className="cols c4" style={{ marginTop: 28 }}>
            <div><h3>The tutorials</h3><p>Each tutorial works through one model and introduces one new part of Helix, with the model loaded in the workspace beside it.</p><p><Link to="/tutorials">Browse the tutorials</Link></p></div>
            <div><h3>The workspace</h3><p>In Build, a model is written with a form or loaded from a YAML file. Monitor shows each stage of the solve. Results shows the paths and the steady states.</p><p><Link to="/workspace">Open the workspace</Link></p></div>
            <div><h3>The Reference</h3><p>The Reference describes each part of the model file and the Julia package, and lists every message that Helix prints.</p><p><Link to="/reference">Reference</Link></p></div>
            <div><h3>How Helix works</h3><p>The page Solution method describes each stage of a solve. The literature lists the papers that Helix builds on.</p><p><Link to="/reference/the-method">Solution method</Link></p></div>
          </div>
        </div>
      </div>
    </SectionPage>
  )
}
