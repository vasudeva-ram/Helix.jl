// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useState, useRef, useCallback, useEffect } from 'react'
import type { StageState, SolveResults, MonitorMessage, LiveSearch } from '../types/model'

// Solve progress over the W4 job API:
//   POST /api/solve                → { job_id } immediately (the solve is a
//                                    background job on the server)
//   GET  /api/jobs/:id/events      → SSE: replay + live tail; every event
//                                    carries an id, so the browser's native
//                                    EventSource reconnect (Last-Event-ID)
//                                    resumes losslessly after tab sleep etc.
//   GET  /api/stages               → the SolveFlow stage enum (the Monitor's
//                                    stage list renders this)
//   GET  /api/session              → on our servers (web/front): the
//                                    session's solver, while a request waits
//                                    for it to start or resume; a Helix
//                                    server has no such route
//   POST /api/jobs/:id/stop        → stop the job (queued: retired now;
//                                    running: at its next check). The hook
//                                    also stops the job it abandons — a new
//                                    submission or a reset — so jobs are
//                                    never left burning behind the page.

export type SolveStatus =
  | 'idle' | 'queued' | 'running' | 'converged' | 'failed' | 'error' | 'cancelled'

export interface SolveState {
  status: SolveStatus
  stages: StageState[]
  ssValues: Record<string, number>
  messages: MonitorMessage[]   // the curated feed (canvas 13a)
  search: LiveSearch | null    // a search's live line under its rows (Helix `search` events)
  logLines: string[]
  results: SolveResults | null
  errorMessage: string | null
  sessionId: string | null
  jobId: string | null
  queuePosition: number | null // jobs ahead of this one while it is queued
  stopping: boolean            // a stop was requested; the server has not landed it yet
  startedAt: number | null     // client clock (ms) when the solve was submitted — the header's elapsed
  worker: 'queued' | 'starting' | null        // our servers: waiting for a free solver, or one starting
  queuePlace: number | null    // our servers: the place in line while queued (1 = next)
  sessionKind: 'tutorial' | 'custom' | null   // our servers: what the session's solver serves
  compiling: boolean           // the solve is compiling (the worker's compile counter)
  summary: { seconds: number; compile: number } | null  // the solve summary's figures (HX-RUN-SUMMARY)
}

// Fallback if /api/stages is unreachable — mirrors Helix.SOLVE_STAGE_TITLES
// (minus pre-checks, which run on the Build tab).
const FALLBACK_STAGES: Array<{ stage: string; title: string }> = [
  { stage: 'model_setup', title: 'Model setup' },
  { stage: 'ss_initial', title: 'Initial steady state' },
  { stage: 'ss_ending', title: 'Ending steady state' },
  { stage: 'jacobian', title: 'Jacobian' },
  { stage: 'transition_solve', title: 'Transition solve' },
  { stage: 'results', title: 'Results' },
]

function initialState(): SolveState {
  return {
    status: 'idle',
    stages: [],
    ssValues: {},
    messages: [],
    search: null,
    logLines: [],
    results: null,
    errorMessage: null,
    sessionId: null,
    jobId: null,
    queuePosition: null,
    stopping: false,
    startedAt: null,
    worker: null,
    queuePlace: null,
    sessionKind: null,
    compiling: false,
    summary: null,
  }
}

// The session's solver on our servers (web/front). null where there is none
// to ask about: a Helix server answers 404.
async function lookAtSession(sessionId: string) {
  try {
    const r = await fetch(`/api/session?session=${encodeURIComponent(sessionId)}`)
    if (!r.ok) return null
    return (await r.json()) as { worker?: string; kind?: string | null; queued?: boolean; place?: number | null }
  } catch {
    return null
  }
}
const asKind = (k: unknown) => (k === 'tutorial' || k === 'custom' ? k : null)

const stopJob = (jobId: string) => {
  fetch(`/api/jobs/${jobId}/stop`, { method: 'POST' }).catch(() => {
    // Best effort: a server that cannot be reached cannot be running the job
    // for us either.
  })
}

