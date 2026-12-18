// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// SteadyStateSection.tsx — the Steady state section (form redesign
// 2026-11-14, §5.11): two tabs, "Initial steady state" and "Ending steady
// state" (Vasudeva: "like the agents — organized by tabs").
//
// Each steady state is ONE of two things, never both:
//   • search   — Helix finds the point from fixed values and guesses
//                (YAML `fixed:` and `guesses:`);
//   • provided — a saved point is loaded (`use:`), verified against every
//                model equation and accepted, or the solve stops. It comes
//                from Helix's own saved steady states (`use: saved`, chosen
//                by the model's variables and calibrated parameters), or,
//                when Helix runs on the user's machine, from a `.helixss` file
//                the user chooses (`use: <file name>`; the file is sent to the
//                server, POST /api/store). Docs/site_modes_and_saved_results.md §2.4.
// While a point is loaded, the fixed and guess rows are kept (not emitted), so
// switching back to search restores them (types/model.ts SSSpec). The Ending
// tab first asks whether the ending steady state is the initial one (a
// temporary shock) or a different one (a permanent shock).

import { useEffect, useRef, useState } from 'react'
import type { SSSpec, SSUseWhich } from '../../types/model'
import type { ServerCapabilities } from '../../hooks/useServerMode'
import { sendStore } from '../../lib/store'
import { SymbolInput, Code, Select, Switch, CellExpr, useActiveRow, doneKeys } from './kit'
import FormTable, { RestRow, OpenRow, C1, C2, C3 } from './FormTable'
import SectionTabs, { panelId, tabId } from './SectionTabs'

type Which = 'initial' | 'ending'

interface Props {
  ssInitial: SSSpec
  ssEnding: SSSpec
  ssSame: boolean
  onInitialChange: (ss: SSSpec) => void
  onEndingChange: (ss: SSSpec) => void
  onSameChange: (same: boolean) => void
  // What the server allows (/api/health); null until known. Without
  // `load_own_steady_states`, only Helix's saved steady states.
  capabilities: ServerCapabilities | null
  sessionId: string
  /** The names "+ Add guess" offers for each steady state: the model's
      variables and STEADY() parameters (the ones fixed or guessed already are
      left out here). */
  candidates: string[]
  /** The model came from a tutorial's file (it may have a saved steady state). */
  tutorial: boolean
  /** The names of the exogenous variables. No equation determines one, so each
      has a row under "Fixed" in every steady state that is searched
      (HX-PARSE-EXOG-NOVALUE; Vasudeva, 2026-12-02). */
  exogenous: string[]
  /** The tab to show (set when a link opens the section). */
  tab?: Which
  onTab?: (t: Which) => void
}

// The `use:` keyword for Helix's own collection (src/Results.jl SAVED_USE).
const SAVED = 'saved'

function uid() { return crypto.randomUUID() }

const UNBOUNDED = /^\s*[([]\s*-Inf\s*,\s*Inf\s*[)\]]\s*$/

// ── Loading a saved point (`use:`) ────────────────────────────────────────────

type Source = 'saved' | 'file'

