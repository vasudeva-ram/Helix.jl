// The tutorial page (Docs/tutorial_redesign_spec.md §9, checks 1–9). Its own
// mock server; nothing is solved.
//
//   node tests/browser/t-tutorial.mjs [folder for the PDF and screenshots]
import { mkdirSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { readFileSync } from 'node:fs'
import { launch } from './cdp.mjs'
import { startServer } from './server.mjs'
import { FRONTEND } from '../support/models.mjs'

const OUT = process.argv[2] ?? join(tmpdir(), 'helix-tutorial-tests')
mkdirSync(OUT, { recursive: true })
const src = readFileSync(`${FRONTEND}/src/pages/TutorialsPage.tsx`, 'utf8')
const SLUGS = [...src.matchAll(/slug:\s*'([^']+)'/g)].map(m => m[1])
const server = await startServer({ port: 3009 })
let failed = 0
const check = (ok, label) => { if (!ok) { failed++; console.log(`FAIL  ${label}`) } else console.log(`pass  ${label}`) }
const near = (a, b, tol = 2) => Math.abs(a - b) <= tol
/** Page errors, without the mock API's refusals (it answers 503 to everything but /api/health). */
const realErrors = errs => errs.filter(e => !/503|Service Unavailable|LOOKFEEL-NO-SOLVE|api\//i.test(String(e)))

const open = async (b, slug) => {
  await b.goto(`${server.url}/tutorials/${slug}`)
  await b.waitFor(`document.querySelector('.tut-facts') && document.querySelector('.ws-root .ws-seg')`, { timeout: 15000, what: `/tutorials/${slug}` })
  await b.sleep(200)
}
const fileInForm = b => b.eval(`document.querySelector('.tut-filebar .fname').textContent`)

try {
  // 1, 2. Every tutorial: front matter, §1 open, every cross-reference resolves.
  {
    const b = await launch({ width: 1440, height: 900 })
    for (const slug of SLUGS) {
      await open(b, slug)
      const r = JSON.parse(await b.eval(`JSON.stringify((() => {
        const rows = [...document.querySelectorAll('.tut-facts .row')]
        const files = rows.find(r => /^Model files?$/.test(r.querySelector('dt').textContent))
        const links = files ? [...files.querySelectorAll('a.filelink')].map(a => a.getAttribute('href')) : []
        const secs = [...document.querySelectorAll('.tut-reader-md .tut-sec')].map(s => s.classList.contains('open'))
        const xrefs = [...document.querySelectorAll('.tut-reader-md a.xref')]
        const dead = xrefs.filter(a => !document.getElementById(decodeURIComponent(a.getAttribute('href').slice(1)))).map(a => a.textContent)
        return { links, secs, xrefs: xrefs.length, dead, title: document.querySelector('.tut-title').textContent, h1s: document.querySelectorAll('h1').length }
      })())`))
      check(r.links.length > 0 && r.links.every(h => h.startsWith('/workspace?open=')), `${slug}: front matter names ${r.links.length} model file(s), each bundled`)
      check(r.secs.length > 1 && r.secs[0] && r.secs.slice(1).every(o => !o), `${slug}: §1 open, the other ${r.secs.length - 1} closed`)
      check(r.dead.length === 0, `${slug}: ${r.xrefs} cross-references, none dead${r.dead.length ? ' — dead: ' + r.dead.join(', ') : ''}`)
      check(r.h1s === 1, `${slug}: one h1 ("${r.title}")`)
    }
    const errs = realErrors(b.errors)
    check(errs.length === 0, `no page errors across the ten tutorials${errs.length ? ': ' + errs.slice(0, 3).join(' | ') : ''}`)
    await b.close()
  }

  // 3. Krusell-Smith: every form line shows its part of the form.
  {
    const b = await launch({ width: 1440, height: 900 })
    await open(b, 'krusell-smith')
    const specs = JSON.parse(await b.eval(`JSON.stringify([...document.querySelectorAll('.tut-reader-md .formlink')].map(f => ({ opens: f.dataset.opens, file: f.dataset.file || '' })))`))
    check(specs.length === 10, `krusell-smith: ten form lines (${specs.length})`)
    for (let i = 0; i < specs.length; i++) {
      const s = specs[i]
      await b.eval(`(() => { const f = document.querySelectorAll('.tut-reader-md .formlink')[${i}]; f.closest('.tut-sec').querySelector('.tut-sec-toggle').getAttribute('aria-expanded') === 'true' || f.closest('.tut-sec').querySelector('.tut-sec-toggle').click(); f.scrollIntoView({ block: 'center' }); f.click() })()`)
      await b.sleep(1600)
      const r = JSON.parse(await b.eval(`JSON.stringify((() => {
        const pane = document.querySelector('.tut-ws-scroll').getBoundingClientRect()
        const mark = document.querySelector('.tut-ws-scroll .ws-arrived')
        const m = mark && mark.getBoundingClientRect()
        const sec = mark && mark.closest('.ws-sec')
        const row = mark && (mark.matches('.ft-row-wrap') ? mark : null)
        const tab = [...document.querySelectorAll('.tut-ws-scroll [role=tab][aria-selected=true]')].map(t => t.textContent)
        return { marked: !!mark, inView: !!m && m.top >= pane.top - 2 && m.top < pane.bottom - 40, sec: sec && sec.id, rowOpen: !!row && row.classList.contains('open'),
          table: mark && (mark.getAttribute('aria-label') || mark.closest('.ft')?.getAttribute('aria-label')), tabs: tab, status: !!document.querySelector('.tut-ws-scroll .ws-status') }
      })())`))
      const file = await fileInForm(b)
      if (s.opens === 'solve') {
        const solve = await b.eval(`(() => { const m = document.querySelector('.tut-ws-scroll .ws-arrived'); return !!m && m.matches('.ws-solve') })()`)
        check(solve && r.inView && r.tabs.includes('Build') && !r.status, `line ${i + 1} (solve): the Solve button is shown and marked, not pressed (tab ${r.tabs.join('/')})`)
        continue
      }
      const parts = s.opens.split('/')
      const wantSec = `ws-sec-${parts[0]}`
      const wantRow = parts[0] === 'agents' ? parts.length > 3 : parts[0] === 'steady-state' ? parts.length > 2 : parts.length > 1
      check(r.marked && r.inView && r.sec === wantSec && (!wantRow || r.rowOpen) && (!s.file || file === s.file.split('/').pop()),
        `line ${i + 1} (${s.file ? s.file.split('/').pop() + ' ' : ''}${s.opens}): ${r.sec}${r.table ? ' · ' + r.table : ''}${wantRow ? (r.rowOpen ? ' · row open' : ' · ROW NOT OPEN') : ''}${r.inView ? '' : ' · NOT IN VIEW'} · file ${file}`)
    }
    errsCheck(b, 'form lines')
    await b.close()
  }

  // 4. T8: a changed form asks before another file opens.
  {
    const b = await launch({ width: 1440, height: 900 })
    await open(b, 'krusell-smith')
    await b.click('.tut-ws-scroll .ws-name')
    await b.eval(`(() => { const i = document.querySelector('.tut-ws-scroll .ws-name'); i.setSelectionRange(i.value.length, i.value.length) })()`)
    await b.insertText(' (edited)')
    await b.sleep(200)
    await b.eval(`document.querySelector('.tut-facts a.filelink[href*="Calibration"]').click()`)
    await b.sleep(300)
    check(await b.exists('.tut-ask'), 'T8: a changed form: the question shows before the calibrated file opens')
    await b.click('.tut-ask button', 'Cancel')
    await b.sleep(200)
    const kept = await b.eval(`document.querySelector('.tut-ws-scroll .ws-name').value`)
    check(!(await b.exists('.tut-ask')) && (await fileInForm(b)) === 'KrusellSmith-Tutorial.yaml' && kept.endsWith('(edited)'), 'T8: Cancel keeps the file and the change')
    await b.eval(`document.querySelector('.tut-facts a.filelink[href*="Calibration"]').click()`)
    await b.sleep(300)
    await b.click('.tut-ask button', 'Discard changes')
    await b.waitFor(`document.querySelector('.tut-filebar .fname').textContent === 'KrusellSmith-Tutorial-Calibration.yaml'`)
    await b.sleep(400)
    const after = await b.eval(`JSON.stringify({ name: document.querySelector('.tut-ws-scroll .ws-name').value, back: !!document.querySelector('.tut-filebar .back'), mark: [...document.querySelectorAll('.tut-facts .file')].find(f => f.querySelector('.infm'))?.querySelector('code').textContent })`)
    const a = JSON.parse(after)
    check(!a.name.endsWith('(edited)') && a.back && a.mark === 'KrusellSmith-Tutorial-Calibration.yaml', `T8: Discard changes opens the calibrated file; the bar offers the way back; the front matter marks it (${after})`)
    await b.click('.tut-filebar .back')
    await b.waitFor(`document.querySelector('.tut-filebar .fname').textContent === 'KrusellSmith-Tutorial.yaml'`)
    check(true, 'T8: "Back to the model of this tutorial" opens the tutorial file (unchanged form: no question)')
    errsCheck(b, 'T8')
    await b.close()
  }

  // 5. T7: the band stays at the top of an open section; Close returns to its heading.
  {
    const b = await launch({ width: 1440, height: 900 })
    await open(b, 'krusell-smith')
    await b.eval(`document.querySelectorAll('.tut-reader-md .tut-sec-toggle')[1].click()`)
    await b.sleep(200)
    await b.eval(`(() => { const p = document.querySelector('.tut-pane-l'); const s = document.querySelectorAll('.tut-reader-md .tut-sec')[1]; p.scrollTop = s.offsetTop + 2000 })()`)
    await b.sleep(300)
    const r = JSON.parse(await b.eval(`JSON.stringify((() => {
      const p = document.querySelector('.tut-pane-l').getBoundingClientRect(); const s = document.querySelectorAll('.tut-reader-md .tut-sec')[1]
      const h = s.querySelector('h2').getBoundingClientRect(); const top = s.querySelector('.sec-acts .sa-top')
      return { stuck: s.classList.contains('stuck'), band: h.top - p.top, topShown: getComputedStyle(top).display !== 'none', bg: getComputedStyle(s.querySelector('h2')).backgroundColor }
    })())`))
    check(r.stuck && near(r.band, 0) && r.topShown, `T7: inside §2 the band is at the top of the pane (${Math.round(r.band)} px) with "Back to the start"; band ${r.bg}`)
    await b.shot(`${OUT}/t7-band.png`)
    await b.eval(`document.querySelectorAll('.tut-reader-md .tut-sec')[1].querySelector('.sec-acts .sa-close').click()`)
    await b.sleep(300)
    const c = JSON.parse(await b.eval(`JSON.stringify((() => {
      const p = document.querySelector('.tut-pane-l').getBoundingClientRect(); const s = document.querySelectorAll('.tut-reader-md .tut-sec')[1]
      return { open: s.classList.contains('open'), at: s.getBoundingClientRect().top - p.top, h: p.height }
    })())`))
    // At the top of the pane, or as near as the shorter page allows.
    check(!c.open && c.at >= -1 && c.at < c.h - 60, `T7: Close closes §2 with its heading in view (${Math.round(c.at)} px from the top of the pane)`)
    errsCheck(b, 'T7')
    await b.close()
  }

  // 6. T11: below 1180 px, one pane at a time; the way back.
  {
    const b = await launch({ width: 390, height: 844 })
    await open(b, 'krusell-smith')
    check(await b.eval(`getComputedStyle(document.querySelector('.tut-switch')).display === 'flex'`), 'T11: the Tutorial | Model switch shows at 390 px')
    await b.eval(`document.querySelectorAll('.tut-reader-md .tut-sec-toggle')[3].click()`)
    await b.sleep(200)
    const y = await b.eval(`(() => { const f = [...document.querySelectorAll('.tut-reader-md .formlink')].find(f => f.dataset.opens === 'agents/Household/policies'); f.scrollIntoView({ block: 'center' }); return document.querySelector('.tut-pane-l').scrollTop })()`)
    await b.eval(`[...document.querySelectorAll('.tut-reader-md .formlink')].find(f => f.dataset.opens === 'agents/Household/policies').click()`)
    await b.sleep(1800)
    const m = JSON.parse(await b.eval(`JSON.stringify({ left: document.querySelector('.tut-frame').scrollLeft, w: document.querySelector('.tut-frame').clientWidth, back: document.querySelector('.tut-back')?.textContent, model: document.querySelector('.tut-switch [aria-selected=true]').textContent, marked: !!document.querySelector('.tut-ws-scroll .ws-arrived, .tut-ws-scroll .ft[aria-label="Policies of Household"]') })`))
    check(near(m.left, m.w, 4) && m.back === 'Back to 4.2' && m.model === 'Model', `T11: the line moved to the Model pane and offers "${m.back}"`)
    await b.shot(`${OUT}/t11-model.png`)
    await b.click('.tut-back')
    await b.sleep(900)
    const t = JSON.parse(await b.eval(`JSON.stringify({ left: document.querySelector('.tut-frame').scrollLeft, y: document.querySelector('.tut-pane-l').scrollTop, back: !!document.querySelector('.tut-back') })`))
    check(t.left < 4 && near(t.y, y, 2) && !t.back, `T11: the way back returns to the same place (${Math.round(t.y)} vs ${Math.round(y)}) and goes`)
    const scroll = await b.eval(`document.documentElement.scrollWidth <= window.innerWidth + 1`)
    check(scroll, 'T11: no horizontal scroll of the page itself at 390 px')
    errsCheck(b, 'T11')
    await b.close()
  }

  // 7. T15: the split.
  {
    const b = await launch({ width: 1280, height: 800 })
    for (const [w, want] of [[1280, 589], [1440, 656], [1920, 656]]) {
      await b.size(w, 900)
      await open(b, 'krusell-smith')
      // The cap is 74ch in the pane's own font: measured before Spectral has
      // loaded, it is 74ch of the fallback (Georgia, 727 px against 592 px).
      await b.waitFor(`document.fonts.status === 'loaded'`, { timeout: 15000, what: 'the web fonts' })
      const got = await b.eval(`document.querySelector('.tut-pane-l').offsetWidth`)
      check(near(got, want, 3), `T15: at ${w} px the tutorial pane is ${got} px (want ≈ ${want})`)
    }
    await b.close()
  }

  // 8. T4: printing gives the whole tutorial.
  {
    const b = await launch({ width: 1440, height: 900 })
    await open(b, 'krusell-smith')
    const { data } = await b.send('Page.printToPDF', { printBackground: true })
    const pdf = Buffer.from(data, 'base64')
    writeFileSync(`${OUT}/krusell-smith.pdf`, pdf)
    const pages = (pdf.toString('latin1').match(/\/Type\s*\/Page[^s]/g) || []).length
    check(pages > 15, `T4: Krusell-Smith prints ${pages} pages from the two-pane view`)
    const closed = await b.eval(`document.querySelectorAll('.tut-reader-md .tut-sec.open').length`)
    check(closed === 1, 'T4: after printing, the sections are as they were (§1 open)')
    await b.close()
  }

  // 9. T14: Markets in the tutorial pane.
  {
    const b = await launch({ width: 1440, height: 900 })
    await open(b, 'krusell-smith')
    await b.click('.tut-ws-scroll #ws-sec-markets > .ws-sec-head')
    await b.sleep(300)
    const r = JSON.parse(await b.eval(`JSON.stringify((() => {
      const t = document.querySelector('.tut-ws-scroll .ft[aria-label="Markets"]')
      const words = document.createRange(); words.selectNodeContents(t.querySelectorAll('.ft-head .ft-h')[1])
      const h = words.getBoundingClientRect(); const a = t.querySelector('.ft-add').getBoundingClientRect(); const all = t.getBoundingClientRect()
      return { overlap: h.right > a.left && h.left < a.right && h.bottom > a.top && h.top < a.bottom, at: (h.left - all.left) / all.width }
    })())`))
    check(!r.overlap && r.at > 0.55 && r.at < 0.75, `T14: "Clears in" starts at ${Math.round(r.at * 100)}% of the table, clear of "+ Add market"`)
    await b.close()
  }
} finally {
  server.stop()
}

function errsCheck(b, what) {
  const errs = realErrors(b.errors)
  check(errs.length === 0, `${what}: no page errors${errs.length ? ': ' + errs.slice(0, 3).join(' | ') : ''}`)
}

console.log(failed ? `\nT: ${failed} FAILED` : '\nT: all passed')
console.log(`files: ${OUT}`)
process.exitCode = failed ? 1 : 0
