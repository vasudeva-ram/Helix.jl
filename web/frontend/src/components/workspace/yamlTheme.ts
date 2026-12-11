// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// The YAML editor's look: the verbatim surface of the rest of the site
// (index.css .code-surface) rather than CodeMirror's stock light theme.
// The same rule as there: oxblood for the token that names something (a
// key), mute for what is not part of the thing (a comment), and everything
// else in the one ink. Colours are the tailwind.config palette, by name.

import { EditorView } from '@uiw/react-codemirror'
import { HighlightStyle, syntaxHighlighting } from '@codemirror/language'
import { tags as t } from '@lezer/highlight'

const C = {
  paper: '#fffdf8',
  paper2: '#fcfaf5',
  chip: '#f4efe4',
  inner: '#efe9db',
  rule: '#e3dccd',
  mute: '#a09484',
  ink: '#23201c',
  code: '#3a352e',
  number: '#b9ada0',
  oxblood: '#8c2f28',
  oxbloodTint: '#f7ece9',
  oxbloodBorder: '#e0c4c0',
}

const MONO = "'IBM Plex Mono', ui-monospace, SFMono-Regular, monospace"

const chrome = EditorView.theme({
  '&': { backgroundColor: C.paper2, color: C.code, fontSize: '14px' },
  '&.cm-focused': { outline: 'none' },
  '.cm-scroller': { fontFamily: MONO, lineHeight: '1.9' },
  '.cm-content': { caretColor: C.oxblood, padding: '12px 0' },
  '.cm-line': { padding: '0 16px 0 12px' },
  '.cm-cursor, .cm-dropCursor': { borderLeftColor: C.oxblood, borderLeftWidth: '1.5px' },
  '&.cm-focused > .cm-scroller > .cm-selectionLayer .cm-selectionBackground, .cm-selectionBackground, ::selection':
    { backgroundColor: C.oxbloodBorder },
  '.cm-activeLine': { backgroundColor: C.chip },
  '.cm-gutters': { backgroundColor: C.paper2, color: C.number, borderRight: `1px solid ${C.inner}` },
  '.cm-activeLineGutter': { backgroundColor: C.chip, color: C.code },
  '.cm-lineNumbers .cm-gutterElement': { padding: '0 10px 0 16px' },
  '.cm-foldGutter .cm-gutterElement': { color: C.mute, padding: '0 6px 0 2px' },
  '.cm-foldPlaceholder': { backgroundColor: C.chip, border: `1px solid ${C.rule}`, color: C.mute },
  '&.cm-focused .cm-matchingBracket': { backgroundColor: C.oxbloodTint, outline: `1px solid ${C.oxbloodBorder}` },
  '&.cm-focused .cm-nonmatchingBracket': { backgroundColor: 'transparent', color: C.oxblood },
  '.cm-selectionMatch': { backgroundColor: C.oxbloodTint },
  '.cm-searchMatch': { backgroundColor: C.oxbloodTint, outline: `1px solid ${C.oxbloodBorder}` },
  '.cm-searchMatch.cm-searchMatch-selected': { backgroundColor: C.oxbloodBorder },
  '.cm-panels': { backgroundColor: C.paper, color: C.code, fontFamily: MONO },
  '.cm-panels.cm-panels-bottom': { borderTop: `1px solid ${C.rule}` },
  '.cm-panels.cm-panels-top': { borderBottom: `1px solid ${C.rule}` },
  '.cm-tooltip': { backgroundColor: C.paper, border: `1px solid ${C.rule}`, color: C.code },
  '.cm-tooltip-autocomplete > ul > li[aria-selected]': { backgroundColor: C.oxbloodTint, color: C.oxblood },
}, { dark: false })

const tokens = HighlightStyle.define([
  { tag: t.definition(t.propertyName), color: C.oxblood },
  { tag: t.lineComment, color: C.mute },
  { tag: [t.meta, t.keyword], color: C.mute },
  { tag: t.invalid, color: C.oxblood, textDecoration: 'underline wavy' },
], { all: { color: C.code } })

export const yamlTheme = [chrome, syntaxHighlighting(tokens)]
