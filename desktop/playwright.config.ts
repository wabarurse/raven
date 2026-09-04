import { defineConfig } from '@playwright/test'

// End-to-end specs drive the BUILT Electron app (out/) through Playwright's
// `_electron` launcher. `npm run test:e2e` builds first; run `electron-vite build`
// yourself if you invoke `playwright test` directly.
export default defineConfig({
  testDir: './e2e',
  timeout: 60_000,
  expect: { timeout: 10_000 },
  fullyParallel: false,
  workers: 1,
  retries: 0,
  reporter: [['list']],
})
