import { expect, test } from '@playwright/test'
import { fileURLToPath } from 'node:url'
import { closeBrowser, launch, type App } from './harness'
import { resizeVideo, videoPreview, playsVideo } from './videoAttachmentFlow'
let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('video uses the image import, resize, reuse and rename flow offline', async () => {
  const { page } = app
  await page.route(app.api.url + '/**', route => route.abort())
  await page.getByRole('button', { name: '+ new', exact: true }).click()
  await page.locator('.cm-content').click(); await page.keyboard.type('Video note\n\n')
  await page.getByRole('button', { name: 'note options', exact: true }).click()
  const chooser = page.waitForEvent('filechooser')
  await page.getByRole('menuitem', { name: 'attach files…', exact: true }).click()
  await (await chooser).setFiles(fileURLToPath(new URL('../../tests/fixtures/video.mp4', import.meta.url)))
  await videoPreview(page)
  await page.screenshot({ path: test.info().outputPath('video-note.png') })
  await resizeVideo(page)
  await page.reload()
  await videoPreview(page)
  await page.getByRole('button', { name: 'note options', exact: true }).click()
  await page.getByRole('menuitem', { name: 'reuse attachment…' }).click()
  await page.getByRole('button', { name: 'insert attachment video.mp4', exact: true }).click()
  await expect(page.locator('.attachment-video[data-ready="true"]')).toHaveCount(2)
  await page.getByRole('button', { name: 'attachments', exact: true }).click()
  const row = page.locator('.attachment-file-row[data-kind="video"]')
  await row.hover(); await row.getByRole('button', { name: 'actions for video.mp4', exact: true }).click()
  await page.getByRole('menuitem', { name: 'rename', exact: true }).click()
  await page.getByRole('textbox', { name: 'attachment name', exact: true }).fill('Renamed clip')
  await page.getByRole('dialog', { name: 'rename attachment', exact: true }).getByRole('button', { name: 'save', exact: true }).click()
  await page.getByRole('button', { name: 'open attachment Renamed clip', exact: true }).click()
  const dialog = page.getByRole('dialog', { name: 'video preview', exact: true })
  await playsVideo(dialog.locator('video'))
  await dialog.getByRole('button', { name: 'close preview', exact: true }).click()
  expect(app.errors.filter(e => !e.includes('ResizeObserver loop'))).toEqual([])
})
