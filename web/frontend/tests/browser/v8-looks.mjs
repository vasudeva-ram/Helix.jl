// V8, the looks and the keyboard (Docs/form_redesign_spec.md §10).
//
//   node tests/browser/v8-looks.mjs <folder for screenshots>
//
// - At 1440, 820 and 390 px: every section open in turn, a screenshot of
//   each, and no horizontal page scroll.
// - The tutorial page at 1180 and 1440 px, with Agents open: the workspace
//   pane takes the narrow layout (the split is set, Docs/tutorial_redesign_spec.md T15).
// - By keyboard: a focus ring on every control Tab reaches; the "?" popover,
//   the More menu and its confirmation, the Solve menu, and the agent tabs.
// - No errors in the page.
import { mkdirSync } from 'node:fs'
import { launch } from './cdp.mjs'
import { startServer } from './server.mjs'

const OUT = process.argv[2]
if (!OUT) { console.log('usage: node tests/browser/v8-looks.mjs <folder>'); process.exit(2) }
mkdirSync(OUT, { recursive: true })
const MODEL = 'one-asset-hank/OneAssetHANK-Tutorial-Calibration.yaml'
const SECTIONS = ['agents', 'markets', 'exogenous', 'parameters', 'steady-state', 'solution']
const server = await startServer({ port: 3007 })
let failed = 0
const check = (ok, label) => { if (!ok) { failed++; console.log(`FAIL  ${label}`) } else console.log(`pass  ${label}`) }
const errors = []

