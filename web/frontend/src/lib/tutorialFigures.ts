// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// tutorialFigures.ts — the figure at the head of each tutorial: the solved
// paths of the tutorial's model, and of the model it builds on, saved as
// numbers by web/tutorial_figures.jl and drawn by the page with the figure
// code of the Results tab (Vasudeva 2026-12-15). One file per tutorial, named
// by the tutorial's slug.

export interface TutorialFigurePanel {
  /** The variable, as the model file names it. */
  name: string
  /** A copy of a variable for one type of an agent without a grid: its base name and type label. */
  copy?: { base: string; label: string }
  description: string
  /** '%': percent deviation from the steady state; 'pp': percentage points. */
  unit: '%' | 'pp'
  values: number[]
  /** One path per compared model, in the order of `compare`; null where that model has no such variable. */
  compare: (number[] | null)[]
}

export interface TutorialFigureData {
  /** The model of the tutorial, as the key under the figure names it. */
  model: string
  /** The models drawn in grey behind it. */
  compare: string[]
  caption: string
  alt: string
  panels: TutorialFigurePanel[]
}

const FILES = import.meta.glob('../content/tutorial-figures/*.json', {
  import: 'default',
  eager: true,
}) as Record<string, TutorialFigureData>

const BY_SLUG: Record<string, TutorialFigureData> = Object.fromEntries(
  Object.entries(FILES).map(([key, data]) => [key.replace(/^.*\/([^/]+)\.json$/, '$1'), data]),
)

/** The figure of a tutorial, or undefined if this build has none for it. */
export function tutorialFigure(slug: string): TutorialFigureData | undefined {
  return Object.prototype.hasOwnProperty.call(BY_SLUG, slug) ? BY_SLUG[slug] : undefined
}
