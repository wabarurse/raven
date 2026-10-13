import { expect, type Page, type Locator } from '@playwright/test'

/** Decode actual H.264 bytes, play and seek; a rendered <video> alone is not proof. */
export async function playsVideo(video: Locator) {
  await expect.poll(() => video.evaluate((el: HTMLVideoElement) => el.videoWidth)).toBe(320)
  await expect(video).toHaveAttribute('controls', '')
  await expect(video).toHaveAttribute('playsinline', '')
  await video.evaluate(async (el: HTMLVideoElement) => { el.muted = true; await el.play() })
  await expect.poll(() => video.evaluate((el: HTMLVideoElement) => el.currentTime)).toBeGreaterThan(0.1)
  await video.evaluate((el: HTMLVideoElement) => { el.pause(); el.currentTime = 1 })
  await expect.poll(() => video.evaluate((el: HTMLVideoElement) => el.currentTime)).toBeCloseTo(1, 1)
}

export async function videoPreview(page: Page) {
  const embed = page.locator('.cm-file-embed[data-embed-kind="video"]').first()
  await expect(embed.locator('.attachment-video')).toHaveAttribute('data-ready', 'true')
  await playsVideo(embed.locator('video'))
  await embed.getByRole('button', { name: 'Open preview', exact: true }).click()
  const dialog = page.getByRole('dialog', { name: 'Video preview', exact: true })
  await playsVideo(dialog.locator('video'))
  const player = await dialog.locator('video').elementHandle()
  await dialog.getByRole('button', { name: 'Close preview', exact: true }).click()
  await expect(dialog).toHaveCount(0)
  expect(await player!.evaluate((el: HTMLVideoElement) => ({ paused: el.paused, src: el.getAttribute('src') }))).toEqual({ paused: true, src: null })
}

export async function resizeVideo(page: Page) {
  const embed = page.locator('.cm-file-embed[data-embed-kind="video"]').first()
  await embed.scrollIntoViewIfNeeded()
  const handle = embed.locator('.cm-file-embed-resize'), box = (await handle.boundingBox())!
  const width = (await embed.boundingBox())!.width
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
  await page.mouse.down(); await page.mouse.move(box.x + box.width / 2 - 60, box.y + box.height / 2, { steps: 5 }); await page.mouse.up()
  await expect.poll(async () => (await embed.boundingBox())!.width).toBeLessThan(width - 40)
  await expect.poll(() => page.evaluate(async () => (await window.sync.db.all<{ content: string }>('SELECT content FROM notes')).map(row => row.content).join('\n'))).toMatch(/video\.mp4\|\d+\]\([^)]* "video"\)/)
}
