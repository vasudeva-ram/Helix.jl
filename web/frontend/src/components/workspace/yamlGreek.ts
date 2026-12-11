// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// yamlGreek.ts — in the YAML view, \sigma followed by Tab gives σ, as in the
// fields of the form (LatexInput). Tab keeps its usual meaning when the text
// before the cursor is not such a command.

import { keymap } from '@codemirror/view'
import { Prec } from '@codemirror/state'
import { detectLatexCommand } from '../../lib/helixToLatex'

export const yamlGreek = Prec.highest(keymap.of([{
  key: 'Tab',
  run(view) {
    const sel = view.state.selection.main
    if (!sel.empty) return false
    const line = view.state.doc.lineAt(sel.head)
    const found = detectLatexCommand(line.text, sel.head - line.from)
    if (!found) return false
    view.dispatch({
      changes: { from: line.from + found.start, to: line.from + found.end, insert: found.replacement },
      selection: { anchor: line.from + found.start + found.replacement.length },
    })
    return true
  },
}]))
