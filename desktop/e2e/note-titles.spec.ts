import { _electron as electron, expect, test, type ElectronApplication } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

test('note titles persist independently of the body and label graph nodes', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-titles-'))
  const server = await startStubApi()
  let app: ElectronApplication | undefined
  try {
    app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')],
      env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
    const page = await app.firstWindow()
    const errors: string[] = []
    page.on('pageerror', error => errors.push(String(error)))
    page.on('console', message => {
      if (message.type() === 'error' && !/sync|fetch|ECONNREFUSED|net::ERR|localhost:8080/i.test(message.text())) errors.push(message.text())
    })
    await page.route('**/api/hnotes', route => route.fulfill({ json: { data: [
      { id: 'drawing', title: 'Named sketchbook', isPinned: false, previewUrl: null, createdAt: '2026', updatedAt: '2026' },
    ] } }))
    const name = `Atlas project ${Date.now()}`
    const content = `Body for ${name}`
    const editor = page.locator('.cm-content')
    const title = page.getByRole('textbox', { name: 'Note title', exact: true })
    await page.getByRole('button', { name: '+ New' }).click()
    await expect(title).toHaveValue(/^new note \(\d+\)$/)
    await title.fill(name)
    await title.press('Enter')
    await editor.click()
    await page.keyboard.type(content)
    await expect.poll(() => page.evaluate(async (body) => window.sync.db.all('SELECT title, content FROM notes WHERE is_deleted = 0 AND content = ?', [body]), content))
      .toEqual([{ title: name, content }])
    await page.getByRole('button', { name: '+ New' }).click()
    await expect(title).toHaveValue(/^new note \(\d+\)$/)
    const previousDefault = await title.inputValue()
    await page.getByRole('button', { name: '+ New' }).click()
    await expect(title).toHaveValue(/^new note \(\d+\)$/)
    await expect(title).not.toHaveValue(previousDefault)
    await title.fill('   ')
    await title.press('Enter')
    await expect(title).toHaveValue(/^new note \(\d+\)$/)
    await page.getByText(name, { exact: true }).first().click()
    await expect(title).toHaveValue(name)
    // Graphs display only linked entities; keep this note connected to the Hnote fixture.
    const noteId = await page.evaluate(async (body) => {
      const rows = await window.sync.db.all<{ id: string }>('SELECT id FROM notes WHERE is_deleted = 0 AND content = ?', [body])
      return rows[0].id
    }, content)
    await page.route('**/api/links**', route => route.fulfill({ json: { data: [
      { id: 'title-graph-link', entityAType: 'note', entityAId: noteId, entityBType: 'hnote', entityBId: 'drawing' },
    ] } }))
    await page.reload()
    await page.getByText(name, { exact: true }).first().click()
    await expect(title).toHaveValue(name)
    await expect(editor).toContainText(content)
    await page.screenshot({ path: join(tmpdir(), 'wab216-note-title.png') })
    await page.evaluate(() => {
      const labels: string[] = []
      Object.assign(window, { paintedTitles: labels })
      const fillText = CanvasRenderingContext2D.prototype.fillText
      CanvasRenderingContext2D.prototype.fillText = function (text, x, y, maxWidth) {
        labels.push(text)
        return maxWidth === undefined ? fillText.call(this, text, x, y) : fillText.call(this, text, x, y, maxWidth)
      }
    })
    await page.getByRole('button', { name: 'Graph', exact: true }).click()
    const painted = () => page.evaluate(() => (window as unknown as { paintedTitles: string[] }).paintedTitles)
    await expect.poll(painted).toContain(name)
    await expect.poll(painted).toContain('Named sketchbook')
    expect(await painted()).not.toContain(content)
    await page.screenshot({ path: join(tmpdir(), 'wab216-graph-titles.png') })
    expect(errors).toEqual([])
  } finally {
    await app?.close()
    await stopStubApi(server)
    rmSync(userData, { recursive: true, force: true })
  }
})
