// A small driver for headless Chromium over the DevTools protocol, for the
// browser tests of Docs/form_redesign_spec.md §10. It is the approach of
// Docs/tutorial_figures/cdp.mjs as a library, and adds no dependency: Node's
// own fetch and WebSocket, and the Playwright Chromium already on the Mac.
//
//   const b = await launch()
//   await b.goto('http://127.0.0.1:3002/workspace?open=rbc/RBC-Tutorial.yaml')
//   await b.click('button', 'YAML')
//   const text = await b.eval('…')
//   await b.close()
import { spawn } from 'node:child_process'
import { mkdirSync, writeFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'

const CHROME = process.env.HELIX_CHROMIUM
  ?? `${process.env.HOME}/Library/Caches/ms-playwright/chromium-1134/chrome-mac/Chromium.app/Contents/MacOS/Chromium`

const sleep = ms => new Promise(r => setTimeout(r, ms))

// Keys sent as real key events (Enter and Escape rest a row; Tab completes \sigma).
const KEYS = {
  Enter:     { key: 'Enter', code: 'Enter', windowsVirtualKeyCode: 13, text: '\r' },
  Escape:    { key: 'Escape', code: 'Escape', windowsVirtualKeyCode: 27 },
  Tab:       { key: 'Tab', code: 'Tab', windowsVirtualKeyCode: 9 },
  Backspace: { key: 'Backspace', code: 'Backspace', windowsVirtualKeyCode: 8 },
  ArrowLeft: { key: 'ArrowLeft', code: 'ArrowLeft', windowsVirtualKeyCode: 37 },
  ArrowRight:{ key: 'ArrowRight', code: 'ArrowRight', windowsVirtualKeyCode: 39 },
  ArrowDown: { key: 'ArrowDown', code: 'ArrowDown', windowsVirtualKeyCode: 40 },
  ArrowUp:   { key: 'ArrowUp', code: 'ArrowUp', windowsVirtualKeyCode: 38 },
  End:       { key: 'End', code: 'End', windowsVirtualKeyCode: 35 },
  Home:      { key: 'Home', code: 'Home', windowsVirtualKeyCode: 36 },
}

export async function launch({ width = 1440, height = 1000 } = {}) {
  const port = 9600 + Math.floor(Math.random() * 300)
  const profile = `${tmpdir()}/helix-form-cdp-${port}`
  mkdirSync(profile, { recursive: true })
  const chrome = spawn(CHROME, [
    '--headless=new', '--disable-gpu', '--hide-scrollbars', '--no-first-run',
    `--remote-debugging-port=${port}`, `--user-data-dir=${profile}`, `--window-size=${width},${height}`, 'about:blank',
  ], { stdio: 'ignore' })

  let targets
  for (let i = 0; i < 150; i++) {
    try { targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json(); if (targets.find(t => t.type === 'page')) break } catch {}
    await sleep(100)
  }
  const target = targets?.find(t => t.type === 'page')
  if (!target) { chrome.kill('SIGKILL'); throw new Error('cdp: Chromium did not start') }
  const ws = new WebSocket(target.webSocketDebuggerUrl)
  await new Promise(r => ws.addEventListener('open', r))

  let nextId = 1
  const pending = new Map()
  const listeners = []
  ws.addEventListener('message', ev => {
    const m = JSON.parse(ev.data)
    if (m.id && pending.has(m.id)) { const { res, rej } = pending.get(m.id); pending.delete(m.id); m.error ? rej(new Error(m.error.message)) : res(m.result) }
    else if (m.method) listeners.forEach(l => l(m))
  })
  const send = (method, params = {}) => new Promise((res, rej) => {
    const id = nextId++
    pending.set(id, { res, rej })
    ws.send(JSON.stringify({ id, method, params }))
  })
  const once = method => new Promise(r => {
    const l = m => { if (m.method === method) { listeners.splice(listeners.indexOf(l), 1); r(m) } }
    listeners.push(l)
  })

  // Everything the page reports as an error, for test V8 ("no errors in the console").
  const errors = []
  // Dialogs the page opens (the browser's "Leave site?" warning of the
  // workspace, §5.14) are recorded and accepted, so a navigation never waits
  // on one.
  const dialogs = []
  listeners.push(m => {
    if (m.method !== 'Page.javascriptDialogOpening') return
    dialogs.push(m.params.type)
    send('Page.handleJavaScriptDialog', { accept: true }).catch(() => {})
  })
  await send('Page.enable'); await send('Runtime.enable'); await send('DOM.enable')
  // Download YAML must never write a file on the Mac: the tests read the
  // download from the page instead (see captureDownload in form.mjs).
  try { await send('Page.setDownloadBehavior', { behavior: 'deny' }) } catch {}
  listeners.push(m => {
    if (m.method === 'Runtime.exceptionThrown')
      errors.push('exception: ' + (m.params.exceptionDetails?.exception?.description ?? m.params.exceptionDetails?.text ?? '').split('\n')[0])
    if (m.method === 'Runtime.consoleAPICalled' && m.params.type === 'error')
      errors.push('console.error: ' + m.params.args.map(a => a.value ?? a.description).join(' ').slice(0, 400))
  })

  let W = width, H = height
  const metrics = () => send('Emulation.setDeviceMetricsOverride', { width: W, height: H, deviceScaleFactor: 1, mobile: false })
  await metrics()

  const evaluate = async expr => {
    const r = await send('Runtime.evaluate', { expression: expr, awaitPromise: true, returnByValue: true })
    if (r.exceptionDetails) throw new Error('eval: ' + (r.exceptionDetails.exception?.description || r.exceptionDetails.text))
    return r.result.value
  }

  const clickAt = async (x, y) => {
    await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y })
    await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', clickCount: 1 })
    await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', clickCount: 1 })
  }

  // The centre of the first visible element that `finder` (page-side JS
  // returning an element or null) returns, scrolled into view at once (the
  // site scrolls smoothly, and a point read during the scroll is wrong). The
  // element under that point must be the element or inside it: a click that
  // would land on something else (the sticky top bar) fails instead.
  const centreOf = finder => evaluate(`(() => {
    const el = (${finder})();
    if (!el) return null;
    el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
    const r = el.getBoundingClientRect();
    const x = r.x + r.width / 2, y = r.y + r.height / 2;
    const at = document.elementFromPoint(x, y);
    const covered = !(at && (at === el || el.contains(at) || at.contains(el) && at.tagName === 'LABEL'));
    return { x, y, covered, at: at ? at.tagName + '.' + at.className : null };
  })()`)

  const VISIBLE = `e => { const r = e.getBoundingClientRect(); const s = getComputedStyle(e); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none' }`
  /** Page-side JS for: the first visible element matching `sel` whose
      accessible text (aria-label, or text content) equals `text`, or
      contains it when no element equals it. Without text, the first visible
      match. `within` narrows the search to a container selector. */
  const finderFor = (sel, text, within) => `() => {
    const root = ${within ? `document.querySelector(${JSON.stringify(within)})` : 'document'};
    if (!root) return null;
    const name = e => (e.getAttribute('aria-label') || e.textContent || e.value || '').replace(/\\s+/g, ' ').trim();
    const all = [...root.querySelectorAll(${JSON.stringify(sel)})].filter(${VISIBLE});
    ${text == null ? 'return all[0] || null;' : `const t = ${JSON.stringify(text)};
    return all.find(e => name(e) === t) || all.filter(e => name(e).includes(t)).sort((a, b) => name(a).length - name(b).length)[0] || null;`}
  }`

  const api = {
    send, errors, dialogs,
    eval: evaluate,
    async size(w, h) { W = w; H = h; await metrics() },
    async goto(url) {
      const l = once('Page.loadEventFired')
      await send('Page.navigate', { url })
      let timer
      await Promise.race([l, new Promise((_, rej) => { timer = setTimeout(() => rej(new Error(`goto: no load event after 20 s: ${url}`)), 20000) })])
      clearTimeout(timer)
      await sleep(300)
    },
    sleep,
    /** Waits until the page-side expression is truthy; returns its value. */
    async waitFor(expr, { timeout = 8000, what = expr } = {}) {
      const end = Date.now() + timeout
      for (;;) {
        const v = await evaluate(`(async () => { try { const v = await (${expr}); return v instanceof Node ? true : v } catch { return null } })()`)
        if (v) return v
        if (Date.now() > end) throw new Error(`waitFor timed out: ${what}`)
        await sleep(60)
      }
    },
    /** A real mouse click on an element found by selector and text. */
    async click(sel, text, { within } = {}) {
      const what = `${sel}${text != null ? ` "${text}"` : ''}${within ? ` in ${within}` : ''}`
      const c = await centreOf(finderFor(sel, text, within))
      if (!c) throw new Error(`click: not found: ${what}`)
      if (c.covered) throw new Error(`click: ${what} is covered by ${c.at}`)
      await clickAt(c.x, c.y)
      await sleep(40)
    },
    async exists(sel, text, { within } = {}) {
      return evaluate(`!!(${finderFor(sel, text, within)})()`)
    },
    clickAt,
    /** Types text where the focus is, as a keyboard would insert it. */
    async insertText(text) { await send('Input.insertText', { text }); await sleep(10) },
    /** Types text one character at a time (for keys a field reacts to). */
    async typeChars(text) {
      for (const ch of text) {
        await send('Input.dispatchKeyEvent', { type: 'keyDown', key: ch, text: ch, unmodifiedText: ch })
        await send('Input.dispatchKeyEvent', { type: 'keyUp', key: ch })
      }
      await sleep(10)
    },
    async key(name, { modifiers = 0 } = {}) {
      const k = KEYS[name]
      if (!k) throw new Error(`key: unknown key ${name}`)
      await send('Input.dispatchKeyEvent', { type: 'rawKeyDown', modifiers, ...k })
      if (k.text) await send('Input.dispatchKeyEvent', { type: 'char', modifiers, key: k.key, text: k.text })
      await send('Input.dispatchKeyEvent', { type: 'keyUp', modifiers, ...k })
      await sleep(20)
    },
    /** Selects everything in the focused field (⌘A) so the next text replaces it. */
    async selectAll() {
      await send('Input.dispatchKeyEvent', { type: 'rawKeyDown', modifiers: 4, key: 'a', code: 'KeyA', windowsVirtualKeyCode: 65, commands: ['selectAll'] })
      await send('Input.dispatchKeyEvent', { type: 'keyUp', modifiers: 4, key: 'a', code: 'KeyA', windowsVirtualKeyCode: 65 })
    },
    /** Sets the files of an <input type=file> (DOM.setFileInputFiles). */
    async setFiles(sel, paths) {
      const { root } = await send('DOM.getDocument', { depth: -1, pierce: true })
      const { nodeId } = await send('DOM.querySelector', { nodeId: root.nodeId, selector: sel })
      if (!nodeId) throw new Error(`setFiles: not found: ${sel}`)
      await send('DOM.setFileInputFiles', { nodeId, files: paths })
    },
    async shot(path, { full = false } = {}) {
      const p = { format: 'png' }
      if (full) {
        const { cssContentSize } = await send('Page.getLayoutMetrics')
        p.clip = { x: 0, y: 0, width: W, height: Math.ceil(cssContentSize.height), scale: 1 }
        p.captureBeyondViewport = true
      }
      const { data } = await send('Page.captureScreenshot', p)
      writeFileSync(path, Buffer.from(data, 'base64'))
    },
    async close() {
      try { ws.close() } catch {}
      try { chrome.kill('SIGKILL') } catch {}
      await sleep(100)
      try { rmSync(profile, { recursive: true, force: true }) } catch {}
    },
  }
  return api
}

/** The text of the YAML view's editor. CodeMirror 6 keeps its view on the
    DOM node of .cm-content: as `cmTile` in the version installed here
    (@codemirror/view 6.39), as `cmView` in earlier ones. */
export const YAML_VIEW_TEXT = `(() => { const c = document.querySelector('.cm-content'); const h = c && (c.cmTile || c.cmView); return h && h.view ? h.view.state.doc.toString() : null })()`
