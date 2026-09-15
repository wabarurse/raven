// WAB-217 — Settings lets the user connect Linear accounts with a personal API
// key, several of them (one per workspace), and disconnect each one. Drives the
// BUILT app; /api/connections* is intercepted at the Playwright level so the
// spec owns the "database" whether or not a real backend listens on :8080.
import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

const DESKTOP = resolve(__dirname, '..')
const MAIN_ENTRY = join(DESKTOP, 'out', 'main', 'index.js')

type Row = {
  id: string
  application: string
  scopes: string[]
  displayName: string | null
  tokenExpiresAt: null
  workspace: string | null
  createdAt: string
  updatedAt: string
}

const ACCOUNTS: Record<string, { displayName: string; workspace: string }> = {
  lin_api_personal: { displayName: 'richard@example.com', workspace: 'wabarurse' },
  lin_api_client: { displayName: 'richard@client.example', workspace: 'client-co' },
}

let app: ElectronApplication
let page: Page
let userData: string
let stubApi: Server | null = null
let pageErrors: string[] = []
let rows: Row[] = []
let postedKeys: string[] = []
let deletedIds: string[] = []

test.beforeEach(async () => {
  if (!existsSync(MAIN_ENTRY)) {
    throw new Error(`Built app not found at ${MAIN_ENTRY} — run \`npm run test:e2e\` (it builds first).`)
  }
  rows = []
  postedKeys = []
  deletedIds = []
  pageErrors = []
  userData = mkdtempSync(join(tmpdir(), 'twozero-linear-e2e-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({ args: [MAIN_ENTRY], env: { ...process.env, TWOZERO_USER_DATA_DIR: userData } })
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))

  await page.route('**/api/connections', (route) =>
    route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ data: rows }) }),
  )
  await page.route('**/api/connections/linear', async (route) => {
    const req = route.request()
    if (req.method() !== 'POST') return route.continue()
    const body = req.postDataJSON() as { apiKey?: string }
    const key = body.apiKey ?? ''
    postedKeys.push(key)
    const account = ACCOUNTS[key]
    if (!account) {
      return route.fulfill({
        status: 400,
        contentType: 'application/json',
        body: JSON.stringify({ code: 'VALIDATION', message: 'Linear rejected this API key' }),
      })
    }
    const now = new Date().toISOString()
    const row: Row = {
      id: `linear-${rows.length + 1}`,
      application: 'linear',
      scopes: ['read'],
      displayName: account.displayName,
      tokenExpiresAt: null,
      workspace: account.workspace,
      createdAt: now,
      updatedAt: now,
    }
    rows = [row, ...rows]
    return route.fulfill({ status: 201, contentType: 'application/json', body: JSON.stringify({ data: row }) })
  })
  await page.route('**/api/connections/linear-*', (route) => {
    if (route.request().method() !== 'DELETE') return route.continue()
    const id = route.request().url().split('/').pop()!
    deletedIds.push(id)
    rows = rows.filter((r) => r.id !== id)
    return route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify({ data: { id } }) })
  })
  await page.waitForLoadState('domcontentloaded')
})

test.afterEach(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userData) rmSync(userData, { recursive: true, force: true })
})

test('Settings connects several Linear accounts by API key and disconnects each', async () => {
  await page.getByRole('button', { name: 'Settings' }).click()
  await expect(page.getByRole('heading', { name: 'Settings' })).toBeVisible()

  const linear = page.getByRole('region', { name: 'Linear' })
  await expect(linear).toBeVisible()
  await expect(linear.getByText('No Linear accounts connected.')).toBeVisible()
  // Google's own Connect button is untouched and still unambiguous.
  await expect(page.getByRole('button', { name: 'Connect', exact: true })).toBeVisible()

  const keyInput = linear.getByLabel(/API key/i)
  const connect = linear.getByRole('button', { name: 'Connect Linear' })
  await expect(connect).toBeDisabled() // nothing typed yet
  await expect(keyInput).toHaveAttribute('type', 'password') // the key is a secret

  // A key Linear rejects shows the backend's message and stores nothing.
  await keyInput.fill('lin_api_wrong')
  await connect.click()
  await expect(linear.getByRole('alert')).toHaveText('Linear rejected this API key')
  await expect(linear.getByText('No Linear accounts connected.')).toBeVisible()

  // First account.
  await keyInput.fill('lin_api_personal')
  await connect.click()
  await expect(linear.getByText('richard@example.com')).toBeVisible()
  await expect(linear.getByText('linear.app/wabarurse')).toBeVisible()
  await expect(keyInput).toHaveValue('') // cleared for the next one
  await expect(linear.getByRole('alert')).toHaveCount(0)

  // Second, different workspace — both stay listed.
  await keyInput.fill('lin_api_client')
  await connect.click()
  await expect(linear.getByText('richard@client.example')).toBeVisible()
  await expect(linear.getByText('linear.app/client-co')).toBeVisible()
  await expect(linear.getByText('richard@example.com')).toBeVisible()
  await expect(linear.getByRole('listitem')).toHaveCount(2)
  await page.screenshot({ path: join(tmpdir(), 'wab217-linear-settings.png') })
  expect(postedKeys).toEqual(['lin_api_wrong', 'lin_api_personal', 'lin_api_client'])

  // Disconnecting one leaves the other alone.
  await linear.getByRole('button', { name: /Disconnect richard@example\.com/ }).click()
  await expect(linear.getByText('richard@example.com')).toHaveCount(0)
  await expect(linear.getByText('richard@client.example')).toBeVisible()
  await expect(linear.getByRole('listitem')).toHaveCount(1)
  expect(deletedIds).toEqual(['linear-1'])

  expect(pageErrors).toEqual([])
})
