import { defineConfig } from 'vitest/config'
import { svelte } from '@sveltejs/vite-plugin-svelte'
import { aliases } from './vite.config.ts'

// Unit tests for the Svelte app's own modules (src/**). The shared engines and
// the reused v1 modules keep their tests in the root suite (desktop/vitest).
export default defineConfig({
  plugins: [svelte()],
  resolve: { alias: aliases, conditions: ['browser'] },
  test: {
    environment: 'jsdom',
    include: ['src/**/*.test.ts'],
  },
})
