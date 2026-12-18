// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useState, useCallback, useEffect, useId } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { parseYaml } from '../lib/yamlParser'
import { exampleYaml } from '../lib/exampleModels'
import Workspace, { type WorkspaceModel } from '../components/workspace/Workspace'
import { useServerMode } from '../hooks/useServerMode'
import { TUTORIALS, SECTIONS as TUTORIAL_SECTIONS } from './TutorialsPage'
import './site.css'

/** The model file of every tutorial, in the groups and the order of the Tutorials page,
    for "Open a tutorial model": the model alone, without its tutorial. */
const TUTORIAL_GROUPS = TUTORIAL_SECTIONS.map(g => ({
  name: g.name,
  models: g.slugs
    .map(slug => TUTORIALS.find(t => t.slug === slug)!)
    .map(t => ({
      label: t.title, het: t.het,
      number: String(TUTORIALS.indexOf(t) + 1).padStart(2, '0'),
      // The version calibrated with STEADY() where the tutorial has one,
      // not the one with every parameter written out (Vasudeva 2026-12-14).
      path: [t.source.replace(/\.md$/, '-Calibration.yaml'), t.source.replace(/\.md$/, '.yaml')].find(p => exampleYaml(p) !== undefined) ?? '',
    }))
    .filter(m => exampleYaml(m.path) !== undefined),
})).filter(g => g.models.length > 0)

// The Workspace page (design notes §4, canvas 17a/17b/17c, 13a).
//
// 17a — the entry screen: three ways in (a tutorial's model · a model you
//       have · start from nothing).
// 17b — the build screen, which is the Workspace component; a tutorial's
//       right pane carries the same component.

/** Read a model file into the form (YAML only; .mod files are not offered
    for now, Vasudeva 2026-11-07). Returns null (after telling the user) when
    the file cannot be read. */
export async function readModelFile(content: string, filename: string, _sessionId: string, tutorial = false): Promise<WorkspaceModel | null> {
  if (!/\.ya?ml$/i.test(filename)) {
    alert('Helix reads model files in YAML (.yaml or .yml).')
    return null
  }
  try {
    return { form: parseYaml(content), yaml: content, uploaded: true, tutorial }
  } catch (e) {
    alert(`The YAML could not be read: ${(e as Error).message}`)
    return null
  }
}

// ── 17a — the entry screen ────────────────────────────────────────────────────
//
// The look round of 2026-12-14 (Helix-design/out/workspace-start.html,
// PORTING.md section 4, row "Workspace, first screen"; text in REVIEW.md §70):
// the title "Workspace", three columns under one rule (the shape of Ways to
// run Helix), the tutorials as a grouped list in place of the drop-down, an
// oxblood "Start building", and the note on compilation at the foot. The
// facts are those of the page before. Styles: pages/site.css (.wss).

