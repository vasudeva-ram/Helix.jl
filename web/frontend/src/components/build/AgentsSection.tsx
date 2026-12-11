// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// AgentsSection.tsx — the Agents section of the agents layout (form redesign
// 2026-11-14, §5.7): one tab per agent, in the model's order, and "+ Add
// agent" at the right end of the tab row. One agent is shown at a time (as
// only one could be open at a time before). Removing an agent asks first, in
// place; switching tabs cancels the question.

import { useEffect, useState } from 'react'
import type { HetBlock, ModelParam, Variable } from '../../types/model'
import { emptyHetBlock } from '../../types/model'
import HetBlockSection from './HetBlockSection'
import SectionTabs, { panelId, tabId } from './SectionTabs'
import InlineConfirm from './InlineConfirm'

export { agentLine, agentCounts } from './HetBlockSection'

interface Props {
  agents: HetBlock[]
  variables: Variable[]       // every symbol any agent, market or exogenous variable determines
  params: ModelParam[]
  functionFile: string
  onChange: (agents: HetBlock[]) => void
  /** The agent to show first (a click on its line in the closed section). */
  selectedId?: string | null
  onSelect?: (id: string) => void
}

const PREFIX = 'agents'

export default function AgentsSection({ agents, variables, params, functionFile, onChange, selectedId, onSelect }: Props) {
  const [ownId, setOwnId] = useState<string | null>(selectedId ?? agents[0]?.id ?? null)
  const [added, setAdded] = useState<string | null>(null)
  const [confirming, setConfirming] = useState(false)
  // The shown agent: the one chosen, or the first when it is gone.
  const shownId = agents.some(a => a.id === ownId) ? ownId : agents[0]?.id ?? null
  const shown = agents.find(a => a.id === shownId) ?? null

  useEffect(() => { if (selectedId) setOwnId(selectedId) }, [selectedId])

  const select = (id: string) => { setOwnId(id); setConfirming(false); onSelect?.(id) }
  const add = () => {
    const a: HetBlock = { ...emptyHetBlock(), agent_name: '' }
    onChange([...agents, a])
    setAdded(a.id ?? null)
    select(a.id ?? '')
  }
  const update = (id: string, b: HetBlock) => onChange(agents.map(x => x.id === id ? { ...b, id } : x))
  const remove = (id: string) => {
    const i = agents.findIndex(x => x.id === id)
    const rest = agents.filter(x => x.id !== id)
    onChange(rest)
    setConfirming(false)
    setOwnId(rest[Math.min(i, rest.length - 1)]?.id ?? null)
  }

  const name = shown?.agent_name || 'this agent'
  return (
    <div>
      <SectionTabs label="Agents" prefix={PREFIX} selected={shownId}
        items={agents.map(a => ({ id: a.id ?? '', label: a.agent_name || <span className="text-paper-mute">unnamed agent</span> }))}
        onSelect={select}
        extra={<button type="button" className="ws-stab-add" onClick={add}>+ Add agent</button>} />

      {!shown && <p className="font-ui text-[14.5px] text-ink-muted">No agents yet.</p>}

      {shown && (
        <div role="tabpanel" id={panelId(PREFIX)} aria-labelledby={tabId(PREFIX, shownId ?? '')}>
          <HetBlockSection
            key={shown.id}
            block={shown}
            variables={variables}
            params={params}
            functionFile={functionFile}
            autoFocusName={added === shown.id}
            onChange={b => update(shown.id ?? '', b)}
          />
          <div className="flex justify-end mt-[18px]">
            {confirming ? (
              <InlineConfirm
                message={`Remove ${name} and everything written for it?`}
                confirmLabel="Remove"
                onConfirm={() => remove(shown.id ?? '')}
                onCancel={() => setConfirming(false)} />
            ) : (
              <button type="button" className="ws-remove" onClick={() => setConfirming(true)}>
                Remove {name} from the model
              </button>
            )}
          </div>
        </div>
      )}
    </div>
  )
}
