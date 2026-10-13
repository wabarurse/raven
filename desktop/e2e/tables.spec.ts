// Obsidian-style tables in live preview (v1 Electron; the widget is shared
// with desktop v2 through the @v1 alias): no toolbar under the table, a cell
// shows its source while focused, Tab adds a row at the end, and the row/
// column operations are a right-click menu — here the widget's own DOM menu.
import { _electron as electron, expect, test } from '@playwright/test'
import type { ElectronApplication, Page } from '@playwright/test'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import type { Server } from 'http'
import { startStubApi, stopStubApi } from './stubApi'
import { tableNavigationTests } from '../../tests/tableNavigation'

const MAIN_ENTRY = resolve(__dirname, '..', 'out', 'main', 'index.js')
const TOKEN = `tz-table-${Date.now()}`

let app: ElectronApplication
let page: Page
let userData: string
let stubApi: Server | null = null
const pageErrors: string[] = []

test.beforeAll(async () => {
  if (!existsSync(MAIN_ENTRY)) throw new Error(`Built app not found at ${MAIN_ENTRY} — run \`npm run test:e2e\` (it builds first).`)
  userData = mkdtempSync(join(tmpdir(), 'twozero-e2e-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({ args: [MAIN_ENTRY], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  await expect(page.getByRole('button', { name: '+ New', exact: true })).toBeVisible()
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userData) rmSync(userData, { recursive: true, force: true })
})

/** The note's EditorView, from the DOM node CodeMirror hangs it on. */
function editorView(): { state: { doc: { toString(): string; length: number } }; dispatch: (spec: unknown) => void } {
  const content = document.querySelector('.cm-content') as (HTMLElement & Record<string, any>) | null
  const tile = content?.cmTile ?? content?.cmView
  const view = tile?.root?.view ?? tile?.view
  if (!view) throw new Error('CodeMirror view not found on .cm-content')
  return view
}
const appendMarkdown = (markdown: string) => page.evaluate(`(() => { const view = (${editorView.toString()})(); view.dispatch({ changes: { from: view.state.doc.length, insert: ${JSON.stringify(markdown)} }, selection: { anchor: 0 } }) })()`)
const persisted = () => page.evaluate(async (token) => {
  const rows = (await (window as unknown as { sync: { db: { all: (sql: string) => Promise<{ content: string }[]> } } }).sync.db.all('SELECT content FROM notes WHERE is_deleted = 0'))
  return rows.map((r) => r.content).find((c) => c.includes(token)) ?? null
}, TOKEN)

test('a table edits in place with a right-click menu and no toolbar', async () => {
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await appendMarkdown(`${TOKEN}\n\n| Name | Value |\n| --- | --- |\n| **bold** | plain |\n\nafter`)
  const widget = page.locator('.notes-table-widget')
  await expect(widget).toBeVisible()
  await expect(widget.locator('.notes-table-tools, button')).toHaveCount(0)
  await expect(widget.locator('[data-cell="1:0"] strong')).toHaveText('bold')

  const bold = widget.locator('[data-cell="1:0"]')
  await bold.click()
  await expect(bold).toHaveAttribute('contenteditable', 'true')
  await expect(bold).toHaveText('**bold**')
  await page.keyboard.press('End')
  await page.keyboard.type(' x')
  await page.keyboard.press('Tab')
  await expect(widget.locator('[data-cell="1:1"]')).toBeFocused()
  await expect(widget.locator('[data-cell="1:0"]')).toHaveText('bold x')
  await page.keyboard.press('Tab') // last cell → a new row
  await expect(widget.locator('[data-cell="2:0"]')).toBeFocused()
  await page.keyboard.press('Escape')
  await expect.poll(persisted, { timeout: 5_000 }).toBe(`${TOKEN}\n\n| Name | Value |\n| --- | --- |\n| **bold** x | plain |\n|  |  |\n\nafter`)

  // The DOM context menu: a real menu with the operations, disabled where they make no sense.
  await widget.locator('[data-cell="0:0"]').click({ button: 'right' })
  const menu = page.getByRole('menu', { name: 'Table' })
  await expect(menu).toBeVisible()
  await expect(menu.getByRole('menuitem')).toHaveCount(13)
  await expect(menu.getByRole('menuitem', { name: 'Insert row above' })).toBeDisabled()
  await expect(menu.getByRole('menuitem', { name: 'Move column left' })).toBeDisabled()
  await menu.getByRole('menuitem', { name: 'Delete column' }).click()
  await expect(menu).toHaveCount(0)
  await expect(widget.locator('th')).toHaveCount(1)
  await expect.poll(persisted, { timeout: 5_000 }).toBe(`${TOKEN}\n\n| Value |\n| --- |\n| plain |\n|  |\n\nafter`)
  await widget.locator('[data-cell="2:0"]').click({ button: 'right' })
  await page.getByRole('menu', { name: 'Table' }).getByRole('menuitem', { name: 'Delete row' }).click()
  await expect.poll(persisted, { timeout: 5_000 }).toBe(`${TOKEN}\n\n| Value |\n| --- |\n| plain |\n\nafter`)
  // Escape closes an open menu without touching the table.
  await widget.locator('[data-cell="1:0"]').click({ button: 'right' })
  await expect(page.getByRole('menu', { name: 'Table' })).toBeVisible()
  await page.keyboard.press('Escape')
  await expect(page.getByRole('menu', { name: 'Table' })).toHaveCount(0)
  await expect(widget.locator('tr')).toHaveCount(2)

  expect(pageErrors, `renderer pageerror(s): ${pageErrors.join('\n')}`).toEqual([])
})

let navigationTitle = ''
tableNavigationTests(test, expect, {
  page: () => page,
  open: async (doc) => {
    navigationTitle = `${TOKEN}-${Date.now()}`
    await page.evaluate(async ({ id, content }) => {
      const now = new Date().toISOString()
      const db = (window as unknown as { sync: { db: { run: (sql: string, params: string[]) => Promise<void> } } }).sync.db
      await db.run('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, 0, ?, ?, 1)', [id, id, content, now, now])
    }, { id: navigationTitle, content: doc })
    await page.reload()
    await page.getByRole('button', { name: navigationTitle, exact: true }).first().click()
    await expect(page.getByRole('textbox', { name: 'Note title', exact: true }).first()).toHaveValue(navigationTitle)
  },
  content: () => page.evaluate(async (title) => {
    const db = (window as unknown as { sync: { db: { all: (sql: string, params: string[]) => Promise<{ content: string }[]> } } }).sync.db
    return (await db.all('SELECT content FROM notes WHERE title = ? AND is_deleted = 0', [title]))[0]?.content
  }, navigationTitle),
})

test.afterEach(() => expect(pageErrors).toEqual([]))
