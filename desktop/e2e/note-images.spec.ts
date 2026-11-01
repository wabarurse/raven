// WAB-192 — images (and PDFs) in notes behave like Obsidian: a fresh embed is
// the width of the text, a drag-resize is written into the markdown as
// `![alt|width](src)` (so it survives the cursor landing on the line and
// reopening the note), and clicking an image opens a zoomable preview instead
// of collapsing the embed to its raw link.
import { expect, test, type Page } from '@playwright/test'
import { mkdirSync, readFileSync, writeFileSync } from 'fs'
import { dirname, join } from 'path'
import { fileURLToPath } from 'url'
import { closeBrowser, launch, type App } from './harness'

const here = dirname(fileURLToPath(import.meta.url))

// A 4:3 image that needs no server: an SVG data URI with no whitespace.
const SVG = `data:image/svg+xml,${encodeURIComponent(
  '<svg xmlns="http://www.w3.org/2000/svg" width="400" height="300"><rect width="400" height="300" fill="#4ade80"/></svg>',
)}`
const TOKEN = `wab192-${Date.now().toString(36)}`

let app: App
let page: Page
// WebKit reports the benign "ResizeObserver loop completed" notice as a page error.
const pageErrors = () => app.errors.filter((e) => !e.includes('ResizeObserver loop'))

test.beforeAll(async () => {
  app = await launch()
  page = app.page
})

test.afterAll(async () => {
  await app?.close()
  await closeBrowser()
})

type CmView = { state: { doc: { length: number; toString(): string } }; dispatch: (tr: unknown) => void }

/**
 * The live CodeMirror view behind `.cm-content`. CM6 hangs its content tile off
 * the DOM node (`cmTile` since @codemirror/view 6.43, `cmView` before) and the
 * root tile points back at the EditorView.
 */
function editorView(): CmView {
  // The note's own editor (not a PDF/transclusion editor nested inside it).
  const content = document.querySelector('.notes-editor > .cm-editor > .cm-scroller > .cm-content') as (HTMLElement & Record<string, any>) | null
  const tile = content?.cmTile ?? content?.cmView
  const view = tile?.root?.view ?? tile?.view
  if (!view) throw new Error('CodeMirror view not found on .cm-content')
  return view as CmView
}

const docText = () => page.evaluate(`(${editorView.toString()})().state.doc.toString()`) as Promise<string>

/** Append markdown to the open note through the editor itself (goes through autosave). */
const appendMarkdown = (markdown: string) =>
  page.evaluate(
    `(() => { const view = (${editorView.toString()})(); view.dispatch({ changes: { from: view.state.doc.length, insert: ${JSON.stringify(markdown)} }, selection: { anchor: 0 } }) })()`,
  )

/** Width of the text column (the embed's `.cm-line` minus its padding) and of the first embed. */
const widths = () =>
  page.evaluate(() => {
    const embedEl = document.querySelector('.cm-file-embed') as HTMLElement | null
    const line = (embedEl?.closest('.cm-line') ?? document.querySelector('.cm-line')) as HTMLElement
    const cs = getComputedStyle(line)
    const text = line.getBoundingClientRect().width - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight)
    const embed = embedEl?.getBoundingClientRect().width ?? 0
    return { text, embed }
  })

const persistedContents = () =>
  page.evaluate(async (token) => {
    const rows = (await window.sync.db.all('SELECT content FROM notes WHERE is_deleted = 0')) as { content: string }[]
    return rows.map((r) => r.content).filter((c) => c.includes(token))
  }, TOKEN)

async function dragHandle(dx: number, dy: number): Promise<void> {
  const handle = page.locator('.cm-file-embed .cm-file-embed-resize').first()
  await handle.scrollIntoViewIfNeeded() // raw mouse events need it on screen
  const box = (await handle.boundingBox())!
  const x = Math.round(box.x + box.width / 2)
  const y = Math.round(box.y + box.height / 2)
  await page.mouse.move(x, y)
  await page.mouse.down()
  await page.mouse.move(x + dx, y + dy, { steps: 6 })
  await page.mouse.up()
}

