// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// ssCounts.ts — how many values a steady state pins, and how many guesses it
// provides, counted from the form's rows (named rows only).
//
// The count of guesses is deliberately not the count of unknowns Helix
// searches over: the search runs on the reduced model, usually two or three
// values, and the rest follow from the equations (Vasudeva, 2026-11-06).

import type { ModelFormState } from '../types/model'

export function ssCounts(f: ModelFormState, which: 'initial' | 'ending'): { pinned: number; guesses: number } {
  const spec = which === 'initial' ? f.ss_initial : f.ss_ending
  const pinned = new Set(spec.fixed.map(x => x.name.trim()).filter(Boolean)).size
  const guesses = new Set(spec.guesses.map(x => x.name.trim()).filter(Boolean)).size
  return { pinned, guesses }
}

/** "N pinned · M guesses provided". */
export function ssCountsText({ pinned, guesses }: { pinned: number; guesses: number }): string {
  return `${pinned} pinned · ${guesses} ${guesses === 1 ? 'guess' : 'guesses'} provided`
}

/** The line a steady state shows at rest. */
export function ssLine(f: ModelFormState, which: 'initial' | 'ending'): string {
  if (which === 'ending' && f.ss_same) return 'same as initial steady state'
  const spec = which === 'initial' ? f.ss_initial : f.ss_ending
  if (spec.mode === 'provided') {
    const use = spec.use.trim()
    return use === 'saved' ? 'saved steady state loaded' : use ? `loaded from ${use}` : 'no file chosen'
  }
  return ssCountsText(ssCounts(f, which))
}
