// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useEffect, useRef, useState, type ReactNode } from 'react'
import { Link, useLocation } from 'react-router-dom'
import './landing/landing.css'
import { GITHUB_URL } from '../site/ia'
import { useHelixVersion } from '../hooks/useServerMode'
import { bibtex, AUTHOR_SITE } from '../lib/citation'

import vHeroFilm from '../assets/landing3/hero-film.mp4'
import vHeroFilmStill from '../assets/landing3/hero-film-still.jpg'
import vEnter1Typing from '../assets/landing3/enter-1-typing.mp4'
import vEnter1TypingStill from '../assets/landing3/enter-1-typing-still.jpg'
import vEnter2AgentTabs from '../assets/landing3/enter-2-agent-tabs.mp4'
import vEnter2AgentTabsStill from '../assets/landing3/enter-2-agent-tabs-still.jpg'
import vEnter3BuiltInGrids from '../assets/landing3/enter-3-built-in-grids.mp4'
import vEnter3BuiltInGridsStill from '../assets/landing3/enter-3-built-in-grids-still.jpg'
import vEnter4OwnGrids from '../assets/landing3/enter-4-own-grids.mp4'
import vEnter4OwnGridsStill from '../assets/landing3/enter-4-own-grids-still.jpg'
import vDoes1Unified from '../assets/landing3/does-1-unified.mp4'
import vDoes1UnifiedStill from '../assets/landing3/does-1-unified-still.jpg'
import vDoes2Reduction from '../assets/landing3/does-2-reduction.mp4'
import vDoes2ReductionStill from '../assets/landing3/does-2-reduction-still.jpg'
import vDoes3ComplicatedModels from '../assets/landing3/does-3-complicated-models.mp4'
import vDoes3ComplicatedModelsStill from '../assets/landing3/does-3-complicated-models-still.jpg'
import vDoes4LatestAdvances from '../assets/landing3/does-4-latest-advances.mp4'
import vDoes4LatestAdvancesStill from '../assets/landing3/does-4-latest-advances-still.jpg'
import vDoes5Julia from '../assets/landing3/does-5-julia.mp4'
import vDoes5JuliaStill from '../assets/landing3/does-5-julia-still.jpg'
import vNumericsMonitor from '../assets/landing3/numerics-monitor.mp4'
import vNumericsMonitorStill from '../assets/landing3/numerics-monitor-still.jpg'
import vTutorialsShowInForm from '../assets/landing3/tutorials-show-in-form.mp4'
import vTutorialsShowInFormStill from '../assets/landing3/tutorials-show-in-form-still.jpg'
import authorPhoto from '../assets/landing/author.webp'

// The landing page of the look round of 2026-12-12: the design that Vasudeva
// approved as Helix-design/out/landing.html (PORTING.md section 2; its text in
// REVIEW.md §77). It replaces the page of 2026-12-02. The hero (headline, the
// refrain, one primary action, the film, a line of facts), then five open
// sections (the model as on paper, the numbers of one solve, what Helix does
// as slides, the tutorials, the three ways to run Helix), and the closing
// band. Styles: landing/landing.css, scoped to .lp.
//
// Round 2 of the look (Helix-design/out/landing-v2.html, PORTING.md section
// 6.5; Vasudeva 2026-12-15): every section fills one screen and its top holds
// the scroll lightly (class lp-snap on the root element, wide and tall screens
// only); "A Helix model is easy to enter" is a section of its own, shown as
// slides like "What Helix does"; the numbers of a solve stand beside the
// Monitor; the tutorials have a picture of a tutorial page; each way to run
// Helix has the drawing and the facts of the page Ways to run Helix. The four
// animations of "A Helix model is easy to enter" are recorded later from the
// finished form, and a marked place is kept for each.
//
// Footage is recorded later, from the finished form (PORTING.md section 1).
// Until then the stand-ins of the mockup are in place, at the sizes of the
// footage: the film (a dark frame), the added state row of slide 4, the agent
// tabs, the grids, and the grid written by hand. Every picture is a crop of a
// real screen as it was on 2026-12-11.
//
// "14 s": the solve of the one-asset HANK tutorial as measured on Helix servers
// on 2026-12-17 and 18 (14 solves, 13.3 to 16.4 s, median 14.2; Vasudeva's
// wording of 2026-12-18). The clip beside it is a solve on a Mac (11.8 s).