try {
  for (const W of [1440, 820, 390]) {
    const b = await launch({ width: W, height: 900 })
    await b.goto(`${server.url}/workspace?open=${MODEL}`)
    await b.waitFor(`document.querySelector('.ws-root .ws-seg')`)
    await b.shot(`${OUT}/${W}-closed.png`, { full: true })
    let worst = await b.eval('document.documentElement.scrollWidth - innerWidth')
    for (const s of SECTIONS) {
      await b.click(`#ws-sec-${s} > .ws-sec-head`)
      await b.sleep(150)
      worst = Math.max(worst, await b.eval('document.documentElement.scrollWidth - innerWidth'))
      await b.shot(`${OUT}/${W}-${s}.png`, { full: true })
    }
    check(worst <= 0, `${W} px: no horizontal page scroll (widest overflow ${worst} px)`)
    errors.push(...b.errors)
    await b.close()
  }

  {
    const b = await launch({ width: 1440, height: 1000 })
    for (const [name, width] of [['1180', 1180], ['1440', 1440]]) {
      await b.size(width, 1000)
      await b.goto(`${server.url}/tutorials/one-asset`)
      await b.waitFor(`document.querySelector('.ws-root .ws-seg')`)
      const w = Math.round(await b.eval(`document.querySelector('.ws-root').getBoundingClientRect().width`))
      await b.click('#ws-sec-agents > .ws-sec-head')
      await b.sleep(200)
      const narrow = await b.eval(`getComputedStyle(document.querySelector('.ft-head')).gridTemplateColumns.split(' ').length === 2`)
      check(narrow, `tutorial page at ${name} px (form ${w} px): the tables take the narrow layout`)
      await b.shot(`${OUT}/pane-${name}.png`)
    }
    errors.push(...b.errors)
    await b.close()
  }

  {
    const b = await launch({ width: 1440, height: 1000 })
    await b.goto(`${server.url}/workspace?open=${MODEL}`)
    await b.waitFor(`document.querySelector('.ws-root .ws-seg')`)
    const active = () => b.eval(`(() => { const e = document.activeElement; return e ? (e.getAttribute('aria-label') || e.textContent || e.tagName).trim().slice(0, 60) : '' })()`)

    // Focus rings: Tab through the top of the form.
    await b.eval(`document.querySelector('input[aria-label="Name of the model"]').focus()`)
    let ringless = []
    for (let i = 0; i < 14; i++) {
      await b.key('Tab')
      const r = await b.eval(`(() => { const e = document.activeElement; const c = getComputedStyle(e);
        const ring = c.outlineStyle !== 'none' && parseFloat(c.outlineWidth) > 0;
        const field = /INPUT|SELECT|TEXTAREA/.test(e.tagName) && c.borderColor === 'rgb(140, 47, 40)';
        return { ok: ring || field, name: (e.getAttribute('aria-label') || e.textContent || e.tagName).trim().slice(0, 40) } })()`)
      if (!r.ok) ringless.push(r.name)
    }
    check(ringless.length === 0, `a focus ring on every control Tab reaches${ringless.length ? ` (none on: ${ringless.join(' | ')})` : ''}`)

    // The "?" popover.
    await b.click('#ws-sec-agents > .ws-sec-head')
    await b.eval(`document.querySelector('button[aria-label="What is a state?"]').focus()`)
    await b.key('Enter')
    check(await b.exists('[role=dialog]'), 'Enter on "?" opens its text')
    await b.key('Tab')
    check(/Read more in the Reference/.test(await active()), 'Tab reaches the link in the "?" text')
    await b.key('Escape')
    check(!(await b.exists('[role=dialog]')) && (await active()) === 'What is a state?', 'Escape closes it and gives the focus back to "?"')

    // The agent tabs.
    await b.eval(`document.querySelector('[role=tab][aria-selected=true].ws-stab').focus()`)
    await b.key('ArrowRight')
    check(await b.eval(`document.querySelectorAll('.ws-stab[role=tab]')[1].getAttribute('aria-selected') === 'true'`), 'ArrowRight moves to the next agent tab')

    // More, and its confirmation.
    await b.eval(`[...document.querySelectorAll('button')].find(e => e.textContent.trim() === 'More').focus()`)
    await b.key('Enter')
    check(/Reset form/.test(await active()), 'Enter on More opens the menu, focus on its first item')
    await b.key('Enter')
    check(await b.exists('[role=alertdialog]') && (await active()) === 'Download YAML first', 'Enter on Reset form asks first, focus on "Download YAML first"')
    await b.key('Escape')
    check(!(await b.exists('[role=alertdialog]')), 'Escape cancels the question')

    // The Solve menu.
    await b.eval(`document.querySelector('button[aria-label="More solve options"]').focus()`)
    await b.key('Enter')
    check(/Check form for errors/.test(await active()), 'Enter on the Solve arrow opens its menu')
    await b.key('Escape')
    check(!(await b.exists('.ws-solve [role=menu]')), 'Escape closes it')
    errors.push(...b.errors)
    await b.close()
  }
  // The check (mock-up mockups/build-gate, 2026-12-03), with /api/precheck
  // answered in the page (the mock server refuses it). Every error that stops
  // the model is shown in one box under the Solve row (Vasudeva, 2026-12-03):
  // its eyebrow names the section and opens it, then the title and message of
  // the parser's one finding with the rest behind a link, or the sentences of
  // the form's own marks, which stop the run before anything is sent.
  {
    const b = await launch({ width: 1440, height: 1000 })
    await b.goto(`${server.url}/workspace?open=${MODEL}`)
    await b.waitFor(`document.querySelector('.ws-root .ws-seg')`)
    const answer = body => b.eval(`(() => {
      const orig = window.__origFetch || (window.__origFetch = window.fetch)
      window.__prechecks = 0
      window.fetch = (url, opts) => String(url).includes('/api/precheck')
        ? (window.__prechecks++, Promise.resolve(new Response(JSON.stringify(${JSON.stringify(body)}), { status: 200, headers: { 'Content-Type': 'application/json' } })))
        : orig(url, opts)
    })()`)
    const text = sel => b.eval(`document.querySelector(${JSON.stringify(sel)})?.textContent ?? ''`)
    const runTop = async () => {
      await b.click('.ws-tabs-row button[aria-label="More solve options"]')
      await b.click('[role=menuitem]', 'Check form for errors')
    }
    await answer({ ok: false, finding: {
      id: 'HX-PARSE-GUESS-BOUNDS', title: 'A guess outside its bounds', section: 'steady_states',
      message: 'The guess for `w`, 0.83, lies outside its bounds.',
      means: 'The search starts from the guess, and stays inside the bounds.', do: ['Change the guess or the bounds of `w`.'],
    } })
    await runTop()
    await b.waitFor(`document.querySelector('.ws-finding')`)
    check(/^Error in Steady state/.test(await text('.ws-finding')), 'a finding: the box under the Solve row, with the eyebrow "Error in Steady state"')
    check(/A guess outside its bounds.*outside its bounds\./.test(await text('.ws-finding')), 'the box has the title and the message')
    check(await b.eval(`document.querySelectorAll('.ws-finding').length === 1 && !document.querySelector('.ws-sec .ws-finding') && !document.querySelector('.ws-status')`), 'one box, outside the sections, and no sentence beside it')
    check(await b.eval(`(() => { const f = document.querySelector('.ws-finding').getBoundingClientRect(), s = document.querySelector('.ws-sec').getBoundingClientRect(); return Math.abs(f.width - s.width) < 2 })()`), 'the box is as wide as the form')
    check(await b.exists('#ws-sec-steady-state .ws-dot.problem') && await b.exists('#ws-sec-steady-state.problem'), 'the section gets the red dot and border')
    check(/1 problem found by the checks/.test(await text('#ws-sec-steady-state .ws-sec-sum')), 'its summary reads "1 problem found by the checks"')
    check(!(await b.exists('.ws-finding-more')), 'the rest of the message is closed')
    await b.click('.ws-finding button', 'Show the whole message')
    check(/What this means.*What to do.*HX-PARSE-GUESS-BOUNDS/.test(await text('.ws-finding-more')),
      '"Show the whole message" opens what it means, what to do, and the code')
    check(await b.eval(`document.querySelector('.ws-finding-more a.ref')?.getAttribute('href') === '/reference/errors#HX-PARSE-GUESS-BOUNDS'`), 'the code links to its entry on the Errors page')
    await b.click('.ws-finding .eyebrow button')
    await b.waitFor(`document.querySelector('#ws-body-steady-state')`)
    check(true, 'pressing the eyebrow opens the section')
    // Editing the section clears its mark: the last run no longer describes it.
    await b.click('[role=button]', 'Edit fixed value Y')
    await b.insertText('0')
    await b.key('Enter')
    check(!(await b.exists('#ws-sec-steady-state .ws-dot.problem')) && !(await b.exists('.ws-finding')), 'an edit in the section clears its red dot and the box')
    // A finding that concerns no section: shown in full under the line.
    await answer({ ok: false, finding: { id: 'HX-PARSE-NO-AGENTS', title: 'The model file has no agents: section', section: null, message: 'This file has no `agents:` section.', means: null, do: [] } })
    await runTop()
    await b.waitFor(`document.querySelector('.ws-finding')`)
    check(/^Error in the model.*no agents: section/.test(await text('.ws-finding')) && !(await b.exists('.ws-sec.problem')), 'a finding with no section: the same box, "Error in the model", and no section is marked')
    // A refusal of the site itself (its registry message, no finding).
    await answer({ id: 'HX-SITE-BUSY', title: 'Every solver is busy', message: 'All the solvers of the site are in use.' })
    await runTop()
    await b.waitFor(`document.querySelector('.ws-finding')?.textContent.includes('busy')`)
    check(/Every solver is busy/.test(await text('.ws-finding')), 'a refusal of the site is shown in the same box')
    // Passed; then no answer from the server.
    await answer({ ok: true })
    await b.click('.ws-foot button[aria-label="More solve options"]')
    await b.click('.ws-foot [role=menuitem]', 'Check form for errors')
    await b.waitFor(`document.querySelector('.ws-foot .ws-status')?.textContent.includes('passed')`)
    check(/The checks passed\. The model can be solved\./.test(await text('.ws-foot .ws-status')) && !(await b.exists('.ws-tabs-row + div .ws-status')),
      'from the foot: "The checks passed. The model can be solved." under the foot button only')
    await b.eval(`window.fetch = (url, opts) => String(url).includes('/api/precheck') ? Promise.reject(new TypeError('offline')) : window.__origFetch(url, opts)`)
    await b.click('.ws-foot button[aria-label="More solve options"]')
    await b.click('.ws-foot [role=menuitem]', 'Check form for errors')
    await b.waitFor(`document.querySelector('.ws-finding')?.textContent.includes('reached')`)
    check(/could not be reached/.test(await text('.ws-finding')) && !(await b.exists('.ws-foot .ws-finding')), 'no answer, from the foot: "The Helix server could not be reached" in the same box under the Solve row')
    errors.push(...b.errors)

    // The form's own marks: hidden until the checks are run, and then they
    // stop the run before anything is sent (no request, so no worker).
    await b.goto(`${server.url}/workspace?open=olg/OLG-Tutorial.yaml`)
    await b.waitFor(`document.querySelector('.ws-root .ws-seg')`)
    await answer({ ok: true })
    await b.click('#ws-sec-agents > .ws-sec-head')
    await b.click('[aria-label="Edit state a(-1)"]')
    await b.click('.ft-row-wrap.open input[aria-label="Grid min"]')
    await b.eval(`document.activeElement.select()`)
    await b.key('Backspace')
    check(!/needs the grid min/.test(await text('.ft-row-wrap.open')), 'an empty field shows no ✕ before the checks are run')
    await runTop()
    await b.waitFor(`document.querySelector('.ws-finding')`)
    check(/^Error in Agents.*The form has marked a problem.*needs the grid min/.test(await text('.ws-finding')), 'the form\'s own mark: the same box, "Error in Agents", with the sentence of the mark')
    check(await b.eval(`window.__prechecks === 0`), 'no request was sent')
    check(/1 problem marked in the form/.test(await text('#ws-sec-agents .ws-sec-sum')) && await b.exists('#ws-sec-agents .ws-dot.problem'), 'the section is marked: "1 problem marked in the form"')
    check(/needs the grid min/.test(await text('#ws-body-agents')), 'the ✕ of the field shows once the checks have been run')
    errors.push(...b.errors)
    await b.close()
  }

  // Closing the tab (§5.14): the browser's warning only while there are
  // changes that were not downloaded.
  {
    const b = await launch({ width: 1440, height: 1000 })
    await b.goto(`${server.url}/workspace?open=${MODEL}`)
    await b.waitFor(`document.querySelector('.ws-root .ws-seg')`)
    const warns = () => b.eval(`(() => { const e = new Event('beforeunload', { cancelable: true }); window.dispatchEvent(e); return e.defaultPrevented })()`)
    check(!(await warns()), 'just opened: no warning on closing the tab')
    await b.click('input[aria-label="Name of the model"]'); await b.insertText('x')
    check(await warns(), 'after an edit: the warning')
    await b.eval(`URL.createObjectURL = () => 'blob:none'`)
    await b.click('button', 'Download YAML')
    check(!(await warns()), 'after Download YAML: no warning')
    await b.click('input[aria-label="Name of the model"]'); await b.insertText('y')
    await b.click('button', 'More'); await b.click('[role=menuitem]', 'Reset form'); await b.click('[role=alertdialog] button', 'Discard changes')
    check(!(await warns()), 'after Reset form: no warning')
    await b.click('.ws-seg button', 'YAML')
    await b.eval(`document.querySelector('.cm-content').cmTile.view.dispatch({ changes: { from: 0, insert: '# ' } })`)
    check(await warns(), 'an edit in the YAML view: the warning')
    errors.push(...b.errors)
    await b.close()
  }

  check(errors.length === 0, `no page errors${errors.length ? `: ${errors.join(' | ')}` : ''}`)
} finally {
  server.stop()
}
console.log(failed ? `\nV8: ${failed} FAILED` : '\nV8: all passed')
process.exitCode = failed ? 1 : 0
