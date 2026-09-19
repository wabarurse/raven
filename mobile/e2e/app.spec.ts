// The phone shell (the Expo app's root layout and tab bar): tabs, the
// floating spotlight, the graph tab, edge-swipe back, notes sync and the
// sync error pill.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, noteContent, seedNotes, type App } from './harness'

let app: App
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('tabs, spotlight (notes and handwritten notes) and edge-swipe back', async () => {
  app = await launch()
  const { page } = app
  await seedNotes(app, [['n1', 'Spotlight target', 'Body']])
  await page.getByRole('button', { name: 'Handwritten', exact: true }).click()
  await page.getByRole('button', { name: '+ New', exact: true }).click()
  await page.getByRole('button', { name: 'Back to handwritten notes' }).click()
  for (const tab of ['Graph', 'Notes', 'Handwritten']) {
    await page.getByRole('button', { name: tab, exact: true }).click()
    await expect(page.getByRole('button', { name: tab, exact: true })).toHaveAttribute('aria-current', 'page')
  }
  await page.getByRole('button', { name: 'Open spotlight search' }).click()
  const spotlight = page.getByRole('dialog', { name: 'Spotlight' })
  await expect(spotlight.getByRole('button', { name: /new hnote \(1\)\s*Handwritten/ })).toBeVisible()
  await page.getByRole('textbox', { name: 'Search everything' }).fill('spotlight')
  await spotlight.getByRole('button', { name: /Spotlight target\s*Note/ }).click()
  await expect(spotlight).toHaveCount(0)
  await expect(page.getByRole('textbox', { name: 'Note title', exact: true })).toHaveValue('Spotlight target')
  // No spotlight button inside a note (as in the Expo app).
  await expect(page.getByRole('button', { name: 'Open spotlight search' })).toHaveCount(0)
  // Swipe in from the left edge → back to the tab it was opened from.
  await page.evaluate(() => {
    const fire = (type: string, x: number) => {
      const event = new Event(type, { bubbles: true })
      Object.defineProperty(event, type === 'touchend' ? 'changedTouches' : 'touches', { value: [{ clientX: x, clientY: 400 }] })
      window.dispatchEvent(event)
    }
    fire('touchstart', 5)
    fire('touchend', 160)
  })
  await expect(page.getByRole('button', { name: 'Handwritten', exact: true })).toHaveAttribute('aria-current', 'page')
  await expect(page.getByRole('button', { name: /^new hnote \(1\)/ })).toBeVisible()
  expect(app.errors).toEqual([])
})

test('graph tab: settings sheet, saved views and search, back to notes', async () => {
  app = await launch()
  const { page } = app
  await seedNotes(app, [['g1', 'Graph Alpha', '[[Graph Beta]]'], ['g2', 'Graph Beta', '[[Graph Alpha]]']])
  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await expect(page.locator('.knowledge-graph-canvas canvas').first()).toBeVisible()
  await expect(page.locator('.knowledge-status')).toContainText('2 items · 2 links')
  await page.getByRole('button', { name: 'Graph settings' }).click()
  const settings = page.getByRole('complementary', { name: 'Graph settings' })
  await expect(settings).toBeVisible()
  // The panel is a bottom sheet on the phone.
  const box = (await settings.boundingBox())!
  expect(box.width).toBeGreaterThan(380)
  await settings.getByRole('button', { name: '+ New graph' }).click()
  await settings.getByRole('textbox', { name: 'Graph name 1' }).fill('Mobile view')
  await expect.poll(() => page.evaluate(() => localStorage.getItem('twozero.saved-graphs'))).toContain('Mobile view')
  await settings.getByRole('textbox', { name: 'Search graph' }).fill('Alpha')
  await expect(page.locator('.knowledge-status')).toContainText('1 items')
  await page.getByRole('button', { name: 'Close graph settings' }).click()
  await page.getByRole('button', { name: 'Back to note' }).click()
  await expect(page.getByRole('button', { name: 'Notes', exact: true })).toHaveAttribute('aria-current', 'page')
  expect(app.errors).toEqual([])
})

test('notes sync: remote notes arrive, local edits push, and a failing server shows the retry pill', async () => {
  let fail = false
  const remote = { id: 'remote-1', title: 'From desktop', content: 'Pulled body', isPinned: false, isDeleted: false, createdAt: '2026-09-01T00:00:00Z', updatedAt: '2026-09-01T00:00:00Z' }
  let pulled = false
  app = await launch({
    api: ({ url }) => {
      if (fail && url.startsWith('/api/')) return undefined
      if (url.startsWith('/api/sync/pull') && !pulled) { pulled = true; return { serverTime: new Date().toISOString(), notes: [remote], files: [] } }
      return undefined
    },
  })
  const { page } = app
  await expect(page.getByText('From desktop', { exact: true })).toBeVisible()
  await page.getByText('From desktop', { exact: true }).click()
  await page.locator('.notes-editor .cm-content').click()
  await page.keyboard.press('ControlOrMeta+End')
  await page.keyboard.type(' + phone edit')
  await expect.poll(() => noteContent(app, 'remote-1')).toBe('Pulled body + phone edit')
  await page.locator('.mobile-note-header').getByRole('button', { name: 'Dismiss keyboard' }).click()
  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await page.getByRole('button', { name: 'Sync now', exact: true }).click()
  await expect.poll(() => app.api.calls.filter((c) => c.url.startsWith('/api/sync/push')).map((c) => JSON.parse(c.body)).flatMap((b) => b.notes ?? []).some((n: { id: string; content: string }) => n.id === 'remote-1' && n.content.endsWith('phone edit'))).toBe(true)
  // Notes never call the HTTP notes API directly (local-first).
  expect(app.api.calls.filter((c) => /^\/api\/notes/.test(c.url))).toEqual([])

  // A failing server: the edit stays local and the pill offers a retry.
  await page.route(app.api.url + '/api/sync/**', (route) => route.fulfill({ status: 500, body: 'down' }))
  fail = true
  await page.getByRole('button', { name: 'Note actions', exact: true }).click()
  await page.getByRole('button', { name: 'All features', exact: true }).click()
  await page.getByRole('button', { name: 'Sync now' }).first().click()
  await expect(page.locator('.mobile-sync-pill')).toHaveText('Saved locally · Retry sync')
  await page.unroute(app.api.url + '/api/sync/**')
  await page.locator('.mobile-sync-pill').click()
  await expect(page.locator('.mobile-sync-pill')).toHaveCount(0)
  expect(app.errors).toEqual([])
})
