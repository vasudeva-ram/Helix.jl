// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useState, type FormEvent } from 'react'
import SectionPage from '../../components/site/SectionPage'
import { GITHUB_URL } from '../../site/ia'

// How to contribute (canvas 29b, design notes §2.10). Rewritten 2026-11-07
// at Vasudeva's request, in a plainer register (Dynare, JAX): two sections,
// contributing a model and sending feedback. The method-building ask and the
// "What we need" / "What happens next" boxes were removed (REVIEW.md §13).
//
// The feedback form opens the visitor's email program with the message
// filled in. There is no mail service behind the site yet; a send from our
// own server would replace `send` below (Docs/preview_decisions_2026-11-07.md,
// decision 21). Which address receives it is open (TODO.md, chunk 4, item 5).
// This page addresses the reader as "you" (Vasudeva 2026-12-03).

const FEEDBACK_TO = 'vasudeva.ram@gmail.com'

function FeedbackForm() {
  const [name, setName] = useState('')
  const [message, setMessage] = useState('')
  const [opened, setOpened] = useState(false)

  const send = (e: FormEvent) => {
    e.preventDefault()
    const body = name.trim() ? `${message.trim()}\n\n${name.trim()}` : message.trim()
    window.location.href =
      `mailto:${FEEDBACK_TO}?subject=${encodeURIComponent('Helix feedback')}&body=${encodeURIComponent(body)}`
    setOpened(true)
  }

  return (
    <form onSubmit={send} className="max-w-[64ch] grid gap-4">
      <label className="grid gap-1.5">
        <span className="text-[14.5px] text-ink-body">Name <span className="text-ink-muted">(optional)</span></span>
        <input className="field-ui" value={name} onChange={e => setName(e.target.value)} autoComplete="name" />
      </label>
      <label className="grid gap-1.5">
        <span className="text-[14.5px] text-ink-body">Message</span>
        <textarea className="field-ui min-h-[180px] leading-[1.6]" required value={message}
                  onChange={e => setMessage(e.target.value)} />
      </label>
      <div className="flex flex-wrap items-center gap-4">
        <button type="submit" className="btn-primary" disabled={!message.trim()}>Send feedback</button>
        <span className="text-[14px] leading-[1.6] text-ink-muted">
          This opens your email program, with the message addressed to {FEEDBACK_TO}.
        </span>
      </div>
      {opened && (
        <p className="text-[14.5px] leading-[1.7] text-ink-body">
          If no email program opened, you can write to{' '}
          <a href={`mailto:${FEEDBACK_TO}`} className="wp-link">{FEEDBACK_TO}</a> directly.
        </p>
      )}
    </form>
  )
}

// The features that need testing (moved here from What Helix can do,
// Vasudeva 2026-12-03). Four blocks held for Vasudeva to fill after chunks 2
// and 3; the two items the old section listed are kept in TODO.md (chunk 4,
// item 5).
const TESTING = [
  'border-sea bg-sea-tint',
  'border-sea bg-sea-tint',
  'border-sea bg-sea-tint',
  'border-sea bg-sea-tint',
]

export default function WorkWithUsPage() {
  return (
    <SectionPage
      eyebrow={null}
      title="How to contribute"
      standfirst="Helix is developed in the open, and contributions are welcome. This page describes two ways to help: contributing a model, and sending feedback."
    >
      <section className="grid gap-10 rails:grid-cols-[minmax(0,64ch)_minmax(300px,1fr)] rails:gap-14 mb-14">
        <div>
          <h2 className="wp-h2 mb-4">Contributing a model</h2>
          <div className="wp-prose space-y-4">
            <p>
              Helix has been tested on the models in the tutorials.
              Its design allows a wider range of models than these, and some of its features (or combinations of features) have not yet been used in any model.
              These features are listed under “Features that need testing” on this page.
            </p>
            <p>
              The most useful contribution at this stage is a model that uses one of these features.
              A published model is especially useful, because its results are known and can be compared with the results from Helix.
            </p>
            <p>
              To propose a model, please open an issue on{' '}
              <a href={GITHUB_URL} target="_blank" rel="noreferrer" className="wp-link">GitHub</a>.
              The issue should describe the model, and give a result to compare against.
              This can be a table or figure from a paper, or output from your own code.
              If the model needs something that Helix does not support yet, we will work with you to add it.
              With your agreement, the model can then be included as a tutorial, with credit to you.
            </p>
            <p>
              To change the code of Helix, please open an issue first.
              A pull request is welcome only for an issue in which the maintainer has said that he would take one.
              A first pull request asks you to agree to the Helix Contributor Agreement, with one tick of a box.
            </p>
          </div>
        </div>

        <aside id="testing" className="rails:pt-12 scroll-mt-20">
          <h3 className="wp-h3 mb-3.5">Features that need testing</h3>
          <div className="grid gap-3 rail:grid-cols-2 rails:grid-cols-1">
            {TESTING.map((tone, i) => (
              <div key={i} className={`border-l-[3px] ${tone} rounded-r-wp-lg px-5 pt-3.5 pb-4`}>
                <div className="font-plexmono text-[11px] uppercase tracking-[0.12em] text-ink-label mb-1">Placeholder</div>
                <p className="text-[15px] leading-[1.6] text-ink-muted">A feature, or a combination of features, that needs testing. To be written after chunks 2 and 3.</p>
              </div>
            ))}
          </div>
        </aside>
      </section>

      {/* The band runs to the edges of the page and down to its end, as on About Helix. */}
      <section className="bg-band-warm border-t border-band-warmrule -mx-5 rail:-mx-[56px] xl:-mx-[76px] -mb-8 rail:-mb-[46px] px-5 rail:px-[56px] xl:px-[76px] pt-11 pb-14">
        <div className="grid gap-8 rails:grid-cols-[minmax(0,1fr)_minmax(0,1.15fr)] rails:gap-14">
          <div>
            <h2 id="feedback" className="wp-h2 mb-4 scroll-mt-20">Sending feedback</h2>
            <div className="wp-prose space-y-4">
              <p>
                Comments, questions and reports of problems can be sent with the form.
                This includes results that look wrong.
                If a model solves but gives a result you do not believe, please include the model file and the result you expected.
              </p>
            </div>
          </div>
          <div className="rails:pt-1">
            <FeedbackForm />
          </div>
        </div>
      </section>
    </SectionPage>
  )
}
