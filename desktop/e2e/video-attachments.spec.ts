import { _electron as electron, expect, test } from '@playwright/test'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { startStubApi, stopStubApi } from './stubApi'
import { resizeVideo, videoPreview } from './videoAttachmentFlow'

test('video imports, plays, resizes and reopens offline in notes', async () => {
  const data = mkdtempSync(join(tmpdir(), 'twozero-video-')), api = await startStubApi(0)
  const address = api!.address() as { port: number }
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, TWOZERO_USER_DATA_DIR: data, TWOZERO_TEST_API_URL: `http://localhost:${address.port}`, ELECTRON_RENDERER_URL: '' } })
  const errors: string[] = []
  try {
    const page = await app.firstWindow()
    page.on('pageerror', error => errors.push(error.message))
    await page.context().setOffline(true)
    await page.getByRole('button', { name: '+ New', exact: true }).click()
    await page.locator('.cm-content').click(); await page.keyboard.type('Video note\n\n')
    await page.getByRole('button', { name: 'Note options', exact: true }).click()
    const chooser = page.waitForEvent('filechooser')
    await page.getByRole('menuitem', { name: 'Attach files…', exact: true }).click()
    expect(await (await chooser).element().getAttribute('accept')).toContain('video/*')
    await (await chooser).setFiles(resolve(__dirname, '../../tests/fixtures/video.mp4'))
    await videoPreview(page)
  await page.screenshot({ path: test.info().outputPath('video-note.png') })
    await resizeVideo(page)
    await page.reload()
    await videoPreview(page)
    await page.getByRole('button', { name: 'Note options', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Reuse attachment…' }).click()
    await page.getByRole('button', { name: 'Insert attachment video.mp4', exact: true }).click()
    await expect(page.locator('.attachment-video[data-ready="true"]')).toHaveCount(2)
    expect(errors).toEqual([])
  } finally { await app.close(); await stopStubApi(api); rmSync(data, { recursive: true, force: true }) }
})
