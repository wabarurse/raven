import { _electron as electron, expect, test } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

const fixture = '# Formatting\n\n**Bold**, *italic*, ~~strike~~, ==highlight== and `inline code`.\n\n- [ ] First task\n\n> [!info] Callout\n> Helpful text.\n\n| Feature | Value |\n| --- | --- |\n| Mobile | Test |\n\n[[TZ Target#Destination|Heading alias]]\n\n![[TZ Target#Destination]]\n\nMath $E=mc^2$.\n\nA footnote[^1].\n[^1]: Footnote detail.\n\n%%Hidden comment%%\n\n#core-audit\n\nBody-only needle.'

test('core note modes, rename-safe references, search, tabs and local graph work together', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-core-'))
  const server = await startStubApi()
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
  try {
    const page = await app.firstWindow()
    const errors: string[] = []
    page.on('pageerror', error => errors.push(String(error)))
    await page.getByRole('button', { name: '+ New', exact: true }).waitFor()
    await page.evaluate(async content => {
      for (const [id, title, body] of [['core-source', 'TZ Reference', content], ['core-target', 'TZ Target', '# Destination\n\nTarget content.\n\nReferenceable paragraph. ^target-block'], ['core-isolated', 'TZ Isolated', 'Isolated body']]) {
        await window.sync.db.run('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, 0, ?, ?, 1)', [id, title, body, new Date().toISOString(), new Date().toISOString()])
      }
    }, fixture)
    await page.reload()
    await page.getByText('TZ Reference', { exact: true }).first().click()
    const mode = page.getByRole('combobox', { name: 'View mode', exact: true })
    const editor = page.locator('.notes-editor .cm-content').first()
    await mode.selectOption('read')
    await expect(editor).toHaveAttribute('contenteditable', 'false')
    await expect(page.locator('.notes-transclusion')).toContainText('Target content.')
    await expect(page.locator('.katex')).toHaveCount(1)
    await expect(editor).not.toContainText('Hidden comment')
    await expect(editor).not.toContainText('==highlight==')
    await expect(page.locator('.cm-footnote-ref').first()).toBeVisible()
    await page.screenshot({ path: join(tmpdir(), 'twozero-parity-desktop-reading.png') })
    await mode.selectOption('source')
    await expect(page.locator('.notes-transclusion')).toHaveCount(0)
    await expect(editor).toContainText('%%Hidden comment%%')
    await expect(editor).toContainText('![[TZ Target#Destination]]')
    await mode.selectOption('read')
    await page.locator('[data-wikilink-alias="Heading alias"]').click()
    const title = page.getByRole('textbox', { name: 'Note title', exact: true })
    await expect(title).toHaveValue('TZ Target')
    await page.getByRole('button', { name: 'Outline & links', exact: true }).click()
    const inspector = page.getByRole('complementary', { name: 'Note inspector' })
    await expect(inspector).toContainText('TZ Reference')
    await title.fill('TZ Renamed')
    await title.press('Enter')
    await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE id = ?', ['core-source']))[0]?.content)).toContain('[[TZ Renamed#Destination|Heading alias]]')
    await page.getByRole('button', { name: 'Back', exact: true }).click()
    await expect(title).toHaveValue('TZ Reference')
    await expect(page.locator('[data-wikilink-alias="Heading alias"]')).toHaveText('Heading alias')
    await expect(page.locator('.notes-transclusion')).toContainText('TZ Renamed')
    await page.getByRole('button', { name: 'Outline & links', exact: true }).click()
    await page.getByRole('button', { name: 'Split right', exact: true }).click()
    await expect(page.getByRole('combobox', { name: 'Split view mode', exact: true })).toBeVisible()
    await page.getByRole('button', { name: 'Close split', exact: true }).click()
    await page.getByRole('textbox', { name: 'Search notes', exact: true }).fill('Body-only needle')
    await expect(page.getByText('TZ Reference', { exact: true }).first()).toBeVisible()
    await expect(page.getByText('TZ Isolated', { exact: true })).toHaveCount(0)
    await page.getByRole('textbox', { name: 'Search notes', exact: true }).fill('')
    await page.evaluate(() => {
      const positions: Record<string, { x: number; y: number; inside: boolean }> = {}
      Object.assign(window, { __graphPositions: positions })
      const arcs = new WeakMap<CanvasRenderingContext2D, { x: number; y: number }>()
      const arc = CanvasRenderingContext2D.prototype.arc, fill = CanvasRenderingContext2D.prototype.fillText
      CanvasRenderingContext2D.prototype.arc = function(x, y, radius, start, end, counter) { arcs.set(this, { x, y }); arc.call(this, x, y, radius, start, end, counter) }
      CanvasRenderingContext2D.prototype.fillText = function(text, x, y, maxWidth) {
        const point = arcs.get(this), rect = this.canvas.getBoundingClientRect(), t = this.getTransform()
        if (point && rect.width > 0) {
          const ratio = this.canvas.width / rect.width, dx = (t.a * point.x + t.c * point.y + t.e) / ratio, dy = (t.b * point.x + t.d * point.y + t.f) / ratio
          positions[text] = { x: rect.left + dx, y: rect.top + dy, inside: dx > 20 && dx < rect.width - 20 && dy > 20 && dy < rect.height - 20 }
        }
        if (maxWidth === undefined) fill.call(this, text, x, y); else fill.call(this, text, x, y, maxWidth)
      }
    })
    await page.getByRole('button', { name: 'Local graph', exact: true }).click()
    await expect(page.getByRole('combobox', { name: 'Local graph focus', exact: true })).toHaveValue('note:core-source')
    await expect(page.locator('canvas')).toBeVisible()
    await expect(page.getByText('2 items · 1 links')).toBeVisible()
    await page.getByRole('checkbox', { name: 'Tags', exact: true }).check()
    await expect(page.getByText('3 items · 2 links')).toBeVisible()
    const targetPosition = () => page.evaluate(() => (window as unknown as { __graphPositions: Record<string, { x: number; y: number; inside: boolean }> }).__graphPositions['TZ Renamed'])
    let previous: { x: number; y: number } | undefined
    await expect.poll(async () => { const current = await targetPosition(); const stable = current?.inside && previous && Math.hypot(current.x - previous.x, current.y - previous.y) < 1; previous = current; return !!stable }).toBe(true)
    await page.screenshot({ path: join(tmpdir(), 'twozero-parity-desktop-graph.png') })
    const point = await targetPosition()
    await page.mouse.click(point.x, point.y)
    await expect(page.getByRole('textbox', { name: 'Note title', exact: true })).toHaveValue('TZ Renamed')
    await page.getByRole('button', { name: 'Back', exact: true }).click()
    await expect(page.getByRole('textbox', { name: 'Note title', exact: true })).toHaveValue('TZ Reference')
    await page.getByRole('button', { name: 'Local graph', exact: true }).click()
    await page.reload()
    await page.getByRole('button', { name: 'Graph', exact: true }).click()
    await expect(page.getByRole('checkbox', { name: 'Tags', exact: true })).toBeChecked()
    await page.getByRole('button', { name: 'Notes', exact: true }).click()
    await expect(page.getByRole('tab', { name: 'TZ Reference', exact: true })).toHaveAttribute('aria-selected', 'true')
    await page.route('**/api/**', route => route.abort('internetdisconnected'))
    await page.reload()
    await expect(page.getByRole('textbox', { name: 'Note title', exact: true })).toHaveValue('TZ Reference')
    await page.getByRole('button', { name: 'Outline & links', exact: true }).click()
    await expect(page.getByRole('complementary', { name: 'Note inspector' })).toContainText('Related items are unavailable offline.')
    await expect(page.locator('.notes-transclusion')).toContainText('Target content.')
    await page.getByRole('button', { name: 'Local graph', exact: true }).click()
    await expect(page.locator('canvas')).toBeVisible()
    expect(errors).toEqual([])
  } finally { await app.close(); await stopStubApi(server); rmSync(userData, { recursive: true, force: true }) }
})

test('formatting shortcuts stay in the editor and undo without opening global UI', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-commands-'))
  const server = await startStubApi()
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
  try {
    const page = await app.firstWindow()
    const errors: string[] = []; page.on('pageerror', error => errors.push(String(error)))
    await page.getByRole('button', { name: '+ New', exact: true }).click()
    const editor = page.locator('.cm-content')
    await page.getByRole('combobox', { name: 'View mode', exact: true }).selectOption('source')
    await editor.click(); await page.keyboard.type('Selected words')
    await page.keyboard.press('ControlOrMeta+A'); await page.keyboard.press('ControlOrMeta+B')
    await expect(editor).toHaveText('**Selected words**')
    await page.keyboard.press('ControlOrMeta+Z')
    await expect(editor).toHaveText('Selected words')
    await page.keyboard.press('ControlOrMeta+A'); await page.keyboard.press('ControlOrMeta+I')
    await expect(editor).toHaveText('*Selected words*')
    await page.keyboard.press('ControlOrMeta+K')
    await expect(editor).toContainText('[Selected words](https://)')
    await expect(page.getByRole('dialog')).toHaveCount(0)
    await page.keyboard.press('ControlOrMeta+E')
    await expect(page.getByRole('combobox', { name: 'View mode', exact: true })).toHaveValue('read')
    await expect(editor).toHaveAttribute('contenteditable', 'false')
    await page.getByRole('button', { name: '+ New', exact: true }).click()
    await expect(page.getByRole('textbox', { name: 'Note title', exact: true })).toHaveValue('new note (2)')
    await page.getByRole('combobox', { name: 'View mode', exact: true }).selectOption('source')
    await editor.click(); await page.keyboard.type('```')
    await expect(editor).toHaveText('```\n```', { useInnerText: true })
    await page.keyboard.press('Enter'); await page.keyboard.type('const value = 1')
    await page.keyboard.press('ControlOrMeta+Enter'); await page.keyboard.type('After code')
    await expect(editor).toHaveText('```\nconst value = 1\n```\nAfter code', { useInnerText: true })
    expect(errors).toEqual([])
  } finally { await app.close(); await stopStubApi(server); rmSync(userData, { recursive: true, force: true }) }
})
