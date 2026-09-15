// WAB-224 — the mouse can place the cursor on a soft-wrapped row.
//
// The note body is a centred column narrower than the editor. A wrapped row
// fills that column, so "click after the end of this line" lands beside the
// text, in the editor's margin. That margin used to belong to the scroller,
// which CodeMirror does not listen on: the click did nothing and the cursor
// stayed where it was. An Enter-made line is short, so the same click hits the
// column and works — exactly the asymmetry the ticket describes. The column is
// now horizontal padding of `.cm-content`, so margin clicks reach CodeMirror
// and resolve to the nearest position on the clicked row.
import { _electron as electron, expect, test, type ElectronApplication } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

declare global {
  interface Window {
    sync: { db: { all: <T>(sql: string, params?: unknown[]) => Promise<T[]> } }
  }
}

type Row = { top: number; bottom: number; left: number; right: number }

/** The live CodeMirror view behind `.cm-content` (see note-images.spec.ts). */
function editorView(): any {
  const content = document.querySelector('.cm-content') as (HTMLElement & Record<string, any>) | null
  const tile = content?.cmTile ?? content?.cmView
  const view = tile?.root?.view ?? tile?.view
  if (!view) throw new Error('CodeMirror view not found on .cm-content')
  return view
}

/** Visual rows of the `.cm-line` whose text starts with `prefix`, top to bottom. */
function visualRows(prefix: string): Row[] {
  const line = [...document.querySelectorAll('.cm-content .cm-line')].find((l) => l.textContent?.startsWith(prefix))
  if (!line) throw new Error(`no line starting with ${prefix}`)
  const range = document.createRange()
  range.selectNodeContents(line)
  const rows: Row[] = []
  for (const r of range.getClientRects()) {
    if (r.width === 0 && r.height === 0) continue
    const row = rows.find((q) => Math.abs(q.top - r.top) < 4)
    if (row) {
      row.left = Math.min(row.left, r.left); row.right = Math.max(row.right, r.right); row.bottom = Math.max(row.bottom, r.bottom)
    } else rows.push({ top: r.top, bottom: r.bottom, left: r.left, right: r.right })
  }
  return rows.sort((a, b) => a.top - b.top)
}

test('clicking beside a soft-wrapped row puts the cursor on that row', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-wrapped-cursor-'))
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
    const token = `wab224-${Date.now().toString(36)}`
    const paragraph = Array.from({ length: 45 }, (_, i) => `${token}w${i}`).join(' ')
    const editor = page.locator('.cm-content')
    const ev = (fn: string) => page.evaluate(`(${editorView.toString()})();(${visualRows.toString()});(${fn})`) as Promise<any>
    const cursor = () => page.evaluate(`(() => { const view = (${editorView.toString()})(); const range = view.state.selection.main; const coords = view.coordsAtPos(range.head, range.assoc || 1); return { head: range.head, caretTop: coords ? coords.top : null } })()`) as Promise<{ head: number; caretTop: number | null }>
    const rows = () => page.evaluate(`(${visualRows.toString()})(${JSON.stringify(token)})`) as Promise<Row[]>
    const posAt = (x: number, y: number) => page.evaluate(`(${editorView.toString()})().posAtCoords({ x: ${x}, y: ${y} })`) as Promise<number>
    const saved = () => page.evaluate(async (prefix) => {
      const notes = await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE is_deleted = 0 AND content LIKE ?', [`%${prefix}%`])
      return notes.map((note) => note.content)
    }, token)
    void ev

    await page.getByRole('button', { name: '+ New' }).click()
    await editor.click()
    await page.keyboard.type(`Intro line\n\n${paragraph}\n\nLast line.`)
    await expect.poll(saved).toEqual([`Intro line\n\n${paragraph}\n\nLast line.`])

    const wrapped = await rows()
    expect(wrapped.length).toBeGreaterThanOrEqual(3) // the paragraph really wraps
    const margin = 24 // well outside the text column, inside the editor

    for (let index = 1; index < wrapped.length; index++) {
      const row = wrapped[index]
      const y = (row.top + row.bottom) / 2
      // What a click on the row's last / first character would give.
      const endOfRow = await posAt(row.right - 1, y)
      const startOfRow = await posAt(row.left + 1, y)
      expect(endOfRow).toBeGreaterThan(startOfRow)

      // Park the cursor on the first line so a no-op click is detectable.
      await page.locator('.cm-content .cm-line').first().click({ position: { x: 4, y: 8 } })
      await page.mouse.click(row.right + margin, y)
      await expect.poll(cursor, `row ${index + 1}: click after its end`).toEqual({ head: endOfRow, caretTop: expect.closeTo(row.top, 0) })

      await page.locator('.cm-content .cm-line').first().click({ position: { x: 4, y: 8 } })
      await page.mouse.click(row.left - margin, y)
      await expect.poll(cursor, `row ${index + 1}: click before its start`).toEqual({ head: startOfRow, caretTop: expect.closeTo(row.top, 0) })
    }

    // Typing after a margin click edits the clicked row, and it persists.
    const second = wrapped[1]
    const y = (second.top + second.bottom) / 2
    const endOfSecond = await posAt(second.right - 1, y)
    const before = await page.evaluate(`(${editorView.toString()})().state.doc.toString()`) as string
    await page.mouse.click(second.right + margin, y)
    await page.keyboard.type('X')
    await expect.poll(saved).toEqual([before.slice(0, endOfSecond) + 'X' + before.slice(endOfSecond)])
    await page.screenshot({ path: join(tmpdir(), 'wab224-wrapped-line-cursor.png') })
    expect(errors).toEqual([])
  } finally {
    await app?.close()
    await stopStubApi(server)
    rmSync(userData, { recursive: true, force: true })
  }
})
