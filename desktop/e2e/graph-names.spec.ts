import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'
import { setNoteMode } from './noteActions'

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
  page.on('console', (message) => {
    if (message.type() === 'error') pageErrors.push(message.text())
  })
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userData) rmSync(userData, { recursive: true, force: true })
})

test('created graph names persist when the renderer reloads', async () => {
  const name = `saved-graph-${Date.now().toString(36)}`
  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await page.getByRole('button', { name: '+ New graph' }).click()
  const nameField = page.getByRole('textbox', { name: /Graph name/ }).last()
  await nameField.fill(name)
  await nameField.press('Enter')

  await page.reload()
  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await expect(page.getByRole('textbox', { name: /Graph name/ }).last()).toHaveValue(name)
})

test('graph paints names only for linked nodes and hides them after unlinking', async () => {
  const name = `named-node-${Date.now().toString(36)}`
  const isolated = `isolated-${Date.now().toString(36)}`
  const source = `source-${Date.now().toString(36)}`
  let links: Record<string, string>[] = []
  await page.route('**/api/links**', async (route) => {
    const request = route.request()
    if (request.method() === 'POST') {
      const body = request.postDataJSON()
      const link = {
        id: 'graph-test-link',
        entityAType: body.entity_a_type, entityAId: body.entity_a_id,
        entityBType: body.entity_b_type, entityBId: body.entity_b_id,
      }
      links.push(link)
      await route.fulfill({ json: { data: link } })
    } else {
      const id = new URL(request.url()).searchParams.get('entity_id')
      await route.fulfill({ json: { data: links.filter((link) => !id || link.entityAId === id || link.entityBId === id) } })
    }
  })
  await page.getByRole('button', { name: 'Notes', exact: true }).click()
  const editor = page.locator('.cm-content')
  for (const label of [isolated, name, source]) {
    await page.getByRole('button', { name: '+ New' }).click()
    await expect(page.getByRole('textbox', { name: 'Note title' })).toHaveValue(/^new note \(\d+\)$/)
    await page.getByRole('textbox', { name: 'Note title' }).fill(label)
    await page.getByRole('textbox', { name: 'Note title' }).press('Enter')
    await editor.click()
    await page.keyboard.type(label)
    await expect.poll(() => page.evaluate(async (content) => {
      const rows = await window.sync.db.all('SELECT id FROM notes WHERE is_deleted = 0 AND content = ? AND title = ?', [content, content])
      return rows.length
    }, label)).toBe(1)
  }

  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await expect(page.locator('canvas')).toHaveCount(0)
  await expect(page.getByText('Link items to see them in the graph.', { exact: false })).toBeVisible()

  await page.getByRole('button', { name: 'Notes', exact: true }).click()
  await editor.click()
  await page.keyboard.press('ControlOrMeta+End')
  await page.keyboard.type(`\n[[${name}`)
  await page.getByRole('option', { name, exact: true }).click()
  expect(links).toEqual([])
  await expect.poll(() => page.evaluate(async (title) => {
    const rows = await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE title = ?', [title])
    return rows[0]?.content
  }, source)).toContain(`[[${name}]]`)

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

  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await expect(page.locator('canvas')).toBeVisible()
  await expect
    .poll(() =>
      page.evaluate(() =>
        (window as unknown as { __graphLabels: string[] }).__graphLabels,
      ),
    )
    .toContain(name)
  const labels = await page.evaluate(() => (window as unknown as { __graphLabels: string[] }).__graphLabels)
  expect(labels.some((label) => label.startsWith(source))).toBe(true)
  expect(labels).not.toContain(isolated)
  await page.screenshot({ path: join(tmpdir(), 'wab180-connected-graph.png') })

  // Remove the actual Markdown reference, then rebuild the graph from persisted content.
  await page.getByRole('button', { name: 'Notes', exact: true }).click()
  await setNoteMode(page, 'source')
  await editor.click()
  await page.keyboard.press('ControlOrMeta+A')
  await page.keyboard.type(source)
  await expect.poll(() => page.evaluate(async title => (await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE title = ?', [title]))[0]?.content, source)).toBe(source)
  await page.reload()
  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await expect(page.locator('canvas')).toHaveCount(0)
  await expect(page.getByText('Link items to see them in the graph.', { exact: false })).toBeVisible()
  await page.screenshot({ path: join(tmpdir(), 'wab180-empty-graph.png') })

  // Filtering the view never deletes the underlying notes.
  expect(await page.evaluate(async (label) => {
    const rows = await window.sync.db.all('SELECT id FROM notes WHERE is_deleted = 0 AND content = ?', [label])
    return rows.length
  }, isolated)).toBe(1)

  expect(pageErrors).toEqual([])
})
