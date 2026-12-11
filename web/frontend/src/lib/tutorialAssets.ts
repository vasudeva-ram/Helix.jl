// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// tutorialAssets.ts — the figures of the tutorials, kept next to their
// Markdown files (tutorials/<tutorial>/figures/) and bundled at build time.
// A picture is served by its address; an SVG drawing is kept as text, so the
// reader can set it into the page (tutorialMarkdown.ts, "Figures").

const PICTURES = import.meta.glob('../../../../tutorials/*/figures/*.{png,jpg,webp}', {
  query: '?url',
  import: 'default',
  eager: true,
}) as Record<string, string>

const DRAWINGS = import.meta.glob('../../../../tutorials/*/figures/*.svg', {
  query: '?raw',
  import: 'default',
  eager: true,
}) as Record<string, string>

const PREFIX = '../../../../'

/** An SVG file without its XML prologue and comments, ready to be set inline. */
const inline = (text: string) => text.replace(/<\?xml[\s\S]*?\?>/, '').replace(/<!--[\s\S]*?-->/g, '').trim()

const BY_PATH = new Map<string, { url?: string; svg?: string }>([
  ...Object.entries(PICTURES).map(([key, url]) => [key.slice(PREFIX.length), { url }] as const),
  ...Object.entries(DRAWINGS).map(([key, text]) => [key.slice(PREFIX.length), { svg: inline(text) }] as const),
])

/** A bundled figure by its path from the repository root, or undefined. */
export function tutorialAsset(path: string): { url?: string; svg?: string } | undefined {
  return BY_PATH.get(path)
}
