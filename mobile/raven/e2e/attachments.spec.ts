// Attachments on the phone: Photo / File from the formatting bar or the note's
// actions, and the file screen, on the shared attachment viewer.
import { expect, test } from '@playwright/test'
import { closeBrowser, fixture, launch, noteContent, seedNotes, type App } from './harness'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('Photo and File import into the note offline, then open, search, copy page links, share and rename', async () => {
  const { page } = app
  // "Offline": the backend is unreachable; bytes can only come from the device's blob store.
  await page.route(app.api.url + '/**', (route) => route.abort())
  await seedNotes(app, [['att', 'Attachment note', 'Start\n']])
  await page.getByText('Attachment note', { exact: true }).click()
  await page.getByRole('button', { name: 'edit note', exact: true }).click()
  await page.locator('.notes-editor .cm-content').click()
  await page.keyboard.press('ControlOrMeta+End')

  // Photo: the formatting bar's attach button → "Photo" → the system photo picker (image/*).
  const photo = page.waitForEvent('filechooser')
  await page.getByRole('toolbar', { name: 'formatting' }).getByRole('button', { name: 'attach file' }).click()
  await page.getByRole('dialog', { name: 'attach' }).getByRole('button', { name: 'photo or video', exact: true }).click()
  const photoChooser = await photo
  expect(await photoChooser.element().getAttribute('accept')).toBe('image/*,video/*')
  await photoChooser.setFiles(fixture('attachment.png'))
  await expect(page.locator('.attachment-image')).toHaveAttribute('data-ready', 'true')
  await expect.poll(() => page.locator('.attachment-image img').evaluate((img: HTMLImageElement) => img.naturalWidth)).toBe(1200)

  // File: the actions sheet → "Attach photo, video or file" → "File" → Files (PDFs and images).
  const file = page.waitForEvent('filechooser')
  await page.locator('.mobile-header').getByRole('button', { name: 'dismiss keyboard' }).click()
  await page.getByRole('button', { name: 'note actions', exact: true }).click()
  await page.getByRole('button', { name: 'attach photo, video or file', exact: true }).click()
  await page.getByRole('dialog', { name: 'attach' }).getByRole('button', { name: 'file', exact: true }).click()
  const fileChooser = await file
  expect(await fileChooser.element().getAttribute('accept')).toBe('image/*,video/*,application/pdf')
  await fileChooser.setFiles(fixture('attachment.pdf'))
  const pdf = page.locator('.cm-file-embed .attachment-pdf')
  await expect(pdf).toHaveAttribute('data-ready', 'true')
  await expect.poll(() => noteContent(app, 'att')).toMatch(/!\[📄 attachment\.pdf\]\([^)]*\/api\/files\/[0-9a-f-]+\/content/)
  const files = await page.evaluate(() => window.sync.db.all<{ id: string; name: string }>('SELECT id, name FROM files ORDER BY name'))
  expect(files.map((f) => f.name)).toEqual(['attachment.pdf', 'attachment.png'])
  expect(app.native.list('files').some((path) => path.endsWith('original.pdf') || path.includes(files[0].id))).toBe(true)

  // The file screen: open the PDF from the Notes list's attachment catalog.
  await page.getByRole('button', { name: 'back to notes' }).click()
  await page.getByRole('button', { name: 'attachments', exact: true }).click()
  await page.getByRole('button', { name: 'open attachment attachment.pdf', exact: true }).click()
  await expect(page.locator('.mobile-file .mobile-header-title')).toHaveText('attachment.pdf')
  const dialog = page.getByRole('dialog', { name: 'pdf preview' })
  await expect(dialog.locator('.attachment-pdf')).toHaveAttribute('data-ready', 'true')
  await expect(dialog.locator('[data-page="2"] .textLayer')).toContainText('aurora-on-page-2')
  await dialog.getByRole('button', { name: 'find in pdf' }).click()
  await dialog.getByRole('searchbox', { name: 'search pdf' }).fill('aurora-on-page-1')
  await expect(dialog.getByRole('spinbutton')).toHaveValue('1')
  await dialog.getByRole('button', { name: 'close pdf search' }).click()
  await dialog.locator('summary').click()
  await dialog.getByRole('button', { name: 'copy link to page or selection' }).click()
  await expect.poll(() => app.native.copiedText.at(-1) ?? '').toContain(`[[file:${files[0].id}#page=1|`)
  await dialog.locator('summary').click()
  await dialog.getByRole('button', { name: 'share pdf' }).click()
  await expect.poll(() => app.native.shared).toEqual([{ name: 'attachment.pdf', mime: 'application/pdf', size: expect.any(Number) }])
  expect(app.native.shared[0].size).toBeGreaterThan(1000)

  // Rename from the file screen's header; closing the viewer goes back.
  await dialog.getByRole('button', { name: 'close preview' }).click()
  await expect(page.getByRole('button', { name: 'notes', exact: true })).toBeVisible()

  // The phone's image preview has no top-right buttons (they sat under the notch, untappable);
  // the file screen's back button (and a tap on the backdrop) leaves it. The PDF keeps its own.
  await page.getByRole('button', { name: 'open attachment attachment.png', exact: true }).click()
  const image = page.getByRole('dialog', { name: 'image preview' })
  await expect(image.locator('img.cm-embed-lightbox-img')).toBeVisible()
  await expect(image.getByRole('button')).toHaveCount(0)
  await expect(image.locator('.cm-embed-lightbox-toolbar')).toHaveCount(0)
  await page.getByRole('button', { name: 'back to notes' }).click()
  await expect(image).toHaveCount(0)
  await page.getByRole('button', { name: 'open attachment attachment.png', exact: true }).click()
  await expect(image.locator('img.cm-embed-lightbox-img')).toBeVisible()
  await image.click({ position: { x: 2, y: 2 } })
  await expect(image).toHaveCount(0)
  await expect(page.getByRole('button', { name: 'notes', exact: true })).toBeVisible()

  await page.getByRole('button', { name: 'open attachment attachment.pdf', exact: true }).click()
  await page.getByRole('button', { name: 'rename attachment' }).click()
  await page.getByRole('textbox', { name: 'attachment name' }).fill('Quarterly report.pdf')
  await page.getByRole('button', { name: 'save', exact: true }).click()
  await expect(page.locator('.mobile-file .mobile-header-title')).toHaveText('Quarterly report.pdf')
  await expect.poll(() => page.evaluate(async (id) => (await window.sync.db.all<{ name: string }>('SELECT name FROM files WHERE id = ?', [id]))[0]?.name, files[0].id)).toBe('Quarterly report.pdf')
  await page.getByRole('button', { name: 'back to notes' }).click()
  await expect(page.getByRole('dialog', { name: 'pdf preview' })).toHaveCount(0)
  expect(app.errors).toEqual([])
})

