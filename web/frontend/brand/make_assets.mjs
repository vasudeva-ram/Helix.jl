// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy
//
// Renders the raster files of the Helix logo from its SVG files
// (brand/README.md), with the headless Chromium of the browser tests,
// so that the mark and the Spectral face come out as on the site.
//
//   node brand/make_assets.mjs            (from web/frontend; needs the internet for the font)
//
// Writes, for the site (public/): favicon.ico (16, 32, 48 px), apple-touch-icon.png
// (180 px), og-card.png (1200 × 630, the link-preview card). For GitHub, which
// takes them by upload (brand/): github-avatar-500.png, github-social-preview-1280x640.png.
import { execFileSync } from 'node:child_process'
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { launch } from '../tests/browser/cdp.mjs'

const here = resolve(import.meta.dirname)
const pub = resolve(here, '../public')
const MARK = `file://${pub}/logo/helix-mark.svg`
const SMALL = `file://${pub}/logo/helix-favicon.svg`
const PAPER = '#faf7f1'
const INK = '#23201c'
// The one-line description of Helix (LAUNCH.md §1; Vasudeva 2026-12-16: the card says what the README and the package say).
const LINE = 'A free, open-source platform for solving DSGE models with sequence-space methods'
const FONT = '<link href="https://fonts.googleapis.com/css2?family=Spectral:wght@400;600&display=block" rel="stylesheet">'

const tmp = mkdtempSync(join(tmpdir(), 'helix-logo-'))
const page = (name, w, h, body, { transparent = false } = {}) => {
  const f = join(tmp, `${name}.html`)
  writeFileSync(f, `<!doctype html><html><head><meta charset="utf-8">${FONT}<style>
    html,body{margin:0;width:${w}px;height:${h}px;overflow:hidden;background:${transparent ? 'transparent' : PAPER}}
    body{display:flex;align-items:center;justify-content:center;font-family:Spectral,serif;color:${INK}}
    img{display:block}
  </style></head><body>${body}</body></html>`)
  return `file://${f}`
}

// The link-preview card: the mark at 200 px on the left, "Helix" beside it, the
// line below, all inside the 1000 × 500 safe area at the centre.
const card = (w, h) => page(`card-${w}`, w, h, `
  <div style="width:1000px;height:500px;display:flex;flex-direction:column;justify-content:center">
    <div style="display:flex;align-items:center;gap:44px">
      <img src="${MARK}" width="200" height="200" alt="">
      <span style="font-weight:600;font-size:96px;line-height:1;letter-spacing:-0.01em">Helix</span>
    </div>
    <p style="margin:44px 0 0 0;font-weight:400;font-size:34px;line-height:1.3;opacity:.75;max-width:1000px;text-wrap:balance">${LINE}</p>
  </div>`)

const jobs = [
  ...[16, 32, 48].map(n => ({ out: join(tmp, `ico-${n}.png`), w: n, h: n, url: page(`ico-${n}`, n, n, `<img src="${SMALL}" width="${n}" height="${n}" alt="">`, { transparent: true }), transparent: true })),
  { out: join(pub, 'apple-touch-icon.png'), w: 180, h: 180, url: page('touch', 180, 180, `<img src="${SMALL}" width="136" height="136" alt="">`) },
  { out: join(pub, 'og-card.png'), w: 1200, h: 630, url: card(1200, 630), font: true },
  { out: join(here, 'github-social-preview-1280x640.png'), w: 1280, h: 640, url: card(1280, 640), font: true },
  { out: join(here, 'github-avatar-500.png'), w: 500, h: 500, url: page('avatar', 500, 500, `<img src="${MARK}" width="300" height="300" alt="">`) },
]

const b = await launch({ width: 1280, height: 720 })
try {
  for (const j of jobs) {
    await b.size(j.w, j.h)
    await b.send('Emulation.setDefaultBackgroundColorOverride', j.transparent ? { color: { r: 0, g: 0, b: 0, a: 0 } } : {})
    await b.goto(j.url)
    await b.waitFor(`Promise.all([...document.images].map(i => i.decode())).then(() => true)`)
    if (j.font) {
      await b.waitFor(`document.fonts.ready.then(() => document.fonts.check('600 96px Spectral') && document.fonts.check('400 34px Spectral'))`, { timeout: 15000, what: 'the Spectral face' })
    }
    await b.shot(j.out)
    console.log('wrote', j.out)
  }
} finally {
  await b.close()
}

execFileSync('magick', [16, 32, 48].map(n => join(tmp, `ico-${n}.png`)).concat(join(pub, 'favicon.ico')))
console.log('wrote', join(pub, 'favicon.ico'))
rmSync(tmp, { recursive: true, force: true })
