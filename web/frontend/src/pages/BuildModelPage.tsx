// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

import { useState, useCallback, useEffect, useId } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { parseYaml } from '../lib/yamlParser'
import { exampleYaml } from '../lib/exampleModels'
import Workspace, { type WorkspaceModel } from '../components/workspace/Workspace'
import { useServerMode } from '../hooks/useServerMode'
import { TUTORIALS } from './TutorialsPage'

/** The model file of every tutorial, in the order of the Tutorials page,
    for "Open a tutorial model": the model alone, without its tutorial. */
const TUTORIAL_MODELS = TUTORIALS
  .map(t => ({ label: t.title, path: t.source.replace(/\.md$/, '.yaml') }))
  .filter(m => exampleYaml(m.path) !== undefined)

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

function EntryScreen({
  onStart,
  onUpload,
}: {
  onStart: (name: string) => void
  onUpload: (content: string, filename: string, tutorial?: boolean) => void
}) {
  const inputId = useId()
  const tutorialTitleId = useId()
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

  return (
    <div className="px-5 rail:px-[76px] py-10 rail:py-[46px] max-w-[1180px]">
      <h1 className="wp-title mb-3">Build and solve models</h1>
      <p className="wp-standfirst mb-9 max-w-[74ch]">
        Build, edit, explore, and solve models in the browser.
        Helix does not store any models on our servers.
        To save a model, download it as a YAML file;
        to continue working on a saved model, upload the file below.
      </p>

      <div className="grid gap-5 rail:grid-cols-3 items-stretch">
        {/* Open a tutorial model: a tutorial's model alone, opened as if
            uploaded, with no tutorial text beside it; under it, the way to the
            tutorials themselves. This box replaces "Work through a tutorial"
            (Vasudeva, 2026-11-12). */}
        <div className="bg-paper border border-paper-rule rounded-wp-lg p-6 flex flex-col">
          <h2 id={tutorialTitleId} className="wp-h2 mb-2">Open a tutorial model</h2>
          <p className="text-[15.5px] leading-[1.65] text-ink-body mb-4">
            Explore standard models in the DSGE literature based on our tutorial collection.
          </p>
          <select aria-labelledby={tutorialTitleId} className="select" value=""
            onChange={e => {
              const path = e.target.value
              const text = exampleYaml(path)
              if (text !== undefined) onUpload(text, path.split('/').pop() ?? path, true)
            }}>
            <option value="" disabled>Choose a model</option>
            {TUTORIAL_MODELS.map(m => <option key={m.path} value={m.path}>{m.label}</option>)}
          </select>
          <p className="text-[15.5px] leading-[1.65] text-ink-body mt-6">
            Want both the economics and the Helix models side-by-side?
          </p>
          <Link to="/tutorials" className="wp-link text-[15px] mt-1 self-start">Visit the tutorials page →</Link>
        </div>

        {/* Open a model you have */}
        <div className="bg-paper border border-paper-rule rounded-wp-lg p-6 flex flex-col">
          <h2 className="wp-h2 mb-2">Open a saved model</h2>
          <p className="text-[15.5px] leading-[1.65] text-ink-body mb-4">
            Continue work on a previously saved Helix model by uploading the YAML file here.
          </p>
          {!pasting ? (
            <>
              <label
                htmlFor={inputId}
                onDragOver={e => { e.preventDefault(); setOver(true) }}
                onDragLeave={() => setOver(false)}
                onDrop={e => { e.preventDefault(); setOver(false); readFile(e.dataTransfer.files?.[0]) }}
                className={`block border border-dashed rounded-wp-lg px-4 py-6 text-center cursor-pointer transition-colors ${
                  over ? 'border-oxblood bg-oxblood-tint' : 'border-paper-rule bg-paper-2 hover:border-oxblood-border'
                }`}
              >
                <div className="text-[15.5px] text-ink">Drop a .yaml file here</div>
                <div className="font-plexmono text-[12px] text-oxblood mt-1">or choose one</div>
                <input id={inputId} type="file" accept=".yaml,.yml" className="sr-only" onChange={e => readFile(e.target.files?.[0])} />
              </label>
              <p className="text-[14.5px] text-ink-muted mt-3">
                You can also <button type="button" onClick={() => setPasting(true)} className="wp-link">paste YAML</button> directly.
              </p>
            </>
          ) : (
            <>
              <textarea
                className="input font-plexmono text-[13.5px] leading-[1.6] h-40 resize-y"
                placeholder="name: my_model&#10;agents:&#10;  - agent_name: Household …"
                value={pasted}
                onChange={e => setPasted(e.target.value)}
                autoFocus
              />
              <div className="flex gap-3 mt-3">
                <button className="btn-primary" disabled={!pasted.trim()} onClick={() => onUpload(pasted, 'pasted.yaml')}>Open it</button>
                <button className="btn-secondary" onClick={() => { setPasting(false); setPasted('') }}>Cancel</button>
              </div>
            </>
          )}
          <p className="text-[13.5px] text-paper-mute mt-auto pt-5 leading-[1.6]">
            Models that require a function file with custom code must be solved with Helix running locally on your computer.
          </p>
        </div>

        {/* Start from nothing */}
        <div className="bg-paper border border-paper-rule rounded-wp-lg p-6 flex flex-col">
          <h2 className="wp-h2 mb-2">Build a new model</h2>
          <p className="text-[15.5px] leading-[1.65] text-ink-body mb-4">
            Open an empty model, and use the intuitive form to guide you through the different model sections.
          </p>
          <label className="eyebrow mb-1.5">Name of the model</label>
          <input className="input mb-4" placeholder="my model" value={name} onChange={e => setName(e.target.value)} />
          <div className="mt-auto">
            <button className="btn-workspace" onClick={() => onStart(name.trim() || 'my_model')}>Start building</button>
          </div>
        </div>
      </div>

      {/* A model of one's own on our servers: its own solver, compiled at its first solve. */}
      {hosted && (
        <p className="text-[14.5px] leading-[1.65] text-ink-muted mt-6">
          On our servers, every solve runs on a fresh solver. All the tutorials are
          pre-compiled; user models are compiled during each solve,
          which adds about ten to twenty seconds to the total solve time.
        </p>
      )}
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
