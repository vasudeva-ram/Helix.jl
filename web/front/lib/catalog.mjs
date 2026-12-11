// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// catalog.mjs — which tutorial a model is. The tutorials are recognised by
// their model's `name:` (read from each tutorial's own file, listed in
// web/front/tutorials.json, so a renamed tutorial needs no change here);
// anything else is a custom model. The front logs and reports the kind.

import { readFileSync } from 'node:fs'
import path from 'node:path'
import { readModel, modelName } from './model.mjs'

export function loadCatalog({ root, tutorialsFile }) {
  const conf = JSON.parse(readFileSync(tutorialsFile, 'utf8'))

  const byName = new Map()
  for (const [key, t] of Object.entries(conf.tutorials)) {
    const yaml = readFileSync(path.join(root, t.file), 'utf8')
    const name = modelName(readModel(yaml))
    if (!name) throw new Error(`${t.file}: no name: entry`)
    if (byName.has(name)) throw new Error(`${t.file}: name "${name}" is used by two tutorials`)
    byName.set(name, { key, kind: 'tutorial', file: t.file, yaml })
  }
  const custom = { key: 'custom', kind: 'custom' }

  return {
    /** The tutorial a model of this name is, else the custom-model entry. */
    match(name) {
      return (name && byName.get(name)) || custom
    },
    tutorials: [...byName.values()],
    custom,
  }
}