function LoadPanel({ which, spec, capabilities, sessionId, onChange }: {
  which: Which; spec: SSSpec; capabilities: ServerCapabilities | null
  sessionId: string; onChange: (ss: SSSpec) => void
}) {
  const source: Source = spec.use.trim() === SAVED ? 'saved' : 'file'
  // A file goes to the server that solves the model: ours do not take one.
  const fileAllowed = capabilities?.load_own_steady_states ?? true
  const sources: { value: Source; label: string }[] = [
    { value: 'saved', label: 'Automatic' },
    ...(fileAllowed || source === 'file' ? [{ value: 'file' as Source, label: 'Choose' }] : []),
  ]
  const setSource = (v: Source) =>
    onChange(v === 'saved' ? { ...spec, use: SAVED, use_which: '' } : { ...spec, use: '', use_which: '' })
  const picker = useRef<HTMLInputElement>(null)
  const [sending, setSending] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const choose = async (file: File | undefined) => {
    if (!file) return
    setError(null)
    setSending(true)
    try {
      const name = await sendStore(file, sessionId)
      onChange({ ...spec, use: name })
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
    } finally {
      setSending(false)
      if (picker.current) picker.current.value = ''   // the same file can be chosen again
    }
  }

  // Where only Helix's saved steady states can be loaded (our servers), the
  // radio option says it all; the one-option switch is not shown (§5.11).
  const sourceRow = sources.length > 1 && (
    <div className="flex flex-wrap items-center gap-[12px] mb-[10px]">
      <span className="font-ui text-[14.5px] text-ink-muted">Load steady state:</span>
      <Switch value={source} options={sources} onChange={setSource} />
    </div>
  )

  if (source === 'saved') {
    return (
      <div className="ml-[22px] mt-[6px]">
        {sourceRow}
        <p className="ws-note !mt-0">
          Steady state files for supported models, such as tutorials, can be loaded automatically by Helix. If the model equations, object names, or parameter values have changed, so
          that the saved point no longer solves it, the solve stops, and Helix will list the
          parameters that don't match.
        </p>
      </div>
    )
  }

  // A .helixss file holds both steady states. With no selector, `use:` takes
  // the one of the same name as this panel, so that one is shown for '' and
  // choosing it writes no selector (the YAML stays as it was).
  const options: { value: Exclude<SSUseWhich, ''>; label: string }[] = [
    { value: 'initial', label: 'Initial steady state' },
    { value: 'ending',  label: 'Ending steady state' },
  ]
  const shown = spec.use_which || which
  const missing = spec.use.trim() === ''
  return (
    <div className="ml-[22px] mt-[6px]">
      {sourceRow}
      {fileAllowed && (
        <p className="ws-note !mt-0 mb-[10px]">
          A <Code>.helixss</Code> file holds both steady states of a solved model: the initial one,
          and the ending one. Choose a file, and then select which of its two steady states to use.{' '}
          <Code>.helixss</Code> files are written
          by <Code>save_steady_state</Code> function in the Helix package, or downloaded from the Results section of an earlier solve.
        </p>
      )}
      <div className="grid grid-cols-[minmax(0,1fr)_minmax(0,280px)] gap-[12px] items-end max-w-[720px]">
        <div>
          <span className="ws-lbl">Saved steady state</span>
          <span className="flex flex-wrap items-center gap-[12px] min-w-0">
            <span className="font-plexmono text-[14px] text-ink truncate">
              {missing ? <span className="text-paper-mute font-ui">no file chosen</span> : spec.use}
            </span>
            <input ref={picker} type="file" accept=".helixss" className="hidden" aria-label="Saved steady state file"
              onChange={e => choose(e.target.files?.[0])} />
            <button type="button" className="link-ox" disabled={!fileAllowed || sending}
              onClick={() => picker.current?.click()}>
              {sending ? 'Sending…' : missing ? 'Choose a file…' : 'Choose another…'}
            </button>
          </span>
        </div>
        <label>
          <span className="ws-lbl">Select</span>
          <Select value={shown} options={options} ariaLabel="Which steady state of the file"
            onChange={v => onChange({ ...spec, use_which: v === which ? '' : v })} />
        </label>
      </div>
      {(error || !fileAllowed || !missing) && (
        <p className={`ws-note ${!fileAllowed || error ? '!text-status-looktext' : ''}`}>
          {error
            ? error
            : !fileAllowed
            ? 'A saved file is read by the computer that solves the model, so it cannot be used on Helix servers. To load one, run Helix on your own computer.'
            : 'Every variable and every calibrated parameter is taken from the saved steady state, and the point is checked against every equation of the model. If the check fails, the solve stops.'}
        </p>
      )}
    </div>
  )
}

// ── "+ Add guess": a picker of the names that have no value yet ──────────────