export function useSolveStream() {
  const [state, setState] = useState<SolveState>(initialState)
  const esRef = useRef<EventSource | null>(null)
  // Client clock at submit — stamps the synthesized stage-separator feed rows
  // (server messages carry their own `t`).
  const startedRef = useRef<number>(0)

  // The job the page is following, and whether it is still in flight — an
  // abandoned in-flight job is stopped, not orphaned.
  const activeJobRef = useRef<string | null>(null)
  const abandonActiveJob = () => {
    if (activeJobRef.current) stopJob(activeJobRef.current)
    activeJobRef.current = null
  }

  const reset = useCallback(() => {
    esRef.current?.close()
    esRef.current = null
    abandonActiveJob()
    setState(initialState())
  }, [])

  // A workspace that goes away (another tutorial, another model, another
  // page) can never show this solve again, so its stream is closed and an
  // in-flight job is stopped rather than left holding the server's queue.
  useEffect(() => () => {
    esRef.current?.close()
    esRef.current = null
    abandonActiveJob()
  }, [])

  // Stop the solve being followed. The Monitor shows "stopping" until the
  // server's terminal status arrives on the stream.
  const stop = useCallback(() => {
    setState(s => {
      if (!s.jobId || !(s.status === 'queued' || s.status === 'running') || s.stopping) return s
      stopJob(s.jobId)
      return { ...s, stopping: true }
    })
  }, [])

  const solve = useCallback(async (yamlStr: string, sessionId: string) => {
    esRef.current?.close()
    esRef.current = null
    abandonActiveJob()

    // Seed the stage list from the server's enum so the Monitor renders the
    // full pipeline as pending rows before the first event arrives.
    let stageEnum = FALLBACK_STAGES
    try {
      const r = await fetch('/api/stages', { headers: { 'X-Helix-Session': sessionId } })
      if (r.ok) stageEnum = (await r.json()).stages
    } catch {
      // fall back silently
    }
    const pendingStages: StageState[] = stageEnum.map(s => ({ ...s, status: 'pending' }))

    startedRef.current = Date.now()
    setState({
      ...initialState(),
      status: 'queued',
      sessionId,
      stages: pendingStages,
      startedAt: startedRef.current,
    })

    // On our servers the request waits in line for a free solver, or while
    // one starts: look once a second and say which. The first look comes after
    // a moment, so a solver that is already up shows nothing.
    let waiting = true
    ;(async () => {
      await new Promise(ok => setTimeout(ok, 400))
      while (waiting) {
        const j = await lookAtSession(sessionId)
        if (!j || !waiting) return
        const w = j.queued ? 'queued' : j.worker === 'starting' ? 'starting' : null
        setState(s => ({ ...s, worker: w, queuePlace: j.queued ? (j.place ?? null) : null,
                         sessionKind: asKind(j.kind) ?? s.sessionKind }))
        await new Promise(ok => setTimeout(ok, 1000))
      }
    })()
    const doneWaiting = () => {
      waiting = false
      setState(s => ({ ...s, worker: null, queuePlace: null }))
    }

    let jobId: string
    try {
      const resp = await fetch('/api/solve', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ yaml: yamlStr, session_id: sessionId }),
      })
      if (!resp.ok) {
        // A refusal from the server (hosting.jl) carries a registry message:
        // show it as the REPL would, headline · body · code. Anything else,
        // as it came.
        const txt = await resp.text()
        let msg = `HTTP ${resp.status}: ${txt}`
        try {
          const d = JSON.parse(txt)
          if (d.id && d.message) msg = `${d.title}\n${d.message}\nerror code: ${d.id}`
          else if (d.error) msg = d.error
        } catch {
          // not JSON: keep the raw text
        }
        doneWaiting()
        setState(s => ({ ...s, status: 'error', errorMessage: msg }))
        return
      }
      jobId = (await resp.json()).job_id
    } catch (err) {
      doneWaiting()
      setState(s => ({ ...s, status: 'error', errorMessage: String(err) }))
      return
    }
    doneWaiting()
    // The solver is up now: what it serves (a custom model's stays warm for a day).
    lookAtSession(sessionId).then(j => {
      if (j) setState(s => ({ ...s, sessionKind: asKind(j.kind) ?? s.sessionKind }))
    })

    setState(s => ({ ...s, jobId }))
    activeJobRef.current = jobId

    // The session names the worker on the hosted site (web/front); a local
    // server ignores it.
    const es = new EventSource(`/api/jobs/${jobId}/events?session=${encodeURIComponent(sessionId)}`)
    esRef.current = es

    const on = (event: string, handler: (data: Record<string, unknown>) => void) => {
      es.addEventListener(event, (e: MessageEvent) => {
        try {
          handler(JSON.parse(e.data))
        } catch {
          // ignore malformed
        }
      })
    }

    const setStage = (stage: string, patch: Partial<StageState>) =>
      setState(s => ({
        ...s,
        stages: s.stages.some(st => st.stage === stage)
          ? s.stages.map(st => (st.stage === stage ? { ...st, ...patch } : st))
          : [...s.stages, { stage, title: stage, status: 'pending', ...patch } as StageState],
      }))

    on('status', data => {
      const st = data.status as string
      if (st === 'queued') {
        setState(s => ({
          ...s,
          status: 'queued',
          queuePosition: typeof data.queue_position === 'number' ? data.queue_position : null,
        }))
      } else if (st === 'running') {
        setState(s => ({ ...s, status: 'running', queuePosition: null }))
      } else if (st === 'cancelled') {
        // Stopped by the user: the stage it was in stays marked, elapsed
        // frozen; nothing after it ran (the 17c vocabulary).
        activeJobRef.current = null
        setState(s => ({
          ...s,
          status: 'cancelled',
          stopping: false,
          search: null,
          queuePosition: null,
          compiling: false,
          stages: settleRunningStage(s.stages, 'cancelled'),
        }))
      } else if (st === 'failed') {
        setState(s => ({
          ...s,
          status: s.status === 'converged' || s.status === 'failed' ? s.status : 'error',
        }))
      }
    })

    on('stage', data => {
      setStage(data.stage as string, {
        status: 'running',
        title: data.title as string,
        startedAt: Date.now(),
      })
      // A stage separator in the feed, stamped off the client clock; it
      // carries its stage key (the feed leaves out the Results separator,
      // under which Helix prints nothing).
      const t = Math.max(0, (Date.now() - startedRef.current) / 1000)
      setState(s => ({
        ...s,
        messages: [...s.messages, { class: 'stage', text: data.title as string, stage: data.stage as string, t }],
      }))
    })

    // A stage resumed (Model setup continuing into the solve's per-model
    // compile): running again, elapsed continuing from the seconds it already
    // has; no feed separator. Its stage_done then carries the total.
    on('stage_resume', data =>
      setStage(data.stage as string, {
        status: 'running',
        title: data.title as string,
        seconds: undefined,
        startedAt: Date.now() - ((data.seconds as number) ?? 0) * 1000,
      }))

    on('stage_done', data =>
      setState(s => ({
        ...s,
        search: null, // a search never outlives its stage
        stages: s.stages.map(st =>
          st.stage === (data.stage as string)
            ? { ...st, status: 'done', seconds: data.seconds as number }
            : st),
      })))

    on('message', data =>
      setState(s => {
        // preline_clear = the backend's TTY "\r\e[2K": retire the open
        // pre-line row so the caller's ✓ line lands where it stood — the
        // feed mirrors the REPL's replace-in-place (live-pass finding 1,
        // 2026-08-17). The full-log view keeps both lines, like the REPL's
        // log file.
        if ((data.class as string) === 'preline_clear') {
          for (let i = s.messages.length - 1; i >= 0; i--) {
            if (s.messages[i].pre) {
              return {
                ...s,
                messages: [...s.messages.slice(0, i), ...s.messages.slice(i + 1)],
              }
            }
          }
          return s
        }
        return {
          ...s,
          messages: [
            ...s.messages,
            {
              class: data.class as MonitorMessage['class'],
              text: data.text as string,
              sub: (data.sub as string | null) ?? null,
              id: (data.id as string | null) ?? null,
              indent: (data.indent as number) ?? 0,
              level: (data.level as number) ?? 0,
              t: (data.t as number) ?? 0,
              pre: (data.pre as boolean | undefined) ?? false,
            },
          ],
        }
      }))

    // A search's live state (Helix `_search_event`): the line under its
    // rows, with the clock started where Helix says the running unit began.
    on('search', data =>
      setState(s => ({
        ...s,
        search: data.state === 'running'
          ? {
              mode: data.mode === 'check' ? 'check' : 'iter',
              iter: (data.iter as number) ?? 0,
              alpha: (data.alpha as number) ?? 1,
              since: Date.now() - ((data.seconds as number) ?? 0) * 1000,
            }
          : null,
      })))

    on('log', data => setState(s => ({ ...s, logLines: [...s.logLines, data.line as string] })))

    // The worker's compile counter: compiling or not, as it changes.
    on('activity', data => setState(s => ({ ...s, compiling: data.compiling === true })))

    // The solve summary's two figures, shown apart on the Monitor.
    on('summary', data =>
      setState(s => ({ ...s, summary: { seconds: data.seconds as number, compile: data.compile as number } })))

    on('ss_values', data => setState(s => ({ ...s, ssValues: data as Record<string, number> })))

    on('converged', data =>
      setState(s => ({
        ...s,
        search: null,
        status: (data.converged as boolean) ? 'converged' : 'failed',
      })))

    on('results', data => {
      const r = data as unknown as SolveResults
      setState(s => ({ ...s, results: r, search: r.converged ? s.search : null, status: r.converged ? 'converged' : 'failed' }))
    })

    // 17c: the stage the solve stopped at stays marked, with its elapsed
    // frozen at the moment of failure (or of the user's stop).
    const settleRunningStage = (stages: StageState[], as: 'failed' | 'cancelled'): StageState[] =>
      stages.map(st =>
        st.status === 'running'
          ? {
              ...st,
              status: as,
              seconds:
                st.seconds ??
                (st.startedAt != null
                  ? Math.round(((Date.now() - st.startedAt) / 1000) * 10) / 10
                  : undefined),
            }
          : st)

    on('error', data =>
      setState(s => ({
        ...s,
        status: 'error',
        compiling: false,
        search: null,
        errorMessage: data.message as string,
        logLines: [...s.logLines, `ERROR: ${data.message}`],
        stages: settleRunningStage(s.stages, 'failed'),
      })))

    on('done', () => {
      es.close()
      esRef.current = null
      if (activeJobRef.current === jobId) activeJobRef.current = null
      setState(s => ({ ...s, compiling: false, search: null }))
      setState(s =>
        s.status === 'cancelled'
          ? { ...s, stages: settleRunningStage(s.stages, 'cancelled') }
          : s.status === 'failed' || s.status === 'error'
          ? // 17c: mark where it stopped; stages after it stay hollow —
            // nothing after it ran, and "skipped" would misreport that.
            { ...s, stages: settleRunningStage(s.stages, 'failed') }
          : // Stages the pipeline never entered (e.g. no ending steady state
            // for a one-steady-state model) are settled as skipped.
            {
              ...s,
              stages: s.stages.map(st =>
                st.status === 'pending' ? { ...st, status: 'skipped' } : st),
            })
    })

    es.onerror = () => {
      // EventSource reconnects on its own (replaying via Last-Event-ID); only
      // a closed stream before `done` is a real failure.
      if (es.readyState === EventSource.CLOSED && esRef.current === es) {
        esRef.current = null
        setState(s =>
          s.status === 'queued' || s.status === 'running'
            ? { ...s, status: 'error', compiling: false, errorMessage: 'The connection to the solve was lost.' }
            : s)
      }
    }

    return () => es.close()
  }, [])

  return { state, solve, reset, stop }
}
