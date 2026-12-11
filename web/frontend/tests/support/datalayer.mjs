// The form's data layer (lib/yamlParser.ts, lib/yamlBuilder.ts,
// types/model.ts), bundled with esbuild so that plain Node scripts can call
// it. esbuild is already installed with Vite; nothing new is added.
import { build } from 'esbuild'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { FRONTEND } from './models.mjs'

export async function loadDataLayer() {
  const out = resolve(FRONTEND, 'node_modules/.cache/helix-tests/datalayer.mjs')
  await build({
    stdin: {
      contents: [
        "export { parseYaml, FILE_KEYS } from './src/lib/yamlParser'",
        "export { buildYaml } from './src/lib/yamlBuilder'",
        "export { emptyFormState } from './src/types/model'",
        "export { detectLatexCommand } from './src/lib/helixToLatex'",
        "export { helixToHtml } from './src/lib/helixToHtml'",
        "export { parseCall } from './src/lib/calls'",
      ].join('\n'),
      resolveDir: FRONTEND,
      loader: 'ts',
    },
    bundle: true,
    format: 'esm',
    platform: 'node',
    outfile: out,
    logLevel: 'error',
  })
  return import(pathToFileURL(out).href + '?t=' + Date.now())
}

/** What the current form writes for a file it opens: Workspace.tsx reads it
    with parseYaml, copies it over an empty form (openingForm), and the YAML
    view shows buildYaml of that form. */
export function formWrites(dl, source) {
  const form = { ...dl.emptyFormState(), ...structuredClone(dl.parseYaml(source)) }
  return dl.buildYaml(form)
}
