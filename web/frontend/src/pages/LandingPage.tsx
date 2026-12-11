// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useEffect, useRef, useState, type CSSProperties, type MouseEvent, type ReactNode } from 'react'
import { Link, useLocation } from 'react-router-dom'
import './landing/landing.css'

import heroPaths from '../assets/landing/hero-paths.webp'
import heroDist from '../assets/landing/hero-dist.webp'
import heroLorenz from '../assets/landing/hero-lorenz.webp'
import shotBuild from '../assets/landing/p1-build.webp'
import shotMonitor from '../assets/landing/p1-monitor.webp'
import shotResults from '../assets/landing/p1-results.webp'
import shotMethod from '../assets/landing/p4-method.webp'
import authorPhoto from '../assets/landing/author.webp'

// The landing page: the design sessions of 2026-12-01 and 2026-12-02 with
// Vasudeva, who LOCKED all four sections on 2026-12-02. Ported from the mockup
// Docs/lookfeel/mockups/landing-v2-src/template-v5.html (its text is recorded
// in REVIEW.md §38; the positioning behind it in Docs/POSITIONING.md). The
// styles are in landing/landing.css, scoped to this page.
//
// Four sections: (1) the headline, the subheader with the refrain "focus on
// the economics", three buttons and three figures from the Results tab;
// (2) What you can do with Helix, four items with a picture each; (3) Ways to
// run Helix; (4) About Helix. The animations planned for the items of section
// 2 wait until the workspace form is settled (chunk 2).

const HANK_LINK = '/workspace?open=one-asset-hank/OneAssetHANK-Tutorial.yaml'

// ---- Section 1: three figures from the Results tab ----------------------------

const FIGURES = [
  {
    cls: 'k1', src: heroPaths, w: 1200, h: 869, align: 'left' as const,
    cap: 'Impulse responses of inflation, real marginal cost, dividends and the interest rate after a 25‑basis‑point cut to the Taylor rule.',
    alt: 'Four panels from the Paths view of the one-asset HANK model, after a 25-basis-point cut to the Taylor rule. Inflation rises by about 0.17 percentage points on impact, real marginal cost by about 0.8 percent, and dividends fall by about 3.7 percent; all three return to the steady state within about 15 periods. The nominal interest rate rises by about 0.01 percentage points and returns more slowly.',
  },
  {
    cls: 'k2', src: heroDist, w: 1100, h: 1020, align: 'right' as const,
    cap: 'The steady-state distribution of agents over bond holdings, by labor productivity.',
    alt: 'The share of agents at or below each level of bond holdings in the steady state of the one-asset HANK model, one curve for each of the seven levels of labor productivity. Agents with lower productivity hold fewer bonds.',
  },
  {
    cls: 'k3', src: heroLorenz, w: 1100, h: 1020, align: 'center' as const,
    cap: 'The steady-state Lorenz curves of consumption, bond holdings and labor hours.',
    alt: 'Lorenz curves of consumption, bond holdings and labor hours in the steady state of the one-asset HANK model. Bond holdings are the most unequal, and labor hours the least.',
  },
]

/** The three figures, laid over one another. The pointer on a figure raises
    it and shows its own line above the line for all three. */
function HeroFigures() {
  const [hover, setHover] = useState<number | null>(null)
  const f = hover === null ? null : FIGURES[hover]
  return (
    <figure className="stack">
      <div className="cards">
        {FIGURES.map((g, i) => (
          <img key={g.cls} className={`card ${g.cls}`} src={g.src} width={g.w} height={g.h} alt={g.alt}
            onMouseEnter={() => setHover(i)} onMouseLeave={() => setHover(h => (h === i ? null : h))} />
        ))}
      </div>
      <figcaption>
        <span className="one" aria-live="polite" style={f ? { textAlign: f.align } : undefined}>{f?.cap ?? ''}</span>
        <span className="all">Results of the one-asset HANK model in the Helix workspace.</span>
      </figcaption>
    </figure>
  )
}

// ---- Section 2: What you can do with Helix ---------------------------------------

