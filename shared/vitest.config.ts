import { resolve } from 'node:path'
import { defineConfig } from 'vitest/config'

// Unit tests of the framework-free engines. They ran under the desktop app's vitest until it was
// deleted (2026-11-28); same environment: jsdom for the CodeMirror helpers, and an API URL pinned
// to loopback so nothing reaches a server.
export default defineConfig({
  test: {
    environment: 'jsdom',
    env: { VITE_API_URL: 'http://127.0.0.1:8080' },
    setupFiles: [resolve(import.meta.dirname, 'vitest.setup.ts')],
    include: ['notesEngine/src/**/*.test.ts', 'graph/src/**/*.test.ts'],
  },
})
