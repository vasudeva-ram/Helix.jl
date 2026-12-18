// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { Link } from 'react-router-dom'
import SectionPage from '../../components/site/SectionPage'
import { GITHUB_URL } from '../../site/ia'

// Troubleshooting and FAQ. The look round of 2026-12-12
// (Helix-design/out/faq.html, PORTING.md section 4): one column, every answer
// open, the question on the left and the answer on the right, the groups in
// the rail, and a closing band. The mockup's questions were a draft written
// without sight of this page, so the questions and answers of Vasudeva's
// language pass (2026-11-02, REVIEW.md §8) are kept word for word where the
// two overlap (marked `kept`), and the draft's other questions are added
// (REVIEW.md §77). Styles: pages/site.css (.faq).

interface QA { q: string; a: React.ReactNode; see?: React.ReactNode }

const C = ({ children }: { children: React.ReactNode }) => <code>{children}</code>

const GROUPS: Array<{ id: string; title: string; items: QA[] }> = [
  {
    id: 'writing', title: 'Writing a model', items: [
      { q: 'Do I need to know the endogenous grid method to use Helix?', a: <>No. The problem of each agent is written as it would be on paper: its states, its choices, its constraints, and the first-order conditions and the envelope condition. Helix builds the policies of a heterogeneous agent from these equations with a generalized endogenous grid method.</>, see: <Link to="/reference/writing-a-model">Writing a model in Helix</Link> },
      { q: 'Do I have to enter the model in a particular order?', a: <>No. The parts of a model can be entered in any order. Helix checks and reads the model only once it is complete.</> },
      // kept
      { q: 'How do I type Greek letters?', a: <>In any field of the form, type <C>\sigma</C> and press Tab. A letter with an accent is typed as <C>\tilde&#123;K&#125;</C> and Tab, which gives K̃, and <C>\hat</C> and <C>\bar</C> work in the same way. Names are case-sensitive, so <C>e</C> and <C>E</C> are different variables.</> },
      // kept
      { q: 'The form says a name is not declared in the model', a: <>The name appears in an equation, but nothing in the model determines it. It is also not a parameter or an exogenous variable. Helix cannot tell which of these you meant. To fix it, add the entry that determines the name, add the name as a parameter or an exogenous variable, or correct its spelling. The message then disappears.</> },
      // kept
      { q: 'Do I have to use the form?', a: <>No. The form and the YAML file are two views of the same model, and you can switch between them at any point. You can also paste in a finished file and never open the form.</> },
      { q: 'Can I enter an equation that I simplified by hand?', a: <>Yes, for a representative agent. For example, the Phillips curve of a representative-agent model can be entered as one equation. The states and envelope conditions of a heterogeneous agent must be written out, because Helix builds the solution of its problem from them.</>, see: <Link to="/reference/writing-a-model">Writing a model in Helix</Link> },
      { q: 'How many heterogeneous agents can a model have?', a: <>A model has at most one heterogeneous agent on a grid in this version of Helix. It can also have heterogeneous agents without a grid, such as the two household types of the TANK model, and any number of representative agents.</>, see: <Link to="/reference/agent-blocks">Agent blocks</Link> },
      { q: 'Can I write my own grid or transition matrix?', a: <>Yes. A grid or a transition matrix can be written by hand, or as a Julia function that returns it. The common ones, such as a double-exponential grid and the Rouwenhorst discretization of an AR(1) process, are built in. Julia functions run only on an installed copy of Helix.</>, see: <Link to="/reference/user-functions">Custom functions</Link> },
    ],
  },
  {
    id: 'solving', title: 'Checks and solving', items: [
      { q: 'What do the checks before a solve look for?', a: <>Before a solve, Helix checks that the model is complete and consistent. The checks stop at the first part of the model that is incomplete, and mark it in the form.</> },
      // kept
      { q: 'The checks passed but the solve failed', a: <>The pre-solve checks read the model as it is written, without building or solving it. Whether the steady-state search converges, and whether the transition path converges, can only be known once the model is solved.</>, see: <Link to="/reference/errors">Errors and messages</Link> },
      { q: 'What can I do when a solve fails?', a: <>The Monitor shows the stage at which the solve stopped, and the message that Helix printed. Every message is listed in the Reference, with what it means and what to do about it. The messages are the same in the workspace and in Julia.</>, see: <Link to="/reference/errors">Errors and messages</Link> },
      // kept
      { q: 'The steady-state search does not converge', a: <>The usual cause is the guesses. When a search fails, Helix names the unknowns of the search, and the guesses and bounds of these unknowns matter most. Guesses that are consistent with each other matter more than guesses that are each close to their own value. It is best to set all the guesses from one plausible economy, rather than one variable at a time.</>, see: <Link to="/reference/steady-state">Steady state</Link> },
      // kept
      { q: 'Which solution method should I use?', a: <>Helix offers two methods. A first-order approximation by perturbation is fast, and is the usual choice for impulse responses. The full nonlinear perfect-foresight solution takes longer. It is the right choice when a shock is large enough for nonlinearities to matter.</>, see: <Link to="/reference/solution">Solution and solver options</Link> },
      // kept
      { q: 'The path has not returned to the steady state by the last period', a: <>Increase <C>T</C>. The horizon must be long enough for the effect of the shock to disappear, and for the economy to reach the ending steady state. If it is too short, the last periods are forced to the steady state too early.</> },
    ],
  },
  {
    id: 'runs', title: 'Where Helix runs', items: [
      // kept
      { q: 'My model was refused before the solve started', a: <>Helix servers refuse three kinds of model before the solve starts: a model that uses a function file, a model that is too large (the size is measured in grid points × periods), and a model that loads a steady state saved in a file of your own (<C>use:</C> with a file name). All three can be solved on an installed copy of Helix.</>, see: <Link to="/ways-to-run">Ways to run Helix</Link> },
      { q: 'Does my model leave my computer when I use the workspace on my own computer?', a: <>No. When Helix is installed on your computer, the workspace in your browser sends the model to your own copy of Helix, and the solve runs on your computer.</> },
      { q: 'Can I move a model from this website to my own computer?', a: <>Yes. A model can be downloaded as a YAML file from the workspace, and loaded into the workspace on your computer, or built in Julia with <C>build_model("model.yaml")</C>.</>, see: <Link to="/ways-to-run#moving">Moving a model between interfaces</Link> },
      { q: 'What do I need to install Helix?', a: <>Julia 1.12, on macOS, Linux, or Windows. Helix is installed once, with the package manager of Julia.</>, see: <Link to="/ways-to-run#install">Installing Helix</Link> },
      // kept
      { q: 'I edited my function file and nothing changed', a: <>The model has to be built again, not only solved again. The functions are read when the model is built, so only a new build picks up the edit. A model built before the edit keeps the old functions.</> },
      // kept
      { q: 'The first solve took much longer than the second', a: <>Julia compiles code the first time it runs in a session, so on an installed copy of Helix the first solve in a session takes longer than later ones. When Helix is installed on a computer with 12 GB of memory or more, it solves each tutorial model once, and keeps their compiled code. The first solve of a tutorial model then compiles for less than five seconds. A model of your own compiles its own code on its first solve in each session. On a computer with less than 12 GB of memory, and with the settings <C>"light"</C> and <C>"none"</C>, the first solve of a tutorial model compiles too.</>, see: <Link to="/ways-to-run#install">Installing Helix</Link> },
    ],
  },
  {
    id: 'cite', title: 'Citing Helix and its license', items: [
      { q: 'How do I cite Helix?', a: <>Work that uses Helix should cite the software and the version used, so results can be reliably reproduced. The citation is on the page About Helix.</>, see: <Link to="/about-helix#a-cite">How to cite Helix</Link> },
      { q: 'Can I use Helix and the tutorial models in my own work?', a: <>Yes. Helix is free software under the GNU Affero General Public License, version 3. The tutorial models are under the MIT License, so a model that starts from one of them can be used on any terms. Your own model files and results are not covered by the license of Helix.</> },
    ],
  },
]

const HEADINGS = [...GROUPS.map(g => ({ id: g.id, label: g.title })), { id: 'help', label: 'Other questions' }]

export default function TroubleshootingPage() {
  return (
    <SectionPage
      title="Troubleshooting and FAQ"
      standfirst="Answers to questions that often come up when starting with Helix, each with a link to the page that covers the topic in full."
      headings={HEADINGS}
    >
      <div className="sp faq">
        {GROUPS.map(g => (
          <section key={g.id} id={g.id} className="sec tsq">
            <div className="rulebar" />
            <h2>{g.title}</h2>
            <div>
              {g.items.map(item => (
                <div key={item.q} className="q">
                  <h3>{item.q}</h3>
                  <p>{item.a}</p>
                  {item.see && <p className="see">See {item.see}</p>}
                </div>
              ))}
            </div>
          </section>
        ))}

        <div className="band" id="help">
          <h2 className="h2">Other questions</h2>
          <div className="cols c2" style={{ marginTop: 24 }}>
            <div><h3>Reporting a problem</h3><p>Problems can be reported as an issue on GitHub. The model file that shows the problem is the most helpful attachment, since it holds the whole model.</p><p><a href={`${GITHUB_URL}/issues`} target="_blank" rel="noreferrer">Open an issue on GitHub</a></p></div>
            <div><h3>Reporting a result that looks wrong</h3><p>If a solve finishes but a result looks wrong, the model file and a short note on what was expected are very helpful. Reports of this kind are among the most useful that Helix receives.</p><p><Link to="/about/work-with-us">How to contribute</Link></p></div>
          </div>
        </div>
      </div>
    </SectionPage>
  )
}
