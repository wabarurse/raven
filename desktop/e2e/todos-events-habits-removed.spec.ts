// WAB-234 — todos, events and habits are gone from the app: no sidebar tabs,
// no screens, no spotlight results and no API traffic to their old endpoints.
// Markdown task checkboxes inside a note are a notes feature and must survive.
// Drives the BUILT app (electron-vite build → out/) with an isolated userData.
import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

const DESKTOP = resolve(__dirname, '..')
const MAIN_ENTRY = join(DESKTOP, 'out', 'main', 'index.js')
const REMOVED_ENDPOINT = /\/api\/(todos|events|habits|habit_entries)\b/
const EXPECTED_NETWORK_NOISE = /sync|fetch|ECONNREFUSED|net::ERR|localhost:8080/i

let app: ElectronApplication
let page: Page
let userData: string
let stubApi: Server | null = null
const pageErrors: string[] = []
const consoleErrors: string[] = []
const removedRequests: string[] = []

test.beforeAll(async () => {
  if (!existsSync(MAIN_ENTRY)) {
    throw new Error(`Built app not found at ${MAIN_ENTRY} — run \`npm run test:e2e\` (it builds first).`)
  }
  userData = mkdtempSync(join(tmpdir(), 'twozero-wab234-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({
    args: [MAIN_ENTRY],
    env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' },
  })
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  page.on('console', (msg) => {
    if (msg.type() === 'error') consoleErrors.push(msg.text())
  })
  page.on('request', (req) => {
    if (REMOVED_ENDPOINT.test(req.url())) removedRequests.push(req.url())
  })
  await page.waitForLoadState('domcontentloaded')
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userData) rmSync(userData, { recursive: true, force: true })
})

test('the navigation offers no Todos, Events or Habits', async () => {
  await expect(page.getByRole('button', { name: 'Notes', exact: true })).toBeVisible()
  for (const label of ['Todos', 'Events', 'Habits']) {
    await expect(page.getByRole('button', { name: label, exact: true })).toHaveCount(0)
  }
  // The surviving views are all still reachable.
  for (const label of ['Notes', 'Handwritten', 'Graph', 'Settings']) {
    await expect(page.getByRole('button', { name: label, exact: true })).toHaveCount(1)
  }
  await page.getByRole('button', { name: 'Settings', exact: true }).click()
  await expect(page.getByRole('heading', { name: 'Settings', exact: true })).toBeVisible()
  await page.getByRole('button', { name: 'Notes', exact: true }).click()
})

test('spotlight searches notes only and never mentions the removed entities', async () => {
  await page.keyboard.press('Meta+k')
  const search = page.getByPlaceholder(/^Search notes/)
  await expect(search).toBeVisible()
  await expect(search).toHaveAttribute('placeholder', 'Search notes and handwritten notes...')
  await search.fill('a')
  for (const label of ['Todo', 'Event', 'Habit']) {
    await expect(page.getByText(label, { exact: true })).toHaveCount(0)
  }
  await page.keyboard.press('Escape')
  await expect(search).toHaveCount(0)
})

test('a note still keeps its markdown task checkboxes, and no removed endpoint is called', async () => {
  await page.getByRole('button', { name: 'Notes', exact: true }).click()
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()
  const token = `wab234-${Date.now()}`
  await page.keyboard.type(`${token}\n- [ ] still a task`)
  await expect(editor).toContainText('still a task')
  await expect(page.locator('.cm-content input[type="checkbox"]')).toHaveCount(1)

  expect(removedRequests).toEqual([])
  expect(pageErrors).toEqual([])
  expect(consoleErrors.filter((m) => !EXPECTED_NETWORK_NOISE.test(m))).toEqual([])
})
