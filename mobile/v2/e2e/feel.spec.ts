// How the app behaves rather than what it contains: swipe-back, pull to
// refresh, scroll restoration, and the footer saying where sync has got to.
// Desktop WebKit cannot construct Touch objects, so the gestures are driven
// with plain events carrying the clientX/clientY the handlers read (the same
// trick the other specs use for long-press and drag-select).
import { expect, test, type Page } from '@playwright/test'
import { closeBrowser, launch, seedNotes, type App } from './harness'

let app: App
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

/** A finger dragging from (x, y) along `dx`, on the element under it. */
async function drag(page: Page, selector: string, x: number, y: number, dx: number, dy = 0) {
  await page.locator(selector).first().evaluate(async (node, [sx, sy, ex, ey]: number[]) => {
    const fire = (type: string, cx: number, cy: number) => {
      const event = new Event(type, { bubbles: true, cancelable: true })
      const point = [{ clientX: cx, clientY: cy }]
      Object.defineProperty(event, 'touches', { value: type === 'touchend' ? [] : point })
      Object.defineProperty(event, 'changedTouches', { value: point })
      node.dispatchEvent(event)
    }
    fire('touchstart', sx, sy)
    for (let step = 1; step <= 8; step++) {
      fire('touchmove', sx + ((ex - sx) * step) / 8, sy + ((ey - sy) * step) / 8)
      await new Promise((r) => setTimeout(r, 16))
    }
    fire('touchend', ex, ey)
  }, [x, y, x + dx, y + dy])
}

test('swipe from the left edge goes back, and a short swipe stays put', async () => {
  app = await launch()
  const { page } = app
  await seedNotes(app, [['n1', 'Swipe me', 'body']])
  await page.getByText('Swipe me', { exact: true }).click()
  await expect(page.getByRole('button', { name: 'Back to notes' })).toBeVisible()

  // A short drag from the edge is not enough: the note stays.
  await drag(page, '.mobile-layer.is-top', 6, 400, 40)
  await expect(page.getByRole('button', { name: 'Back to notes' })).toBeVisible()

  // Well past a third of the width pops the screen, as the back button does.
  await drag(page, '.mobile-layer.is-top', 6, 400, 300)
  await expect(page.getByRole('button', { name: 'Notes', exact: true })).toHaveAttribute('aria-current', 'page')

  // A drag that does not start in the edge strip is the list's, not the stack's.
  await page.getByText('Swipe me', { exact: true }).click()
  await drag(page, '.mobile-layer.is-top', 200, 400, 300)
  await expect(page.getByRole('button', { name: 'Back to notes' })).toBeVisible()
  expect(app.errors).toEqual([])
})

test('pull the list down to sync, and the footer says when it last succeeded', async () => {
  app = await launch()
  const { page } = app
  await seedNotes(app, [['n1', 'Anything', 'body']])
  const footer = page.locator('.knowledge-vault [role=status]')
  await expect(footer).toHaveText(/^Synced/)

  const before = app.api.calls.filter((c) => c.url.startsWith('/api/sync/pull')).length
  await drag(page, '.knowledge-file-scroll', 195, 200, 0, 120)
  await expect
    .poll(() => app.api.calls.filter((c) => c.url.startsWith('/api/sync/pull')).length)
    .toBeGreaterThan(before)
  await expect(footer).toHaveText(/^Synced · /)
  expect(app.errors).toEqual([])
})

test('a first launch with nothing local shows setup, not an empty list', async () => {
  let release = () => {}
  const held = new Promise<void>((resolve) => (release = resolve))
  app = await launch({
    // Hold the very first pull open, the way a cold start on a slow link does.
    api: async ({ url }) => {
      if (!url.startsWith('/api/sync/pull')) return undefined
      await held
      return undefined
    },
  })
  const { page } = app
  await expect(page.getByText('Setting up your notes…')).toBeVisible()
  await expect(page.getByRole('complementary', { name: 'Note files' })).toHaveCount(0)
  release()
  await expect(page.getByRole('complementary', { name: 'Note files' })).toBeVisible()
  await expect(page.getByText('Setting up your notes…')).toHaveCount(0)
  expect(app.errors).toEqual([])
})

test('going back to the list returns to where it was scrolled', async () => {
  app = await launch()
  const { page } = app
  await seedNotes(app, Array.from({ length: 60 }, (_, i) => [`n${i}`, `Note ${String(i).padStart(2, '0')}`, 'body'] as [string, string, string]))
  const scroller = page.locator('.knowledge-file-scroll')
  await expect(page.getByText('Note 00', { exact: true })).toBeVisible()
  await scroller.evaluate((node) => (node.scrollTop = 600))
  await expect.poll(() => scroller.evaluate((node) => node.scrollTop)).toBe(600)

  // Click without Playwright scrolling the row into view first.
  await page.getByText('Note 40', { exact: true }).evaluate((node) => (node as HTMLElement).click())
  await page.getByRole('button', { name: 'Back to notes' }).click()
  await expect.poll(() => scroller.evaluate((node) => node.scrollTop)).toBe(600)
  expect(app.errors).toEqual([])
})