/** Output after a one-time 100-basis-point cut to the Taylor rule in the
    one-asset HANK model, under the two methods (two real solves, 2026-11-21;
    from Docs/lookfeel/mockups/landing-v2-src/data.json). */
const METHODS = {
  pert: [0.7633, 0.4617, 0.2813, 0.1706, 0.1029, 0.0615, 0.0362, 0.0207, 0.0113, 0.0055, 0.0019, -0.0002, -0.0015, -0.0024, -0.0028, -0.0031, -0.0033, -0.0033, -0.0033, -0.0033, -0.0033],
  pf: [0.877, 0.5114, 0.299, 0.1767, 0.1057, 0.0628, 0.0368, 0.0211, 0.0115, 0.0057, 0.0021, -0.0001, -0.0014, -0.0022, -0.0027, -0.003, -0.0031, -0.0032, -0.0032, -0.0032, -0.0032],
}

function nice(x: number) {
  const e = Math.pow(10, Math.floor(Math.log10(x))), f = x / e
  return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * e
}
function ticks(lo: number, hi: number, n: number) {
  const st = nice((hi - lo) / n), out: number[] = []
  for (let v = Math.floor(lo / st) * st; v <= hi + st * 1e-6; v += st) out.push(+v.toFixed(8))
  if (out[out.length - 1] < hi) out.push(+(out[out.length - 1] + st).toFixed(8))
  return { t: out, st }
}
function digits(st: number) {
  return Math.max(0, Math.ceil(-Math.log10(st) - 1e-9)) + (/\.(25|5)$/.test(String(st)) ? 1 : 0)
}

/** The chart of item 3, drawn as the Results tab draws a path. */
function MethodsChart() {
  const W = 520, H = 200, T = 21
  const series = [
    { v: METHODS.pert, cls: 'a', label: 'Perturbation' },
    { v: METHODS.pf, cls: 'b', label: 'Perfect foresight' },
  ]
  const L = 46, Rx = W - 12, Tp = 46, B = H - 34
  const all = series.flatMap(s => s.v)
  let lo = Math.min(0, ...all)
  const hi = Math.max(0, ...all)
  if (-lo < 0.04 * hi) lo = 0
  const { t, st } = ticks(lo, hi, 3), a = t[0], b = t[t.length - 1], d = Math.min(3, digits(st))
  const X = (i: number) => L + (Rx - L) * i / (T - 1)
  const Y = (v: number) => B - (B - Tp) * (v - a) / (b - a)
  let lx = Rx
  const legend = series.slice().reverse().map(s => { lx -= s.label.length * 6.4 + 26; return { ...s, x: lx } })
  return (
    <svg className="chart" viewBox={`0 0 ${W} ${H}`} role="img" style={{ marginTop: 22 }}
      aria-label="Output after a 100-basis-point cut to the Taylor rule: the perturbation solution peaks at 0.76 percent and the perfect-foresight solution at 0.88 percent">
      {t.map(v => {
        const zero = Math.abs(v) < 1e-12, y = Y(v).toFixed(1)
        return (
          <g key={v}>
            <line className={zero ? 'zero' : 'axis'} x1={L} x2={Rx} y1={y} y2={y} strokeDasharray={zero ? undefined : '2 3'} />
            <text x={L - 6} y={(Y(v) + 3.5).toFixed(1)} textAnchor="end">{v.toFixed(d).replace('-', '−')}</text>
          </g>
        )
      })}
      {[0, 5, 10, 15, 20].map(i => <text key={i} x={X(i)} y={B + 14} textAnchor="middle">{i}</text>)}
      <text className="note" x={(L + Rx) / 2} y={B + 28} textAnchor="middle">periods</text>
      <text className="note" x={L - 36} y={12}>output, % deviation from the steady state</text>
      {legend.map(s => (
        <g key={s.cls}>
          <line className={`ln ${s.cls}`} x1={s.x} x2={s.x + 16} y1={26} y2={26} />
          <text className={`lbl-${s.cls}`} x={s.x + 21} y={30}>{s.label}</text>
        </g>
      ))}
      {series.map(s => (
        <path key={s.cls} className={`ln ${s.cls}`}
          d={s.v.slice(0, T).map((v, i) => (i ? 'L' : 'M') + X(i).toFixed(1) + ',' + Y(v).toFixed(1)).join('')} />
      ))}
    </svg>
  )
}