test('heading links: the picker inserts section links and they open at the heading', async () => {
  const { page } = app
  const targetBody = 'Intro.\n\n'.repeat(40) + '# Overview\n\nTop.\n\n' + 'More.\n\n'.repeat(20) + '## **Plan**\n\nSecond.'
  await seedNotes(app, [['src', 'Source', '\n\n## Local checkpoint\n\n[[Project#Absent]]'], ['tgt', 'Project', targetBody]])
  await page.getByText('Source', { exact: true }).click()
  const editor = page.locator('.notes-editor .cm-content').first()
  await page.getByRole('button', { name: 'edit note', exact: true }).click()
  await editor.click()
  await page.keyboard.press('ControlOrMeta+Home')
  await page.keyboard.type('[[Project#')
  await expect(page.getByRole('option', { name: /Project#Plan/ })).toBeVisible()
  await expect(page.getByRole('option', { name: /create new note/ })).toHaveCount(0)
  await page.getByRole('option', { name: /Project#Plan/ }).click()
  await expect.poll(() => noteContent(app, 'src')).toMatch(/^\[\[Project#Plan\]\]/)
  await page.locator('.mobile-header').getByRole('button', { name: 'dismiss keyboard' }).click()
  await page.getByRole('button', { name: 'reading view', exact: true }).click()
  await page.locator('[data-note-target="Project#Absent"]').click()
  await expect(page.getByRole('alert').filter({ hasText: 'section “Absent” was not found' })).toBeVisible()
  const link = page.locator('[data-note-target="Project#Plan"]')
  await expect(link).toHaveText('Project › Plan')
  await link.click()
  // Source stays mounted underneath; inspect the newly pushed note.
  await expect(page.locator('.mobile-layer.is-top .notes-editor .cm-content')).toContainText('Second.')
  // The note opened at the heading, not at the top.
  await expect.poll(() => page.locator('.mobile-layer.is-top .notes-editor .cm-scroller').evaluate((el) => el.scrollTop)).toBeGreaterThan(100)
  expect(app.errors).toEqual([])
})
