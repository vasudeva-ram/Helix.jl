// A mock dev server of its own for a browser test (tests/vite.mock.config.mjs
// on a port of its own), so that the tests never depend on, or disturb, the
// servers someone is looking at (3001, 3002, 3003).
import { spawn } from 'node:child_process'
import { FRONTEND } from '../support/models.mjs'

const sleep = ms => new Promise(r => setTimeout(r, ms))

export async function startServer({ port, local = false, store = false }) {
  const url = `http://127.0.0.1:${port}`
  try {
    await fetch(`${url}/api/health`)
    throw new Error(`port ${port} is already in use`)
  } catch (e) { if (String(e.message).includes('already in use')) throw e }
  const proc = spawn('npx', ['vite', '--config', 'tests/vite.mock.config.mjs'], {
    cwd: FRONTEND,
    env: {
      ...process.env,
      HELIX_MOCK_PORT: String(port),
      ...(local ? { HELIX_MOCK_MODE: 'local' } : {}),
      ...(store ? { HELIX_MOCK_STORE: '1' } : {}),
    },
    stdio: 'ignore',
    detached: true,
  })
  for (let i = 0; i < 200; i++) {
    try { if ((await fetch(`${url}/api/health`)).ok) break } catch {}
    await sleep(100)
  }
  // The first page load makes Vite bundle the dependencies; do it before the test.
  try { await fetch(`${url}/workspace`) } catch {}
  return {
    url,
    stop() { try { process.kill(-proc.pid, 'SIGTERM') } catch {} },
  }
}
