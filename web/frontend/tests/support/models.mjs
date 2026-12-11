// The model files the tests run on (Docs/form_redesign_spec.md §10), and
// where each one's golden lives.
//
//   TUTORIALS — the 17 files under tutorials/ (bundled with the site,
//               opened with /workspace?open=<path>);
//   LEGACY    — a fixture in the layout the form no longer reads (Vasudeva,
//               2026-12-02): the tests check that it is refused. The model
//               files of the repository all have `agents:` since 2026-12-05;
//   COVERAGE  — the hand-written fixture of test V6 (tests/fixtures/).
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
export const FRONTEND = resolve(HERE, '../..')
export const REPO = resolve(FRONTEND, '../..')
export const GOLDENS = resolve(FRONTEND, 'tests/goldens')

export const TUTORIALS = [
  'krusell_smith/KrusellSmith-Tutorial.yaml',
  'krusell_smith/KrusellSmith-Tutorial-Calibration.yaml',
  'labor-search-hank/LaborSearch-Tutorial.yaml',
  'nk/NK-Tutorial.yaml',
  'nk/NK-Tutorial-Calibration.yaml',
  'nk2/NK2-Tutorial.yaml',
  'nk2/NK2-Tutorial-Calibration.yaml',
  'olg/OLG-Tutorial.yaml',
  'one-asset-hank/OneAssetHANK-Tutorial.yaml',
  'one-asset-hank/OneAssetHANK-Tutorial-Calibration.yaml',
  'rbc/RBC-Tutorial.yaml',
  'tank/TANK-Tutorial.yaml',
  'two-asset-hank/TwoAssetHANK-Tutorial.yaml',
  'two-asset-hank/TwoAssetHANK-Tutorial-Calibration.yaml',
  'two-beta/TwoBeta-Tutorial.yaml',
]

// A file in the earlier layout, without `agents:` (the RBC tutorial as it was
// written before the agents-in-markets layout).
export const LEGACY = ['no-agents.yaml']

export const COVERAGE = ['coverage.yaml']

/** Every model the tests cover, with its source file and its golden. */
export const legacyFiles = () => LEGACY.map(p => resolve(FRONTEND, 'tests/fixtures', p))

export function allModels() {
  const g = (name) => resolve(GOLDENS, name)
  return [
    ...TUTORIALS.map(p => ({ kind: 'tutorial', id: p, source: resolve(REPO, 'tutorials', p), golden: g(p.replace('/', '__')) })),
    ...COVERAGE.map(p => ({ kind: 'coverage', id: `fixtures/${p}`, source: resolve(FRONTEND, 'tests/fixtures', p), golden: g('fixtures__' + p) })),
  ]
}
