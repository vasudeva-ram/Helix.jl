// Helpers that drive the workspace form (the redesign of 2026-11-14) as a
// user would: by its controls' accessible names, with real clicks and typed
// text. Shared by the browser tests V4, V5, V7 and V8.
import { readFileSync } from 'node:fs'
import { YAML_VIEW_TEXT } from './cdp.mjs'

const q = JSON.stringify

/** Opens a model: a tutorial's file by ?open=, any other by pasting it on the
    entry screen ("pasted directly", then "Open it"), which reads it as an
    uploaded file is read. */
export async function openModel(b, base, m) {
  if (m.kind === 'tutorial') {
    await b.goto(`${base}/workspace?open=${m.id}`)
  } else {
    await b.goto(`${base}/workspace`)
    await b.click('button', 'pasted directly')
    await b.waitFor(`document.activeElement && document.activeElement.tagName === 'TEXTAREA'`)
    await b.insertText(readFileSync(m.source, 'utf8'))
    await b.click('button', 'Open it')
  }
  await b.waitFor(`document.querySelector('.ws-root .ws-seg')`, { what: 'the workspace' })
}

/** Switches to the YAML view and returns the editor's text. */
export async function yamlView(b) {
  await b.click('.ws-seg button', 'YAML')
  return b.waitFor(YAML_VIEW_TEXT, { what: 'the YAML view' })
}

export async function formView(b) {
  await b.click('.ws-seg button', 'Form')
  await b.waitFor(`document.querySelector('.ws-sec')`, { what: 'the form' })
}

/** Download YAML, read from the page (the download itself is denied). */
export async function captureDownload(b) {
  await b.eval(`(() => {
    window.__helixDownload = null
    if (!window.__helixPatched) {
      const orig = URL.createObjectURL.bind(URL)
      URL.createObjectURL = blob => { window.__helixDownload = blob; return orig(blob) }
      window.__helixPatched = true
    }
  })()`)
  await b.click('button', 'Download YAML')
  return b.waitFor(`window.__helixDownload && window.__helixDownload.text()`, { what: 'the download' })
}

/** Opens a section of the form if it is closed. */
export async function openSection(b, key) {
  const open = await b.eval(`document.querySelector('#ws-sec-${key} > .ws-sec-head')?.getAttribute('aria-expanded') === 'true'`)
  if (!open) await b.click(`#ws-sec-${key} > .ws-sec-head`)
  await b.waitFor(`document.querySelector('#ws-body-${key}')`, { what: `section ${key}` })
}

/** Clicks a field and replaces its text with `text` ('' clears it). */
export async function fill(b, sel, text) {
  await b.click(sel)
  await b.eval(`document.activeElement.select ? document.activeElement.select() : null`)
  if (text === '') await b.key('Backspace')
  else await b.insertText(text)
}

/** Chooses an option of a <select> (the page sees a change event, as from a
    real choice; a closed native drop-down cannot be driven headless). */
export async function choose(b, sel, value) {
  const ok = await b.eval(`(() => {
    const el = document.querySelector(${q(sel)})
    if (!el || ![...el.options].some(o => o.value === ${q(value)})) return false
    el.focus()
    el.value = ${q(value)}
    el.dispatchEvent(new Event('change', { bubbles: true }))
    return true
  })()`)
  if (!ok) throw new Error(`choose: no option ${value} in ${sel}`)
  await b.sleep(30)
}

/** Waits until the focused element is the field named `label`. */
export async function focusIs(b, label) {
  await b.waitFor(`document.activeElement && document.activeElement.getAttribute('aria-label') === ${q(label)}`,
    { what: `focus on the field "${label}"` })
}

/** Waits until no row is open. */
export async function noOpenRow(b) {
  await b.waitFor(`!document.querySelector('.ft-row-wrap.open')`, { what: 'the row to rest' })
}
