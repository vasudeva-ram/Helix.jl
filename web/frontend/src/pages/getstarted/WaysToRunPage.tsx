// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { Link } from 'react-router-dom'
import SectionPage from '../../components/site/SectionPage'
import { CodeBlock } from '../../components/shared/DocLayout'

// Ways to run Helix (design notes §4.8; redesigned 2026-11-19 from the
// approved mockup Docs/lookfeel/get-started.html, copy in REVIEW.md §23).
// Two panels (without installing | installed on your computer), each with a
// Features list and its action; then moving models between the three
// interfaces; how large a model can run on our servers; the other limits on
// our servers; installing Helix, then the workspace on your computer and the
// Julia package. Styles: the .wtr block in index.css.
//
// The numbers are those of the hosted site (Helix-hosted, feat/hosted-site):
// the memory estimate of web/front/lib/estimate.mjs, refused above 18 GB, and
// the 30-minute solve (Vasudeva, D6, 2026-11-05); 60 solves an hour from one
// address, counted over the last hour (D8.6, "for now"; web/front/lib/
// sessions.mjs). If a limit changes, this page changes with it. The install
// commands and the measured times are those of LAUNCH v4 chunk 5
// (Docs/chunk5_design.md on chunk5/package, rulings of 2026-12-07); the times
// on Linux and Windows are added when its install tests have run.
//
// Other pages link to #install, #low-memory, #local and #package.

const C = ({ children }: { children: string }) => <code className="code-inline">{children}</code>

/** The two-way arrow of the picture: across on a wide screen, down on a phone. */
function Arrows() {
  const s = { fill: 'none', stroke: 'currentColor', strokeWidth: 1.1, strokeLinecap: 'round', strokeLinejoin: 'round' } as const
  return (
    <div>
      <svg className="h" width="40" height="14" viewBox="0 0 40 14"><path d="M5 7h30M9.5 2.5 5 7l4.5 4.5M30.5 2.5 35 7l-4.5 4.5" {...s} /></svg>
      <svg className="v" width="14" height="26" viewBox="0 0 14 26"><path d="M7 4v18M2.5 8.5 7 4l4.5 4.5M2.5 17.5 7 22l4.5-4.5" {...s} /></svg>
    </div>
  )
}

function Code({ lang, title, children }: { lang: string; title?: string; children: string }) {
  return (
    <div className="wtr-code">
      {title && <h4>{title}</h4>}
      <CodeBlock lang={lang}>{children}</CodeBlock>
    </div>
  )
}

