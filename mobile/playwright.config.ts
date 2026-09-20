import { defineConfig } from '@playwright/test'

// Specs drive the BUILT mobile frontend (dist/) in Playwright's WebKit — the
// engine of the iOS WKWebView Capacitor hosts it in — at a phone viewport,
// with e2e/harness.ts standing in for the native plugins. The native plugins
// themselves are exercised on the simulator by `npm run test:ios`.
export default defineConfig({
  testDir: './e2e',
  timeout: 60_000,
  expect: { timeout: 10_000 },
  fullyParallel: false,
  workers: 1,
  retries: 0,
  reporter: [['list']],
})
