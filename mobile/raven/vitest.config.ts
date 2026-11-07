import { defineConfig } from 'vitest/config'
import { svelte } from '@sveltejs/vite-plugin-svelte'
import { DEDUPE } from '../../shared/ui/vite.ts'
import { aliases } from './vite.config.ts'

// Unit tests for the mobile-only modules (src/**): the local-first handwritten
// notes store and sync, run against node:sqlite. The shared UI's and the
// engines' tests run in the desktop app's vitest suite.
export default defineConfig({
  plugins: [svelte()],
  resolve: { alias: aliases, dedupe: DEDUPE, conditions: ['browser'] },
  // Unit tests never reach a server: pin the baked API URL to loopback so the
  // production default (shared/ui/src/lib/apiUrl.ts) can't apply here.
  test: { environment: 'jsdom', include: ['src/**/*.test.ts'], env: { VITE_API_URL: 'http://127.0.0.1:8080' } },
})
