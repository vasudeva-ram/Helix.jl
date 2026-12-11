// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// browser.mjs <steps.json> — the site in a headless Chromium, driven over the
// DevTools protocol: pages opened, buttons
// pressed, screenshots taken. Node 22+ (its WebSocket); no dependencies.
//
// Usage, from web/front:
//   HELIX_SITE=https://<the site> node test/browser.mjs steps.json
// HELIX_SITE   the site (default http://127.0.0.1:3000, the Vite dev server)
// CHROMIUM     the browser (default: Playwright's Chromium in ~/Library/Caches)
// When the site asks for a password, every request carries it (HTTP Basic):
// HELIX_FRONT_PASSWORD.
//
// Steps, in order (each object may hold several, run in this order):
//   {init: "js"}          run before each page's own scripts
//   {nav: "/path", after?: ms}
//   {w: px, h?: px}       the window's size
//   {eval: "js", after?: ms}
//   {until: "js", timeout?: ms}   wait until the expression is true
//   {print: "js", label?}
//   {wait: ms}
//   {shot: "out.png"}
// Started by Vasudeva's site session (2026-11-02) as a scratchpad tool.

import { spawn } from 'node:child_process'
import { readFileSync, writeFileSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import path from 'node:path'

const SITE = (process.env.HELIX_SITE ?? 'http://127.0.0.1:3000').replace(/\/$/, '')
const CHROMIUM = process.env.CHROMIUM ??
  `${process.env.HOME}/Library/Caches/ms-playwright/chromium-1134/chrome-mac/Chromium.app/Contents/MacOS/Chromium`
const password = process.env.HELIX_FRONT_PASSWORD ?? ''

const steps = JSON.parse(readFileSync(process.argv[2], 'utf8'))
const profile = mkdtempSync(path.join(tmpdir(), 'helix-browser-'))
const port = 9333 + Math.floor(Math.random() * 500)
const proc = spawn(CHROMIUM, ['--headless=new', '--disable-gpu', '--hide-scrollbars', `--remote-debugging-port=${port}`,
  `--user-data-dir=${profile}`, '--window-size=1440,1000', 'about:blank'], { stdio: 'ignore' })
const sleep = ms => new Promise(ok => setTimeout(ok, ms))

let targets = []
for (let i = 0; i < 60 && !targets.length; i++) {
  try { targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json() } catch {}
  if (!targets.length) await sleep(250)
}
const ws = new WebSocket(targets.find(t => t.type === 'page').webSocketDebuggerUrl)
await new Promise(ok => ws.addEventListener('open', ok))
let id = 0
const pending = new Map()
ws.addEventListener('message', ev => {
  const m = JSON.parse(ev.data)
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id) }
})
const send = (method, params = {}) => new Promise(ok => {
  const i = ++id
  pending.set(i, ok)
  ws.send(JSON.stringify({ id: i, method, params }))
})
const evaluate = async js => {
  const r = await send('Runtime.evaluate', { expression: js, awaitPromise: true, returnByValue: true })
  if (r.result?.exceptionDetails) {
    return 'EXCEPTION: ' + JSON.stringify(r.result.exceptionDetails.exception?.description ?? r.result.exceptionDetails.text)
  }
  return r.result?.result?.value
}

await send('Page.enable')
await send('Runtime.enable')
await send('Emulation.setDeviceMetricsOverride', { width: 1440, height: 1000, deviceScaleFactor: 2, mobile: false })
if (password) {
  await send('Network.enable')
  await send('Network.setExtraHTTPHeaders',
    { headers: { Authorization: `Basic ${Buffer.from(`browser:${password}`).toString('base64')}` } })
}
try {
  for (const s of steps) {
    if (s.init) await send('Page.addScriptToEvaluateOnNewDocument', { source: s.init })
    if (s.nav) { await send('Page.navigate', { url: SITE + s.nav }); await sleep(s.after ?? 2500) }
    if (s.w) await send('Emulation.setDeviceMetricsOverride', { width: s.w, height: s.h ?? 1000, deviceScaleFactor: 2, mobile: false })
    if (s.eval) {
      const v = await evaluate(s.eval)
      if (typeof v === 'string' && v.startsWith('EXCEPTION')) console.log(v)
      await sleep(s.after ?? 400)
    }
    if (s.until) {
      const t0 = Date.now()
      while (!(await evaluate(s.until)) && Date.now() - t0 < (s.timeout ?? 120_000)) await sleep(1000)
      console.log('until', ((Date.now() - t0) / 1000).toFixed(1), 's')
    }
    if (s.print) console.log(s.label ?? 'print', '→', JSON.stringify(await evaluate(s.print)))
    if (s.wait) await sleep(s.wait)
    if (s.shot) {
      const r = await send('Page.captureScreenshot', { format: 'png' })
      writeFileSync(s.shot, Buffer.from(r.result.data, 'base64'))
      console.log('shot', s.shot)
    }
  }
} finally {
  ws.close()
  proc.kill('SIGKILL')
  await sleep(300)
  rmSync(profile, { recursive: true, force: true })
}
