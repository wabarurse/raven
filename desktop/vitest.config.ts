import { defineConfig } from 'vitest/config'
import { resolve } from 'path'

// Unit/integration tests for the desktop renderer and the shared engines.
// `dir` is the repo root so a *.test.ts anywhere (desktop/, shared/, root) is
// picked up; resolution still happens from desktop/ so the aliases below pin
// every shared-code import to desktop's own node_modules (same trick as
// electron.vite.config.ts).
const nm = (p: string) => resolve(__dirname, 'node_modules', p)

export default defineConfig({
  // Test files live outside desktop/ (shared/, repo root); let vite serve them.
  server: { fs: { allow: [resolve(__dirname, '..')] } },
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
      '**/*.native.test.{ts,tsx}',
    ],
  },
})
