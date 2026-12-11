// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { Link } from 'react-router-dom'
import SectionPage from '../../components/site/SectionPage'
import { GITHUB_URL } from '../../site/ia'

// Troubleshooting & FAQ (canvas 11b, design notes §4.9): the first hour's
// questions, grouped writing the model · checks and solving · where it
// runs; each answer a short paragraph that hands off with a link. Copy from
// Vasudeva's language pass, 2026-11-02 (REVIEW.md §8).

interface QA { q: string; a: React.ReactNode }

// LOOK_AND_FEEL.md (2026-12-05): every card is blue-green; colour carries no meaning.
const TONES = [
  { rule: 'border-sea', text: '!text-sea', fill: 'bg-sea-tint' },
  { rule: 'border-sea', text: '!text-sea', fill: 'bg-sea-tint' },
  { rule: 'border-sea', text: '!text-sea', fill: 'bg-sea-tint' },
]

const GROUPS: Array<{ id: string; title: string; items: QA[] }> = [
  {
    id: 'writing', title: 'Writing the model', items: [
      { q: 'How do I type Greek letters?', a: <>In any field of the form, type <code className="code-inline">\sigma</code> and press Tab. A letter with an accent is typed as <code className="code-inline">\tilde&#123;K&#125;</code> and Tab, which gives K̃, and <code className="code-inline">\hat</code> and <code className="code-inline">\bar</code> work in the same way. Names are case-sensitive, so <code className="code-inline">e</code> and <code className="code-inline">E</code> are different variables.</> },
      { q: 'The form says a symbol is used but never declared', a: <>The name appears in an equation, but nothing in the model determines it. It is also not a parameter or an exogenous variable. Helix cannot tell which of these you meant. To fix it, add the entry that determines the name, add the name as a parameter or an exogenous variable, or correct its spelling. The message then disappears.</> },
      { q: 'Do I have to use the form?', a: <>No. The form and the YAML file are two views of the same model, and you can switch between them at any point. You can also paste in a finished file and never open the form.</> },
    ],
  },
  {
    id: 'solving', title: 'Checks and solving', items: [
      { q: 'The checks passed but the solve failed', a: <>The pre-solve checks read the model as it is written, without building or solving it. Whether the steady-state search converges, and whether the transition path converges, can only be known once the model is solved. <Link to="/reference/errors" className="wp-link">Errors and messages →</Link></> },
      { q: 'The steady-state search does not converge', a: <>The usual cause is the guesses. When a search fails, Helix names the unknowns of the search, and the guesses and bounds of these unknowns matter most. Guesses that are consistent with each other matter more than guesses that are each close to their own value. It is best to set all the guesses from one plausible economy, rather than one variable at a time. <Link to="/reference/steady-state" className="wp-link">Steady state →</Link></> },
      { q: 'Which solution method should I use?', a: <>Helix offers two methods. A first-order approximation by perturbation is fast, and is the usual choice for impulse responses. The full nonlinear perfect-foresight solution takes longer. It is the right choice when a shock is large enough for nonlinearities to matter. <Link to="/reference/solution" className="wp-link">Solution and solver options →</Link></> },
      { q: 'The path has not returned to the steady state by the last period', a: <>Increase <code className="code-inline">T</code>. The horizon must be long enough for the effect of the shock to disappear, and for the economy to reach the ending steady state. If it is too short, the last periods are forced to the steady state too early.</> },
    ],
  },
  {
    id: 'runs', title: 'Where Helix runs', items: [
      { q: 'My model was refused before the solve started', a: <>Our servers refuse three kinds of model before the solve starts: a model that uses a function file, a model that is too large (the size is measured in grid points × periods), and a model that loads a steady state saved in a file of your own (<code className="code-inline">use:</code> with a file name). All three can be solved on an installed copy of Helix. <Link to="/ways-to-run" className="wp-link">Ways to run Helix →</Link></> },
      { q: 'I edited my function file and nothing changed', a: <>The model has to be built again, not only solved again. The functions are read when the model is built, so only a new build picks up the edit. A model built before the edit keeps the old functions.</> },
      { q: 'The first solve took much longer than the second', a: <>Julia compiles code the first time it runs in a session, so on an installed copy of Helix the first solve in a session takes longer than later ones. When Helix is installed on a computer with 12 GB of memory or more, it solves each tutorial model once, and keeps their compiled code. The first solve of a tutorial model then compiles for less than five seconds. A model of your own compiles its own code on its first solve in each session. On a computer with less than 12 GB of memory, and with the settings <code className="code-inline">"light"</code> and <code className="code-inline">"none"</code>, the first solve of a tutorial model compiles too. <Link to="/ways-to-run#install" className="wp-link">Installing Helix →</Link></> },
    ],
  },
]

export default function TroubleshootingPage() {
  return (
    <SectionPage
      title="Troubleshooting and FAQ"
      standfirst="These are questions that often come up in the first hour of using Helix, with their answers. When an answer needs more than a paragraph, it links to the Reference section."
    >
      {/* Version A (Docs/lookfeel/LOOK_AND_FEEL.md): each group in its own
          colour, its questions as tinted cards, two in a row at full width. */}
      {GROUPS.map((g, gi) => {
        const tone = TONES[gi % TONES.length]
        return (
          <section key={g.id} id={g.id} className="tsq scroll-mt-24 mb-12">
            <div className={`eyebrow-accent border-b-2 ${tone.rule} pb-2.5 mb-4 ${tone.text}`}>{g.title}</div>
            <div className="grid gap-4 rails:grid-cols-2">
              {g.items.map(item => (
                <div key={item.q} className={`border-t-[3px] ${tone.rule} ${tone.fill} rounded-b-wp-lg px-5 pt-4 pb-5`}>
                  <h3 className="font-spectral text-[17.5px] text-ink mb-1.5">{item.q}</h3>
                  <p className="text-[15.5px] leading-[1.7] text-ink-body">{item.a}</p>
                </div>
              ))}
            </div>
          </section>
        )
      })}

      <div className="grid gap-6 rail:grid-cols-[1fr_260px] mt-12 bg-band-warm border-t border-band-warmrule -mx-5 rail:-mx-[56px] xl:-mx-[76px] -mb-8 rail:-mb-[46px] px-5 rail:px-[56px] xl:px-[76px] pt-9 pb-14">
        <p className="text-[15.5px] leading-[1.7] text-ink-body max-w-[72ch]">
          If none of these answers helps, please open an issue on GitHub.
          A model file that reproduces the problem is the most useful thing you can attach.
        </p>
        <div className="flex flex-col gap-1.5 text-[15px]">
          <Link to="/reference/errors" className="wp-link">Errors and messages →</Link>
          <a href={`${GITHUB_URL}/issues`} target="_blank" rel="noreferrer" className="wp-link">Open an issue on GitHub →</a>
        </div>
      </div>
    </SectionPage>
  )
}
