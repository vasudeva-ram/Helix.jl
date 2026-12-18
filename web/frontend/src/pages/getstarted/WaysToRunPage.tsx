// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import type { CSSProperties } from 'react'
import { Link } from 'react-router-dom'
import SectionPage from '../../components/site/SectionPage'

// Ways to run Helix. The look round of 2026-12-12
// (Helix-design/out/ways-to-run.html, PORTING.md section 4; text in REVIEW.md
// §57): three columns with small drawings (not screenshots), a model.yaml
// that moves between the three ways, the sizes of two tutorial models drawn
// against the limit of the servers, the other limits as a definition list,
// and the installation as three numbered rows in the closing band. Styles:
// pages/site.css (.wtr2).
//
// The numbers are those of the hosted site (Helix-hosted, feat/hosted-site):
// the memory estimate of web/front/lib/estimate.mjs, refused above 18 GB, and
// the 30-minute solve (Vasudeva, D6, 2026-11-05); 60 solves an hour from one
// address, counted over the last hour (D8.6, "for now"; web/front/lib/
// sessions.mjs). If a limit changes, this page changes with it. The install
// commands and the measured times are those of LAUNCH v4 chunk 5
// (Docs/chunk5_design.md, rulings of 2026-12-07); they were on the page
// before this round and are kept word for word, since the mockup had
// placeholders for them. The times on Linux and Windows are added when the
// install tests have run.
//
// Other pages, and the workspace, link to #install, #low-memory, #local and
// #package; #two-ways, #moving, #size and #other are kept as well.

const HEADINGS = [
  { id: 'two-ways', label: 'Three ways to run Helix' },
  { id: 'moving', label: 'Moving a model between interfaces' },
  { id: 'size', label: 'Model size limits on Helix servers' },
  { id: 'other', label: 'Other limits on Helix servers' },
  { id: 'install', label: 'Installing Helix' },
]

const Pre = ({ lang, children }: { lang: string; children: string }) => (
  <pre className="code"><span className="lang">{lang}</span>{children}</pre>
)

function MiniWorkspace({ address }: { address: string }) {
  return (
    <div className="mini-win" aria-hidden="true">
      <div className="mw-bar"><i /><i /><i /><span>{address}</span></div>
      <div className="mw-body">
        <span className="tab on">Build</span><span className="tab">Monitor</span><span className="tab">Results</span>
        <div className="lines"><b /><b /><b style={{ width: '60%' }} /></div>
      </div>
    </div>
  )
}

// The sizes are in millions of grid points × periods; the axis runs to 11 million.
const AXIS = 11
const pct = (x: number) => `${(100 * x / AXIS).toFixed(1)}%`
const SIZES = [
  { name: 'One-asset HANK tutorial', detail: '3,500 grid points × 300 periods · one constraint', size: 1.05, limit: 10.8, label: '1.05 million',
    title: 'One-asset HANK tutorial: 3,500 grid points × 300 periods = 1.05 million. One inequality constraint: the limit is about 10.8 million.' },
  { name: 'Two-asset HANK tutorial', detail: '10,500 grid points × 300 periods · two constraints', size: 3.2, limit: 9.4, label: '3.2 million',
    title: 'Two-asset HANK tutorial: 10,500 grid points × 300 periods, about 3.2 million. Two inequality constraints: the limit is about 9.4 million.' },
  { name: 'The largest model with one constraint', detail: '36,000 grid points × 300 periods', size: 10.8, limit: 10.8, label: '10.8 million', inside: true,
    title: 'An agent with one borrowing constraint and 36,000 grid points, over 300 periods: 10.8 million, at the limit.' },
]

