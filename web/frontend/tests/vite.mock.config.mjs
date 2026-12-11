// Dev server with the look-and-feel mock API, for the form-redesign worktree
// and its browser tests.
//
// It reuses Docs/lookfeel/vite.lookfeel.config.mjs unchanged (/api/health is
// answered, every other /api call is refused with 503, so no click can start a
// solve) and changes:
//   - the port: 3002, or 3003 with HELIX_MOCK_MODE=local (function files on),
//     or HELIX_MOCK_PORT;
//   - the dependency cache. The shared config keeps it in one folder of the
//     system temp directory, which the Helix-site server on port 3001 uses.
//     Vite keys that cache on the project root, so a server started from this
//     worktree would rebuild the folder under the running 3001 server.
//   - with HELIX_MOCK_STORE=1 (the browser tests only): POST /api/store
//     answers with the name of the file sent, as a local server does, so that
//     a function file or a saved steady state can be chosen. Nothing is kept.
//
// Start it from web/frontend:
//   npx vite --config tests/vite.mock.config.mjs
//   HELIX_MOCK_MODE=local npx vite --config tests/vite.mock.config.mjs
import base from '../../../Docs/lookfeel/vite.lookfeel.config.mjs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const LOCAL = process.env.HELIX_MOCK_MODE === 'local'
const PORT = Number(process.env.HELIX_MOCK_PORT) || (LOCAL ? 3003 : 3002)
const STORE = process.env.HELIX_MOCK_STORE === '1'

const storeMock = {
  name: 'helix-test-mock-store',
  configureServer(server) {
    if (!STORE) return
    server.middlewares.use('/api/store', (req, res, next) => {
      if (req.method !== 'POST') return next()
      let body = ''
      req.on('data', c => { body += c })
      req.on('end', () => {
        let name = ''
        try { name = String(JSON.parse(body).name ?? '') } catch { /* answered below */ }
        res.setHeader('Content-Type', 'application/json')
        res.statusCode = name ? 200 : 400
        res.end(JSON.stringify(name ? { name } : { error: 'No file name.' }))
      })
    })
  },
}

export default {
  ...base,
  plugins: [storeMock, ...base.plugins],
  cacheDir: resolve(HERE, `../node_modules/.vite-mock-${PORT}`),
  server: { ...base.server, port: PORT },
}
