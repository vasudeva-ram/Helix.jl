import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

export default defineConfig({
  plugins: [react()],
  server: {
    port: 3000,
    // The tutorial Markdown and model files are read from tutorials/ at
    // the repository root (src/lib/tutorialSources.ts, exampleModels.ts).
    // Relative entries resolve against the project root (web/frontend).
    fs: { allow: ['../..'] },
    proxy: {
      '/api': {
        target: 'http://127.0.0.1:2048',
        changeOrigin: true,
        // SSE streams need these options
        configure: (proxy) => {
          proxy.on('proxyReq', (_proxyReq, req) => {
            if (req.headers.accept?.includes('text/event-stream')) {
              // Keep SSE connections alive
            }
          })
        },
      },
    },
  },
})