export default function WaysToRunPage() {
  return (
    <SectionPage
      title="Ways to run Helix"
      standfirst="Helix can be used on this website with nothing to install, or installed on your own computer. In every case a model is a single YAML file, and the same file works in all three ways."
      headings={HEADINGS}
    >
      <div className="sp wtr2">
        <section className="sec" id="two-ways" aria-label="Three ways to run Helix">
          <div className="ways3">
            <div className="way">
              <div className="viz"><MiniWorkspace address="helixmacro.org/workspace" /><p className="viz-cap">Solved on Helix servers</p></div>
              <h2>In the browser, on Helix servers</h2>
              <p>Models are built and solved in the workspace on this website, with nothing to install.</p>
              <ul className="facts">
                <li>All tutorials, ready to be solved.</li>
                <li>Models up to about 10 million grid points × periods.</li>
                <li>Up to 30 minutes for each solve.</li>
              </ul>
              <p className="act"><Link className="btn btn-primary" to="/workspace">Open the workspace</Link></p>
            </div>
            <div className="way">
              <div className="viz"><MiniWorkspace address="localhost" /><p className="viz-cap">Solved on your own computer</p></div>
              <h2>In the browser, on your own computer</h2>
              <p>The same workspace, with the solve running on your own computer. The model never leaves that computer.</p>
              <ul className="facts">
                <li>Models as large as the computer allows, with no time limit.</li>
                <li>Parts of a model written as Julia functions.</li>
                <li>Saved steady states.</li>
              </ul>
              <p className="act"><a className="btn btn-line" href="#install">How to install Helix</a></p>
            </div>
            <div className="way">
              <div className="viz">
                <div className="mini-win repl" aria-hidden="true">
                  <div className="mw-bar"><i /><i /><i /><span>Julia</span></div>
                  <pre><span className="p">julia&gt;</span> using Helix{'\n'}<span className="p">julia&gt;</span> m = build_model("model.yaml"){'\n'}<span className="p">julia&gt;</span> <span className="cur" /></pre>
                </div>
                <p className="viz-cap">Called from Julia code</p>
              </div>
              <h2>As a Julia package</h2>
              <p>Models are built and solved from Julia code. This is the natural way to use Helix within an existing project.</p>
              <ul className="facts">
                <li>The same installed copy as the local workspace.</li>
                <li>Every figure of the workspace, drawn by a Julia function.</li>
                <li>The full flexibility of Julia around the model.</li>
              </ul>
              <p className="act"><a className="btn btn-line" href="#package">Using Helix from Julia</a></p>
            </div>
          </div>
        </section>

        <section className="sec" id="moving">
          <div className="rulebar" />
          <h2>Moving a model between interfaces</h2>
          <p className="measure">All three ways read the same YAML file, which defines the whole model. A model can be moved from one to another at any time, and this is a normal way to work with Helix.</p>
          <div className="flow" aria-hidden="true">
            <div className="node">The workspace<br /><span>on Helix servers</span></div>
            <div className="node">The workspace<br /><span>on your computer</span></div>
            <div className="node">Julia code<br /><span>on your computer</span></div>
            <div className="track"><span className="file mono">model.yaml</span></div>
          </div>
          <p className="measure">For example, a model can be written in the workspace on this website and downloaded as a YAML file. The same file can then be solved on your own computer, either in the workspace or in Julia with <code>build_model("model.yaml")</code>. In the other direction, a YAML file written in a text editor can be loaded into the workspace on this website, and checked and solved there.</p>
          <p className="measure">A model that uses a function file can be solved only on an installed copy of Helix. When such a model is moved, the function file is moved together with the YAML file.</p>
        </section>

        <section className="sec" id="size">
          <div className="rulebar" />
          <h2>Model size limits on Helix servers</h2>
          <p className="measure">Each solve on Helix servers has a limited amount of memory. Before a solve starts, the website checks the size of the model, and a model that is too large is refused. The size is the number of grid points of the heterogeneous agent times the number of periods. The largest size accepted depends on the number of inequality constraints, such as borrowing constraints, in the problem of the agent.</p>
          <figure className="sizes">
            <div className="sz-head" aria-hidden="true"><span className="mono">0</span><span className="mono" style={{ left: pct(5) }}>5 million</span><span className="mono" style={{ left: pct(10) }}>10 million</span></div>
            {SIZES.map(s => (
              <div key={s.name} className="sz" title={s.title}>
                <p className="nm">{s.name}<span>{s.detail}</span></p>
                <div className="trk" style={{ '--half': pct(5) } as CSSProperties}>
                  <i className="lim" style={{ left: pct(s.limit) }} />
                  <b style={{ width: pct(s.size) }} />
                  <em className={s.inside ? 'in' : undefined} style={{ left: pct(s.size) }}>{s.label}</em>
                </div>
              </div>
            ))}
            <figcaption>The size of two tutorial models, and the limit for their number of inequality constraints (the vertical mark).</figcaption>
          </figure>
          <table className="t lims">
            <thead><tr><th scope="col">Inequality constraints</th><th scope="col">Largest size, in grid points × periods</th></tr></thead>
            <tbody>
              <tr><td>None or one</td><td>about 10.8 million</td></tr>
              <tr><td>Two</td><td>about 9.4 million</td></tr>
              <tr><td>Three</td><td>about 8.0 million</td></tr>
            </tbody>
          </table>
          <p className="measure">A model has at most one heterogeneous agent on a grid. If it also has heterogeneous agents without a grid, their few points are added. A model without a heterogeneous agent, such as the RBC model, is well within the limit, and so is every tutorial model.</p>
          <details className="more">
            <summary>How the limit is set</summary>
            <p>Each solve on Helix servers can use up to 18 GB of memory. The memory that a model needs is known only once the model is solved. The website therefore estimates it from the model file before the solve starts, with the following rule of thumb:</p>
            <p className="formula mono">memory in GB ≈ 2.8 + 1.4 × (millions of grid points × periods) + 2.0 × (inequality constraints beyond the first)</p>
            <p>The rule of thumb was fitted to measurements of the tutorial models on Helix servers, and it gives a little more memory than each of them used. For a model that also has heterogeneous agents without a grid, the last two terms are added up over the agents. A model whose estimate is above 18 GB is refused, even if it would need less than 18 GB in practice. Such a model can be solved on an installed copy of Helix, where the only limit is the memory of the computer.</p>
          </details>
        </section>

        <section className="sec" id="other">
          <div className="rulebar" />
          <h2>Other limits on Helix servers</h2>
          <dl className="lim-list">
            <dt>Time</dt>
            <dd><p>A solve can run for up to 30 minutes. A solve that takes longer is stopped.</p></dd>
            <dt>Number of solves</dt>
            <dd>
              <p>Up to 60 solves can be started from one internet address in any one-hour period.</p>
              <p className="small muted">This is not a lifetime limit. Each solve stops counting one hour after it started. Computers on the same network, such as a university network, may share one internet address, and then the 60 solves an hour are shared among them. When many people use the website at the same time, a solve may wait before it starts, or the website may ask for the solve to be started again later.</p>
            </dd>
            <dt>Julia functions</dt>
            <dd>
              <p>A model that uses a function file (<code>function_file:</code>) is refused.</p>
              <p className="small muted">Running code sent over the internet is not safe on shared servers. Such a model can be solved on an installed copy of Helix.</p>
            </dd>
            <dt>Saved steady states</dt>
            <dd>
              <p>Helix servers load only the steady states that Helix has saved for its tutorial models (<code>use: saved</code>).</p>
              <p className="small muted">A steady state saved in a <code>.helixss</code> file can be loaded only on an installed copy of Helix. A steady state solved on this website can be downloaded, and loaded later on your own computer.</p>
            </dd>
          </dl>
          <p className="measure small">Models that are refused are accompanied by a message that explains why. The messages are listed in <Link to="/reference/errors">Errors and messages</Link>.</p>
        </section>

        <div className="band" id="install">
          <h2 className="h2">Installing Helix</h2>
          <p className="measure">Helix is a Julia package. It is installed once, with the package manager of Julia. After installation, Helix can be used through the workspace in the browser or as a Julia package. Both use the same installed copy.</p>
          <p className="need"><span>Requirements</span><em>Julia 1.12, on macOS, Linux, or Windows. Julia can be downloaded from <a href="https://julialang.org/downloads/" target="_blank" rel="noreferrer">julialang.org</a>.</em></p>
          <ol className="steps">
            <li className="around">
              <div className="code"><Pre lang="Julia">{'using Pkg\nPkg.add("Helix")'}</Pre></div>
              <div>
                <h3>The installation</h3>
                <p>In Julia, the commands below install Helix and the packages that it uses.</p>
                <p>The installation takes several minutes. Most of this time is spent at the end, when Julia compiles Helix. On a computer with 12 GB of memory or more, Helix also solves each tutorial model once while it is compiled, so that the compiled code of the tutorial models is kept. On a Mac with 16 GB of memory, this step took about 7 minutes, used a peak of 6.3 GB of memory, and took 624 MB of disk space. It runs again after each update of Helix.</p>
                <p>When the tutorial models were solved during the installation, the first solve of a tutorial model in each Julia session compiles for less than five seconds. Any other model still compiles its own code on its first solve in each session. For example, the calibrated versions of the Krusell-Smith and one-asset HANK models are not compiled during the installation. When they are run on a Mac without prior compilation, the first solve takes about 16 and 24 seconds respectively. With prior compilation, and for every solve after the first one, they take about 5 and 8.5 seconds respectively.</p>
                <p>On an installed copy of Helix, a model can use Julia functions written for it. The model file gives the name of the function file in its <code>function_file:</code> field. This works both in the workspace and in Julia.</p>
              </div>
            </li>
            <li className="around" id="local">
              <div className="code"><Pre lang="Julia">{'using Helix\nHelix.serve()'}</Pre></div>
              <div>
                <h3>The workspace on your computer</h3>
                <p>The workspace is started from Julia, and opens in the browser at the address that it prints. It is the same workspace as on this website. The difference is that models are solved on your own computer instead of on Helix servers.</p>
                <p>Helix takes about half a minute to start when the tutorial models were solved during the installation. When they were not, Helix takes from one to several minutes to start. The workspace then opens in the browser, at <code>http://127.0.0.1:2048</code>. If another program already uses this address, Helix uses the next free port, and prints the address that it uses. The Julia window must stay open while the workspace is in use. Ctrl+C in the Julia window stops Helix.</p>
                <p>In the workspace on your computer, a model can use a function file, and it can load a steady state saved in a <code>.helixss</code> file. The function file is chosen in the workspace.</p>
              </div>
            </li>
            <li id="package">
              <div>
                <h3>Helix as a Julia package</h3>
                <p>A model is built from its YAML file and solved from Julia code. This is useful when a solve is one step of a longer piece of work, such as a loop over parameter values, a set of experiments, or the figures for a paper. The result of a solve is a Julia object, so its paths can be used in further Julia code.</p>
                <p>Helix solves a model faster when Julia has several threads. Julia starts with one thread, unless it is started with more.</p>
                <p><Link to="/reference/julia-api">Julia API</Link></p>
              </div>
              <div>
                <Pre lang="Shell">{'julia --threads=auto'}</Pre>
                <h4>Solving a model</h4>
                <Pre lang="Julia">{'julia> using Helix\njulia> model  = build_model("model.yaml");\njulia> solved = solve_model(model);\njulia> solved.sequences.K'}</Pre>
                <h4>Solving a model in stages</h4>
                <Pre lang="Julia">{'julia> ss   = get_steady_state(model);\njulia> J    = get_jacobian(ss);\njulia> pert = solve_perturbation(ss, J);\njulia> pf   = solve_transition(ss, J);'}</Pre>
              </div>
            </li>
          </ol>

          <h3 className="mark" id="low-memory">Installing Helix on a computer with less than 12 GB of memory</h3>
          <p className="measure">Helix reads the memory of the computer when it is compiled. On a computer with less than 12 GB of memory, Helix is compiled without solving the tutorial models, and it prints a notice that says so. The installation needs no other command on such a computer. Helix works in full, but the first solve of each model in a Julia session takes longer. The limit of 12 GB comes from tests of the installation: the compilation with all tutorial models did not finish on computers with 8 GB of memory, and it finished on computers with 14 GB and 16 GB.</p>
          <p className="measure">The choice that Helix makes can be replaced by a setting. The setting is changed in Julia, and Julia must then be restarted. For example, the commands below choose the setting <code>"none"</code>:</p>
          <Pre lang="Julia">{'using Helix\nHelix.set_precompile_tutorials("none")'}</Pre>
          <p className="measure">Julia compiles Helix again the next time that Helix is loaded. Without a setting, Helix chooses <code>"all"</code> on a computer with 12 GB of memory or more, and <code>"none"</code> on a computer with less. The three settings, measured on a Mac with 16 GB of memory, are the following:</p>
          <div className="scroll">
            <table className="t settings">
              <thead><tr>
                <th scope="col">Setting</th>
                <th scope="col">Tutorial models solved during the compilation</th>
                <th scope="col">Compilation</th>
                <th scope="col">Peak memory</th>
                <th scope="col">Disk space</th>
              </tr></thead>
              <tbody>
                <tr><td><code>"all"</code></td><td>all tutorials</td><td>about 7 minutes</td><td>6.3 GB</td><td>624 MB</td></tr>
                <tr><td><code>"light"</code></td><td>RBC and Krusell-Smith</td><td>about 2 minutes</td><td>6.5 GB</td><td>187 MB</td></tr>
                <tr><td><code>"none"</code></td><td>none</td><td>about 30 seconds</td><td>1.4 GB</td><td>8 MB</td></tr>
              </tbody>
            </table>
          </div>
          <p className="measure">On a Mac, <code>"light"</code> needs as much memory as <code>"all"</code>. Only <code>"none"</code> reduces the memory that the compilation needs. With <code>"light"</code>, the first solve in each session of a tutorial model other than RBC and Krusell-Smith compiles for 25 seconds to one minute, and for about three minutes for the two-asset HANK model. With <code>"none"</code>, the first solve in each session of every tutorial model compiles for one to two minutes, and for about four minutes for the two-asset HANK model.</p>
        </div>
      </div>
    </SectionPage>
  )
}