type Item = { heading: string; body: ReactNode; more: ReactNode; panel: ReactNode }

const ITEMS: Item[] = [
  {
    heading: 'Describe the economy, and Helix builds and solves the model',
    body: 'A model in Helix is a set of agents who interact in markets. You write down the equations describing the agents, their choices, and their constraints. Helix simplifies the model, finds the steady state, and computes the solutions.',
    more: <Link to="/tutorials/rbc">How a model is written: the RBC tutorial</Link>,
    panel: (
      <>
        <div className="vis" style={{ '--r': '.49', '--fix': '30px', '--cap': '76px' } as CSSProperties}>
          <p className="steps" aria-hidden="true"><span><b>1</b>Build</span><i>→</i><span><b>2</b>Monitor</span><i>→</i><span><b>3</b>Results</span></p>
          <div className="frames">
            <img className="shot f1" src={shotBuild} width={760} height={891} alt="1. The Build tab of the workspace, with the states and policies of the household in the one-asset HANK model" />
            <img className="shot f2" src={shotMonitor} width={760} height={891} alt="2. The Monitor tab after the solve: each stage of the solve and the time it took" />
            <img className="shot f3" src={shotResults} width={760} height={891} alt="3. The Results tab: the paths of labor demand and inflation after the shock" />
          </div>
        </div>
        <p className="cap">The one-asset HANK model in the workspace: its equations in Build, the stages of the solve in Monitor, and the paths in Results.</p>
      </>
    ),
  },
  {
    heading: 'Write and read all models — RANK, TANK, HANK, OLG — the same way',
    body: 'Adding dimensions of heterogeneity — such as labor productivity, asset holdings, employment status, or age — to representative agents is easy and intuitive. Helix builds the joint distribution over all the dimensions accurately and efficiently.',
    // To the Reference page that lists every kind of dimension once the
    // Reference pages are rebuilt (TODO.md, chunk 4; Vasudeva 2026-12-02).
    more: <Link to="/tutorials">Explore supported heterogeneity dimensions</Link>,
    panel: (
      <>
        <div className="dims">
          <figure><span className="flabel"><b>RANK</b></span><p className="who">A representative household</p><p className="none">No dimensions of heterogeneity.</p></figure>
          <figure><span className="flabel"><b>TANK</b></span><p className="who">Savers and spenders</p><ul><li><code>is_R</code>Household type, permanent</li></ul></figure>
          <figure><span className="flabel"><b>One-asset HANK</b></span><p className="who">Households that differ in wealth and income</p><ul><li><code>b</code>Bond holdings</li><li><code>e</code>Labor productivity</li></ul></figure>
          <figure><span className="flabel"><b>OLG HANK</b></span><p className="who">Households that also age</p><ul><li><code>a</code>Household assets</li><li><code>e</code>Labor productivity</li><li><code>j</code>Age</li></ul></figure>
        </div>
        <p className="cap">The dimensions of heterogeneity of the household in four of the tutorial models. Each dimension is one state of the household, written in the same way.</p>
      </>
    ),
  },
  {
    heading: 'Solve models fast, using state-of-the-art methods',
    // "Policy interpolation" is ENGINE (src/ENGINE.jl). "~10 seconds" was
    // measured on 2026-12-01 on a local copy; measured again on our servers
    // before launch.
    body: 'Helix solves models using the latest advances in macro-modeling: sequence-space methods, automatic differentiation, policy interpolation. Perturbation-based and perfect-foresight-based solutions are both available. The one-asset HANK model solves in ~10 seconds.',
    more: <Link to="/reference/solution">Solution and solver options</Link>,
    panel: (
      <>
        <div className="vis" style={{ '--r': '.622', '--fix': '22px', '--cap': '112px' } as CSSProperties}>
          <img className="shot" src={shotMethod} width={1444} height={342} alt="The two methods in the Solution settings of the workspace: perturbation, which is selected, and perfect foresight, each with a one-sentence description" />
          <MethodsChart />
        </div>
        <p className="cap">Output after a one-time 100-basis-point cut to the Taylor rule in the one-asset HANK model, solved both ways. The nonlinear solution keeps the price-adjustment cost, which is second order in inflation, and output rises by more on impact (0.88% against 0.76%).</p>
      </>
    ),
  },
  {
    heading: 'Learn and teach the latest advances in macroeconomic modeling',
    body: 'Use the tutorials page to study and solve benchmark models in the literature. Use the frequently updated Reference page to learn about the latest computational methods and advances.',
    more: <Link to="/tutorials">Explore all examples</Link>,
    panel: (
      <>
        <div className="tuts">
          <div className="grp"><span className="flabel"><b>Real business cycle models</b></span><ul><li><Link to="/tutorials/rbc">RBC, nonlinear</Link></li><li><Link to="/tutorials/krusell-smith">Krusell–Smith</Link></li></ul></div>
          <div className="grp"><span className="flabel"><b>New Keynesian models</b></span><ul><li><Link to="/tutorials/nonlinear-nk">Nonlinear RANK</Link></li><li><Link to="/tutorials/one-asset">One-asset HANK</Link></li></ul></div>
          <div className="grp"><span className="flabel"><b>Other dimensions of heterogeneity</b></span><ul><li><Link to="/tutorials/two-beta">Two-beta HANK</Link></li><li><Link to="/tutorials/tank">TANK</Link></li><li><Link to="/tutorials/olg">OLG HANK</Link></li><li><Link to="/tutorials/labor-search">Labor-search HANK</Link></li></ul></div>
          <div className="grp"><span className="flabel"><b>Two-asset models</b></span><ul><li><Link to="/tutorials/two-asset-nk">Two-asset RANK</Link></li><li><Link to="/tutorials/two-asset">Two-asset HANK</Link></li></ul></div>
        </div>
        <p className="cap">The tutorials, in the four groups of the tutorials page.</p>
      </>
    ),
  },
]

