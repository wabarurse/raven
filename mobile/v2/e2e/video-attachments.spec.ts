import { expect, test } from '@playwright/test'
import { fileURLToPath } from 'node:url'
import { closeBrowser, launch, seedNotes, type App } from './harness'
import { videoPreview, playsVideo } from './videoAttachmentFlow'
let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('photo picker accepts a video, plays offline in editing and reading, and shares its original', async () => {
  const { page } = app
  await page.route(app.api.url + '/**', route => route.abort())
  await seedNotes(app, [['video-note', 'Video note', 'Start\n']])
  await page.getByText('Video note', { exact: true }).click()
  await page.getByRole('button', { name: 'Edit note', exact: true }).click()
  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await page.getByRole('button', { name: 'Attach photo, video or file', exact: true }).click()
  const chooser = page.waitForEvent('filechooser')
  await page.getByRole('button', { name: 'Photo or video', exact: true }).click()
  expect(await (await chooser).element().getAttribute('accept')).toBe('image/*,video/*')
  await (await chooser).setFiles(fileURLToPath(new URL('../../../tests/fixtures/video.mp4', import.meta.url)))
  await videoPreview(page)
  await page.screenshot({ path: test.info().outputPath('video-note.png') })
  await page.locator('.mobile-header').getByRole('button', { name: 'Dismiss keyboard', exact: true }).click()
  await page.getByRole('button', { name: 'Reading view', exact: true }).click()
  await videoPreview(page)
  await page.getByRole('button', { name: 'Back to notes' }).click()
  await page.getByRole('button', { name: 'Attachments', exact: true }).click()
  await page.getByRole('button', { name: 'Open attachment video.mp4', exact: true }).click()
  const dialog = page.getByRole('dialog', { name: 'Video preview', exact: true })
  await playsVideo(dialog.locator('video'))
  await dialog.getByRole('button', { name: 'Save or share video', exact: true }).click()
  await expect.poll(() => app.native.shared).toEqual([{ name: 'video.mp4', mime: 'video/mp4', size: expect.any(Number) }])
  expect(app.native.shared[0].size).toBeGreaterThan(1000)
  await dialog.getByRole('button', { name: 'Close preview', exact: true }).click()
  await expect(page.getByRole('button', { name: 'Notes', exact: true })).toBeVisible()
  expect(app.errors.filter(e => !e.includes('ResizeObserver loop'))).toEqual([])
})
