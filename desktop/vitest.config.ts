import { defineConfig } from 'vitest/config'
import { realpathSync } from 'fs'
import { resolve } from 'path'

// Unit/integration tests for the desktop renderer and the shared engines.
// `dir` is the repo root so a *.test.ts anywhere (desktop/, shared/, root) is
// picked up; resolution still happens from desktop/ so the aliases below pin
// every shared-code import to desktop's own node_modules (same trick as
// electron.vite.config.ts).
const nm = (p: string) => resolve(__dirname, 'node_modules', p)

export default defineConfig({
  // Test files live outside desktop/ (shared/, repo root); let vite serve them.
  // In a worktree node_modules is a symlink into the main checkout, and vite
  // checks `?raw` imports (pdfjs' worker) against the real path — allow it too.
  server: { fs: { allow: [resolve(__dirname, '..'), realpathSync(resolve(__dirname, 'node_modules'))] } },
  resolve: {
    alias: {
      '@': resolve(__dirname, 'src/renderer/src'),
      '@notes-engine': resolve(__dirname, '../shared/notesEngine/src'),
      '@hnote-engine': resolve(__dirname, '../shared/hnoteEngine/src'),
      '@graph': resolve(__dirname, '../shared/graph/src'),
      react: nm('react'),
      'react/jsx-runtime': nm('react/jsx-runtime'),
      'react-dom': nm('react-dom'),
      '@tanstack/react-query': nm('@tanstack/react-query'),
      'strata-editor': nm('strata-editor'),
      '@codemirror/autocomplete': nm('@codemirror/autocomplete'),
      '@codemirror/commands': nm('@codemirror/commands'),
      '@codemirror/lang-markdown': nm('@codemirror/lang-markdown'),
      '@codemirror/language': nm('@codemirror/language'),
      '@codemirror/language-data': nm('@codemirror/language-data'),
      '@codemirror/search': nm('@codemirror/search'),
      '@codemirror/state': nm('@codemirror/state'),
      '@codemirror/view': nm('@codemirror/view'),
      '@lezer/common': nm('@lezer/common'),
      '@lezer/highlight': nm('@lezer/highlight'),
      '@lezer/lr': nm('@lezer/lr'),
      '@lezer/markdown': nm('@lezer/markdown'),
    },
  },
  // Shared packages carry no tsconfig of their own, so esbuild would fall back
  // to the classic JSX transform and a shared .tsx would call a `React` that is
  // never imported. The apps both compile these files with the automatic
  // runtime; match it here.
  esbuild: { jsx: 'automatic' },
  test: {
    environment: 'jsdom',
    setupFiles: [resolve(__dirname, 'vitest.setup.ts')],
    dir: resolve(__dirname, '..'),
    include: ['**/*.test.{ts,tsx}'],
    exclude: [
      '**/node_modules/**',
      '**/out/**',
      '**/dist/**',
      '**/.worktrees/**',
      '**/ios/**',
      '**/e2e/**',
      // The Svelte apps have their own vitest configs and runners: desktop/v2
      // (which also runs shared/ui's tests) and mobile (Capacitor).
      'desktop/v2/**',
      'shared/ui/**',
      'mobile/v2/**',
    ],
  },
})
