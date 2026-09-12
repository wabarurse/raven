import { _electron as electron, expect, test, type ElectronApplication } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

test('select all stays inside the current note, including after a sidebar selection', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-select-all-'))
  const server = await startStubApi()
  let app: ElectronApplication | undefined
  try {
    app = await electron.launch({
      args: [resolve(__dirname, '../out/main/index.js')],
      env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' },
    })
    const page = await app.firstWindow()
    const errors: string[] = []
    page.on('pageerror', (error) => errors.push(String(error)))
    page.on('console', (message) => {
      if (message.type() === 'error' && !/sync|fetch|ECONNREFUSED|net::ERR|localhost:8080/i.test(message.text())) errors.push(message.text())
    })
    const token = `select-all-${Date.now()}`
    const title = `${token} first`
    const body = `${title}\nSecond line\nFinal line`
    const other = `${token} untouched`
    const editor = page.locator('.cm-content')
    const selected = () => page.evaluate(() => {
      const selection = window.getSelection()
      const content = document.querySelector('.cm-content')
      return {
        // Chromium includes a final line break for CodeMirror's block lines.
        text: selection?.toString().trimEnd(),
        inside: !!selection && !!content && content.contains(selection.anchorNode) && content.contains(selection.focusNode),
      }
    })
    const saved = () => page.evaluate(async (prefix) => {
      const rows = await window.sync.db.all<{ content: string }>(
        'SELECT content FROM notes WHERE is_deleted = 0 AND content LIKE ? ORDER BY content', [`%${prefix}%`],
      )
      return rows.map((row) => row.content)
    }, token)

    await page.getByRole('button', { name: '+ New' }).click()
    await editor.click()
    await page.getByRole('textbox', { name: 'Note title' }).fill(title)
    await page.getByRole('textbox', { name: 'Note title' }).press('Enter')
    await editor.click()
    await page.keyboard.type(body)
    await page.keyboard.press('ControlOrMeta+A')
    await expect.poll(selected).toEqual({ text: body, inside: true })

    await page.getByRole('button', { name: '+ New' }).click()
    await editor.click()
    await page.keyboard.type(other)
    await expect.poll(saved).toEqual([body, other])
    // Selecting a note from the list leaves focus outside CodeMirror.
    await page.getByText(title, { exact: true }).first().click()
    await expect(editor).toContainText('Second line')
    await page.keyboard.press('ControlOrMeta+A')
    await expect.poll(selected).toEqual({ text: body, inside: true })
    await page.keyboard.press('ControlOrMeta+A')
    await expect.poll(selected).toEqual({ text: body, inside: true })
    await page.screenshot({ path: join(tmpdir(), 'wab215-note-select-all.png') })

    // A real edit must replace the note, not append or affect another note.
    const replacement = `${token} replacement`
    await page.keyboard.type(replacement)
    await expect.poll(saved).toEqual([replacement, other].sort())
    await page.keyboard.press('ControlOrMeta+Z')
    await expect.poll(saved).toEqual([body, other])

    // The in-note find field retains its own native select-all behavior.
    await page.keyboard.press('ControlOrMeta+F')
    const find = page.getByRole('textbox', { name: 'Find in note' })
    await find.fill('Second')
    await page.keyboard.press('ControlOrMeta+A')
    expect(await find.evaluate((element: HTMLInputElement) => [element.selectionStart, element.selectionEnd])).toEqual([0, 6])
    await page.keyboard.type('Final')
    await expect(find).toHaveValue('Final')
    await expect.poll(saved).toEqual([body, other])
    expect(errors).toEqual([])
  } finally {
    await app?.close()
    await stopStubApi(server)
    rmSync(userData, { recursive: true, force: true })
  }
})
