// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { type ReactNode } from 'react'
import { Link } from 'react-router-dom'
import SectionPage from '../../components/site/SectionPage'
import { GITHUB_URL } from '../../site/ia'

// Privacy and terms: what Helix servers receive and keep, and the terms on
// which Helix is offered. The fourth page under About, linked from the
// sentence beside the feedback form of How to contribute (the site has no
// footer). Text: Vasudeva's edit of the draft of 2026-12-18
// (Docs/privacy_note_draft_2026-12-18.md; REVIEW.md §97). Each fact was read
// from the site as built (Docs/production_plan_2026-12-17.md §8); a change
// to what the servers record, to the mail service, or to the host changes
// this page. The website carries its typefaces and its math styles, so a
// page asks no other server for anything (the same REVIEW section).
// Styles: pages/site.css (.sp), as on What Helix can do.

const FEEDBACK_TO = 'feedback@helixmacro.org'

const SECTIONS = [
  { id: 'solved', label: 'A model solved on Helix servers' },
  { id: 'record', label: 'What Helix servers record' },
  { id: 'feedback', label: 'The feedback form' },
  { id: 'services', label: 'Other services' },
  { id: 'own-computer', label: 'Helix on a computer of your own' },
  { id: 'terms', label: 'Terms' },
]

function Section({ id, children }: { id: string; children: ReactNode }) {
  const label = SECTIONS.find(s => s.id === id)!.label
  return (
    <section id={id} className="sec">
      <div className="rulebar" />
      <h2>{label}</h2>
      <div className="measure">{children}</div>
    </section>
  )
}

export default function PrivacyPage() {
  return (
    <SectionPage eyebrow={null} title="Privacy and terms" headings={SECTIONS}>
      <div className="sp">
        <div className="measure">
          <p>
            Helix can be used in two ways: in the browser, on Helix servers, and on a computer of your own.
            This page says what Helix servers receive in the first case, what they keep, and on what terms
            Helix is offered.
          </p>
        </div>

        <Section id="solved">
          <p>
            A model that is solved at www.helixmacro.org is sent to Helix servers.
            The model and its results are held in memory while the session is open, and a session with no
            activity ends after 30 minutes.
            After that, the model and the results are gone.
            Helix servers write no model and no result to disk, and nobody reads a model that is solved there.
          </p>
        </Section>

        <Section id="record">
          <p>
            The log of Helix servers records, for each session, a random identifier, the times of its solves,
            and the name of a tutorial when a tutorial is opened.
            It does not record the model, and it does not record the address of the visitor's computer.
            That address is held in memory for one hour, to limit the number of solves from one address,
            and for no other purpose.
            The website sets no cookies.
          </p>
        </Section>

        <Section id="feedback">
          <p>
            A message sent with the form on <Link to="/about/work-with-us#feedback">How to contribute</Link> goes
            to {FEEDBACK_TO}, with the name and the email address if they were given.
            It is sent through a mail service, Resend.
            Nothing else is sent with it, and Helix servers keep no copy.
          </p>
        </Section>

        <Section id="services">
          <p>
            The website is hosted by Railway, in the United States.
            Railway keeps its own records of the connections to its servers.
          </p>
        </Section>

        <Section id="own-computer">
          <p>
            A copy of Helix that runs on a computer of your own, in Julia or in the browser
            through <code>Helix.serve()</code>, sends nothing to Helix servers or to anyone else.
          </p>
        </Section>

        <Section id="terms">
          <p>
            Helix is free software under
            the <a href={`${GITHUB_URL}/blob/main/LICENSE`}>GNU Affero General Public License, version 3</a>.
            It is offered as it is, without warranty of any kind, for research and teaching.
            Results should be checked before they are relied on, as with any numerical software.
            Helix servers are offered without a promise that they are available at any given time, and a
            session may end when the servers are updated.
          </p>
          <p>
            Questions about this page can be sent to <a href={`mailto:${FEEDBACK_TO}`}>{FEEDBACK_TO}</a>.
          </p>
        </Section>
      </div>
    </SectionPage>
  )
}