const reducedMotion = () => typeof window !== 'undefined' && window.matchMedia('(prefers-reduced-motion: reduce)').matches

function useMedia(query: string) {
  const [on, setOn] = useState(() => typeof window !== 'undefined' && window.matchMedia(query).matches)
  useEffect(() => {
    const m = window.matchMedia(query), f = () => setOn(m.matches)
    m.addEventListener('change', f); f()
    return () => m.removeEventListener('change', f)
  }, [query])
  return on
}

/** The four items. While the section is in view, the selection moves on every
    10 s (the bar beside the selected heading fills over that time). Pointer
    over the items or focus inside them pauses; a click on any heading stops it
    for good. Not under reduced motion. Below 1121 px the list is one column,
    and each picture sits under its own item. */
function Items() {
  const [cur, setCur] = useState(0)
  const [auto, setAuto] = useState(false)
  const [stopped, setStopped] = useState(false)
  const [inView, setInView] = useState(false)
  const [held, setHeld] = useState(false)
  const narrow = useMedia('(max-width: 1120px)')
  const ref = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (reducedMotion() || !ref.current) return
    const io = new IntersectionObserver(([en]) => {
      setInView(en.isIntersecting)
      if (en.isIntersecting) setAuto(true)
    }, { threshold: 0.5 })
    io.observe(ref.current)
    return () => io.disconnect()
  }, [])

  const running = auto && !stopped
  const cls = ['feat', running && 'auto', running && !inView && 'paused', running && held && 'held'].filter(Boolean).join(' ')
  const panel = (k: number) => (
    <div key={k} className="feat-panel" id={`fp${k + 1}`} role="group" aria-labelledby={`ft${k + 1}`} hidden={k !== cur}>
      {ITEMS[k].panel}
    </div>
  )

  return (
    <div className={cls} id="feat" ref={ref}
      onAnimationEnd={e => { if (running && e.animationName === 'lp-feat-fill') setCur(c => (c + 1) % ITEMS.length) }}
      onMouseEnter={() => setHeld(true)} onMouseLeave={() => setHeld(false)}
      onFocus={() => setHeld(true)} onBlur={() => setHeld(false)}>
      <ol className="feat-list">
        {ITEMS.map((it, k) => {
          const on = k === cur
          return (
            <li key={k} className={`feat-item${on ? ' on' : ''}`}>
              <span className="bar" aria-hidden="true" />
              <h3>
                <button className="feat-tab" type="button" id={`ft${k + 1}`} aria-expanded={on} aria-controls={`fb${k + 1} fp${k + 1}`}
                  onClick={() => { setStopped(true); setCur(k) }}>
                  <span className="n">{k + 1}</span><span>{it.heading}</span>
                </button>
              </h3>
              <div className="feat-body" id={`fb${k + 1}`} hidden={!on}>
                <p>{it.body}</p>
                <p className="more">{it.more}</p>
              </div>
              {narrow && panel(k)}
            </li>
          )
        })}
      </ol>
      {!narrow && <div className="feat-panels">{ITEMS.map((_, k) => panel(k))}</div>}
    </div>
  )
}