function GuessPicker({ names, onPick, onOther }: {
  names: string[]
  onPick: (name: string) => void
  onOther: () => void
}) {
  const [open, setOpen] = useState(false)
  const wrap = useRef<HTMLSpanElement>(null)
  const menu = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (!open) return
    menu.current?.querySelector('button')?.focus()
    const onDown = (e: MouseEvent) => { if (!wrap.current?.contains(e.target as Node)) setOpen(false) }
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setOpen(false) }
    document.addEventListener('mousedown', onDown)
    document.addEventListener('keydown', onKey)
    return () => { document.removeEventListener('mousedown', onDown); document.removeEventListener('keydown', onKey) }
  }, [open])
  return (
    <span ref={wrap} className="ft-add">
      <button type="button" className="link-ox" aria-haspopup="menu" aria-expanded={open}
        onClick={() => names.length ? setOpen(o => !o) : onOther()}>
        + Add a guess
      </button>
      {open && (
        <div ref={menu} role="menu" className="ws-menu ws-picker left-0 top-[calc(100%+6px)] w-[300px]">
          <p className="font-ui text-[12.5px] leading-[1.45] text-ink-muted px-[10px] pt-[6px] pb-[4px]">
            Variables and STEADY() parameters that are not fixed and have no guess yet
          </p>
          <div className="flex flex-wrap gap-[6px] px-[8px] pt-[4px] pb-[8px]">
            {names.map(n => (
              <button key={n} type="button" role="menuitem" aria-label={n} onClick={() => { setOpen(false); onPick(n) }}
                className="font-user text-[15px] text-ink bg-paper border border-paper-rule rounded-wp px-[10px] py-[3px] hover:bg-paper-2 focus-visible:bg-paper-2">
                <CellExpr expr={n} />
              </button>
            ))}
            <button type="button" role="menuitem" onClick={() => { setOpen(false); onOther() }}
              className="font-ui text-[14px] text-ink-muted bg-paper border border-paper-rule rounded-wp px-[10px] py-[3px] hover:bg-paper-2 hover:text-ink">
              Other…
            </button>
          </div>
        </div>
      )}
    </span>
  )
}

// ── One steady state: how it is obtained, then its two tables ────────────────

