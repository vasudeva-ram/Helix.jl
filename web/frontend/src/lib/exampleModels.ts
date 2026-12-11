// SPDX-License-Identifier: AGPL-3.0-only
// Copyright (C) 2024–2026 Vasudeva Ramaswamy

// exampleModels.ts — the model files under tutorials/, bundled at build
// time and looked up by their path relative to that folder
// ("rbc/RBC-Tutorial.yaml"). One table for the tutorial reader (which links
// to them) and the workspace (which opens them). Only tutorials/ is on the
// site; the legacy examples/ folder is never bundled.

import { parseYaml } from './yamlParser'
import type { WorkspaceModel } from '../components/workspace/Workspace'

const FILES = import.meta.glob('../../../../tutorials/**/*.yaml', {
  query: '?raw',
  import: 'default',
  eager: true,
}) as Record<string, string>

const PREFIX = '../../../../tutorials/'

const BY_PATH: Record<string, string> = Object.fromEntries(
  Object.entries(FILES).map(([key, text]) => [key.slice(PREFIX.length), text]),
)

/** The text of a bundled model file, or undefined if there is none at that path. */
export function exampleYaml(path: string): string | undefined {
  return Object.prototype.hasOwnProperty.call(BY_PATH, path) ? BY_PATH[path] : undefined
}

/** The workspace address that opens a bundled model file on the Build tab. */
export function workspaceHref(path: string): string {
  return `/workspace?open=${path.split('/').map(encodeURIComponent).join('/')}`
}

/** A bundled model file read into the form, as a workspace opens it, or null
    if there is no such file or it cannot be read. */
export function loadExampleModel(path: string): WorkspaceModel | null {
  const text = exampleYaml(path)
  if (text === undefined) return null
  try {
    return { form: parseYaml(text), yaml: text, uploaded: true, tutorial: true }
  } catch {
    return null
  }
}
