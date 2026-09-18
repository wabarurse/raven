import { defineConfig } from '@playwright/test'

// Specs drive the BUILT frontend in WebKit through e2e/harness.ts; PDF export
// runs the debug Tauri binary. `npm run test:e2e` builds both first.
export default defineConfig({
  testDir: './e2e',
  timeout: 60_000,
  expect: { timeout: 10_000 },
  fullyParallel: false,
  workers: 1,
  retries: 0,
  reporter: [['list']],
})
