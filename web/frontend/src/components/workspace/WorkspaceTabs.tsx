// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// The workspace tab bar (canvas 13a): Build · Monitor · Results.
// Design sheet 2026-09-20: 14px sans labels, the active tab in oxblood with
// a 2px underline and a 6px dot on Monitor while a solve is live or stopped. Monitor lights up while a solve runs; Results unlocks when a
// payload arrives. The workspace puts the Solve button at the right end
// (Vasudeva's redesign, 2026-11-02).

export type WorkspaceTab = 'build' | 'monitor' | 'results'

export default function WorkspaceTabs({
  active,
  onSelect,
  monitorEnabled,
  monitorLive,
  monitorFailed = false,
  resultsEnabled,
  right,
  bare = false,
}: {
  active: WorkspaceTab
  onSelect: (t: WorkspaceTab) => void
  monitorEnabled: boolean
  monitorLive: boolean
  monitorFailed?: boolean // 17c: a failed or user-stopped solve keeps a still dot on Monitor
  resultsEnabled: boolean
  right?: React.ReactNode  // at the right end of the bar
  /** Only the tabs: the workspace draws the row, its rule and the Solve
      button itself (form redesign 2026-11-14). */
  bare?: boolean
}) {
  const tabs: Array<{ id: WorkspaceTab; label: string; enabled: boolean }> = [
    { id: 'build',   label: 'Build',   enabled: true },
    { id: 'monitor', label: 'Monitor', enabled: monitorEnabled },
    { id: 'results', label: 'Results', enabled: resultsEnabled },
  ]

  return (
    <div className={bare ? 'flex items-end' : 'flex items-end border-b border-paper-rule mb-6'} role="tablist" aria-label="Workspace">
      {tabs.map(t => {
        const isActive = active === t.id
        const showDot = t.id === 'monitor' && (monitorLive || monitorFailed)
        return (
          <button
            key={t.id}
            role="tab"
            aria-selected={isActive}
            onClick={() => t.enabled && onSelect(t.id)}
            disabled={!t.enabled}
            className={`relative inline-flex items-center gap-[10px] px-[14px] sm:px-[32px] pb-[14px] pt-[6px] -mb-px font-ui text-[15px] border-b-2 transition-colors ${
              isActive
                ? 'text-oxblood border-oxblood'
                : t.enabled
                  ? 'text-ink-muted hover:text-ink border-transparent'
                  : 'text-paper-mute cursor-not-allowed border-transparent'
            }`}
          >
            {showDot && (
              <span className={`inline-block w-[6px] h-[6px] rounded-full ${isActive || monitorFailed ? 'bg-oxblood' : 'bg-oxblood'} ${monitorLive ? 'animate-pulse' : ''}`} />
            )}
            {t.label}
          </button>
        )
      })}
      {right && <div className="ml-auto self-center mb-[8px] pl-3 sm:pl-4 flex items-center gap-3">{right}</div>}
    </div>
  )
}