function SSPanel({ which, spec, capabilities, sessionId, onChange, candidates, tutorial, exogenous }: {
  which: Which
  exogenous: string[]
  spec: SSSpec
  capabilities: ServerCapabilities | null
  sessionId: string
  onChange: (ss: SSSpec) => void
  candidates: string[]
  tutorial: boolean
}) {
  const fixedRows = useActiveRow()
  const guessRows = useActiveRow()
  // A guess added from the picker has its name; the cursor starts in its value.
  const [picked, setPicked] = useState<string | null>(null)
  const provided = spec.mode === 'provided'

  const setFixed   = (fixed: SSSpec['fixed'])     => onChange({ ...spec, fixed })
  const setGuesses = (guesses: SSSpec['guesses']) => onChange({ ...spec, guesses })

  const addFixed = () => { const f = { id: uid(), name: '', value: '' }; setFixed([...spec.fixed, f]); fixedRows.setActiveId(f.id) }
  const addGuess = (name = '') => {
    const g = { id: uid(), name, value: '', bounds: '(0.0, Inf)' }
    setGuesses([...spec.guesses, g]); guessRows.setActiveId(g.id); setPicked(name ? g.id : null)
  }

  // Loading starts from Helix's saved steady states, available everywhere.
  const setMode = (mode: SSSpec['mode']) =>
    onChange(mode === 'provided' && !spec.use.trim() ? { ...spec, mode, use: SAVED, use_which: '' } : { ...spec, mode })

  // An exogenous variable without a fixed value yet has its row all the same.
  // The row joins `spec.fixed` when a value is typed, with the id it has here.
  const exogSet = new Set(exogenous.map(n => n.trim()).filter(Boolean))
  const fixedNames = new Set(spec.fixed.map(f => f.name.trim()))
  const shownFixed = [...spec.fixed,
    ...[...exogSet].filter(n => !fixedNames.has(n)).map(n => ({ id: `exog:${n}`, name: n, value: '' }))]
  const setFixedRow = (id: string, patch: Partial<SSSpec['fixed'][number]>) =>
    setFixed(shownFixed.map(x => x.id === id ? { ...x, ...patch } : x)
      .filter(x => spec.fixed.some(f => f.id === x.id) || x.id === id))

  const taken = new Set([...spec.fixed, ...spec.guesses].map(x => x.name.trim()).filter(Boolean))
  const offered = candidates.filter(n => !taken.has(n))
  const radio = `ss-how-${which}`

  return (
    <div>
      <div className="ws-choice" role="radiogroup" aria-label="How the steady state is obtained">
        <label className="ws-radio">
          <input type="radio" name={radio} checked={!provided} onChange={() => setMode('search')} />
          Find it from the fixed values and guesses below
        </label>
        <label className="ws-radio">
          <input type="radio" name={radio} checked={provided} onChange={() => setMode('provided')} />
          {tutorial ? 'Load the saved steady state of this tutorial model' : 'Load a saved steady state'}
        </label>
      </div>

      {provided ? (
        <LoadPanel which={which} spec={spec} capabilities={capabilities} sessionId={sessionId} onChange={onChange} />
      ) : (
        <>
          <FormTable label={`Fixed values of the ${which} steady state`} first headings={['Fixed', 'Value', '']}
            cols="112px 190px minmax(0,1fr)" colsNarrow="104px minmax(0,1fr)" help="fixed"
            addLabel="fixed value" onAdd={addFixed} onBlur={fixedRows.onBlur}
            isEmpty={shownFixed.length === 0} empty="No fixed values yet.">
            {shownFixed.map(f => {
              const name = f.name || 'unnamed'
              // The row of an exogenous variable stays: its name is the
              // variable's, and it cannot be deleted.
              const exog = exogSet.has(f.name.trim())
              // A row the form made for the variable has its name as text. A row
              // that was typed, or read from a file, keeps its name field.
              const locked = f.id.startsWith('exog:')
              const remove = exog ? undefined : () => setFixed(spec.fixed.filter(x => x.id !== f.id))
              const exogNote = <span className={`ws-entry-note ${f.value.trim() ? '' : 'req'}`}>exogenous variable{f.value.trim() ? '' : ' · required'}</span>
              if (f.id === fixedRows.activeId) {
                const keys = doneKeys(() => fixedRows.setActiveId(null))
                return (
                  <OpenRow key={f.id} onRemove={remove} removeLabel={`Delete fixed value ${name}`}>
                    <div className={locked ? `${C1} ft-sym` : C1}>
                      {locked
                        ? <CellExpr expr={f.name} empty="unnamed" />
                        : <SymbolInput value={f.name} onChange={n => setFixedRow(f.id, { name: n })}
                            autoFocus onKeyDown={keys} placeholder="Z" ariaLabel="Fixed" />}
                    </div>
                    <div className={C2}>
                      <SymbolInput value={f.value} onChange={value => setFixedRow(f.id, { value })}
                        autoFocus={locked} onKeyDown={keys} placeholder="1.0" ariaLabel="Value" />
                    </div>
                    <div className={C3}>
                      <p className="ws-note !mt-[8px]">
                        {exog
                          ? 'No equation determines an exogenous variable, so its value in the steady state is given here: a number, or a parameter name.'
                          : 'A value the steady state is held at: a number, or a parameter name.'}
                      </p>
                    </div>
                  </OpenRow>
                )
              }
              return (
                <RestRow key={f.id} label={`Edit fixed value ${name}`} onOpen={() => fixedRows.setActiveId(f.id)}
                  onRemove={remove} removeLabel={`Delete fixed value ${name}`}>
                  <div className={`${C1} ft-sym`}><CellExpr expr={f.name} empty="unnamed" /></div>
                  <div className={`${C2} ft-ex`}><CellExpr expr={f.value} empty="" /></div>
                  <div className={C3}>{exog ? exogNote : null}</div>
                </RestRow>
              )
            })}
          </FormTable>

          <FormTable label={`Guesses for the ${which} steady state`} headings={['Guess for', 'Guess', 'Bounds']}
            cols="112px 190px minmax(0,1fr)" colsNarrow="104px 72px minmax(0,1fr)" narrow="keep" help="guess"
            addSlot={<GuessPicker names={offered} onPick={n => addGuess(n)} onOther={() => addGuess()} />}
            onBlur={guessRows.onBlur} isEmpty={spec.guesses.length === 0} empty="No guesses yet.">
            {spec.guesses.map(g => {
              const name = g.name || 'unnamed'
              const unbounded = UNBOUNDED.test(g.bounds)
              const remove = () => setGuesses(spec.guesses.filter(x => x.id !== g.id))
              if (g.id === guessRows.activeId) {
                const keys = doneKeys(() => guessRows.setActiveId(null))
                const setG = (patch: Partial<typeof g>) => setGuesses(spec.guesses.map(x => x.id === g.id ? { ...x, ...patch } : x))
                return (
                  <OpenRow key={g.id} onRemove={remove} removeLabel={`Delete guess for ${name}`}>
                    <div className={C1}>
                      <SymbolInput value={g.name} onChange={n => setG({ name: n })} autoFocus={picked !== g.id} onKeyDown={keys}
                        placeholder="Y" ariaLabel="Guess for" />
                    </div>
                    <div className={C2}>
                      <SymbolInput value={g.value} onChange={value => setG({ value })} autoFocus={picked === g.id} onKeyDown={keys}
                        placeholder="1.0" ariaLabel="Guess" />
                    </div>
                    <div className={C3}>
                      <SymbolInput value={g.bounds} onChange={bounds => setG({ bounds })} onKeyDown={keys} placeholder="(0.0, Inf)"
                        ariaLabel="Bounds" className={unbounded ? 'border-status-lookrule' : ''} />
                      <p className={`ws-note ${unbounded ? '!text-status-looktext' : ''}`}>
                        {unbounded
                          ? 'No bounds are set. Narrower bounds help the search.'
                          : 'Bounds are written (lb, ub) for an open interval and [lb, ub] for a closed one.'}
                      </p>
                    </div>
                  </OpenRow>
                )
              }
              return (
                <RestRow key={g.id} label={`Edit guess for ${name}`} onOpen={() => { setPicked(null); guessRows.setActiveId(g.id) }}
                  onRemove={remove} removeLabel={`Delete guess for ${name}`}>
                  <div className={`${C1} ft-sym`}><CellExpr expr={g.name} empty="unnamed" /></div>
                  <div className={`${C2} ft-ex`}><CellExpr expr={g.value} empty="" /></div>
                  <div className={`${C3} ft-ex`}>
                    {unbounded
                      ? <span className="font-plexmono text-[14px] text-status-looktext">{g.bounds}</span>
                      : <CellExpr expr={g.bounds} empty="" />}
                  </div>
                </RestRow>
              )
            })}
          </FormTable>
        </>
      )}
    </div>
  )
}

