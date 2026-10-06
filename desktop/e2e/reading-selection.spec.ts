// Reading view is for reading AND copying: dragging across text must select it
// and the selection must be painted (strata-editor's read-mode theme makes
// `::selection` transparent, which looked like "can't highlight").
import { _electron as electron, expect, test } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'
import { setNoteMode } from './noteActions'

test('dragging across text in reading view shows the selection', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-read-select-'))
  const server = await startStubApi()
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
  try {
    const page = await app.firstWindow()
    const errors: string[] = []
    page.on('pageerror', error => errors.push(String(error)))
    const token = String(Date.now()), title = 'Read select ' + token, sentence = `Highlight ${token} while reading.`
    await page.getByRole('button', { name: '+ New', exact: true }).waitFor()
    await page.evaluate(async ([id, noteTitle, content]) => {
      await window.sync.db.run('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, 0, ?, ?, 1)', [id, noteTitle, content, new Date().toISOString(), new Date().toISOString()])
    }, ['read-select-' + token, title, sentence + '\n\nSecond paragraph.'])
    await page.reload()
    await page.getByText(title, { exact: true }).first().click()
    const editor = page.locator('.notes-editor .cm-content').first()
    await setNoteMode(page, 'read')
    await expect(editor).toHaveAttribute('contenteditable', 'false')

    const line = editor.locator('.cm-line', { hasText: sentence })
    const box = (await line.boundingBox())!
    const clip = { x: box.x, y: box.y, width: box.width, height: box.height }
    const before = await page.screenshot({ clip })
    await page.mouse.move(box.x + 2, box.y + box.height / 2)
    await page.mouse.down()
    await page.mouse.move(box.x + box.width - 2, box.y + box.height / 2, { steps: 8 })
    await page.mouse.up()

    await expect.poll(() => page.evaluate(() => window.getSelection()?.toString().trim())).toBe(sentence)
    await expect.poll(() => line.evaluate(element => getComputedStyle(element, '::selection').backgroundColor)).not.toMatch(/transparent|rgba\(0, 0, 0, 0\)/)
    expect((await page.screenshot({ clip })).equals(before)).toBe(false)
    expect(errors).toEqual([])
  } finally {
    await app.close()
    await stopStubApi(server)
    rmSync(userData, { recursive: true, force: true })
  }
})
