// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// The Solve button. Until 2026-12-14 it carried a small arrow that opened a
// menu with "Check form for errors"; the check is now the button "Check
// model" beside it (Vasudeva 2026-12-14). Solve runs the same check first.
// The workspace shows it twice: in the header, and at the foot of the form.

export default function SolveButton({
  onSolve,
  solveDisabled,
  solveTitle,
  checking,
  label = 'Solve',
}: {
  onSolve: () => void
  solveDisabled: boolean
  solveTitle: string
  checking: boolean
  /** Names the button for assistive technology ("Solve, at the foot of the form"). */
  label?: string
}) {
  return (
    <div className="relative inline-flex ws-solve" role="group" aria-label={label}>
      <button
        type="button"
        onClick={onSolve}
        disabled={solveDisabled}
        title={solveTitle}
        className="inline-flex items-center font-spectral text-[15.5px] text-paper bg-oxblood rounded-wp px-[26px] py-[8px] hover:bg-oxblood-deep transition-colors disabled:bg-paper-disabled disabled:cursor-not-allowed"
      >
        {checking ? 'Checking…' : 'Solve'}
      </button>
    </div>
  )
}
