// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// The feedback form of How to contribute, sent from Helix servers.
//
// The page posts the visitor's message to /api/feedback, and the front sends
// it as one e-mail through a mail service (Resend) to a fixed address. The
// visitor chooses nothing but the text: the recipient, the sender, and the
// subject are set here, so the route cannot be used to write to anyone else.
// The visitor's own address, when given, becomes the Reply-To.
//
// Without a key (HELIX_FEEDBACK_MAIL_KEY) there is no route: /api/health says
// so, and the page opens the visitor's e-mail program instead, as a copy on
// the user's own computer does.
//
// Nothing of a message is kept or logged: the log gets one line that a
// message was sent or refused, without its text, name, or address.

export const FEEDBACK_TO = 'feedback@helixmacro.org'
export const FEEDBACK_FROM = 'Helix website <website@helixmacro.org>'
export const FEEDBACK_LIMITS = { message: 5000, name: 200, email: 254 }

const EMAIL_RE = /^[^\s@<>"',;]+@[^\s@<>"',;]+\.[^\s@<>"',;]+$/
// Line breaks never reach a header (the name goes into the subject line).
const oneLine = s => s.replace(/[\r\n\t]+/g, ' ').trim()

// What the form sent, checked. Returns `{ ok: true, name, email, message }` or
// `{ ok: false, error }`, the error a sentence for the page.
export function readFeedback(json) {
  if (!json || typeof json !== 'object') return { ok: false, error: 'The message could not be read.' }
  const text = v => (typeof v === 'string' ? v : '')
  const message = text(json.message).trim()
  const name = oneLine(text(json.name))
  const email = oneLine(text(json.email))
  if (!message) return { ok: false, error: 'The message is empty.' }
  if (message.length > FEEDBACK_LIMITS.message) {
    return { ok: false, error: `The message is longer than ${FEEDBACK_LIMITS.message} characters.` }
  }
  if (name.length > FEEDBACK_LIMITS.name) return { ok: false, error: 'The name is too long.' }
  if (email && (email.length > FEEDBACK_LIMITS.email || !EMAIL_RE.test(email))) {
    return { ok: false, error: 'The e-mail address does not look complete.' }
  }
  return { ok: true, name, email, message }
}

// How many messages may be sent: per address in an hour, and from all
// visitors in a day (the mail service's free plan allows 100 a day).
export class FeedbackLimiter {
  constructor({ perAddressPerHour = 5, perDay = 80, now = Date.now } = {}) {
    this.perAddressPerHour = perAddressPerHour
    this.perDay = perDay
    this.now = now
    this.byAddress = new Map()
    this.all = []
  }

  // true and counted, or false.
  take(address) {
    const t = this.now()
    this.all = this.all.filter(x => t - x < 24 * 3600_000)
    const mine = (this.byAddress.get(address) ?? []).filter(x => t - x < 3600_000)
    if (mine.length >= this.perAddressPerHour || this.all.length >= this.perDay) {
      this.byAddress.set(address, mine)
      return false
    }
    mine.push(t)
    this.all.push(t)
    this.byAddress.set(address, mine)
    if (this.byAddress.size > 5000) {
      for (const [a, ts] of this.byAddress) if (!ts.some(x => t - x < 3600_000)) this.byAddress.delete(a)
    }
    return true
  }
}

// The sender through Resend: `send({ name, email, message })` resolves when
// the service has accepted the message and rejects otherwise.
export function resendSender({ key, to = FEEDBACK_TO, from = FEEDBACK_FROM, fetchFn = fetch, timeout = 15_000 }) {
  return async function send({ name, email, message }) {
    const r = await fetchFn('https://api.resend.com/emails', {
      method: 'POST',
      headers: { authorization: `Bearer ${key}`, 'content-type': 'application/json' },
      body: JSON.stringify({
        from, to: [to],
        subject: name ? `Helix feedback from ${name}` : 'Helix feedback',
        text: `${message}\n\n-- \nName: ${name || '(not given)'}\nE-mail: ${email || '(not given)'}\nSent with the form at www.helixmacro.org.\n`,
        ...(email && { reply_to: email }),
      }),
      signal: AbortSignal.timeout(timeout),
    })
    if (!r.ok) throw new Error(`the mail service answered ${r.status}`)
  }
}
