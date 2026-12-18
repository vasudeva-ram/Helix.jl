// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useState, type FormEvent } from 'react'
import { Link } from 'react-router-dom'
import SectionPage from '../../components/site/SectionPage'
import { GITHUB_URL } from '../../site/ia'

// How to contribute (canvas 29b, design notes §2.10). Rewritten 2026-11-07
// at Vasudeva's request, in a plainer register (Dynare, JAX): two sections,
// contributing a model and sending feedback. The method-building ask and the
// "What we need" / "What happens next" boxes were removed (REVIEW.md §13).
// 2026-12-16 (Vasudeva, REVIEW.md §86): three sections only: models from
// published papers (RANK and HANK, to check the machinery), problems reported
// along the way, and features agreed on GitHub before they are built (no
// unagreed pull requests); the placeholder list of features that need testing
// is gone, and the areas for features are What comes next on What Helix can do.
//
// The feedback form opens the visitor's email program with the message
// filled in. There is no mail service behind the site yet; a send from our
// own server would replace `send` below (Docs/preview_decisions_2026-11-07.md,
// decision 21). Which address receives it is open (TODO.md, chunk 4, item 5).
// This page addresses the reader as "you" (Vasudeva 2026-12-03).
//
// The look round of 2026-12-14: the page in the look of the redesigned pages
// (no mockup was drawn for it; the text is unchanged). Styles: pages/site.css
// (.wwu2).

const FEEDBACK_TO = 'feedback@helixmacro.org'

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
    <form onSubmit={send} className="fb">
      <label>
        <span className="lbl">Name <span className="muted">(optional)</span></span>
        <input value={name} onChange={e => setName(e.target.value)} autoComplete="name" />
      </label>
      <label>
        <span className="lbl">Message</span>
        <textarea required value={message} onChange={e => setMessage(e.target.value)} />
      </label>
      <div className="fb-acts">
        <button type="submit" className="btn btn-primary" disabled={!message.trim()}>Send feedback</button>
        <span className="small muted">
          This opens your email program, with the message addressed to {FEEDBACK_TO}.
        </span>
      </div>
      {opened && (
        <p className="small">
          If no email program opened, you can write to{' '}
          <a href={`mailto:${FEEDBACK_TO}`}>{FEEDBACK_TO}</a> directly.
        </p>
      )}
    </form>
  )
}

export default function WorkWithUsPage() {
  return (
    <SectionPage
      eyebrow={null}
      title="How to contribute"
      standfirst="Helix is developed in the open, and contributions are welcome. This page describes three ways to help: building a model from a published paper, reporting problems, and contributing a feature."
    >
      <div className="sp wwu2">
      <section className="sec">
        <div className="rulebar" />
        <h2>Building a model from a published paper</h2>
        <div className="measure">
          <p>
            At this stage, the most useful contribution to Helix is a model from a published paper, built in Helix and compared with the results of the paper.
            Both representative-agent (RANK) and heterogeneous-agent (HANK) models are useful.
            The results of a published model are known, so a replication shows whether Helix computes them correctly.
          </p>
          <p>
            To propose a model, please open an issue on{' '}
            <a href={GITHUB_URL} target="_blank" rel="noreferrer">GitHub</a>.
            The issue should name the paper, and the table or figure that the results of Helix are compared with.
          </p>
        </div>
      </section>

      <section className="sec">
        <div className="rulebar" />
        <h2>Reporting problems</h2>
        <div className="measure">
          <p>
            Errors, results that look wrong, and messages that are hard to follow are worth reporting whenever they come up, including while a model is being built.
            Please report them as an issue on <a href={`${GITHUB_URL}/issues`} target="_blank" rel="noreferrer">GitHub</a>, with the model file that shows the problem.
            Comments and questions can also be sent with the form at the end of this page.
          </p>
        </div>
      </section>

      <section className="sec">
        <div className="rulebar" />
        <h2>Contributing a feature</h2>
        <div className="measure">
          <p>
            A feature must be agreed before it is built.
            Please open an issue on GitHub that describes the feature, and wait until the maintainer has approved it before you start work.
            Pull requests for work that was not agreed in this way will not be accepted.
          </p>
          <p>
            The problems listed under <Link to="/about#next">What comes next</Link>, on the page What Helix can do, are the areas in which a contribution is most welcome, once it has been agreed.
            A first pull request asks you to agree to the Helix Contributor Agreement, with one tick of a box.
          </p>
        </div>
      </section>

      <section className="band">
        <div className="fbgrid">
          <div>
            <h2 id="feedback" className="h2">Sending feedback</h2>
            <p>
              Comments and questions can be sent with the form.
              If a model solves but gives a result you do not believe, please include the model file and the result you expected.
            </p>
          </div>
          <FeedbackForm />
        </div>
      </section>
      </div>
    </SectionPage>
  )
}
