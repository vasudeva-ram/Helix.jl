// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { Link, useParams } from 'react-router-dom'
import { TUTORIALS, type TutorialEntry } from '../TutorialsPage'
import TutorialReader, { type FormLinkSpec } from '../../components/tutorial/TutorialReader'
import Workspace, { type WorkspaceControl } from '../../components/workspace/Workspace'
import InlineConfirm from '../../components/build/InlineConfirm'
import { loadExampleModel as loadModel } from '../../lib/exampleModels'
import { useMediaQuery, TWO_PANE_QUERY } from '../../hooks/useMediaQuery'

// /tutorials/:slug — one tutorial, with its model open in the form beside it
// (Docs/tutorial_redesign_spec.md). At 1180px and wider the two panes sit side
// by side at a set split (T15), each scrolling on its own; a tab on the line
// between them gives either pane the whole width. Narrower, one pane shows at
// a time: a switch under the top bar, or a swipe, moves between them, and each
// keeps its place (T11). Keyed by slug, so moving to the next tutorial starts
// a fresh reader at the top and a fresh workspace on the next model.

export default function TutorialPage() {
  const { slug = '' } = useParams()
  const tutorial = TUTORIALS.find(t => t.slug === slug)
  if (!tutorial) {
    return (
      <div className="px-5 rail:px-[76px] py-10">
        <p className="wp-prose">There is no tutorial at this address. <Link to="/tutorials" className="wp-link">All tutorials →</Link></p>
      </div>
    )
  }
  return <TutorialWorkspace key={tutorial.slug} tutorial={tutorial} />
}

/** A pane hidden by a tab on the divider (Vasudeva, 2026-11-12). Not
    remembered: every tutorial page opens with both panes. */
type Side = 'tutorial' | 'workspace'

const fileName = (path: string) => path.split('/').pop() ?? path
const frames = (n: number) => new Promise<void>(res => {
  const step = (k: number) => (k <= 0 ? res() : requestAnimationFrame(() => step(k - 1)))
  step(n)
})

/** The first block of the tutorial text at or below the top of its pane, and
    how far below the top it starts (negative when it starts above). */
function readingPlace(pane: HTMLElement): { el: Element; offset: number } | null {
  const top = pane.getBoundingClientRect().top
  for (const el of pane.querySelectorAll('.tut-head, .tut-facts > .row, .tut-sec > h2, .tut-sec-body > *')) {
    const r = el.getBoundingClientRect()
    if (r.height > 0 && r.bottom > top) return { el, offset: r.top - top }
  }
  return null
}

/** Where a line in the text sits, for the way back: "4.2", "3", or ''. */
function placeOf(el: HTMLElement): string {
  const article = el.closest('.tut-reader')
  if (!article) return ''
  let place = ''
  for (const h of article.querySelectorAll<HTMLElement>('.tut-sec > h2, .tut-md h3')) {
    if (!(h.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING)) break
    place = h.tagName === 'H2'
      ? h.querySelector('.tut-sec-num')?.textContent?.trim() ?? ''
      : /^\d+(?:\.\d+)*/.exec(h.textContent?.trim() ?? '')?.[0] ?? place
  }
  return place
}

function Chevron({ dir }: { dir: 'left' | 'right' }) {
  return (
    <svg width="7" height="12" viewBox="0 0 7 12" fill="none" stroke="currentColor" strokeWidth="1.5"
      strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
      <path d={dir === 'left' ? 'M6 1 1 6l5 5' : 'M1 1l5 5-5 5'} />
    </svg>
  )
}

