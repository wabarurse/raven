// `npm run tauri:dev` loads the Vite DEV server, not dist/. Dependency
// pre-bundling there once broke startup (pdf.js's `?raw` worker import lost
// its default export) while every build-based spec stayed green. Boot the dev
// server and require the app shell to mount with no page errors.
import { expect, test, webkit } from '@playwright/test'
import { createServer } from 'vite'
import { dirname, resolve } from 'path'
import { fileURLToPath } from 'url'

test('the app mounts from the Vite dev server', async () => {
  const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
  const server = await createServer({ root, configFile: resolve(root, 'vite.config.ts'), server: { port: 0, strictPort: false }, logLevel: 'error' })
  await server.listen()
  const browser = await webkit.launch()
  try {
    const page = await browser.newPage()
    const errors: string[] = []
    page.on('pageerror', (e) => errors.push(String(e)))
    await page.addInitScript(() => {
      const noop = async () => {}
      window.__TWOZERO_BRIDGE__ = {
        config: async () => ({ testApiBaseUrl: 'http://127.0.0.1:9' }),
        db: { all: async () => [] as never, get: async () => undefined, run: noop, batch: noop, execScript: noop },
        blob: { has: async () => false, writeBytes: noop, readBytes: async () => null, downloadFromUrl: noop, uploadTo: noop, remove: noop, localUri: (r) => r },
        pdf: { exportNote: async () => ({ ok: false }) },
        deepLink: { onDeepLink: () => () => {}, consumePending: async () => null },
        openExternal: noop, copyImage: noop, copyText: noop, saveFile: async () => ({ ok: false }), contextMenu: noop,
      }
    })
    await page.goto(server.resolvedUrls!.local[0])
    await expect(page.locator('nav[aria-label="TwoZero"]')).toBeVisible({ timeout: 30_000 })
    expect(errors).toEqual([])
  } finally {
    await browser.close()
    await server.close()
  }
})
