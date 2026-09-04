import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

const DESKTOP = resolve(__dirname, '..')
const MAIN_ENTRY = join(DESKTOP, 'out', 'main', 'index.js')

let app: ElectronApplication
let page: Page
let userData: string
let stubApi: Server | null = null
const pageErrors: string[] = []

test.beforeAll(async () => {
  if (!existsSync(MAIN_ENTRY)) throw new Error(`Built app not found at ${MAIN_ENTRY}`)
  userData = mkdtempSync(join(tmpdir(), 'twozero-graph-e2e-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({
    args: [MAIN_ENTRY],
    env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData },
  })
  page = await app.firstWindow()
  page.on('pageerror', (error) => pageErrors.push(String(error)))
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userData) rmSync(userData, { recursive: true, force: true })
})

test('created graph names persist when the renderer reloads', async () => {
  const name = `saved-graph-${Date.now().toString(36)}`
  await page.getByRole('button', { name: 'Graph' }).click()
  await page.getByRole('button', { name: '+ New graph' }).click()
  const nameField = page.getByRole('textbox', { name: /Graph name/ }).last()
  await nameField.fill(name)
  await nameField.press('Enter')

  await page.reload()
  await page.getByRole('button', { name: 'Graph' }).click()
  await expect(page.getByRole('textbox', { name: /Graph name/ }).last()).toHaveValue(name)
})

test('graph paints a persistent name for each node', async () => {
  const name = `named-node-${Date.now().toString(36)}`
  await page.getByRole('button', { name: 'Notes' }).click()
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await editor.click()
  await page.keyboard.type(name)

  await expect
    .poll(async () => {
      const rows = await page.evaluate(async (label) =>
        (window as unknown as {
          sync: { db: { all: <T>(sql: string, params: unknown[]) => Promise<T[]> } }
        }).sync.db.all<{ content: string }>(
          'SELECT content FROM notes WHERE is_deleted = 0 AND content = ?',
          [label],
        ), name)
      return rows.length
    })
    .toBe(1)

  await page.evaluate(() => {
    const labels: string[] = []
    ;(window as unknown as { __graphLabels: string[] }).__graphLabels = labels
    const original = CanvasRenderingContext2D.prototype.fillText
    CanvasRenderingContext2D.prototype.fillText = function (text, x, y, maxWidth) {
      labels.push(String(text))
      return maxWidth === undefined
        ? original.call(this, text, x, y)
        : original.call(this, text, x, y, maxWidth)
    }
  })

  await page.getByRole('button', { name: 'Graph' }).click()
  await expect(page.locator('canvas')).toBeVisible()
  await expect
    .poll(() =>
      page.evaluate(() =>
        (window as unknown as { __graphLabels: string[] }).__graphLabels,
      ),
    )
    .toContain(name)

  expect(pageErrors).toEqual([])
})