export default function WaysToRunPage() {
  return (
    <SectionPage
      title="Ways to run Helix"
      standfirst="Helix can be used on this website, with nothing to install, or installed on your own computer. In both cases, a model is a single YAML file, and the same file can be used on this website and on your own computer."
      headings={[
        { id: 'two-ways', label: 'Two ways to use Helix' },
        { id: 'moving', label: 'Moving models between interfaces' },
        { id: 'size', label: 'Size limits on our servers' },
        { id: 'other', label: 'Other limits on our servers' },
        { id: 'install', label: 'Installing Helix' },
        { id: 'low-memory', label: 'Installing Helix on a computer with little memory', sub: true },
        { id: 'local', label: 'Using the workspace on your computer', sub: true },
        { id: 'package', label: 'Using Helix as a Julia package', sub: true },
      ]}
    >
      <div className="wtr">
        <section className="wtr-doors" id="two-ways" aria-label="Two ways to use Helix">
          <div className="wtr-door">
            <h2>Use Helix without installing</h2>
            <p className="wtr-lead">The workspace on this website runs in your browser. Models are solved on our servers, so there is nothing to install.</p>
            <h3 className="wtr-feat">Features</h3>
            <ul>
              <li>Write models on the website, or load saved YAML files directly.</li>
              <li>Solve models with up to about 10 million grid points × periods, for up to 30 minutes per solve.</li>
              <li>Access all tutorials and teaching materials.</li>
            </ul>
            <p className="wtr-see"><a className="wtr-link" href="#size">Size limits on our servers</a></p>
            <div className="wtr-acts">
              <Link className="wtr-btn dark" to="/workspace">Open the workspace</Link>
              <Link className="wtr-link" to="/tutorials">Start from a tutorial</Link>
            </div>
          </div>
          <div className="wtr-door">
            <h2>Install Helix on your computer</h2>
            <p className="wtr-lead">Models are solved on your own computer. An installed copy of Helix can be used through the same workspace in your browser, or as a Julia package.</p>
            <h3 className="wtr-feat">Features</h3>
            <ul>
              <li>Use custom Julia functions to extend the capabilities of Helix.</li>
              <li>Solve models with no time limit.</li>
              <li>Run models as large as your computer allows.</li>
              <li>Load steady states that you have saved.</li>
            </ul>
            <p className="wtr-needs">Installation requires Julia 1.12, on macOS, Linux or Windows.</p>
            <div className="wtr-acts">
              <a className="wtr-btn light" href="#install">How to install Helix</a>
            </div>
          </div>
        </section>

        <section className="wtr-sec" id="moving" aria-labelledby="h-moving">
          <h2 id="h-moving">Moving models between interfaces</h2>
          <p className="wtr-p">
            Helix has three interfaces: the workspace on this website, the same workspace on your own computer, and the Julia package.
            All three read the same model file, a YAML file that holds the whole model.
            A model can therefore be moved from one interface to another at any time.
            This is a normal way to work with Helix.
          </p>
          <div className="wtr-flow" aria-hidden="true">
            <div className="end">The workspace on this website<span>solved on our servers</span></div>
            <Arrows />
            <div className="file">model.yaml</div>
            <Arrows />
            <div className="end">Helix on your computer<span>the workspace, or the Julia package</span></div>
          </div>
          <p className="wtr-p">
            For example, a model can be written in the workspace on this website and downloaded as a YAML file.
            The same file can then be solved on your own computer, either in the workspace or in Julia with <C>{'build_model("model.yaml")'}</C>.
            In the other direction, a YAML file written in a text editor can be loaded into the workspace on this website, and checked and solved there.
          </p>
          <p className="wtr-p">
            A model that uses a function file can be solved only on an installed copy of Helix.
            When such a model is moved, the function file must be moved together with the YAML file.
          </p>
        </section>

        <section className="wtr-sec" id="size" aria-labelledby="h-size">
          <h2 id="h-size">Size limits on our servers</h2>
          <p className="wtr-p">
            Each solve on our servers has a limited amount of memory.
            Before a solve starts, the website checks the size of the model, and a model that is too large is refused.
            The size of a model is measured in grid points × periods.
          </p>
          <p className="wtr-p">
            The number of grid points is the number of points in the grid of the heterogeneous agent.
            It is the product of the sizes of all the state variables of the agent.
            The number of periods is the horizon <C>T</C> over which the model is solved.
            For example, an agent with 500 asset points and 7 productivity states has 3,500 grid points.
            Over 300 periods, this is 1.05 million grid points × periods.
          </p>
          <p className="wtr-p">The largest size accepted depends on the number of inequality constraints, such as borrowing constraints, in the problem of the agent:</p>
          <table className="wtr-sizes">
            <thead><tr><th scope="col">Inequality constraints</th><th scope="col">Largest size, in grid points × periods</th></tr></thead>
            <tbody>
              <tr><td>None or one</td><td>about 10.8 million</td></tr>
              <tr><td>Two</td><td>about 9.4 million</td></tr>
              <tr><td>Three</td><td>about 8.0 million</td></tr>
            </tbody>
          </table>
          <p className="wtr-p">
            For example, an agent with one borrowing constraint and 36,000 grid points can be solved over 300 periods.
            A model has at most one heterogeneous agent on a grid. If it also has heterogeneous agents without a grid, their few points are added.
            A model without a heterogeneous agent, such as the RBC model, is well within the limit.
          </p>
          <p className="wtr-p">
            Every tutorial model is well within the limit.
            The largest is the two-asset HANK model.
            It has 10,500 grid points (50 × 70 × 3), 300 periods and two inequality constraints, so its size is about 3.2 million grid points × periods.
          </p>
          <div className="wtr-how">
            <details>
              <summary>
                <svg width="10" height="10" viewBox="0 0 10 10" aria-hidden="true"><path d="M3.5 1.5 7 5 3.5 8.5" fill="none" stroke="currentColor" strokeWidth="1.2" strokeLinecap="round" strokeLinejoin="round" /></svg>
                How the limit is set
              </summary>
              <p>
                Each solve on our servers can use up to 18 GB of memory.
                The memory that a model needs is known only once the model is solved.
                The website therefore estimates it from the model file before the solve starts, with the following rule of thumb:
              </p>
              <p className="wtr-formula">memory in GB ≈ 2.8 + 1.4 × (millions of grid points × periods) + 2.0 × (inequality constraints beyond the first)</p>
              <p>
                The rule of thumb was fitted to measurements of the tutorial models on our servers, and it gives a little more memory than each of them used.
                For a model that also has heterogeneous agents without a grid, the last two terms are added up over the agents.
                A model whose estimate is above 18 GB is refused, even if it would need less than 18 GB in practice.
                Such a model can be solved on an installed copy of Helix, where the only limit is the memory of your computer.
              </p>
            </details>
          </div>
        </section>

        <section className="wtr-sec" id="other" aria-labelledby="h-other">
          <h2 id="h-other">Other limits on our servers</h2>
          <dl className="wtr-limits">
            <div>
              <dt>Time</dt>
              <dd><p className="val">A solve can run for up to 30 minutes. A solve that takes longer is stopped.</p></dd>
            </div>
            <div>
              <dt>Number of solves</dt>
              <dd>
                <p className="val">Up to 60 solves can be started from one internet address in any one-hour period.</p>
                <p className="exp">
                  This is not a lifetime limit.
                  Each solve stops counting one hour after it started.
                  Computers on the same network, such as a university network, may share one internet address, and then the 60 solves an hour are shared among them.
                  When many people use the website at the same time, a solve may wait before it starts, or the website may ask you to try again later.
                </p>
              </dd>
            </div>
            <div>
              <dt>Julia functions</dt>
              <dd>
                <p className="val">A model that uses a function file (<C>function_file:</C>) is refused.</p>
                <p className="exp">
                  Running code sent over the internet is not safe on shared servers.
                  Such a model can be solved on an installed copy of Helix.
                </p>
              </dd>
            </div>
            <div>
              <dt>Saved steady states</dt>
              <dd>
                <p className="val">Our servers load only the steady states that Helix has saved for its tutorial models (<C>use: saved</C>).</p>
                <p className="exp">
                  A steady state that you saved yourself, as a <C>.helixss</C> file, can be loaded only on an installed copy of Helix.
                  A steady state solved on this website can be downloaded, and loaded later on your own computer.
                </p>
              </dd>
            </div>
          </dl>
          <p className="wtr-p">
            Models that are refused will be accompanied by an explanatory message.
            The messages are listed in <Link className="wtr-link" to="/reference/errors">Errors and messages</Link>.
          </p>
        </section>

        <section className="wtr-sec" id="install" aria-labelledby="h-install">
          <h2 id="h-install">Installing Helix</h2>
          <p className="wtr-p wtr-intro">
            Helix is a Julia package.
            It is installed once, with the package manager of Julia.
            After installation, Helix can be used through the workspace in your browser or as a Julia package.
            Both use the same installed copy.
          </p>
          <dl className="wtr-needs-dl">
            <dt>You need</dt>
            <dd>Julia 1.12, on macOS, Linux or Windows. Julia can be downloaded from <a className="wtr-link" href="https://julialang.org/downloads/" target="_blank" rel="noreferrer">julialang.org</a>.</dd>
          </dl>
          <p className="wtr-p">In Julia, the commands below install Helix and the packages that it uses:</p>
          <Code lang="Julia">{`using Pkg\nPkg.add("Helix")`}</Code>
          <p className="wtr-p">
            The installation takes several minutes.
            Most of this time is spent at the end, when Julia compiles Helix.
            On a computer with 12 GB of memory or more, Helix also solves each tutorial model once while it is compiled, so that the compiled code of the tutorial models is kept.
            On a Mac with 16 GB of memory, this step took about 7 minutes, used a peak of 6.3 GB of memory, and took 624 MB of disk space.
            It runs again after each update of Helix.
          </p>
          <p className="wtr-p">
            When the tutorial models were solved during the installation, the first solve of a tutorial model in each Julia session compiles for less than five seconds.
            A model of your own still compiles its own code on its first solve in each session.
            For example, the calibrated versions of the Krusell-Smith and one-asset HANK models are not compiled during the installation.
            When they are run on a Mac without prior compilation, the first solve takes about 16 and 24 seconds respectively.
            With prior compilation, and for every solve after the first one, they take about 5 and 8.5 seconds respectively.
          </p>
          <p className="wtr-p">
            On an installed copy of Helix, a model can use Julia functions that you write.
            The model file gives the name of the function file in its <C>function_file:</C> field.
            This works both in the workspace and in Julia.
          </p>

          <div className="wtr-sub" id="low-memory">
            <h3>Installing Helix on a computer with less than 12 GB of memory</h3>
            <p className="wtr-p">
              Helix reads the memory of the computer when it is compiled.
              On a computer with less than 12 GB of memory, Helix is compiled without solving the tutorial models, and it prints a notice that says so.
              The installation needs no other command on such a computer.
              Helix works in full, but the first solve of each model in a Julia session takes longer.
              The limit of 12 GB comes from tests of the installation: the compilation with all tutorial models did not finish on computers with 8 GB of memory, and it finished on computers with 14 GB and 16 GB.
            </p>
            <p className="wtr-p">
              The choice that Helix makes can be replaced by a setting.
              The setting is changed in Julia, and Julia must then be restarted.
              For example, the commands below choose the setting <C>"none"</C>:
            </p>
            <Code lang="Julia">{`using Helix\nHelix.set_precompile_tutorials("none")`}</Code>
            <p className="wtr-p">
              Julia compiles Helix again the next time that Helix is loaded.
              Without a setting, Helix chooses <C>"all"</C> on a computer with 12 GB of memory or more, and <C>"none"</C> on a computer with less.
              The three settings, measured on a Mac with 16 GB of memory, are the following:
            </p>
            <div className="wtr-scroll">
            <table className="wtr-sizes wtr-settings">
              <thead><tr>
                <th scope="col">Setting</th>
                <th scope="col">Tutorial models solved during the compilation</th>
                <th scope="col">Compilation</th>
                <th scope="col">Peak memory</th>
                <th scope="col">Disk space</th>
              </tr></thead>
              <tbody>
                <tr><td><C>"all"</C></td><td>all tutorials</td><td>about 7 minutes</td><td>6.3 GB</td><td>624 MB</td></tr>
                <tr><td><C>"light"</C></td><td>RBC and Krusell-Smith</td><td>about 2 minutes</td><td>6.5 GB</td><td>187 MB</td></tr>
                <tr><td><C>"none"</C></td><td>none</td><td>about 30 seconds</td><td>1.4 GB</td><td>8 MB</td></tr>
              </tbody>
            </table>
            </div>
            <p className="wtr-p">
              On a Mac, <C>"light"</C> needs as much memory as <C>"all"</C>.
              Only <C>"none"</C> reduces the memory that the compilation needs.
              With <C>"light"</C>, the first solve in each session of a tutorial model other than RBC and Krusell-Smith compiles for 25 seconds to one minute, and for about three minutes for the two-asset HANK model.
              With <C>"none"</C>, the first solve in each session of every tutorial model compiles for one to two minutes, and for about four minutes for the two-asset HANK model.
            </p>
          </div>

          {/* The two ways to use an installed copy, side by side (Vasudeva 2026-12-03). */}
          <div className="wtr-subs">
          <div className="wtr-sub" id="local">
            <h3>Using the workspace on your computer</h3>
            <p className="wtr-p">
              This is the same workspace as on this website.
              The difference is that models are solved on your own computer instead of on our servers.
            </p>
            <p className="wtr-p">In Julia, the commands below start Helix and the workspace:</p>
            <Code lang="Julia">{`using Helix\nHelix.serve()`}</Code>
            <p className="wtr-p">
              Helix takes about half a minute to start when the tutorial models were solved during the installation.
              When they were not, Helix takes from one to several minutes to start.
              The workspace then opens in your browser, at <C>http://127.0.0.1:2048</C>.
              If another program already uses this address, Helix uses the next free port, and prints the address that it uses.
              The Julia window must stay open while the workspace is in use.
              Ctrl+C in the Julia window stops Helix.
            </p>
            <p className="wtr-p">
              In the workspace on your computer, a model can use a function file, and it can load a steady state that you saved yourself.
              The function file is chosen in the workspace.
            </p>
          </div>

          <div className="wtr-sub" id="package">
            <h3>Using Helix as a Julia package</h3>
            <p className="wtr-p">
              Helix can also be used directly from Julia, without the workspace.
              This is useful when a solve is one step of a longer piece of work, such as a loop over parameter values, a set of experiments, or the figures for a paper.
              The result of a solve is a Julia object, so its paths can be used in further Julia code.
            </p>
            <p className="wtr-p">
              Helix solves a model faster when Julia has several threads.
              Julia starts with one thread, unless it is started with more:
            </p>
            <Code lang="Shell">{`julia --threads=auto`}</Code>
            <Code lang="Julia" title="Solving a model">{`julia> using Helix\njulia> model  = build_model("model.yaml");\njulia> solved = solve_model(model);\njulia> solved.sequences.K`}</Code>
            <Code lang="Julia" title="Solving a model in stages">{`julia> ss   = get_steady_state(model);\njulia> J    = get_jacobian(ss);\njulia> pert = solve_perturbation(ss, J);\njulia> pf   = solve_transition(ss, J);`}</Code>
          </div>
          </div>
        </section>

        <nav className="wtr-closing" aria-label="Further reading">
          <Link className="wtr-link" to="/reference/julia-api">Julia API</Link>
          <Link className="wtr-link" to="/reference/yaml">YAML reference</Link>
          <Link className="wtr-link" to="/reference/errors">Errors and messages</Link>
          <Link className="wtr-link" to="/troubleshooting">Troubleshooting and FAQ</Link>
        </nav>
      </div>
    </SectionPage>
  )
}
