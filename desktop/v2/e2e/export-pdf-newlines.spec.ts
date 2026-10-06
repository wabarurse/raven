// WAB-194 — "export pdf doesnt show new lines": a note typed as `hello1⏎hello2`
// exported as the single line "hello1 hello2". Port of
// desktop/e2e/export-pdf-newlines.spec.ts: creates a note, types two lines,
// clicks "export pdf", and reads the lines back out of the PDF the REAL Tauri
// binary rendered (the harness runs `twozero2-desktop-v2 --print-pdf`; only the
// native save dialog is replaced by a fixed path in the data dir).
import { expect, test } from '@playwright/test'
import { existsSync, readFileSync } from 'fs'
import { binary, closeBrowser, launch, type App } from './harness'

// Text of a PDF as visual lines: pdf.js text items carry their baseline y in
// `transform[5]`; items sharing a baseline are one printed line.
async function pdfLines(path: string): Promise<string[]> {
  const pdfjs = await import('pdfjs-dist/legacy/build/pdf.mjs')
  const task = pdfjs.getDocument({ data: new Uint8Array(readFileSync(path)) })
  const doc = await task.promise
  const lines: string[] = []
  for (let p = 1; p <= doc.numPages; p++) {
    const content = await (await doc.getPage(p)).getTextContent()
    const byY = new Map<number, string[]>()
    for (const item of content.items) {
      if (!('str' in item) || !item.str.trim()) continue
      const y = Math.round(item.transform[5])
      byY.set(y, [...(byY.get(y) ?? []), item.str])
    }
    for (const y of [...byY.keys()].sort((a, b) => b - a)) {
      lines.push(byY.get(y)!.join('').replace(/\s+/g, ' ').trim())
    }
  }
  await task.destroy()
  return lines
}

let app: App
test.beforeAll(async () => {
  // A missing native build must FAIL, not skip — a skipped e2e proves nothing.
  if (!existsSync(binary)) throw new Error(`Tauri binary not found at ${binary}. Run \`npm run test:e2e\` (builds first).`)
  app = await launch()
})
test.afterAll(async () => { await app?.close(); await closeBrowser() })

test('Export PDF keeps each typed line on its own line', async () => {
  const { page } = app
  const token = `wab194-${Date.now().toString(36)}`
  const line1 = `hello1 ${token}`
  const line2 = `hello2 ${token}`

  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()
  await page.keyboard.type(line1)
  await page.keyboard.press('Enter')
  await page.keyboard.type(line2)

  // The note autosaves (debounced) into the on-device SQLite mirror as two lines.
  const persisted = () =>
    page.evaluate(async (tok) => {
      const rows = await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE is_deleted = 0 AND content LIKE ?', [`%${tok}%`])
      return rows.map((r) => r.content)
    }, token)
  await expect.poll(persisted, { timeout: 5_000 }).toEqual([`${line1}\n${line2}`])

  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  await page.getByRole('menuitem', { name: 'Export PDF…', exact: true }).click()
  await expect(page.getByText('Note exported as PDF')).toBeVisible({ timeout: 30_000 })
  const pdfPath = app.native.pdfs.at(-1)!.path
  await expect.poll(() => existsSync(pdfPath)).toBe(true)

  // The PDF must print "hello1 …" and "hello2 …" as two separate lines — not
  // glued into one "hello1 … hello2 …" line (the bug in WAB-194).
  const lines = await pdfLines(pdfPath)
  expect(lines).toContain(line1)
  expect(lines).toContain(line2)
  expect(lines.indexOf(line2)).toBe(lines.indexOf(line1) + 1)
  expect(lines.some((l) => l.includes(`${line1} ${line2}`))).toBe(false)

  // WebKit reports the benign "ResizeObserver loop completed" notice as a page error.
  const errors = app.errors.filter((e) => !e.includes('ResizeObserver loop'))
  expect(errors, `renderer pageerror(s): ${errors.join('\n')}`).toEqual([])
})