// ---- Section 4: the citation -------------------------------------------------------

// The DOI and the year are placeholders until the repository is
// public and Zenodo gives the release its DOI (chunk 6); the title is still to
// be chosen. A CITATION.cff file in the repository carries the same entry.
const BIBTEX = `@software{helix,
  author  = {Ramaswamy, Vasudeva},
  title   = {Helix},
  version = {0.1.0},
  year    = {2026},
  doi     = {10.5281/zenodo.XXXXXXX},
  url     = {https://www.helixmacro.org}
}`

function Citation() {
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
    <div className="bibbox">
      <button className="copy" type="button" aria-label="Copy the BibTeX entry" onClick={copy}>{copied ? 'Copied' : 'Copy'}</button>
      <pre className="bib">{BIBTEX}</pre>
    </div>
  )
}

// ---- The page ------------------------------------------------------------------------

export default function LandingPage() {
  // Scroll snapping (proximity) on the landing page only.
  useEffect(() => {
    document.documentElement.classList.add('lp-snap')
    return () => document.documentElement.classList.remove('lp-snap')
  }, [])

  // A link to a band of this page (the old How to cite address is /#about)
  // lands on that band; the router alone leaves the page at the top.
  const { hash } = useLocation()
  useEffect(() => {
    if (hash) document.getElementById(decodeURIComponent(hash.slice(1)))?.scrollIntoView()
  }, [hash])

  const toItems = (e: MouseEvent) => {
    e.preventDefault()
    document.getElementById('can')?.scrollIntoView({ behavior: reducedMotion() ? 'auto' : 'smooth' })
  }

  return (
    <div className="lp">
      <div className="wrap">

        {/* 1. The headline, the subheader, three buttons, three figures */}
        <section className="first" aria-labelledby="h-first">
          <div className="msg">
            <h1 id="h-first"><span className="l">Build and solve</span> <span className="l">DSGE models.</span> <span className="l">Fast. Free. Online.</span></h1>
            <p className="sub">Helix is an open-source macroeconomic modeling platform designed to let you <em className="refrain">focus on the economics</em>.</p>
            <p className="sub sub2">From RANK and TANK to HANK and OLG, Helix provides the machinery for fast, accurate solutions using state-of-the-art computational methods.</p>
            <div className="ctas">
              <Link className="btn-dark" to={HANK_LINK}>Solve a HANK model now</Link>
              <span className="brk" aria-hidden="true" />
              <Link className="btn-line" to="/tutorials">Explore all examples</Link>
              <Link className="btn-line" to="/workspace">Open the workspace</Link>
            </div>
          </div>
          <a className="cue" href="#can" onClick={toItems}>
            See what you can do with Helix{' '}
            <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3 6l5 5 5-5" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" /></svg>
          </a>
          <HeroFigures />
        </section>

        {/* 2. What you can do with Helix */}
        <section className="band tint" id="can" aria-labelledby="h-can">
          <div className="band-head"><div><h2 id="h-can">What you can do with Helix</h2></div></div>
          <Items />
          <p className="after-slides"><Link to="/about">See planned and in-development features</Link></p>
        </section>

        {/* 3. Ways to run Helix */}
        <section className="band" id="ways" aria-labelledby="h-ways">
          <div className="band-head">
            <div>
              <h2 id="h-ways">Ways to run Helix</h2>
              <p>Helix has three interfaces: the workspace on this website, the same workspace on your own computer, and the Julia package. All three read the same model file, a YAML file that holds the whole model.</p>
            </div>
          </div>
          <div className="cols">
            <div>
              <h3>In the browser, on our servers</h3>
              <p>Build your model in the Helix workspace in the browser, solve it on our servers. Powerful solver, no installation. Some restrictions on model size, time usage, and custom code apply.</p>
              <p className="act"><Link className="btn-dark" to="/workspace">Open the workspace</Link></p>
            </div>
            <div>
              <h3>In the browser, on your computer</h3>
              <p>Build your model in the same Helix workspace in the browser, solve it on your own computer. No restrictions on model size, time usage, or custom code. Installation required.</p>
              <p className="act"><Link to="/ways-to-run#local">How to install Helix</Link></p>
            </div>
            <div>
              <h3>As a Julia package</h3>
              <p>Build and solve models calling Helix functions as Julia code. Enjoy the full flexibility and advantages of Helix and Julia. Installation required.</p>
              <p className="act"><Link to="/ways-to-run#package">Using Helix from Julia</Link></p>
            </div>
          </div>
          <div className="after"><p><Link to="/ways-to-run">See interface details and Helix install instructions</Link></p></div>
        </section>

        {/* 4. About Helix */}
        <section className="band tint" id="about" aria-labelledby="h-about">
          <div className="band-head">
            <div>
              <h2 id="h-about">About Helix</h2>
              <p>Helix is free and open source. If you use it in your work, please cite it.</p>
            </div>
          </div>
          <div className="cols">
            <div>
              <h3>About Helix’s creator</h3>
              <div className="author">
                <img src={authorPhoto} width={72} height={72} alt="Vasudeva Ramaswamy" />
                <div className="who">Vasudeva Ramaswamy<br /><a href="https://vasudeva-ram.github.io/">vasudeva-ram.github.io</a></div>
              </div>
              <p>I am a quantitative macroeconomist with research interests in macroeconomic policy, household inequality, and financial trading exchanges. I am presently an Assistant Professor at Centro de Investigación y Docencia Económicas (CIDE) in Mexico City. Prior to starting at CIDE, I was at the Institute for Macroeconomic and Policy Analysis in Washington D.C., where I led the implementation and code development of the institute’s core macroeconomic model.</p>
            </div>
            <div>
              <h3>License</h3>
              {/* The texts are chunk 6's (Docs/chunk6_note_for_chunk4.md, points 2 and 4). */}
              <p>© 2024–2026 Vasudeva Ramaswamy. Helix is free software under the GNU Affero General Public License, version 3.</p>
              <p>The tutorial models are under the MIT License, so that a model which starts from one of them can be used on any terms. The text of this website is under the Creative Commons Attribution-ShareAlike 4.0 licence. Your own model files, function files and results are not covered by the licence of Helix.</p>
            </div>
            <div>
              <h3>How to cite Helix</h3>
              <p>Please cite the software and the version you used, because results can be reproduced with that version.</p>
              <Citation />
              <p style={{ marginTop: 12 }}>An academic paper describing Helix is in preparation.</p>
            </div>
          </div>
          <div className="after">
            <Link to="/about-helix">About Helix</Link>
            <Link to="/about/work-with-us">How to contribute</Link>
          </div>
        </section>
      </div>
    </div>
  )
}
