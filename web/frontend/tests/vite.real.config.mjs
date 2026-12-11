// Dev server that sends /api to a REAL Helix backend, for test V9 only
// (Docs/form_redesign_spec.md §10: solves through the form). Every other test
// uses tests/vite.mock.config.mjs, which cannot start a solve.
//
// Run V9 only when Vasudeva says the Mac's Julia is free. Start the backend
// first, from the top folder of the repository:
//   HELIX_PORT=2049 julia --startup-file=no --project=. --threads=auto,3 web/backend/server.jl --local
// then this server, from web/frontend:
//   HELIX_REAL_PORT=3010 npx vite --config tests/vite.real.config.mjs
//
// Settings (environment):
//   HELIX_BACKEND        the backend (default http://127.0.0.1:2049)
//   HELIX_REAL_PORT      this server's port (default 3010)
//   HELIX_FRONTEND_ROOT  the frontend to serve (default this one). V9 serves
//                        the old form from an export of an earlier commit
//                        with it, so that both forms solve on one backend.
import { createRequire } from 'node:module'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const FRONTEND = resolve(HERE, '..')
const ROOT = resolve(process.env.HELIX_FRONTEND_ROOT || FRONTEND)
const PORT = Number(process.env.HELIX_REAL_PORT) || 3010
const BACKEND = process.env.HELIX_BACKEND || 'http://127.0.0.1:2049'
const react = createRequire(FRONTEND + '/package.json')('@vitejs/plugin-react')

export default {
  root: ROOT,
  // A cache of its own (Vite keys it on the root; see vite.mock.config.mjs).
  cacheDir: resolve(FRONTEND, `node_modules/.vite-real-${PORT}`),
  plugins: [react()],
  server: {
    port: PORT,
    strictPort: true,
    host: '127.0.0.1',
    fs: { allow: [resolve(ROOT, '../..'), resolve(FRONTEND, '../..')] },
    proxy: { '/api': { target: BACKEND, changeOrigin: true } },
  },
}
