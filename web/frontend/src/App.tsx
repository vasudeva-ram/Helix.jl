// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { lazy, Suspense, useLayoutEffect } from 'react'
import { BrowserRouter, Routes, Route, Navigate, useLocation, useNavigationType } from 'react-router-dom'
import TopBar from './components/site/TopBar'
import StubPage from './components/site/StubPage'
import LandingPage from './pages/LandingPage'
import TutorialsPage from './pages/TutorialsPage'
import BuildModelPage from './pages/BuildModelPage'
import ReferenceIndexPage from './pages/ReferenceIndexPage'
import AboutHelixPage from './pages/getstarted/AboutHelixPage'
import WaysToRunPage from './pages/getstarted/WaysToRunPage'
import TroubleshootingPage from './pages/getstarted/TroubleshootingPage'
import WhatHelixCanDoPage from './pages/about/WhatHelixCanDoPage'
import WorkWithUsPage from './pages/about/WorkWithUsPage'
import PrivacyPage from './pages/about/PrivacyPage'
import MonitorFixturePage from './pages/dev/MonitorFixturePage'
import { SECTIONS } from './site/ia'

// The tutorial reader carries the ten Markdown files and the Markdown
// renderer; it loads on the first tutorial opened, not with the site.
const TutorialPage = lazy(() => import('./pages/tutorials/TutorialPage'))
// The Reference pages written as Markdown load the same way, with the
// bibliography and the message registry.
const ReferenceDocPage = lazy(() => import('./pages/reference/ReferenceDocPage'))

// Routes follow the five-section IA (design notes §2.2). Old paths redirect
// so links in the wild — and the Build page's Section Guide anchors — keep
// working; hashes are preserved.

function Redirect({ to }: { to: string }) {
  const { hash } = useLocation()
  return <Navigate to={to + hash} replace />
}

/** A page opened by a link starts at its top. Without this the new page
    keeps the scroll position of the page the reader came from. A link to a
    place within a page (a hash) is left to that page, and Back and Forward
    return to where the reader was, as the browser does. */
function ScrollToTop() {
  const { pathname, hash } = useLocation()
  const how = useNavigationType()
  useLayoutEffect(() => {
    if (how === 'POP' || hash) return
    window.scrollTo(0, 0)
  }, [pathname]) // eslint-disable-line react-hooks/exhaustive-deps
  return null
}

/** Every Reference page written as Markdown. */
function docRoutes() {
  return SECTIONS.flatMap(s =>
    s.pages.filter(p => p.doc && !p.stub).map(p => (
      <Route
        key={p.path}
        path={p.path}
        element={<Suspense fallback={null}><ReferenceDocPage key={p.path} slug={p.path.split('/').pop()!} /></Suspense>}
      />
    )),
  )
}

/** Every rail page not yet written renders as a stub (21b). */
function stubRoutes() {
  return SECTIONS.flatMap(s =>
    s.pages.filter(p => p.stub).map(p => {
      const eyebrow = p.group ? `${s.label} · ${p.group}` : s.label
      return <Route key={p.path} path={p.path} element={<StubPage eyebrow={eyebrow} title={p.label} />} />
    }),
  )
}

export default function App() {
  return (
    <BrowserRouter>
      <ScrollToTop />
      <div className="min-h-screen flex flex-col">
        <TopBar />
        <main className="flex-1">
          <Routes>
            {/* Get started */}
            <Route path="/"                element={<LandingPage />} />
            <Route path="/about-helix"     element={<AboutHelixPage />} />
            <Route path="/ways-to-run"     element={<WaysToRunPage />} />
            <Route path="/troubleshooting" element={<TroubleshootingPage />} />

            {/* Tutorials */}
            <Route path="/tutorials"       element={<TutorialsPage />} />
            <Route path="/tutorials/:slug" element={<Suspense fallback={null}><TutorialPage /></Suspense>} />

            {/* About */}
            <Route path="/about"              element={<WhatHelixCanDoPage />} />
            <Route path="/about/work-with-us" element={<WorkWithUsPage />} />
            <Route path="/about/privacy"      element={<PrivacyPage />} />
            {/* How to cite was a repeat of the landing page's citation (Vasudeva 2026-12-03). */}
            <Route path="/about/how-to-cite"  element={<Navigate to="/#about" replace />} />

            {/* Workspace */}
            <Route path="/workspace" element={<BuildModelPage />} />
            {import.meta.env.DEV && <Route path="/dev/monitor" element={<MonitorFixturePage />} />}
            <Route path="/build"     element={<Redirect to="/workspace" />} />

            {/* Reference */}
            <Route path="/reference"            element={<ReferenceIndexPage />} />
            <Route path="/technical"            element={<Redirect to="/reference/the-method" />} />
            <Route path="/quickstart"           element={<Redirect to="/reference/yaml" />} />
            <Route path="/api"                  element={<Redirect to="/reference/julia-api" />} />
            <Route path="/reference/layouts"    element={<Redirect to="/reference/writing-a-model" />} />
            <Route path="/reference/agents-in-markets" element={<Redirect to="/reference/writing-a-model" />} />

            {docRoutes()}

            {/* Pages not yet written, on every rail */}
            {stubRoutes()}

            <Route path="*" element={<Navigate to="/" replace />} />
          </Routes>
        </main>
      </div>
    </BrowserRouter>
  )
}