// ── Main section ──────────────────────────────────────────────────────────────

const PREFIX = 'ss'

export default function SteadyStateSection({
  ssInitial, ssEnding, ssSame, onInitialChange, onEndingChange, onSameChange, capabilities, sessionId,
  candidates, tutorial, exogenous, tab: givenTab, onTab,
}: Props) {
  const [ownTab, setOwnTab] = useState<Which>(givenTab ?? 'initial')
  useEffect(() => { if (givenTab) setOwnTab(givenTab) }, [givenTab])
  const tab = ownTab
  const select = (t: string) => { setOwnTab(t as Which); onTab?.(t as Which) }
  return (
    <div>
      <SectionTabs label="Steady states" prefix={PREFIX} prose selected={tab} onSelect={select}
        items={[{ id: 'initial', label: 'Initial steady state' }, { id: 'ending', label: 'Ending steady state' }]} />
      <div role="tabpanel" id={panelId(PREFIX)} aria-labelledby={tabId(PREFIX, tab)}>
        {tab === 'initial' ? (
          <SSPanel key="initial" which="initial" spec={ssInitial} capabilities={capabilities} sessionId={sessionId}
            onChange={onInitialChange} candidates={candidates} tutorial={tutorial} exogenous={exogenous} />
        ) : (
          <>
            <div className="ws-choice" role="radiogroup" aria-label="The ending steady state">
              <p className="ws-choice-title">The ending steady state is</p>
              <label className="ws-radio">
                <input type="radio" name="ss-ending-same" checked={ssSame} onChange={() => onSameChange(true)} />
                <span>the same as the initial one <span className="sub">— the shock is temporary</span></span>
              </label>
              <label className="ws-radio">
                <input type="radio" name="ss-ending-same" checked={!ssSame} onChange={() => onSameChange(false)} />
                <span>different from the initial one <span className="sub">— the shock is permanent</span></span>
              </label>
            </div>
            {!ssSame && (
              <div className="mt-[18px]">
                <SSPanel key="ending" which="ending" spec={ssEnding} capabilities={capabilities} sessionId={sessionId}
                  onChange={onEndingChange} candidates={candidates} tutorial={tutorial} exogenous={exogenous} />
              </div>
            )}
          </>
        )}
      </div>
    </div>
  )
}
