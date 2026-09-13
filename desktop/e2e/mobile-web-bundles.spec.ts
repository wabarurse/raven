import { _electron as electron, expect, test } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { GRAPH_HTML } from '../../shared/graph/src/generated/graphHtml'
import { NOTES_HTML } from '../../mobile/src/generated/notesHtml'

test('mobile note reports editing focus and applies native toolbar commands without a software keyboard', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-mobile-toolbar-'))
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
  try {
    const page = await app.firstWindow()
    await page.goto('about:blank')
    await page.setViewportSize({ width: 390, height: 720 })
    const errors: string[] = []
    page.on('pageerror', error => errors.push(String(error)))
    await page.evaluate(() => {
      const messages: Record<string, unknown>[] = []
      Object.assign(window, { __messages: messages, ReactNativeWebView: { postMessage: (raw: string) => messages.push(JSON.parse(raw)) } })
    })
    await page.setContent(NOTES_HTML)
    const messages = () => page.evaluate(() => (window as unknown as { __messages: Record<string, unknown>[] }).__messages)
    const send = (message: unknown) => page.evaluate(payload => window.dispatchEvent(new MessageEvent('message', { data: JSON.stringify(payload) })), message)
    await expect.poll(messages).toContainEqual({ type: 'ready' })
    const state = { type: 'state', noteId: 'toolbar', title: 'Toolbar audit', content: 'Select these words', notes: [], mode: 'live', theme: 'dark', version: 0 }
    await send(state)
    const editor = page.locator('.notes-editor > .cm-editor .cm-content').first()
    const editing = async () => (await messages()).filter(message => message.type === 'editing').at(-1)?.editing
    const changedContent = async () => (await messages()).filter(message => message.type === 'change').at(-1)?.content
    await expect(editor).toBeVisible()
    // All mobile footer controls are native; the WebView must never duplicate them.
    await expect(page.getByRole('toolbar', { name: 'Formatting' })).toBeHidden()
    await editor.click()
    await expect.poll(editing).toBe(true)
    await page.keyboard.press('ControlOrMeta+Home')
    await page.keyboard.press('ControlOrMeta+Shift+End')
    await send({ type: 'command', name: 'bold' })
    await expect.poll(changedContent).toBe('**Select these words**')
    await expect(editor).toBeFocused()
    await send({ type: 'command', name: 'undo' })
    await expect.poll(changedContent).toBe('Select these words')
    await send({ type: 'command', name: 'redo' })
    await expect.poll(changedContent).toBe('**Select these words**')
    // Native keyboard layout changes must not end the editing session.
    await page.setViewportSize({ width: 390, height: 380 })
    await expect.poll(editing).toBe(true)
    await send({ type: 'blur' })
    await expect(editor).not.toBeFocused()
    await expect.poll(editing).toBe(false)
    await page.setViewportSize({ width: 390, height: 720 })
    await send({ type: 'command', name: 'bold' })
    await expect(editor).toBeFocused()
    await expect.poll(editing).toBe(true)
    await send({ type: 'blur' })
    await expect.poll(editing).toBe(false)
    const title = page.getByRole('textbox', { name: 'Note title', exact: true })
    await title.focus()
    await expect.poll(editing).toBe(true)
    await title.press('Enter')
    await expect.poll(editing).toBe(false)
    await send({ ...state, mode: 'source', version: 20 })
    await expect.poll(editing).toBe(false)
    await editor.click()
    await expect.poll(editing).toBe(true)
    await send({ ...state, mode: 'read', version: 21 })
    await expect.poll(editing).toBe(false)
    await expect(editor).toHaveAttribute('contenteditable', 'false')
    await send({ ...state, mode: 'live', noteId: 'next-note', version: 0 })
    await expect(editor).not.toBeFocused()
    expect(errors).toEqual([])
  } finally { await app.close(); rmSync(userData, { recursive: true, force: true }) }
})

