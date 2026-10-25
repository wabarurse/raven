import { defineConfig } from 'vitest/config'
import { svelte } from '@sveltejs/vite-plugin-svelte'
import { resolve } from 'path'
import { DEDUPE } from '../../shared/ui/vite.ts'
import viteConfig, { aliases } from './vite.config.ts'

// Unit tests for this app's own modules (src/**), the shared Svelte UI
// (shared/ui/src) and the framework-free engines (shared/notesEngine,
// shared/graph). Mobile's own modules run in mobile/v2's suite.
export default defineConfig({
  plugins: [svelte()],
  resolve: { alias: aliases, dedupe: DEDUPE, conditions: ['browser'] },
  // Match the app's shared sources and linked worktree dependencies (PDF worker ?raw).
  server: { fs: viteConfig.server?.fs },
  test: {
    environment: 'jsdom',
    // jsdom has no layout; the setup file stubs what CodeMirror measures.
    setupFiles: [resolve(import.meta.dirname, 'vitest.setup.ts')],
    dir: '../..',
    include: [
      'desktop/v2/src/**/*.test.ts',
      'shared/ui/src/**/*.test.ts',
      'shared/notesEngine/src/**/*.test.ts',
      'shared/graph/src/**/*.test.ts',
    ],
  },
})