function EntryScreen({
  onStart,
  onUpload,
}: {
  onStart: (name: string) => void
  onUpload: (content: string, filename: string, tutorial?: boolean) => void
}) {
  const inputId = useId()
  const nameId = useId()
  const hosted = useServerMode() === 'hosted'
  const [name, setName] = useState('')
  const [pasting, setPasting] = useState(false)
  const [pasted, setPasted] = useState('')
  const [over, setOver] = useState(false)

  const readFile = (file: File | undefined) => {
    if (!file) return
    const reader = new FileReader()
    reader.onload = ev => onUpload(ev.target?.result as string, file.name)
    reader.readAsText(file)
  }
  const openTutorial = (path: string) => {
    const text = exampleYaml(path)
    if (text !== undefined) onUpload(text, path.split('/').pop() ?? path, true)
  }

  return (
    <div className="sp wss">
      <div className="wrap">
        <div className="wss-top">
          <img src="/logo/helix-mark.svg" width={48} height={48} alt="" className="wss-mark" />
          <h1>Workspace</h1>
          <p className="standfirst">
            Models are built, explored, and solved here, in the browser. A model can start from a tutorial,
            from a model file saved earlier, or from an empty form.
          </p>
        </div>

        <div className="ways">
          {/* A tutorial's model alone, opened as if uploaded, with no tutorial
              text beside it (Vasudeva, 2026-11-12). */}
          <section className="way" aria-labelledby="wss-tut">
            <h2 id="wss-tut">Open a tutorial</h2>
            <p>The models of the tutorial collection, from the DSGE literature, open here ready to be explored and solved.</p>
            <div className="tlist">
              {TUTORIAL_GROUPS.map(g => (
                <div key={g.name} role="group" aria-label={g.name}>
                  <p className="grp">{g.name}</p>
                  <ul>
                    {g.models.map(m => (
                      <li key={m.path}>
                        <button type="button" onClick={() => openTutorial(m.path)}>
                          <span className="n" aria-hidden="true">{m.number}</span>
                          <span className="nm">{m.label}</span>
                          <span className="k">{m.het ? 'heterogeneous' : 'representative'}</span>
                        </button>
                      </li>
                    ))}
                  </ul>
                </div>
              ))}
            </div>
            <p className="small">To read the economics of a model beside it, each model can also be opened from its tutorial. <Link to="/tutorials">Tutorials</Link></p>
          </section>

          <div className="way-r">
          <section className="way" aria-labelledby="wss-saved">
            <h2 id="wss-saved">Open a saved model</h2>
            <p>Helix does not store models. A model is saved by downloading it as a YAML file, and work on it continues by opening that file here.</p>
            {!pasting ? (
              <>
                <label
                  htmlFor={inputId}
                  onDragOver={e => { e.preventDefault(); setOver(true) }}
                  onDragLeave={() => setOver(false)}
                  onDrop={e => { e.preventDefault(); setOver(false); readFile(e.dataTransfer.files?.[0]) }}
                  className={`drop${over ? ' over' : ''}`}
                >
                  <span className="file">model.yaml</span>
                  <span className="say">Drop a .yaml file here, or <span className="pick">choose one</span></span>
                  <input id={inputId} type="file" accept=".yaml,.yml" className="sr-only" onChange={e => readFile(e.target.files?.[0])} />
                </label>
                <p className="small">YAML can also be <button type="button" className="lnk" onClick={() => setPasting(true)}>pasted directly</button>.</p>
              </>
            ) : (
              <>
                <textarea
                  className="paste"
                  aria-label="The YAML of the model"
                  placeholder="name: my_model&#10;agents:&#10;  - agent_name: Household …"
                  value={pasted}
                  onChange={e => setPasted(e.target.value)}
                  autoFocus
                />
                <div className="paste-acts">
                  <button type="button" className="btn btn-primary" disabled={!pasted.trim()} onClick={() => onUpload(pasted, 'pasted.yaml')}>Open it</button>
                  <button type="button" className="btn btn-line" onClick={() => { setPasting(false); setPasted('') }}>Cancel</button>
                </div>
              </>
            )}
            <p className="small">Models that need a function file with custom code are solved with Helix running on your own computer. <Link to="/ways-to-run">Ways to run Helix</Link></p>
          </section>

          <section className="way" aria-labelledby="wss-new">
            <h2 id="wss-new">Build a new model</h2>
            <p>An empty model opens in the form, which leads through the sections of a model one at a time.</p>
            <label className="lbl" htmlFor={nameId}>Name of the model</label>
            <input id={nameId} className="nm-field" placeholder="My model" value={name}
              onChange={e => setName(e.target.value)}
              onKeyDown={e => { if (e.key === 'Enter') onStart(name.trim() || 'Model Name') }} />
            <p className="start"><button type="button" className="btn btn-primary" onClick={() => onStart(name.trim() || 'Model Name')}>Start building</button></p>
            <p className="small">The page <Link to="/reference/writing-a-model">Writing a model in Helix</Link> provides a good introduction.</p>
          </section>
          </div>
        </div>

        <div className="wss-foot">
          {/* A model of one's own on the servers: its own solver, compiled at its first solve. */}
          {hosted && (
            <div>
              <h3>Compilation</h3>
              <p>On Helix servers every solve runs on a fresh solver. The tutorial models are compiled in advance; any other model is compiled during its solve, which adds about ten to twenty seconds to the total solve time.</p>
            </div>
          )}
          <div>
            <h3>The model file</h3>
            <p>The <Link to="/reference/yaml">YAML reference</Link> lists every key of the model file and the values it accepts.</p>
          </div>
        </div>
      </div>
    </div>
  )
}

export default function BuildModelPage() {
  const [model, setModel] = useState<WorkspaceModel | null>(null)
  // Bumped on every new model, so the workspace starts fresh for each.
  const [generation, setGeneration] = useState(0)
  const [sessionId] = useState(() => crypto.randomUUID())

  const open = useCallback((m: WorkspaceModel) => {
    setModel(m)
    setGeneration(g => g + 1)
  }, [])

  const handleUpload = useCallback(async (content: string, filename: string, tutorial = false) => {
    const m = await readModelFile(content, filename, sessionId, tutorial)
    if (m) open(m)
  }, [sessionId, open])

  // A link from a tutorial arrives as ?open=<path under tutorials/>: the
  // bundled file opens as if uploaded, on Build, and the parameter is dropped
  // from the address. An unknown path falls through to the entry screen.
  const [searchParams, setSearchParams] = useSearchParams()
  const openPath = searchParams.get('open')
  useEffect(() => {
    if (openPath === null) return
    const content = exampleYaml(openPath)
    if (content !== undefined) handleUpload(content, openPath.split('/').pop() ?? openPath, true)
    setSearchParams(p => { const q = new URLSearchParams(p); q.delete('open'); return q }, { replace: true })
  }, [openPath, handleUpload, setSearchParams])

  // A new model opens on Agents: the name is at the top.
  const startFromNothing = (name: string) =>
    open({ form: { model_name: name }, yaml: '', uploaded: false, openSection: 'agents' })

  if (!model) {
    return <EntryScreen onStart={startFromNothing} onUpload={handleUpload} />
  }
  return <Workspace key={generation} model={model} sessionId={sessionId} onStartOver={() => setModel(null)} />
}
