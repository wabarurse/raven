import { defineConfig } from 'vitest/config'
import { svelte } from '@sveltejs/vite-plugin-svelte'
import { DEDUPE } from '../../shared/ui/vite.ts'
import { aliases } from './vite.config.ts'

// Unit tests for the mobile-only modules (src/**): the local-first handwritten
// notes store and sync, run against node:sqlite. The shared UI's tests run in
// desktop/v2's suite; the engines' in the root suite.
export default defineConfig({
  plugins: [svelte()],
  resolve: { alias: aliases, dedupe: DEDUPE, conditions: ['browser'] },
  test: { environment: 'jsdom', include: ['src/**/*.test.ts'] },
})
