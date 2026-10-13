import { realpathSync } from 'node:fs'
import { resolve } from 'node:path'
import { defineConfig } from 'vitest/config'
import { svelte } from '@sveltejs/vite-plugin-svelte'
import { DEDUPE } from '../../shared/ui/vite.ts'
import { aliases } from './vite.config.ts'

// Unit tests for the shared Svelte UI (shared/ui/src) and this app's own
// modules (src/**). The shared engines and the reused v1 modules keep their
// tests in the root suite (desktop/vitest).
export default defineConfig({
  plugins: [svelte()],
  resolve: { alias: aliases, dedupe: DEDUPE, conditions: ['browser'] },
  server: { fs: { allow: [resolve(import.meta.dirname, '../..'), realpathSync(resolve(import.meta.dirname, 'node_modules'))] } },
  test: {
    environment: 'jsdom',
    dir: '../..',
    include: ['desktop/v2/src/**/*.test.ts', 'shared/ui/src/**/*.test.ts'],
  },
})
