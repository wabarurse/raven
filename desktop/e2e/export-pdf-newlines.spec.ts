// WAB-194 — "export pdf doesnt show new lines": a note typed as `hello1⏎hello2`
// exported as the single line "hello1 hello2". Drives the BUILT app: creates a
// note, types two lines, clicks "Export PDF", and reads the lines back out of the
// PDF the main process actually rendered. The native save dialog and the Finder
// reveal are stubbed in the main process so a headless run never blocks on (or
// steals focus with) a native window.
import { _electron as electron, expect, test, type ElectronApplication, type Page } from '@playwright/test'
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'fs'
import type { Server } from 'http'
import { tmpdir } from 'os'
import { join } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

declare global {
  interface Window {
    sync: { db: { all: (sql: string, params?: unknown[]) => Promise<unknown[]> } }
  }
}

const desktopDir = join(__dirname, '..')
const mainEntry = join(desktopDir, 'out', 'main', 'index.js')

let app: ElectronApplication
let page: Page
let userDataDir: string
let stubApi: Server | null = null
const pageErrors: string[] = []
const consoleErrors: string[] = []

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

test.beforeAll(async () => {
  // A missing build must FAIL, not skip — a skipped e2e proves nothing.
  if (!existsSync(mainEntry)) {
    throw new Error(`Built app not found at ${mainEntry}. Run \`npm run test:e2e\` (builds first) or \`electron-vite build\`.`)
  }
  userDataDir = mkdtempSync(join(tmpdir(), 'twozero-e2e-'))
  stubApi = await startStubApi(8080)
  app = await electron.launch({
    args: [desktopDir],
    env: { ...process.env, TWOZERO_USER_DATA_DIR: userDataDir },
  })
  page = await app.firstWindow()
  page.on('pageerror', (err) => pageErrors.push(String(err)))
  page.on('console', (msg) => {
    if (msg.type() === 'error') consoleErrors.push(msg.text())
  })
  await page.waitForLoadState('domcontentloaded')
})

test.afterAll(async () => {
  await app?.close()
  await stopStubApi(stubApi)
  if (userDataDir) rmSync(userDataDir, { recursive: true, force: true })
})

test('Export PDF keeps each typed line on its own line', async () => {
  const token = `wab194-${Date.now().toString(36)}`
  const line1 = `hello1 ${token}`
  const line2 = `hello2 ${token}`

  // Route the export to a known file: the real renderer + printToPDF still run,
  // only the OS save dialog and the "reveal in Finder" call are replaced.
  const pdfPath = join(userDataDir, 'export.pdf')
  await app.evaluate(({ dialog, shell }, filePath) => {
    dialog.showSaveDialog = async () => ({ canceled: false, filePath })
    shell.showItemInFolder = () => {}
  }, pdfPath)

  // Notes is the default view; create a fresh note and type the ticket's example.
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
      const rows = (await window.sync.db.all(
        'SELECT content FROM notes WHERE is_deleted = 0 AND content LIKE ?',
        [`%${tok}%`],
      )) as { content: string }[]
      return rows.map((r) => r.content)
    }, token)
  await expect.poll(persisted, { timeout: 5_000 }).toEqual([`${line1}\n${line2}`])

  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  await page.getByRole('menuitem', { name: 'Export PDF', exact: true }).click()
  await expect(page.getByText('Note exported as PDF')).toBeVisible()
  await expect.poll(() => existsSync(pdfPath)).toBe(true)

  // The PDF must print "hello1 …" and "hello2 …" as two separate lines — not
  // glued into one "hello1 … hello2 …" line (the bug in WAB-194).
  const lines = await pdfLines(pdfPath)
  expect(lines).toContain(line1)
  expect(lines).toContain(line2)
  expect(lines.indexOf(line2)).toBe(lines.indexOf(line1) + 1)
  expect(lines.some((l) => l.includes(`${line1} ${line2}`))).toBe(false)

  expect(pageErrors, `renderer pageerror(s): ${pageErrors.join('\n')}`).toEqual([])
  const fatalConsole = consoleErrors.filter((m) => !/sync|fetch|ECONNREFUSED|Failed to load resource|net::ERR/i.test(m))
  expect(fatalConsole, `console.error(s): ${fatalConsole.join('\n')}`).toEqual([])
})
