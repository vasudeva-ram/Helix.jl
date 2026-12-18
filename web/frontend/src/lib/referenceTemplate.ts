// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// The shapes of a Reference page (look round of 2026-12-12,
// Helix-design/out/reference-writing-a-model.html; PORTING.md section 4, row
// "A Reference page"). A Reference page is plain Markdown, and stays plain
// Markdown: this file reads four patterns in the rendered page and sets each
// in its shape. A page that has none of them is returned as it is.
//
// 1. A list in which every item begins "**Name** (`key:`). " is a definition
//    grid: the name and its key on the left, the text on the right.
// 2. Two lists in a row, each under a paragraph that is one bold label, are
//    two blocks side by side with an arrow between them.
// 3. A code block followed by a list in which every item begins "Lines 3–9. "
//    (or "Line 12. ") has the items beside the code, each level with the
//    lines it names, with a rule as long as those lines.
// 4. A last section "Where to go next" whose list items each begin with a
//    bold label is the closing band of the page, in columns.
//
// Runs in the browser only (DOMParser).

export interface TemplatedPage {
  html: string
  /** The closing band, to be set after everything else on the page; '' if the page has none. */
  band: string
}

const KEY_ITEM = /^<strong>([^<]+)<\/strong> \((<code>[^<]+<\/code>)\)\.\s+/
const LINES_ITEM = /^Lines? (\d+)(?:[–-](\d+))?\.\s+/
const LABEL_ITEM = /^<strong>([^<]+?)\.?<\/strong>\s*/

const items = (ul: Element) => Array.from(ul.children).filter(c => c.tagName === 'LI')
const isLabel = (el: Element | null) =>
  !!el && el.tagName === 'P' && el.children.length === 1 && el.firstElementChild!.tagName === 'STRONG' &&
  el.textContent!.trim() === el.firstElementChild!.textContent!.trim()

export function referenceTemplate(html: string): TemplatedPage {
  const doc = new DOMParser().parseFromString(`<div id="root">${html}</div>`, 'text/html')
  const root = doc.getElementById('root')!
  const make = (tag: string, cls?: string, inner?: string) => {
    const el = doc.createElement(tag)
    if (cls) el.className = cls
    if (inner !== undefined) el.innerHTML = inner
    return el
  }

  // 4. the closing band (first, so that its list is not read as anything else)
  let band = ''
  const h2s = Array.from(root.querySelectorAll(':scope > h2'))
  const last = h2s[h2s.length - 1]
  if (last && last.textContent!.trim() === 'Where to go next') {
    const ul = last.nextElementSibling
    const lis = ul && ul.tagName === 'UL' && !ul.nextElementSibling ? items(ul) : []
    if (lis.length >= 2 && lis.length <= 4 && lis.every(li => LABEL_ITEM.test(li.innerHTML))) {
      const cols = lis.map(li => {
        const m = LABEL_ITEM.exec(li.innerHTML)!
        return `<div><h3>${m[1]}</h3><p>${li.innerHTML.slice(m[0].length)}</p></div>`
      }).join('')
      band = `<div class="band"><h2 class="h2" id="${last.id}">Where to go next</h2><div class="cols c${lis.length} ref-next">${cols}</div></div>`
      ul!.remove()
      last.remove()
    }
  }

  // 1. definition grids
  for (const ul of Array.from(root.querySelectorAll(':scope > ul'))) {
    const lis = items(ul)
    if (lis.length < 2 || !lis.every(li => KEY_ITEM.test(li.innerHTML))) continue
    const dl = make('dl', 'ref-parts')
    for (const li of lis) {
      const m = KEY_ITEM.exec(li.innerHTML)!
      dl.append(make('dt', undefined, `${m[1]} ${m[2]}`), make('dd', undefined, li.innerHTML.slice(m[0].length)))
    }
    ul.replaceWith(dl)
  }

  // 2. two labelled lists side by side
  for (const p of Array.from(root.querySelectorAll(':scope > p'))) {
    if (!p.parentElement || !isLabel(p)) continue
    const ul1 = p.nextElementSibling
    const p2 = ul1?.nextElementSibling ?? null
    const ul2 = p2?.nextElementSibling ?? null
    if (ul1?.tagName !== 'UL' || !isLabel(p2) || ul2?.tagName !== 'UL') continue
    const split = make('div', 'ref-split')
    const block = (label: Element, ul: Element) => {
      const b = make('div', 'ref-block')
      b.append(make('p', 'ref-block-h', label.firstElementChild!.innerHTML.replace(/[.:]$/, '')), ul.cloneNode(true))
      return b
    }
    split.append(
      block(p, ul1),
      make('div', 'ref-arrow', '<svg width="40" height="20" viewBox="0 0 40 20" aria-hidden="true"><path d="M2 10h34M28 3l8 7-8 7" fill="none" stroke="#1f5c58" stroke-width="1.5"/></svg>'),
      block(p2!, ul2),
    )
    p.replaceWith(split)
    ul1.remove(); p2!.remove(); ul2.remove()
  }

  // 3. notes beside a code block
  for (const code of Array.from(root.querySelectorAll(':scope > .tut-code'))) {
    const ul = code.nextElementSibling
    if (!ul || ul.tagName !== 'UL') continue
    const lis = items(ul)
    if (!lis.length || !lis.every(li => LINES_ITEM.test(li.innerHTML))) continue
    const notes = make('div', 'ref-ex-notes')
    for (const li of lis) {
      const m = LINES_ITEM.exec(li.innerHTML)!
      const from = Number(m[1]), to = Number(m[2] ?? m[1])
      const note = make('p', undefined, li.innerHTML.slice(m[0].length))
      note.setAttribute('style', `--l:${from - 1};--n:${to - from + 1}`)
      notes.append(note)
    }
    const ex = make('div', 'ref-ex')
    code.replaceWith(ex)
    ex.append(code, notes)
    ul.remove()
  }

  return { html: root.innerHTML, band }
}
