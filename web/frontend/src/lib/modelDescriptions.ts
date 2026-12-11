// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// modelDescriptions.ts — every named thing in the form, with its description,
// so that the Results figures can name states and policies the way the model
// does ("Household assets", "Consumption (OLG-3)"). The server's figure options
// carry names only (a heterogeneity dimension has no description in the
// package); the workspace takes this map from the form when Solve is clicked,
// so the Results describe the model that was solved, not later edits.

import type { ModelFormState } from '../types/model'

export function modelDescriptions(f: ModelFormState): Record<string, string> {
  const out: Record<string, string> = {}
  const put = (name: string | undefined, desc: string | undefined) => {
    const n = (name ?? '').trim()
    const d = (desc ?? '').trim()
    if (n && d && !(n in out)) out[n] = d
  }
  for (const a of f.agents) {
    // A state is written "a(-1)" in the file; the dimension is named "a".
    a.state_spec.forEach(s => put(s.state.replace(/\(\s*-\s*1\s*\)\s*$/, ''), s.description))
    a.policies.forEach(p => put(p.variable, p.description))
    a.definitions.forEach(d => put(d.defined_var, d.description))
    a.aggregates.forEach(g => put(g.aggregate_var, g.description))
  }
  f.variables.forEach(v => put(v.name, v.description))
  return out
}

/** A description without its equation tag: "Consumption (OLG-3)" → "Consumption". */
export function plainDescription(d: string): string {
  return d.replace(/\s*\([A-Za-z0-9]+-[A-Za-z0-9]+\)\s*$/, '').trim()
}

/** For the middle of a sentence: "Labor productivity" → "labor productivity";
    an acronym ("GDP", "TFP") keeps its case. */
export function lowerFirst(s: string): string {
  return s.length > 1 && s[1] === s[1].toUpperCase() && s[1] !== s[1].toLowerCase()
    ? s
    : s.charAt(0).toLowerCase() + s.slice(1)
}
