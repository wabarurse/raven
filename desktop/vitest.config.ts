import { defineConfig } from 'vitest/config'
import { svelte } from '@sveltejs/vite-plugin-svelte'
import { resolve } from 'path'
import { DEDUPE } from '../shared/ui/vite.ts'
import { aliases, serveFs } from './vite.config.ts'

// Unit tests for this app's own modules (src/**), the shared Svelte UI
// (shared/ui/src) and the framework-free engines (shared/notesEngine,
// shared/graph). Mobile's own modules run in mobile's suite.
export default defineConfig({
  plugins: [svelte()],
  resolve: { alias: aliases, dedupe: DEDUPE, conditions: ['browser'] },
  // Match the app's shared sources and linked worktree dependencies (PDF worker ?raw).
  server: { fs: serveFs },
  test: {
    environment: 'jsdom',
    // Unit tests never reach a server: pin the baked API URL to loopback so the
    // production default (shared/ui/src/lib/apiUrl.ts) can't apply here.
    env: { VITE_API_URL: 'http://127.0.0.1:8080' },
    // jsdom has no layout; the setup file stubs what CodeMirror measures.
    setupFiles: [resolve(import.meta.dirname, 'vitest.setup.ts')],
    dir: '..',
    include: [
      'desktop/src/**/*.test.ts',
      'shared/ui/src/**/*.test.ts',
      'shared/notesEngine/src/**/*.test.ts',
      'shared/graph/src/**/*.test.ts',
    ],
  },
})