test('an attached image is text-width, resizes into the markdown, survives the cursor and reopening, and previews on click', async () => {
  await page.getByRole('button', { name: '+ new' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()
  await page.keyboard.type(`${TOKEN} intro`)
  await appendMarkdown(`\n\n![cat](${SVG})\n\nafter`)

  // 1. A freshly attached image is the width of the text (not a fixed thumbnail).
  const embed = page.locator('.cm-file-embed[data-embed-kind="image"]')
  await expect(embed).toBeVisible()
  const initial = await widths()
  expect(initial.text).toBeGreaterThan(320)
  expect(Math.abs(initial.embed - initial.text)).toBeLessThan(2)
  // The markdown collapses onto the image: a block widget that replaces its whole
  // line, not an image inside a (now empty) text line with widget buffers around it.
  await expect(page.locator('.cm-line .cm-file-embed')).toHaveCount(0)
  await expect(embed.locator('xpath=ancestor::div[contains(@class,"cm-file-embed-block")]')).toHaveCount(1)
  expect(await embed.evaluate((el) => !!el.closest('.cm-line'))).toBe(false)

  // 2. Clicking the image opens a zoomable preview; the markdown stays hidden.
  await embed.locator('img.cm-file-embed-img').click()
  const lightbox = page.locator('.cm-embed-lightbox')
  await expect(lightbox).toBeVisible()
  await expect(lightbox).toHaveAttribute('role', 'dialog')
  await expect(lightbox.locator('.cm-embed-lightbox-img')).toBeVisible()
  expect(await editor.innerText()).not.toContain('![cat')
  // One wheel notch is a gentle ~10% (WAB-198); a button press is the full 25% step.
  await page.mouse.wheel(0, -100)
  await expect(lightbox).toHaveAttribute('data-scale', '1.1052')
  await lightbox.locator('.cm-embed-lightbox-zoom-in').click()
  await expect(lightbox).toHaveAttribute('data-scale', '1.3815')
  await page.keyboard.press('Escape')
  await expect(lightbox).toHaveCount(0)
  await expect(embed).toBeVisible()

  // 3. Dragging the corner handle narrows the image and writes `|width` into the note.
  await dragHandle(-150, 0)
  const expected = Math.round(initial.embed - 150)
  await expect.poll(docText).toContain(`![cat|${expected}](`)
  await expect.poll(async () => Math.round((await widths()).embed)).toBe(expected)
  await expect.poll(persistedContents, { timeout: 5_000 }).toEqual([
    expect.stringContaining(`![cat|${expected}](`),
  ])

  // 4. Moving the cursor down onto the image line reveals the source but keeps
  //    the image rendered at its saved size; leaving the line keeps it too.
  await editor.locator('.cm-line').first().click()
  await page.keyboard.press('ArrowDown')
  await page.keyboard.press('ArrowDown')
  await expect.poll(() => editor.innerText()).toContain(`![cat|${expected}]`)
  await expect(embed).toBeVisible()
  expect(Math.round((await widths()).embed)).toBe(expected)
  // (The data-URI line wraps, so leave it by clicking the last line rather than
  // counting ArrowDowns.)
  await editor.locator('.cm-line').last().click()
  await expect.poll(() => editor.innerText()).not.toContain('![cat')
  await expect(embed).toBeVisible()
  expect(Math.round((await widths()).embed)).toBe(expected)

  // 5. Reopening the note (switch away, come back) restores the saved size.
  await page.getByRole('button', { name: '+ new' }).click()
  await expect(page.locator('.cm-file-embed')).toHaveCount(0)
  await page.getByText('new note (1)', { exact: true }).first().click()
  await expect(page.locator('.cm-file-embed[data-embed-kind="image"]')).toBeVisible()
  await expect.poll(async () => Math.round((await widths()).embed)).toBe(expected)
  expect(await docText()).toContain(`![cat|${expected}](`)

  expect(pageErrors(), `renderer pageerror(s): ${pageErrors().join('\n')}`).toEqual([])
})

test('a PDF embed gets the same treatment: text-width, |WxH persisted, preview button', async () => {
  await page.getByRole('button', { name: '+ new' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()
  await page.keyboard.type(`${TOKEN} pdf`)
  const pdf = 'data:application/pdf;base64,' + readFileSync(join(here, 'fixtures/attachment.pdf')).toString('base64')
  await appendMarkdown(`\n\n![📄 report.pdf](${pdf} "open:${pdf}")\n`)

  const embed = page.locator('.cm-file-embed[data-embed-kind="pdf"]')
  await expect(embed).toBeVisible()
  const initial = await widths()
  expect(Math.abs(initial.embed - initial.text)).toBeLessThan(2)
  const frame = embed.locator('.attachment-pdf.cm-file-embed-frame')
  expect(Math.round((await frame.boundingBox())!.height)).toBe(600)
  await expect(embed.locator('.cm-file-embed-caption')).toHaveText('📄 report.pdf')

  await dragHandle(-100, -200)
  const w = Math.round(initial.embed - 100)
  await expect.poll(docText).toContain(`![📄 report.pdf|${w}x400](`)
  expect(Math.round((await frame.boundingBox())!.height)).toBe(400)
  await expect.poll(persistedContents, { timeout: 5_000 }).toEqual(
    expect.arrayContaining([expect.stringContaining(`![📄 report.pdf|${w}x400](`)]),
  )

  await expect(frame).toHaveAttribute('data-ready', 'true')
  await embed.getByRole('button', { name: 'open preview', exact: true }).click()
  const lightbox = page.locator('.cm-embed-lightbox[data-embed-kind="pdf"]')
  await expect(lightbox).toBeVisible()
  await expect(lightbox.locator('.attachment-pdf')).toHaveAttribute('data-ready', 'true')
  expect(await editor.innerText()).not.toContain('![📄')
  await page.keyboard.press('Escape')
  await expect(lightbox).toHaveCount(0)

  expect(pageErrors(), `renderer pageerror(s): ${pageErrors().join('\n')}`).toEqual([])
})

// Copy Image: the app builds its native menu through the bridge (`contextMenu`) and copies PNG
// bytes decoded from the <img> (`copyImage`); the harness records the menu, so
// the spec clicks the recorded item and decodes the PNG the app produced.
for (const source of ['data', 'cached'] as const) {
  test(`Copy Image copies full image pixels from a ${source} note embed and its preview`, async () => {
    mkdirSync(app.native.blobs, { recursive: true })
    writeFileSync(join(app.native.blobs, 'copy-image.svg'), decodeURIComponent(SVG.split(',')[1]))
    const src = source === 'data' ? SVG : await page.evaluate(() => window.sync.blob.localUri('copy-image.svg'))
    await page.getByRole('button', { name: '+ new' }).click()
    await expect(page.locator('.cm-content').first()).toBeVisible()
    // The new note's editor mounts after the create resolves; retry until it is the empty one.
    await expect.poll(() => docText().catch(() => null)).toBe('')
    await appendMarkdown(`${TOKEN} copy ${source}\n\n![green|120](${src})\n\nafter`)
    const img = page.locator('img.cm-file-embed-img')
    await expect(img).toBeVisible()
    await expect.poll(() => img.evaluate((el: HTMLImageElement) => el.naturalWidth)).toBe(400)
    const before = await docText()
    // Capture the PNG bytes the app hands to the native clipboard.
    await page.evaluate(() => {
      const w = window as unknown as { __png: number[] | null; __RAVEN_BRIDGE__: { copyImage: (png: Uint8Array) => Promise<void> } }
      w.__RAVEN_BRIDGE__.copyImage = async (png) => { w.__png = Array.from(png) }
    })
    for (const preview of [false, true]) {
      if (preview) await img.click()
      const target = preview ? page.locator('img.cm-embed-lightbox-img') : img
      await page.evaluate(() => { const w = window as unknown as { __png: unknown; __menuItems: unknown }; w.__png = null; w.__menuItems = null })
      await target.click({ button: 'right' })
      await expect.poll(() => page.evaluate(() => ((window as unknown as { __menuItems: { text: string; enabled?: boolean }[] | null }).__menuItems ?? []).map((i) => ({ label: i.text, enabled: i.enabled ?? true }))))
        .toEqual([{ label: 'copy image', enabled: true }])
      await page.evaluate(() => (window as unknown as { __menuItems: { action: () => void }[] }).__menuItems[0].action())
      await expect.poll(() => page.evaluate(async () => {
        const png = (window as unknown as { __png: number[] | null }).__png
        if (!png) return null
        const bitmap = await createImageBitmap(new Blob([new Uint8Array(png)], { type: 'image/png' }))
        const canvas = document.createElement('canvas'); canvas.width = bitmap.width; canvas.height = bitmap.height
        const ctx = canvas.getContext('2d')!; ctx.drawImage(bitmap, 0, 0)
        return { size: { width: bitmap.width, height: bitmap.height }, pixel: [...ctx.getImageData(0, 0, 1, 1).data] }
      })).toEqual({ size: { width: 400, height: 300 }, pixel: [74, 222, 128, 255] })
      expect(await docText()).toBe(before)
      if (preview) await page.keyboard.press('Escape')
      else await expect(page.locator('.cm-embed-lightbox')).toHaveCount(0)
    }
    await expect.poll(persistedContents).toContain(before)
    expect(pageErrors()).toEqual([])
  })
}
