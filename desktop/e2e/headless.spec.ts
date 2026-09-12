import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import type { Server } from 'http'
import { startStubApi, stopStubApi } from './stubApi'

// WAB-178: an e2e run must not put the app on the user's screen. The app is
// launched exactly like the other specs (no extra env) so this proves the
// automation auto-detection, then asserts through Electron's own APIs that
// nothing became visible while the renderer is still fully drivable.

const DESKTOP = resolve(__dirname, '..')
const MAIN_ENTRY = join(DESKTOP, 'out', 'main', 'index.js')

let app: ElectronApplication
let page: Page
let userData: string
let stubApi: Server | null = null
const pageErrors: string[] = []
const consoleErrors: string[] = []
const EXPECTED_NETWORK_NOISE = /sync|fetch|ECONNREFUSED|net::ERR|localhost:8080/i

test.beforeAll(async () => {
  if (!existsSync(MAIN_ENTRY)) {
    throw new Error(`Built app not found at ${MAIN_ENTRY} — run \`npm run test:e2e\` (it builds first).`)
  }
  userData = mkdtempSync(join(tmpdir(), 'twozero-e2e-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({
    args: [MAIN_ENTRY],
    env: { ...process.env, TWOZERO_USER_DATA_DIR: userData },
  })
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  page.on('console', (msg) => {
    if (msg.type() === 'error') consoleErrors.push(msg.text())
  })
  await page.waitForLoadState('domcontentloaded')
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userData) rmSync(userData, { recursive: true, force: true })
})

type Visibility = { windows: number; visible: boolean[]; focused: boolean[]; dockVisible: boolean | null }

async function visibility(): Promise<Visibility> {
  return app.evaluate(({ BrowserWindow, app: electronApp }) => {
    const wins = BrowserWindow.getAllWindows()
    return {
      windows: wins.length,
      visible: wins.map((w) => w.isVisible()),
      focused: wins.map((w) => w.isFocused()),
      dockVisible: process.platform === 'darwin' ? (electronApp.dock?.isVisible() ?? null) : null,
    }
  })
}

test('the app runs under test without appearing on screen', async () => {
  // The renderer is up and usable: Notes is the default view and "+ New" works.
  await expect(page.getByRole('button', { name: '+ New' })).toBeVisible()
  await page.getByRole('button', { name: '+ New' }).click()
  await expect(page.locator('.cm-content')).toBeVisible()

  // ...yet nothing was put on the user's screen: the window was never shown,
  // never took focus, and (macOS) no Dock icon appeared.
  const v = await visibility()
  expect(v.windows).toBeGreaterThan(0)
  expect(v.visible).toEqual(v.visible.map(() => false))
  expect(v.focused).toEqual(v.focused.map(() => false))
  if (process.platform === 'darwin') expect(v.dockVisible).toBe(false)

  // Even a build with a production URL must never upload the test profile.
  const testApi = await page.evaluate(() => window.testApiBaseUrl)
  expect(testApi).toMatch(/^https?:\/\/(localhost|127\.0\.0\.1|\[::1\])(?::\d+)?$/)

  expect(pageErrors).toEqual([])
  expect(consoleErrors.filter((e) => !EXPECTED_NETWORK_NOISE.test(e))).toEqual([])
})