function TutorialWorkspace({ tutorial }: { tutorial: TutorialEntry }) {
  const tutorialModel = tutorial.source.replace(/\.md$/, '.yaml')
  const twoPane = useMediaQuery(TWO_PANE_QUERY)

  // The model in the form: the tutorial's own file, or another file the text
  // opened (a calibrated version). Bumping the generation reloads it.
  const [path, setPath] = useState(tutorialModel)
  const [generation, setGeneration] = useState(0)
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const model = useMemo(() => loadModel(path), [path, generation])
  const control = useRef<WorkspaceControl | null>(null)
  const openModel = useCallback((p: string) => {
    control.current = null
    setPath(p)
    setGeneration(g => g + 1)
  }, [])

  const [scroller, setScroller] = useState<HTMLDivElement | null>(null)
  const trackRef = useRef<HTMLDivElement>(null)
  const wsScrollRef = useRef<HTMLDivElement>(null)

  // ── At 1180px and wider: a pane hidden by a tab (T15 keeps the tabs) ───────
  const [hidden, setHidden] = useState<Side | null>(null)
  const savedScroll = useRef(0)
  const restoring = useRef<Side | null>(null)
  const place = useRef<{ el: Element; offset: number } | null>(null)
  const paneOf = (side: Side) => side === 'tutorial' ? scroller : wsScrollRef.current
  const hide = (side: Side) => {
    savedScroll.current = paneOf(side)?.scrollTop ?? 0
    if (side === 'workspace' && scroller) place.current = readingPlace(scroller)
    setHidden(side)
  }
  const show = () => {
    if (hidden === null) return
    restoring.current = hidden
    if (hidden === 'workspace' && scroller) place.current = readingPlace(scroller)
    setHidden(null)
  }
  useLayoutEffect(() => {
    if (hidden === null && restoring.current !== null) {
      const pane = paneOf(restoring.current)
      if (pane) pane.scrollTop = savedScroll.current
      restoring.current = null
    }
    if (place.current && scroller) {
      const { el, offset } = place.current
      scroller.scrollTop += el.getBoundingClientRect().top - scroller.getBoundingClientRect().top - offset
      place.current = null
    }
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [hidden])
  // Below 1180px both panes are in the track; a pane hidden above it shows again.
  useEffect(() => { if (!twoPane) setHidden(null) }, [twoPane])

  // ── Below 1180px: the switch, the swipe and the way back (T11) ─────────────
  const [onModel, setOnModel] = useState(false)
  const [back, setBack] = useState<string | null>(null)
  const reachedModel = useRef(false)
  const showPane = (which: 'tutorial' | 'model') => {
    const track = trackRef.current
    if (!track) return
    track.scrollTo({ left: which === 'model' ? track.clientWidth : 0, behavior: 'smooth' })
  }
  useEffect(() => {
    const track = trackRef.current
    if (!track) return
    const onScroll = () => {
      if (twoPane) return
      const m = track.scrollLeft > track.clientWidth / 2
      setOnModel(m)
      if (m) reachedModel.current = true
      // The way back goes once the reader is back on the tutorial.
      if (reachedModel.current && track.scrollLeft < 4) { setBack(null); reachedModel.current = false }
    }
    track.addEventListener('scroll', onScroll, { passive: true })
    return () => track.removeEventListener('scroll', onScroll)
  }, [twoPane])
  useEffect(() => {
    if (twoPane && trackRef.current) { trackRef.current.scrollLeft = 0; setOnModel(false); setBack(null) }
  }, [twoPane])
  /** Before the form shows something the text asked for: the model pane in view. */
  const toModel = (from: HTMLElement | null) => {
    if (!twoPane) {
      const p = from ? placeOf(from) : ''
      setBack(p ? `Back to ${p}` : 'Back to the tutorial')
      reachedModel.current = false
      showPane('model')
    } else if (hidden !== null) show()
  }

  // ── Another model file (T8): ask first when the form has changes ───────────
  const [ask, setAsk] = useState<{ file: string; done: (ok: boolean) => void } | null>(null)
  const requestFile = (file: string) => new Promise<boolean>(done => {
    if (file === path) { done(true); return }
    if (!control.current?.isDirty()) { openModel(file); done(true); return }
    setAsk({ file, done })
  })
  const answer = (ok: boolean) => {
    if (!ask) return
    if (ok) openModel(ask.file)
    ask.done(ok)
    setAsk(null)
  }
  /** The control of the workspace now mounted (a new one after a file opens). */
  const ready = async () => {
    for (let i = 0; i < 60 && !control.current; i++) await frames(1)
    return control.current
  }

  /** Mark a part of the form for a moment (one mark at a time). */
  const mark = (el: HTMLElement) => {
    wsScrollRef.current?.querySelectorAll('.ws-arrived').forEach(m => m.classList.remove('ws-arrived'))
    void el.offsetWidth
    el.classList.add('ws-arrived')
    el.addEventListener('animationend', () => el.classList.remove('ws-arrived'), { once: true })
  }

  /** Scroll the workspace pane to an element, and mark it for a moment. */
  const showInForm = (el: HTMLElement, offset = 16) => {
    const pane = wsScrollRef.current
    if (!pane) return
    const top = el.getBoundingClientRect().top - pane.getBoundingClientRect().top + pane.scrollTop - offset
    pane.scrollTo({ top: Math.max(0, top), behavior: 'smooth' })
    mark(el)
  }

  const onFormLink = async (spec: FormLinkSpec, from: HTMLElement) => {
    toModel(from)
    if (spec.file && !(await requestFile(spec.file))) return
    const c = await ready()
    if (!c) return
    // "Solve this model in the form" shows the Solve button; the reader
    // presses it (Vasudeva, 2026-11-15).
    if (spec.opens === 'solve') {
      const solve = await c.reveal('solve')
      if (solve) { await frames(1); showInForm(solve, 24) }
      return
    }
    const el = await c.reveal(spec.opens)
    if (el) { await frames(1); showInForm(el) }
  }

  const onOpenModel = async (file: string, from: HTMLElement) => {
    toModel(from)
    if (file === path) {
      wsScrollRef.current?.scrollTo({ top: 0, behavior: 'smooth' })
      const head = wsScrollRef.current?.querySelector<HTMLElement>('.ws-name')
      if (head) mark(head)
      return
    }
    if (await requestFile(file)) wsScrollRef.current?.scrollTo({ top: 0 })
  }

  const leftTab = hidden === 'workspace' ? 'Show the model' : 'Show only the model'
  const rightTab = hidden === 'tutorial' ? 'Show the tutorial' : 'Show only the tutorial'
  const calibrated = /-Calibration\.ya?ml$/i.test(path)

  return (
    <div className="tut-page">
      <div className="tut-switch" role="tablist" aria-label="Tutorial or model">
        <button type="button" role="tab" aria-selected={!onModel} onClick={() => showPane('tutorial')}>Tutorial</button>
        <button type="button" role="tab" aria-selected={onModel} onClick={() => showPane('model')}>Model</button>
        <span className="hint">or swipe</span>
      </div>

      <div ref={trackRef} className={`tut-frame ${hidden ? `hide-${hidden}` : ''}`}>
        <div ref={setScroller} className="tut-pane-l">
          {scroller && (
            <TutorialReader tutorial={tutorial} scroller={scroller} openFile={path} wide={twoPane && hidden === 'workspace'}
              onOpenModel={onOpenModel} onFormLink={onFormLink} />
          )}
        </div>

        {/* The line between the panes. It does not move (T15); its tabs give
            either pane the whole width, and with a pane hidden the one tab
            brings it back. */}
        <div className="tut-divider">
          <div className="line" />
          {hidden !== 'tutorial' && (
            <button type="button" className="tut-dtab l" title={leftTab} aria-label={leftTab}
              onClick={() => hidden === 'workspace' ? show() : hide('tutorial')}>
              <Chevron dir="left" /><span aria-hidden="true" className="w">Model</span>
            </button>
          )}
          {hidden !== 'workspace' && (
            <button type="button" className="tut-dtab r" title={rightTab} aria-label={rightTab}
              onClick={() => hidden === 'tutorial' ? show() : hide('workspace')}>
              <Chevron dir="right" /><span aria-hidden="true" className="w">Tutorial</span>
            </button>
          )}
        </div>

        <div className="tut-pane-r">
          <div className="tut-filebar">
            <span>Model file</span>
            <span className="fname">{fileName(path)}</span>
            <span className="fnote">{path === tutorialModel ? 'the model of this tutorial' : calibrated ? 'the calibrated version' : ''}</span>
            {path !== tutorialModel && (
              <button type="button" className="back" onClick={() => onOpenModel(tutorialModel, wsScrollRef.current ?? document.body)}>
                Back to the model of this tutorial
              </button>
            )}
          </div>
          {ask && (
            <InlineConfirm className="tut-ask"
              message={<>Open <span className="fname">{fileName(ask.file)}</span> in the form? Changes that were not downloaded are lost.</>}
              confirmLabel="Discard changes"
              onDownload={() => control.current?.downloadYaml()}
              onConfirm={() => answer(true)}
              onCancel={() => answer(false)} />
          )}
          <div ref={wsScrollRef} className="tut-ws-scroll">
            {model ? (
              <Workspace
                key={`${path}#${generation}`}
                model={model}
                compact
                control={control}
                // Reset form goes back to the model of this tutorial, also when a
                // link in the text opened another file.
                onReset={path === tutorialModel ? undefined : () => openModel(tutorialModel)}
              />
            ) : (
              <div className="px-7 py-8">
                <p className="wp-prose">The model file of this tutorial is missing from this build of the site.</p>
              </div>
            )}
          </div>
          {back && (
            <button type="button" className="tut-back" onClick={() => { showPane('tutorial'); setBack(null) }}>
              <Chevron dir="left" />{back}
            </button>
          )}
        </div>
      </div>
    </div>
  )
}
