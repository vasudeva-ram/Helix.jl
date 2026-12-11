// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// tutorialSources.ts — the tutorial Markdown files, read from tutorials/
// at build time and never copied (design notes §4: the Markdown is the single
// source of the tutorial text). Keys are paths relative to tutorials/
// ("rbc/RBC-Tutorial.md").

const FILES = import.meta.glob('../../../../tutorials/*/*-Tutorial.md', {
  query: '?raw',
  import: 'default',
  eager: true,
}) as Record<string, string>

const PREFIX = '../../../../tutorials/'

const BY_PATH: Record<string, string> = Object.fromEntries(
  Object.entries(FILES).map(([key, text]) => [key.slice(PREFIX.length), text]),
)

/** A tutorial's Markdown, or undefined if the file is not in the bundle. */
export function tutorialMarkdown(path: string): string | undefined {
  return Object.prototype.hasOwnProperty.call(BY_PATH, path) ? BY_PATH[path] : undefined
}
