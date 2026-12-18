// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import type { SolveState } from '../../hooks/useSolveStream'
import type { StageState, MonitorMessage, LiveSearch } from '../../types/model'
import { CUSTOM_WARM_NOTE } from '../../lib/hostedNotes'
import { useServerMode } from '../../hooks/useServerMode'

// The Monitor (canvas 13a; design sheet 2026-09-20): the stages rail on the
// left, the feed on the right, the full raw log one click away.
//
// The feed is a report, not a terminal. Lines come in groups (2026-11-21):
// Helix marks each line a header (`level` 0) or a sub-line of the header
// above it (`level` 1), where it prints — the REPL indents the same lines.
// A header carries the time stamp (shown when it changes); its sub-lines do
// not. A search is one group: its `Solver:` (or `Method:`) header, then one
// row per iteration or timed check, then a live line with its clock (from
// Helix's `search` events) until the closer arrives. Three kinds of line:
//   main       — a timestamp in mono at the left, the message in Spectral;
//                anything in parentheses is set in the sub-line face;
//   prose sub  — sans 13.5, indented past the main text, NO timestamp: a
//                message's own sub-line, a "└ …" line from the flow, and the
//                search heartbeat (temporary text the next main line replaces);
//                an open pre-line ("Building the Jacobian…") is a main line;
//   value sub  — mono 12.5 for a sub-line of values (K = 11.41 · r = 0.01).
// Stage separators keep the feed in order and carry no timestamp. The
// words themselves are never changed here; only the furniture is.