// The version calibrated with STEADY() (Vasudeva 2026-12-14).
const HANK_LINK = '/workspace?open=one-asset-hank/OneAssetHANK-Tutorial-Calibration.yaml'


const Chrome = ({ title }: { title: string }) => <div className="chrome"><i /><i /><i /><span>{title}</span></div>

// ---- The film -------------------------------------------------------------------

/** The film: a recording of the workspace (the one-asset HANK tutorial read
    in the form, solved, and its results looked at; 70 s, no sound; recorded
    2026-12-18, Helix-site bench/scratch_jbi/film_2026-12-18). It plays muted
    and looping in its frame while the frame is on the screen, and a click
    shows it full screen with the browser's controls, closed by Esc or the
    Close button. Under prefers-reduced-motion it does not start by itself:
    its first frame is shown, and the full screen plays it on a click. */
function Film() {
  const [watching, setWatching] = useState(false)
  const reduce = typeof window !== 'undefined' && window.matchMedia('(prefers-reduced-motion: reduce)').matches
  const ref = useRef<HTMLVideoElement>(null)
  const inView = useInView(ref, 0.2)
  useEffect(() => {
    if (!watching) return
    const prev = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setWatching(false) }
    window.addEventListener('keydown', onKey)
    return () => { document.body.style.overflow = prev; window.removeEventListener('keydown', onKey) }
  }, [watching])
  useEffect(() => {
    const v = ref.current
    if (!v) return
    if (!inView && !watching) { v.pause(); return }
    if (reduce && !watching) { v.pause(); return }
    playClip(v)
    if (watching) return   // full screen: the visitor has the controls
    // A browser may hold a clip back (a tab that was in the background): try again.
    const again = window.setInterval(() => { if (!document.hidden) playClip(v) }, 1000)
    return () => window.clearInterval(again)
  }, [inView, watching, reduce])
  return (
    <figure className={`film${watching ? ' is-watching' : ''}`} id="film">
      <div className="frame">
        <video ref={ref} src={vHeroFilm} poster={vHeroFilmStill} muted playsInline loop controls={watching}
          preload={reduce ? 'metadata' : 'auto'}
          aria-label="A recording of the Helix workspace: the one-asset HANK model in the form, with its agents, markets, exogenous variables, parameters, and solution settings; the Monitor during the solve; and the results, with impulse responses, the distribution of bond holdings, policies, and inequality." />
        <button className="grow" type="button" aria-label="Play the film full screen" onClick={() => setWatching(true)}>
          <span>Watch full screen</span>
          <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true"><path d="M1 6V1h5M10 1h5v5M15 10v5h-5M6 15H1v-5" fill="none" stroke="currentColor" strokeWidth="1.6" /></svg>
        </button>
        <button className="shut" type="button" aria-label="Close the film" onClick={() => setWatching(false)}>Close <span aria-hidden="true">×</span></button>
      </div>
      <figcaption>Solving a one-asset HANK model in Helix</figcaption>
    </figure>
  )
}

// ---- What Helix does: five slides -------------------------------------------------

const SLIDES = [
  { t: 'Solves every model with one framework', d: 'Helix uses the same sequence-space framework to solve every model: RANK, TANK, HANK, and OLG models, and any combination of them. A representative agent is the simplest case of the description, so heterogeneity can be added without rewriting the whole model.' },
  { t: 'Reduces your model automatically, with no DAG to specify', d: 'Helix automatically reduces your model to its simplest tractable version. This reduces solve time and model complexity significantly, and requires no intervention from you.' },
  { t: 'Handles complicated models easily', d: 'A type, an age, or an employment status is one more row under State. The rest of the model stays as it is, and Helix handles the larger distribution, including agents who enter and leave.' },
  { t: 'Applies the latest advances in macroeconomic modeling', d: 'A generalized endogenous grid method, multilinear interpolation, automatic differentiation, and an N-dimensional generalization of the lottery method of Young (2010). Each is implemented to handle occasionally binding constraints, several states, and leaky distributions.' },
  { t: 'Offers the full power and flexibility of Julia', d: 'Helix is a Julia package. Any model can be built, solved, and extended using the Julia functions Helix ships.' },
]