for (const bundle of ['graph', 'notes'] as const) test('mobile ' + bundle + ' bundle boots and handles the native bridge offline', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-mobile-bundle-'))
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
  try {
    const page = await app.firstWindow()
    await page.goto('about:blank')
    const errors: string[] = []
    page.on('pageerror', error => errors.push(String(error)))
    await page.evaluate(() => {
      const w = window as unknown as { ReactNativeWebView: { postMessage: (message: string) => void }; __messages: Record<string, unknown>[]; __labels: string[] }
      w.__messages = []; w.__labels = []
      w.ReactNativeWebView = { postMessage: message => w.__messages.push(JSON.parse(message)) }
      const positions: Record<string, { x: number; y: number }> = {}
      Object.assign(window, { __positions: positions })
      const arcs = new WeakMap<CanvasRenderingContext2D, { x: number; y: number }>()
      const arc = CanvasRenderingContext2D.prototype.arc
      CanvasRenderingContext2D.prototype.arc = function(x, y, radius, start, end, counter) { arcs.set(this, { x, y }); arc.call(this, x, y, radius, start, end, counter) }
      const original = CanvasRenderingContext2D.prototype.fillText
      CanvasRenderingContext2D.prototype.fillText = function (text, x, y, maxWidth) {
        w.__labels.push(text)
        const center = arcs.get(this), rect = this.canvas.getBoundingClientRect()
        if (center && rect.width > 0) { const transform = this.getTransform(), ratio = this.canvas.width / rect.width; positions[text] = { x: rect.left + (transform.a * center.x + transform.c * center.y + transform.e) / ratio, y: rect.top + (transform.b * center.x + transform.d * center.y + transform.f) / ratio } }
        if (maxWidth === undefined) original.call(this, text, x, y); else original.call(this, text, x, y, maxWidth)
      }
    })
    await page.setContent(bundle === 'graph' ? GRAPH_HTML : NOTES_HTML)
    const messages = () => page.evaluate(() => (window as unknown as { __messages: Record<string, unknown>[] }).__messages)
    await expect.poll(messages).toContainEqual({ type: 'ready' })
    const send = (payload: unknown) => page.evaluate(message => window.dispatchEvent(new MessageEvent('message', { data: JSON.stringify(message) })), payload)
    if (bundle === 'graph') {
      await send({ type: 'props', nodes: [{ id: 'note:a', type: 'note', label: 'Mobile Alpha', val: 2 }, { id: 'note:b', type: 'note', label: 'Mobile Beta', val: 2 }], links: [{ source: 'note:a', target: 'note:b' }], width: 390, height: 650 })
      await expect(page.locator('canvas').first()).toBeVisible()
      await expect.poll(() => page.evaluate(() => (window as unknown as { __labels: string[] }).__labels)).toContain('Mobile Alpha')
      expect(await page.locator('canvas').first().evaluate(canvas => canvas.getBoundingClientRect().width)).toBe(390)
      await expect.poll(async () => {
        const point = await page.evaluate(() => (window as unknown as { __positions: Record<string, { x: number; y: number }> }).__positions['Mobile Alpha'])
        if (point && point.x > 15 && point.x < 375 && point.y > 15 && point.y < 635) await page.mouse.click(point.x, point.y)
        return messages()
      }).toContainEqual({ type: 'nodeClick', id: 'note:a' })
    } else {
      await page.setViewportSize({ width: 390, height: 844 })
      const svg = btoa('<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32"><rect width="32" height="32" fill="green"/></svg>')
      const mediaUrl = 'https://example.test/api/files/00000000-0000-0000-0000-000000000001/content'
      const content = '# Mobile\n\n**Bold** and ==highlight==\n\n- [ ] Task\n\n> [!info] Note\n> Callout body\n\nMath $E=mc^2$.\n\n[[Target]]\n\n| Name | Value |\n| --- | --- |\n| Row | One |' + '\n\n![photo](' + mediaUrl + ')'
      await page.evaluate(base64 => { const bridge = window.ReactNativeWebView!; const original = bridge.postMessage; bridge.postMessage = message => { original(message); const request = JSON.parse(message); if (request.type === 'attachment-load') window.dispatchEvent(new MessageEvent('message', { data: JSON.stringify({ type: 'attachment-result', requestId: request.requestId, base64, mime: 'image/svg+xml', name: 'photo.svg' }) })) } }, svg)
      const state = { type: 'state', noteId: 'a', title: 'Mobile', content, notes: [{ id: 'a', title: 'Mobile', content }, { id: 'b', title: 'Target', content: '# Destination\nTarget body' }], mode: 'read', theme: 'dark', version: 0 }
      await send(state)
      const title = page.getByRole('textbox', { name: 'Note title', exact: true })
      await expect(title).toHaveValue('Mobile')
      await title.fill('Renamed mobile note')
      await title.press('Enter')
      await expect.poll(messages).toContainEqual({ type: 'rename', title: 'Renamed mobile note' })
      await expect(page.locator('.cm-content').first()).toContainText('highlight')
      await expect(page.locator('.cm-task-checkbox')).toHaveCount(1)
      await expect(page.locator('[data-wikilink-target="Target"]')).toBeVisible()
      await expect(page.locator('.katex')).toHaveCount(1)
      await expect(page.locator('.katex-html')).toBeHidden()
      await expect(page.locator('.cm-content').first()).toHaveAttribute('contenteditable', 'false')
      await expect(page.locator('img.cm-file-embed-img')).toBeVisible()
      await expect.poll(() => page.locator('img.cm-file-embed-img').evaluate((image: HTMLImageElement) => image.naturalWidth)).toBe(32)
      await expect(page.locator('.cm-file-embed-resize')).toHaveCount(0)
      await page.screenshot({ path: join(tmpdir(), 'twozero-parity-mobile-editor.png') })
      await page.locator('[data-wikilink-target="Target"]').click()
      await expect.poll(messages).toContainEqual({ type: 'navigate', noteId: 'b', offset: 0 })
      await send({ ...state, mode: 'source' })
      await expect(page.locator('.cm-content').first()).toContainText('==highlight==')
      await page.locator('.cm-content').first().click()
      await page.keyboard.press('ControlOrMeta+End')
      await page.keyboard.type('\nPersisted edit')
      await expect.poll(async () => (await messages()).filter(m => m.type === 'change').at(-1)?.content).toContain('Persisted edit')
      await expect(page.locator('.cm-content').first()).toBeFocused()
      await send({ type: 'blur' })
      await expect(page.locator('.cm-content').first()).not.toBeFocused()
      await send({ ...state, mode: 'live', version: 0 })
      await expect(page.locator('.cm-content').first()).toContainText('Persisted edit')
      await expect(page.getByRole('textbox', { name: 'Table row 2 column 2' })).toBeVisible()
      await page.getByRole('textbox', { name: 'Table row 2 column 2' }).fill('Changed')
      await page.getByRole('textbox', { name: 'Table row 2 column 2' }).press('Tab')
      await expect.poll(async () => (await messages()).filter(m => m.type === 'change').at(-1)?.content).toContain('| Row | Changed |')
    }
    expect(errors).toEqual([])
    expect((await messages()).filter(m => m.type === 'error')).toEqual([])
  } finally { await app.close(); rmSync(userData, { recursive: true, force: true }) }
})