const fmtClock = (t: number) => {
  const s = Math.max(0, Math.floor(t))
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`
}

// One time format (the look round, Vasudeva 2026-12-13): a clock time is m:ss
// (0:02), a duration is in seconds (1.9 s), and from 100 s in minutes and
// seconds (2 min 5 s), so that a duration is never read as a clock time.
const fmtMinSecs = (s: number) => { const t = Math.round(s); return `${Math.floor(t / 60)} min ${t % 60} s` }
const fmtStageSecs = (s: number) => (s >= 100 ? fmtMinSecs(s) : `${s.toFixed(1)} s`)


// Banner/box rules mirrored from the screen add nothing in a feed.
const isRuleLine = (text: string) => /^[\s─━═-]+$/.test(text)

// A "└ …" line from the flow: a sub-line of the main line above it.
const SUB_GLYPH = /^\s*└\s*/
const isSubLine = (m: MonitorMessage) => SUB_GLYPH.test(m.text)

// The log pads its label columns ("Method:     perturbation") and separates
// fields with runs of spaces; on the Monitor a single space does that work.
// Newlines inside a message are kept. The log file is not touched.
const tidy = (text: string) => text.replace(/^[ \t]+/, '').replace(/[ \t]{2,}/g, ' ')

// A sub-line of values (K = 11.41 · r = 0.01) reads in mono; prose in sans.
const isValueSub = (sub: string) => /\S\s*=\s*\S/.test(sub) && !/[.!?]\s+[A-Z]/.test(sub)

// A sub-line: Helix's level 1 (2026-11-21), or a "└ …" line from before.
const isSub = (m: MonitorMessage) => (m.level ?? 0) >= 1 || isSubLine(m)

// The rows of a search and the two time lines of the summary: numbers in
// columns, set in mono with their spacing kept, so that ‖F‖ or ‖f‖ reads
// straight down the column.
const ROW_IDS = new Set([
  'HX-RUN-SS-ITER0', 'HX-RUN-SS-ITER', 'HX-RUN-SS-CHECK',
  'HX-RUN-TR-ITER0', 'HX-RUN-TR-ITER',
  'HX-RUN-SUMMARY', 'HX-RUN-SUMMARY-COMPILE',
])

// Lines the Monitor leaves out: the REPL's model banner (the page header
// names the model) and the Results separator (Helix prints nothing under it).
const leftOut = (m: MonitorMessage) =>
  m.class === 'banner' || (m.class === 'stage' && m.stage === 'results')

// The live line of a running search, as the REPL draws it.
const liveLine = (s: LiveSearch, now: number) => {
  const secs = Math.max(0, Math.floor((now - s.since) / 1000))
  if (s.mode === 'iter' && s.iter >= 1)
    return `iter ${s.iter}${s.alpha < 1 ? `   step α = ${s.alpha}` : ''}   (${secs} s)`
  return `searching   (${secs} s)`
}

// The nearest scrolling ancestor (a tutorial's workspace pane), or null for the page.
function scrollParent(el: HTMLElement | null): HTMLElement | null {
  for (let p = el?.parentElement ?? null; p; p = p.parentElement) {
    const oy = getComputedStyle(p).overflowY
    if (oy === 'auto' || oy === 'scroll') return p
  }
  return null
}

// Faces from the sheet.
const TS       = 'w-[46px] shrink-0 font-plexmono text-[12.5px] tabular-nums pt-[5px]'
const MAIN     = 'font-spectral text-[16.5px] leading-[1.5] text-ink whitespace-pre-wrap break-words'
const SUB      = 'font-ui text-[14.5px] leading-[1.65] text-ink-muted whitespace-pre-wrap break-words'
const SUB_MONO = 'font-plexmono text-[13.5px] leading-[1.8] text-ink-body whitespace-pre-wrap break-words'
const ROW      = 'font-plexmono text-[13.5px] leading-[1.8] whitespace-pre'
const EYEBROW  = 'font-plexmono text-[11px] uppercase tracking-[0.12em] text-oxblood'
const LABEL    = 'font-ui text-[13.5px] font-semibold text-ink-label'

/** A main line: the words as printed, less the REPL's leading ✓ (the full log
    and the REPL keep it), with every parenthetical in the sub face. */
function MainText({ text }: { text: string }) {
  const parts = tidy(text.replace(/^\s*✓\s*/, '')).split(/(\([^()]*\))/)
  return (
    <>
      {parts.map((p, i) =>
        /^\([^()]*\)$/.test(p)
          ? <span key={i} className="font-ui text-[14.5px] text-ink-muted">{p}</span>
          : <span key={i}>{p}</span>)}
    </>
  )
}

// ── Stage list (left column) ──────────────────────────────────────────────────

function StageRow({ stage, now }: { stage: StageState; now: number }) {
  const st = stage.status
  const current = st === 'running'
  // A mark as well as a colour (the look round, Vasudeva 2026-12-13): ✓ for
  // a finished stage, a filled dot that pulses for the running one, ✕ for
  // the stage at which the solve stopped, a ring for one not reached.
  const mark =
    st === 'done'      ? <span className="mon-st done" role="img" aria-label="Finished">✓</span> :
    st === 'running'   ? <span className="mon-st running" role="img" aria-label="Running" /> :
    st === 'failed'    ? <span className="mon-st failed" role="img" aria-label="Stopped here">✕</span> :
    st === 'cancelled' ? <span className="mon-st cancelled" role="img" aria-label="Stopped" /> :
                         <span className="mon-st pending" role="img" aria-label="Not reached" />
  const name = st === 'pending' || st === 'skipped' ? 'text-ink-muted' : 'text-ink'
  const runningSecs = current && stage.startedAt != null ? (now - stage.startedAt) / 1000 : null
  const time =
    stage.seconds != null ? fmtStageSecs(stage.seconds) :
    runningSecs != null   ? fmtClock(runningSecs) : ''

  return (
    <div className={`flex items-center gap-[12px] px-[10px] py-[9px] rounded-[3px] ${current || st === 'failed' ? 'bg-oxblood-tint' : ''}`}>
      {mark}
      <span className={`font-ui text-[15px] ${name}`}>{stage.title}</span>
      <span className={`ml-auto font-plexmono text-[12.5px] tabular-nums whitespace-nowrap ${current ? 'text-oxblood' : 'text-ink-muted'}`}>{time}</span>
    </div>
  )
}

// ── Feed rows (right column) ─────────────────────────────────────────────────

function FeedRow({ m, current, showStamp }: { m: MonitorMessage; current: boolean; showStamp: boolean }) {
  if (m.class === 'stage') {
    return (
      <div className="flex items-center gap-3 mt-[22px] first:mt-0">
        <span className="w-[46px] shrink-0" />
        <span className="font-ui text-[13px] font-semibold text-ink-muted whitespace-nowrap">{m.text}</span>
        <div className="h-px flex-1 bg-paper-rule" />
      </div>
    )
  }

  // A sub-line: no timestamp, tight under its header. A search row (or a
  // summary time) in mono with its columns; anything else in the prose
  // sub-line face.
  if (isSub(m)) {
    const text = m.text.replace(SUB_GLYPH, '').replace(/^\s+/, '')
    const row = m.id != null && ROW_IDS.has(m.id)
    return (
      <div className="flex gap-3 mt-[3px]">
        <span className="w-[46px] shrink-0" />
        {row
          ? <p className={`${ROW} text-ink-body pl-[18px]`}>{text}</p>
          : <p className={`${SUB} pl-[18px]`}>{tidy(text.replace(/^✓\s*/, ''))}</p>}
      </div>
    )
  }

  const isError   = m.class === 'error'
  const isWarning = m.class === 'warning'

  return (
    <div className={`flex gap-3 mt-[12px] first:mt-0 ${isError ? 'bg-oxblood-tint border-l-2 border-oxblood -ml-[2px] rounded-sm' : ''}`}>
      <span className={`${TS} ${current ? 'text-oxblood' : 'text-ink-muted'}`}>{showStamp ? fmtClock(m.t) : ''}</span>
      <div className="min-w-0">
        <p className={MAIN}>
          <MainText text={m.text} />
          {(isError || isWarning) && m.id && (
            <span className="ml-2 align-middle font-plexmono text-[11px] text-oxblood whitespace-nowrap">{m.id}</span>
          )}
        </p>
        {m.sub && <p className={`${isValueSub(m.sub) ? SUB_MONO : SUB} mt-[2px] pl-[18px]`}>{tidy(m.sub)}</p>}
      </div>
    </div>
  )
}

// ── Full raw log (§2.13 case 2 + 34b header strip) ───────────────────────────

function FullLog({ lines, jobId }: { lines: string[]; jobId: string | null }) {
  const ref = useRef<HTMLPreElement>(null)
  useEffect(() => {
    const el = ref.current
    if (el) el.scrollTop = el.scrollHeight
  }, [lines])

  return (
    <div className="rounded border border-paper-rule bg-paper-2 overflow-hidden">
      <div className="flex items-center justify-between bg-paper-strip border-b border-paper-rule px-3 py-1.5">
        <span className="font-plexmono text-[12px] uppercase tracking-[0.08em] text-ink-muted">Helix prints · the full log</span>
        {jobId && (
          <a href={`/api/jobs/${jobId}/log`} target="_blank" rel="noreferrer" className="font-plexmono text-[11px] text-oxblood hover:underline">
            open raw ↗
          </a>
        )}
      </div>
      <pre ref={ref} className="font-plexmono text-[14px] leading-[1.9] text-ink-code px-4 py-3 overflow-x-auto overflow-y-auto max-h-[60vh] whitespace-pre">
        {lines.join('\n') || '— waiting for output —'}
      </pre>
    </div>
  )
}

// ── The Monitor tab ──────────────────────────────────────────────────────────

export default function MonitorTab({ state, onViewResults, onBackToModel }: {
  state: SolveState
  onViewResults?: () => void
  onBackToModel?: () => void
}) {
  const [showLog, setShowLog] = useState(false)
  const feedRef = useRef<HTMLDivElement>(null)
  const endRowRef = useRef<HTMLDivElement>(null)

  // Live clock: keeps the running stage's elapsed moving between events.
  const [now, setNow] = useState(() => Date.now())
  const active = state.status === 'queued' || state.status === 'running'
  useEffect(() => {
    if (!active) return
    const id = setInterval(() => setNow(Date.now()), 1000)
    return () => clearInterval(id)
  }, [active])

  // A Stop that does not land: Stop takes effect at the solve's next check,
  // and a solve inside a long call (a compile, a symbolic solve) reaches
  // none. On our servers the solver is then ended 30 s after Stop. On the
  // user's own computer nothing ends it, so after 30 s the footnote says
  // what does (TODO.md, chunk 7's hand-over of 2026-12-08).
  const serverMode = useServerMode()
  const [stoppingSince, setStoppingSince] = useState<number | null>(null)
  useEffect(() => { setStoppingSince(state.stopping ? Date.now() : null) }, [state.stopping])
  const stopStuck = serverMode === 'local' && state.stopping
    && stoppingSince != null && now - stoppingSince >= 30_000

  // Follow the feed unless the READER scrolls up (2026-11-21). Only a wheel,
  // touch or drag gesture stops following; reaching the bottom resumes it.
  // (The old test read every scroll event, including the feed's own scroll
  // after a burst of lines had already grown it, and stopped following by
  // itself partway through most solves.)
  const following = useRef(true)
  const gesture = useRef(false)
  const onFeedScroll = () => {
    const el = feedRef.current
    if (!el) return
    // Lines have scrolled out at the top: the top edge fades (index.css,
    // .mon-feed), so a line is not cut through its middle (workspace review 4).
    el.toggleAttribute('data-scrolled', el.scrollTop > 4)
    const gap = el.scrollHeight - el.scrollTop - el.clientHeight
    if (gap < 8) following.current = true
    else if (gesture.current) following.current = false
  }
  useLayoutEffect(() => {
    const el = feedRef.current
    if (el && following.current) el.scrollTop = el.scrollHeight
  })

  // The feed's height (2026-11-21): whatever leaves room, below it, for the
  // finished solve's row (View results), so that row is on screen when the
  // solve ends without scrolling the page — in the workspace page and in a
  // tutorial's pane alike.
  const [feedMax, setFeedMax] = useState<number | null>(null)
  useLayoutEffect(() => {
    const fit = () => {
      const el = feedRef.current
      if (!el) return
      const pane = scrollParent(el)
      const viewH = pane ? pane.clientHeight : window.innerHeight
      const top = pane
        ? el.getBoundingClientRect().top - pane.getBoundingClientRect().top + pane.scrollTop
        : el.getBoundingClientRect().top + window.scrollY
      const reserve = 112   // the row with View results, and the panel's foot
      setFeedMax(Math.max(240, Math.round(viewH - top - reserve)))
    }
    fit()
    window.addEventListener('resize', fit)
    return () => window.removeEventListener('resize', fit)
  }, [showLog])
  // When the solve ends, its row (View results, or the way back) comes into view.
  // A converged solve's row waits for the results themselves: the transition's
  // closer (the `converged` event) arrives a few seconds before them.
  const resultsIn = state.results != null
  const ended = (state.status === 'converged' && resultsIn) || state.status === 'failed' ||
                state.status === 'error' || state.status === 'cancelled'
  useEffect(() => {
    if (ended) endRowRef.current?.scrollIntoView({ block: 'nearest' })
  }, [ended])

  // Screen spacing (blank lines) and box rules are furniture — the feed's
  // own rhythm replaces them.
  const feedMessages = state.messages.filter(
    m => !leftOut(m) && (m.class === 'stage' || (m.text.trim() !== '' && !isRuleLine(m.text))),
  )
  // The current line: the last header while the solve is live — unless a
  // search is running, whose live line is then the current one.
  let currentIdx = -1
  if (active && !state.search) {
    for (let i = feedMessages.length - 1; i >= 0; i--) {
      const m = feedMessages[i]
      if (m.class !== 'stage' && !isSub(m)) { currentIdx = i; break }
    }
  }
  // A header shows its time stamp when it differs from the last one shown.
  let lastStamp = ''
  const stampShown = feedMessages.map((m, i) => {
    if (m.class === 'stage' || isSub(m)) return false
    const st = fmtClock(m.t)
    const show = st !== lastStamp || i === currentIdx
    if (show) lastStamp = st
    return show
  })

  // The feed's heading names the state: on our servers, a solver starting or
  // waking first; then compiling or working; once the solve is over, how it
  // ended. A finished solve is the heading the reader waited for (the look
  // round, Vasudeva 2026-12-13): "Model solved in 7.3 s", with View results
  // beside it as well as under the feed.
  const solved = state.status === 'converged'
  const heading =
    state.stopping               ? 'Stopping' :
    state.worker === 'queued'    ? 'Waiting for a solver' :
    state.worker === 'starting'  ? 'Starting a solver' :
    active && state.compiling    ? 'Compiling' :
    active                       ? 'What Helix is doing' :
    solved                       ? (state.summary ? `Model solved in ${fmtStageSecs(state.summary.seconds)}` : 'Model solved') :
    state.status === 'failed'    ? 'Did not converge' :
    state.status === 'error'     ? 'Error' :
    state.status === 'cancelled' ? 'Solve stopped' : 'What Helix is doing'
  const headMark =
    active                       ? null :
    solved                       ? <span className="mon-st done" aria-hidden="true">✓</span> :
    state.status === 'failed' || state.status === 'error' ? <span className="mon-st failed" aria-hidden="true">✕</span> :
    state.status === 'cancelled' ? <span className="mon-st cancelled" aria-hidden="true" /> : null

  // The rail's footnote: the queue makes a wait legible; a stop in flight
  // says where it will land; otherwise the standing note.
  const custom = state.sessionKind === 'custom'
  const footnote =
    state.stopping
      ? stopStuck
        ? 'Stopping. The solve ends at its next step. The present step cannot be interrupted, and it can take several minutes. To end the solve now, stop Helix with Ctrl+C in the terminal in which it runs, and start it again.'
        : 'Stopping. The solve ends at its next step.'
      : state.worker === 'queued'
        ? `Every solver on Helix servers is busy. This solve is ${state.queuePlace == null || state.queuePlace <= 1 ? 'next in line' : `number ${state.queuePlace} in line`} and starts when one is free.`
      : state.worker === 'starting'
        ? 'Starting a solver for this solve. This takes up to a minute.'
      : active && state.compiling
        ? `Julia is compiling code for this model before running it.${custom ? ` ${CUSTOM_WARM_NOTE}` : ''}`
      : custom && !active && state.summary
        ? CUSTOM_WARM_NOTE
      : state.status === 'queued' && state.queuePosition != null && state.queuePosition > 0
        ? `Waiting for ${state.queuePosition === 1 ? 'one solve' : `${state.queuePosition} solves`} to finish. Solves run one at a time.`
        : state.stages.some(st => st.status === 'failed')
          ? 'The stage at which the solve stopped stays marked. No later stage ran.'
          : 'Leaving or closing the tab does not stop the solve.'

  return (
    <div className="bg-paper border border-paper-rule rounded-wp-lg overflow-hidden">
      <div className="grid md:grid-cols-[270px_1fr]">
        {/* Stages rail */}
        <aside className="bg-paper-ground px-[20px] pt-[26px] pb-[22px]">
          <div className={`${LABEL} mb-[12px] px-[10px]`}>Stages</div>
          <div className="space-y-[2px]">
            {state.stages.map(st => <StageRow key={st.stage} stage={st} now={now} />)}
          </div>
          <p className="font-ui text-[14px] leading-[1.6] text-ink-muted border-t border-paper-rule mt-[22px] pt-[18px]">{footnote}</p>
        </aside>

        {/* Feed / full log */}
        <section className="min-w-0 bg-paper border-l border-paper-rule">
          <div className="flex flex-wrap items-center gap-x-[16px] gap-y-[8px] px-[32px] pt-[20px] pb-[14px] border-b border-paper-rule">
            <h2 className="flex items-center gap-[10px] font-spectral text-[20px] leading-[1.4] font-medium text-ink">{headMark}{heading}</h2>
            <button
              onClick={() => setShowLog(v => !v)}
              className="ml-auto font-ui text-[14px] text-ink-muted underline underline-offset-[5px] decoration-paper-field hover:text-oxblood"
            >
              {showLog ? 'Back to the report' : 'Show the full log'}
            </button>
            {solved && resultsIn && onViewResults && (
              <button
                onClick={onViewResults}
                className="font-spectral text-[15px] bg-oxblood text-paper px-4 py-[7px] rounded-wp hover:bg-oxblood-deep transition-colors"
              >
                View results →
              </button>
            )}
          </div>

          <div className="px-[32px] pt-[20px] pb-[28px]">
            {showLog ? (
              <FullLog lines={state.logLines} jobId={state.jobId} />
            ) : (
              <>
                <div
                  ref={feedRef}
                  onScroll={onFeedScroll}
                  onWheel={e => { if (e.deltaY < 0) following.current = false }}
                  onPointerDown={() => { gesture.current = true }}
                  onPointerUp={() => { gesture.current = false }}
                  onTouchStart={() => { gesture.current = true }}
                  onTouchEnd={() => { gesture.current = false }}
                  style={{ maxHeight: feedMax ?? undefined }}
                  className={`mon-feed ${feedMax == null ? 'max-h-[60vh] ' : ''}overflow-y-auto pr-2`}
                >
                  {feedMessages.length === 0 ? (
                    <p className={SUB}>waiting for the first line…</p>
                  ) : (
                    feedMessages.map((m, i) => <FeedRow key={i} m={m} current={i === currentIdx} showStamp={stampShown[i]} />)
                  )}
                  {/* The running search's live line, under its rows: what is
                      running and its clock (the REPL draws the same line). */}
                  {active && state.search && (
                    <div className="flex gap-3 mt-[3px]">
                      <span className="w-[46px] shrink-0" />
                      <p className={`${ROW} text-oxblood pl-[18px]`}>{liveLine(state.search, now)}</p>
                    </div>
                  )}
                </div>
                {state.errorMessage && state.status === 'error' && (
                  <div className="mt-4 rounded-sm bg-oxblood-tint border border-oxblood-border px-4 py-3">
                    <p className={`${EYEBROW} mb-1`}>error</p>
                    <p className="font-plexmono text-[12.5px] leading-[1.7] text-ink whitespace-pre-wrap break-words">{state.errorMessage}</p>
                  </div>
                )}
              </>
            )}

            {/* A converged solve stays here — the closing lines deserve a read. */}
            {state.status === 'converged' && resultsIn && onViewResults && (
              <div ref={endRowRef} className="flex justify-end mt-[20px] pt-[16px] border-t border-paper-rule">
                <button
                  onClick={onViewResults}
                  className="font-spectral text-[15px] bg-oxblood text-paper px-4 py-[7px] rounded-wp hover:bg-oxblood-deep transition-colors"
                >
                  View results →
                </button>
              </div>
            )}

            {/* A solve that failed or was stopped (Vasudeva, 2026-11-07: here,
                not above the tabs): the state named plainly, and the two
                exits, the log and the model as the user left it. */}
            {(state.status === 'failed' || state.status === 'error' || state.status === 'cancelled') && (
              <div ref={endRowRef} className="flex flex-wrap items-center gap-x-4 gap-y-3 mt-[20px] pt-[16px] border-t border-paper-rule">
                <span className="font-spectral text-[16px] text-oxblood">
                  {state.status === 'cancelled' ? 'Solve stopped' : 'Solve did not finish'}
                </span>
                <span className="ml-auto flex flex-wrap items-center gap-4">
                  {state.jobId && (
                    <a
                      href={`/api/jobs/${state.jobId}/log`}
                      target="_blank"
                      rel="noreferrer"
                      className="font-plexmono text-[12.5px] text-oxblood hover:underline"
                    >
                      Download the log
                    </a>
                  )}
                  {onBackToModel && (
                    <button
                      onClick={onBackToModel}
                      className="font-spectral text-[15px] bg-oxblood text-paper px-4 py-[7px] rounded-wp hover:bg-oxblood-deep transition-colors"
                    >
                      Back to the model
                    </button>
                  )}
                </span>
              </div>
            )}
          </div>
        </section>
      </div>
    </div>
  )
}