const ENTER = [
  { t: 'Write the model as you would on paper', d: <>The Helix form is another way of writing a Bellman problem. The states, the choices, and the constraints are entered as they appear on paper, and the first-order conditions and the envelope condition become the equations of the model. Greek letters can be typed by name: <span className="kbd">\beta</span> then Tab gives β. Tildes, bars, subscripts, and leads such as <span className="kbd">Vb(+1)</span> work as they do on paper, and each equation is shown as it reads while it is typed.</> },
  { t: 'A tab for each agent', d: 'The household, the firm, the central bank, and the government each have a tab with their own states, policies, and constraints, and a summary line shows what each agent contains.' },
  { t: 'Built-in grids and processes', d: 'The grids and processes used most often are built in: a double-exponential grid, the Rouwenhorst discretization of an AR(1) process, and AR(1) processes for shocks. Each is set with a few numbers.' },
  { t: 'Grids and matrices of your own', d: 'Any grid or transition matrix can also be written by hand, or as a Julia function that returns it. Functions are available when Helix runs on your own computer.' },
]
/** A clip of the landing page (Helix-design/out/round3/ready, READY.md):
    H.264 at twice the size of its box, with a still of the same size that is
    its poster, and that is shown in its place under prefers-reduced-motion.
    `len` is its length in seconds: the slide's bar runs for it. */
interface Clip { src: string; still: string; alt: string; len: number }

const ENTER_CLIPS: Clip[] = [
  { src: vEnter1Typing, still: vEnter1TypingStill, len: 7.2, alt: 'The bond first-order condition typed into the form, with \\beta, \\mu, and \\lambda turning into Greek letters as they are typed.' },
  { src: vEnter2AgentTabs, still: vEnter2AgentTabsStill, len: 7.5, alt: 'A click through the agent tabs Household, Firm, Central bank, and Government, each with its own equations.' },
  { src: vEnter3BuiltInGrids, still: vEnter3BuiltInGridsStill, len: 7.2, alt: 'A double-exponential grid chosen for bond holdings and a Rouwenhorst process for labor productivity.' },
  { src: vEnter4OwnGrids, still: vEnter4OwnGridsStill, len: 7.7, alt: 'A grid and a transition matrix typed by hand, then the same grid given as a Julia function call.' },
]

/** Whether an element is on the screen (a part `threshold` of it), followed
    for as long as the element is mounted. */
function useInView(ref: React.RefObject<HTMLElement | null>, threshold: number) {
  const [inView, setInView] = useState(false)
  useEffect(() => {
    const el = ref.current
    if (!el) return
    if (typeof IntersectionObserver === 'undefined') { setInView(true); return }
    const io = new IntersectionObserver(es => setInView(es[es.length - 1].isIntersecting), { threshold })
    io.observe(el)
    return () => io.disconnect()
  }, [ref, threshold])
  return inView
}

/** Starts a clip, and tries again when the browser holds it back (a tab that
    was in the background, a clip that was still loading). */
function playClip(v: HTMLVideoElement | null) {
  if (!v || !v.paused) return
  v.play().catch(() => {})
}

/** The slides of a section. Each slide's clip plays while the slide is shown,
    from its start, and the next slide follows when it ends (READY.md). The
    clips play while the section is on the screen: they wait when it is
    scrolled away or the tab is hidden, and go on from where they were when
    it comes back. The pointer does not pause them (Vasudeva 2026-12-18: a
    pointer at rest over the section left the clips standing). The clip of
    the slide shown and the one after it are loaded in full ahead of time,
    and each clip keeps its player from slide to slide, so a slide starts
    without a wait. The bar under a slide's title follows the clip itself.
    If a clip makes no progress for some seconds, the next slide is shown.
    Slides can be picked by click or with the arrow keys (they are a
    tablist), and under prefers-reduced-motion they show their stills and do
    not advance. The page has two sets: "What Helix does" (id mx, the clips
    fill the stage) and "A Helix model is easy to write" (id ex). */
function Slides({ id, label, items, clips, fill = false }: { id: string; label: string; items: Array<{ t: string; d: ReactNode }>; clips: Clip[]; fill?: boolean }) {
  const [cur, setCur] = useState(0)
  const [run, setRun] = useState(0)   // restarts the clip of a slide that is picked again
  const still = typeof window !== 'undefined' && window.matchMedia('(prefers-reduced-motion: reduce)').matches
  const ref = useRef<HTMLDivElement>(null)
  const tabs = useRef<Array<HTMLButtonElement | null>>([])
  const videos = useRef<Array<HTMLVideoElement | null>>([])
  const bars = useRef<Array<HTMLElement | null>>([])
  const inView = useInView(ref, 0.25)
  const [seen, setSeen] = useState(false)   // the section has been on the screen once
  const n = items.length
  const next = () => { setCur(c => (c + 1) % n); setRun(r => r + 1) }

  useEffect(() => { if (inView) setSeen(true) }, [inView])

  // A slide is shown: its clip goes back to its start, the others stop.
  useEffect(() => {
    if (still) return
    videos.current.forEach((v, i) => {
      if (!v) return
      if (i !== cur) { v.pause(); return }
      try { v.currentTime = 0 } catch { /* not loaded yet: it starts at 0 anyway */ }
    })
    bars.current.forEach(b => { if (b) b.style.transform = 'scaleX(0)' })
  }, [cur, run, still])

  // The clip of the slide shown plays while the section is on the screen and
  // the tab is in front. The bar follows the clip, and a clip that stands
  // still for six seconds (or never ends) gives way to the next slide.
  useEffect(() => {
    if (still) return
    const v = videos.current[cur]
    if (!v) return
    if (!inView) { v.pause(); return }
    let frame = 0
    let last = -1
    let moved = performance.now()
    const tick = () => {
      frame = requestAnimationFrame(tick)
      if (document.hidden) { moved = performance.now(); return }
      playClip(v)
      const t = v.currentTime
      const len = Number.isFinite(v.duration) && v.duration > 0 ? v.duration : clips[cur].len
      const bar = bars.current[cur]
      if (bar) bar.style.transform = `scaleX(${Math.min(1, t / len)})`
      if (t !== last) { last = t; moved = performance.now() }
      else if (performance.now() - moved > 6000) { moved = performance.now(); next() }
    }
    frame = requestAnimationFrame(tick)
    return () => cancelAnimationFrame(frame)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [cur, run, inView, still])

  const pick = (i: number, focus = false) => {
    setCur(i); setRun(r => r + 1)
    if (focus) tabs.current[i]?.focus()
  }
  const onKey = (e: React.KeyboardEvent, i: number) => {
    if (e.key === 'ArrowDown' || e.key === 'ArrowRight') { e.preventDefault(); pick((i + 1) % n, true) }
    else if (e.key === 'ArrowUp' || e.key === 'ArrowLeft') { e.preventDefault(); pick((i + n - 1) % n, true) }
    else if (e.key === 'Home') { e.preventDefault(); pick(0, true) }
    else if (e.key === 'End') { e.preventDefault(); pick(n - 1, true) }
  }

  return (
    <div className={`mx${fill ? ' mx-fill' : ''}${still ? ' still' : ''}`} id={id} ref={ref}>
      <ol className="mx-list" role="tablist" aria-label={label} aria-orientation="vertical">
        {items.map((s, i) => (
          <li key={i} role="presentation">
            <button role="tab" id={`${id}-tab-${i}`} aria-selected={cur === i} aria-controls={`${id}-${i}`} tabIndex={cur === i ? 0 : -1}
              ref={el => { tabs.current[i] = el }} onClick={() => pick(i)} onKeyDown={e => onKey(e, i)}>
              <span className="t">{s.t}</span><span className="d">{s.d}</span>
              <span className="bar"><i ref={el => { bars.current[i] = el }} /></span>
            </button>
          </li>
        ))}
      </ol>

      <div className="mx-stage">
        {clips.map((c, i) => {
          const on = cur === i
          // Loaded in full: the clip shown and the one after it, once the
          // section has been on the screen (or is about to be: the first clip
          // of each set is loaded with the page).
          const near = on || i === (cur + 1) % n
          const media = still
            ? <img src={c.still} alt={c.alt} />
            : <video ref={el => { videos.current[i] = el }} src={c.src} poster={c.still} muted playsInline
                preload={near && (seen || i === 0) ? 'auto' : 'metadata'} aria-label={c.alt} onEnded={on ? next : undefined} />
          return (
            <div className={`mx-slide${on ? ' on' : ''}`} key={i} id={`${id}-${i}`} role="tabpanel" aria-labelledby={`${id}-tab-${i}`}>
              {fill ? media : <div className="clip">{media}</div>}
            </div>
          )
        })}
      </div>
    </div>
  )
}

const DOES_CLIPS: Clip[] = [
  { src: vDoes1Unified, still: vDoes1UnifiedStill, len: 18.4, alt: 'The form and the results of four tutorial models in turn: RANK, HANK, OLG with HANK, and TANK with HANK, each with its impulse responses and, for the heterogeneous models, its distribution.' },
  { src: vDoes2Reduction, still: vDoes2ReductionStill, len: 7.6, alt: 'The Jacobian as 13 by 13 blocks; ten unknowns are removed and the three left, Ld, π, and C, form a Jacobian of 897 by 897.' },
  { src: vDoes3ComplicatedModels, still: vDoes3ComplicatedModelsStill, len: 16.2, alt: 'Four kinds of exogenous state, ergodic, frozen, leaky, and dynamic, each shown with its grid and transition matrix and then added as one row of the household.' },
  { src: vDoes4LatestAdvances, still: vDoes4LatestAdvancesStill, len: 6.8, alt: 'The first-order condition for consumption and the consumption policy it produces, beside the four methods Helix uses.' },
  { src: vDoes5Julia, still: vDoes5JuliaStill, len: 10.4, alt: 'A Julia session: using Helix, build_model, solve_model, and plot_var_irfs, which draws four impulse responses.' },
]

/** A clip that is not a slide: it loops while it is on the screen, and under
    prefers-reduced-motion its still is shown. */
function LoopClip({ src, still, alt }: { src: string; still: string; alt: string }) {
  const reduce = typeof window !== 'undefined' && window.matchMedia('(prefers-reduced-motion: reduce)').matches
  const ref = useRef<HTMLVideoElement>(null)
  const inView = useInView(ref, 0.1)
  useEffect(() => {
    const v = ref.current
    if (!v) return
    if (!inView) { v.pause(); return }
    playClip(v)
    // A browser may hold a clip back (a tab that was in the background): try again.
    const again = window.setInterval(() => { if (!document.hidden) playClip(v) }, 1000)
    return () => window.clearInterval(again)
  }, [inView])
  return reduce
    ? <img src={still} alt={alt} />
    : <video ref={ref} src={src} poster={still} muted playsInline loop preload={inView ? 'auto' : 'metadata'} aria-label={alt} />
}

/** The small drawing of the workspace, as on the page Ways to run Helix. */
function MiniWorkspace({ address }: { address: string }) {
  return (
    <div className="mw"><div className="mw-bar"><i /><i /><i /><span>{address}</span></div>
      <div className="mw-body"><span className="t on">Build</span><span className="t">Monitor</span><span className="t">Results</span><b /><b style={{ width: '70%' }} /></div></div>
  )
}

// ---- The citation ------------------------------------------------------------------

function Citation() {
  const BIBTEX = bibtex(useHelixVersion())
  const [copied, setCopied] = useState(false)
  const copy = async () => {
    try { await navigator.clipboard.writeText(BIBTEX) }
    catch {
      const t = document.createElement('textarea')
      t.value = BIBTEX; document.body.append(t); t.select(); document.execCommand('copy'); t.parentNode?.removeChild(t)
    }
    setCopied(true)
    window.setTimeout(() => setCopied(false), 2000)
  }
  return (
    <>
      <button className="copy" type="button" aria-label="Copy the BibTeX entry" onClick={copy}>{copied ? 'Copied' : 'Copy'}</button>
      <pre className="cite mono">{BIBTEX}</pre>
    </>
  )
}

// ---- The page ------------------------------------------------------------------------

const TUTORIAL_GROUPS: Array<{ name: string; items: Array<[string, string]> }> = [
  { name: 'Real business cycle models', items: [['rbc', 'RBC, nonlinear'], ['krusell-smith', 'Krusell–Smith']] },
  { name: 'New Keynesian models', items: [['nonlinear-nk', 'Nonlinear RANK'], ['one-asset', 'One-asset HANK']] },
  { name: 'Two-asset models', items: [['two-asset-nk', 'Two-asset RANK'], ['two-asset', 'Two-asset HANK']] },
  { name: 'Other dimensions of heterogeneity', items: [['two-beta', 'Two-beta HANK'], ['tank', 'TANK'], ['olg', 'OLG HANK'], ['labor-search', 'Labor-search HANK']] },
]

export default function LandingPage() {
  // A link to a band of this page (the old How to cite address is /#about)
  // lands on that band; the router alone leaves the page at the top.
  const { hash } = useLocation()
  // The tops of the sections hold the scroll lightly, on this page only.
  useEffect(() => {
    document.documentElement.classList.add('lp-snap')
    return () => document.documentElement.classList.remove('lp-snap')
  }, [])
  useEffect(() => {
    if (hash) document.getElementById(decodeURIComponent(hash.slice(1)))?.scrollIntoView()
  }, [hash])

  return (
    <div className="lp">
      <div className="wrap hero">
        <div className="hero-grid">
          <div className="hero-text">
            <h1>Build and solve DSGE models.</h1>
            <p className="lead">Focus on the economics. <span>Let Helix handle the numerical work.</span></p>
            <p className="body">Helix solves RANK, TANK, HANK, and OLG models from a description of the agents and the markets in which they meet. Write each agent's problem as you would on paper, and Helix takes care of the steady state, the Jacobians, and the impulse responses.</p>
            <div className="actions">
              <Link className="btn btn-primary" to={HANK_LINK}>Solve a HANK model now <span aria-hidden="true">→</span></Link>
              <Link className="text" to="/tutorials">Start with the tutorials</Link>
            </div>
          </div>
          <Film />
        </div>
        <div className="facts">
          <span><b>Free and open source</b> under AGPL-3.0</span>
          <span>Source code on <a href={GITHUB_URL} target="_blank" rel="noreferrer">GitHub</a></span>
          <span><a href="#cite">How to cite Helix</a></span>
        </div>
      </div>

      {/* 1. What Helix does */}
      <section className="s" id="machinery">
        <div className="wrap">
          <div className="rulebar" />
          <div className="s-head">
            <h2>What Helix does</h2>
            <p className="measure">Most of the difficulty of a heterogeneous-agent model lies in the problem of the agent and in its distribution. Helix takes care of both, so that you can concentrate on the economics of the model.</p>
          </div>
          <Slides id="mx" label="What Helix does" items={SLIDES} clips={DOES_CLIPS} fill />
        </div>
      </section>

      {/* 2. Easy to write (with the model as on paper, Vasudeva 2026-12-16) */}
      <section className="s" id="write">
        <div className="wrap">
          <div className="rulebar" />
          <div className="s-head">
            <h2>A Helix model is easy to write</h2>
            <p className="measure">The form asks for the same objects as the problem of the agent on paper, and each is entered much as it would be written.</p>
          </div>
          <Slides id="ex" label="A Helix model is easy to write" items={ENTER} clips={ENTER_CLIPS} />
        </div>
      </section>

      {/* 3. The numerical work */}
      <section className="s" id="numerics">
        <div className="wrap">
          <div className="rulebar" />
          <div className="s-head">
            <h2>Helix handles the numerical work</h2>
            <p className="measure">Helix reduces the model to the fewest unknowns, solves the problem of the heterogeneous agent on a grid, finds the distribution and the steady state, and computes the Jacobians of the model.</p>
          </div>
          <div className="nm-grid">
            <div>
              <p className="numlbl">The numbers of one solve of the one-asset HANK model</p>
              <div className="nums">
                <div className="num"><b>3,500</b><span>points on the grid of the household of the model</span></div>
                <div className="num"><b>13 <em>→</em> 3</b><span>unknowns after the model is reduced</span></div>
                <div className="num"><b>897×897</b><span>the Jacobian, down from 3887×3887</span></div>
                <div className="num"><b>14 s</b><span>to solve the model on Helix servers, after compilation</span></div>
              </div>
            </div>
            <div>
              <div className="shot mon">
                <Chrome title="Monitor · one-asset HANK, solved" />
                <LoopClip src={vNumericsMonitor} still={vNumericsMonitorStill} alt="The Helix Monitor solving the one-asset HANK model: steady state, Jacobian, and transition, ending with Model solved in 11.8 seconds." />
              </div>
              <p className="figcap">The Monitor after a solve of the one-asset HANK model. The full log of every solve can be opened and downloaded.</p>
            </div>
          </div>
        </div>
      </section>

      {/* 4. Tutorials */}
      <section className="s" id="tutorials">
        <div className="wrap">
          <div className="rulebar" />
          <div className="s-head">
            <h2>Tutorials on models from the literature</h2>
            <p className="measure">Every tutorial is presented with the Helix model beside it, so you can explore, change, and solve the model to understand it better. The tutorials build on each other, covering everything from a simple RBC model to frontier HANK models.</p>
          </div>
          <div className="tut-grid">
              <div className="tuts">
                {TUTORIAL_GROUPS.map(g => (
                  <div key={g.name} className="tg">
                    <h3>{g.name}</h3>
                    {g.items.map(([slug, title]) => <Link key={slug} to={`/tutorials/${slug}`}>{title}</Link>)}
                  </div>
                ))}
              </div>
            <figure className="tut-pic">
              <div className="shot"><LoopClip src={vTutorialsShowInForm} still={vTutorialsShowInFormStill} alt="The one-asset HANK tutorial: Show in the form opens the agents of the model in the pane beside it." /></div>
              <figcaption>The one-asset HANK tutorial, with its model open beside the text.</figcaption>
            </figure>
          </div>
        </div>
      </section>

      {/* 5. Ways to run */}
      <section className="s" id="ways">
        <div className="wrap">
          <div className="rulebar" />
          <div className="s-head">
            <h2>Three ways to run Helix</h2>
            <p className="measure">All three ways read the same input YAML file which defines the whole model. A model built in the browser can be downloaded and solved in either of the other two ways.</p>
          </div>
          <div className="ways">
            <div className="way">
              <div className="viz" aria-hidden="true"><MiniWorkspace address="helixmacro.org/workspace" /><p className="viz-cap">Solved on Helix servers</p></div>
              <h3>In the browser, on Helix servers</h3>
              <p>Models are built and solved in the workspace on this website, with nothing to install.</p>
              <ul className="wf"><li>All tutorials, ready to be solved.</li><li>Models up to about 10 million grid points × periods.</li><li>Up to 30 minutes for each solve.</li></ul>
              <p><Link to="/workspace">Open the workspace</Link></p>
            </div>
            <div className="way">
              <div className="viz" aria-hidden="true"><MiniWorkspace address="localhost" /><p className="viz-cap">Solved on your own computer</p></div>
              <h3>In the browser, on your own computer</h3>
              <p>The same workspace, with the solve running on your own computer. The model stays on your computer.</p>
              <ul className="wf"><li>Models as large as your computer allows, with no time limit.</li><li>Parts of a model written as Julia functions.</li><li>Saved steady states.</li></ul>
              <p><Link to="/ways-to-run#install">How to install Helix</Link></p>
            </div>
            <div className="way">
              <div className="viz" aria-hidden="true">
                <div className="mw"><div className="mw-bar"><i /><i /><i /><span>Julia</span></div><div className="mw-body"><pre>{'julia> using Helix\njulia> m = build_model("model.yaml")\njulia> '}</pre></div></div>
                <p className="viz-cap">Called from your own Julia code</p>
              </div>
              <h3>As a Julia package</h3>
              <p>Models are built and solved from Julia code, with the full flexibility of Julia. This is the natural way to use Helix within an existing project.</p>
              <ul className="wf"><li>The same installed copy as the local workspace.</li><li>Every figure of the workspace, drawn by a Julia function.</li></ul>
              <p><Link to="/ways-to-run#package">Using Helix from Julia</Link></p>
            </div>
          </div>
        </div>
      </section>

      {/* The closing band */}
      <div className="band" id="about">
        <div className="wrap">
          <h2>About Helix</h2>
          <div className="trio">
            <div>
              <div className="who"><img src={authorPhoto} width={56} height={56} alt="" /><div><b>Vasudeva Ramaswamy</b><a href={AUTHOR_SITE}>vasudeva-ram.github.io</a></div></div>
              <p>Helix is written and maintained by Vasudeva Ramaswamy, Assistant Professor at Centro de Investigación y Docencia Económicas (CIDE) in Mexico City. He previously led the implementation and code development of the core macroeconomic model at the Institute for Macroeconomic and Policy Analysis in Washington, DC.</p>
            </div>
            <div id="cite">
              <h3 style={{ marginBottom: 10 }}>Cite Helix</h3>
              <p>Work that uses Helix should cite the software and the version used, so results can be reliably reproduced.</p>
              <Citation />
              <p>An academic paper describing Helix is forthcoming.</p>
            </div>
            <div>
              <h3 style={{ marginBottom: 10 }}>License</h3>
              <p>Helix is free software under the GNU Affero General Public License, version 3. The tutorial models are under the MIT License, so a model that starts from one of them can be used on any terms. Your own model files and results are not covered by the license of Helix.</p>
              <p><Link to="/about-helix">About Helix</Link> · <Link to="/about/work-with-us">How to contribute</Link></p>
            </div>
          </div>
        </div>
      </div>
    </div>
  )
}
