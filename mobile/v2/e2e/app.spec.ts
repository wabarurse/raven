// The phone shell: two tabs, and notes sync (automatic push after edits,
// remote notes arriving, the retry pill when the server fails).
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, noteContent } from './harness'

let app: App
type App = Awaited<ReturnType<typeof launch>>
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('two tabs, each keeping its own screen; notes and attachments open over them with a back button', async () => {
  app = await launch()
  const { page } = app
  const tabs = page.getByRole('navigation', { name: 'TwoZero' })
  await expect(tabs.getByRole('button')).toHaveText(['Notes', 'Handwritten'])
  await tabs.getByRole('button', { name: 'Handwritten' }).click()
  await expect(tabs.getByRole('button', { name: 'Handwritten' })).toHaveAttribute('aria-current', 'page')
  await expect(page.getByRole('complementary', { name: 'Handwritten notes' })).toBeVisible()
  await tabs.getByRole('button', { name: 'Notes' }).click()
  await expect(page.getByRole('complementary', { name: 'Note files' })).toBeVisible()
  await page.getByRole('button', { name: '+ New', exact: true }).click()
  // The tab shell stays mounted under the pushed screen but is inert, so it
  // is out of the accessibility tree entirely.
  await expect(tabs).toHaveCount(0)
  await page.getByRole('button', { name: 'Back to notes' }).click()
  await expect(tabs).toBeVisible()
  expect(app.errors).toEqual([])
})

test('notes sync: remote notes arrive, local edits push by themselves, and a failing server shows the retry pill', async () => {
  const remote = { id: 'remote-1', title: 'From desktop', content: 'Pulled body', isPinned: false, isDeleted: false, createdAt: '2026-09-01T00:00:00Z', updatedAt: '2026-09-01T00:00:00Z' }
  let pulled = false
  app = await launch({
    api: ({ url }) => {
      if (url.startsWith('/api/sync/pull') && !pulled) { pulled = true; return { serverTime: new Date().toISOString(), notes: [remote], files: [] } }
      return undefined
    },
  })
  const { page } = app
  await expect(page.getByText('From desktop', { exact: true })).toBeVisible()
  await page.getByText('From desktop', { exact: true }).click()
  // A note tapped in the list opens in reading view; edit is one tap away.
  await page.getByRole('button', { name: 'Edit note', exact: true }).click()
  await page.locator('.notes-editor .cm-content').click()
  await page.keyboard.press('ControlOrMeta+End')
  await page.keyboard.type(' + phone edit')
  await expect.poll(() => noteContent(app, 'remote-1')).toBe('Pulled body + phone edit')
  await expect.poll(() => app.api.calls.filter((c) => c.url.startsWith('/api/sync/push')).map((c) => JSON.parse(c.body)).flatMap((b) => b.notes ?? []).some((n: { id: string; content: string }) => n.id === 'remote-1' && n.content.endsWith('phone edit')), { timeout: 20_000 }).toBe(true)
  // Notes never call the HTTP notes API directly (local-first).
  expect(app.api.calls.filter((c) => /^\/api\/notes/.test(c.url))).toEqual([])

  // A failing server: edits stay local; the list footer says so (and retries on
  // tap), and inside a note the pill does.
  await page.route(app.api.url + '/api/sync/**', (route) => route.fulfill({ status: 500, body: 'down' }))
  await page.getByRole('button', { name: 'Back to notes' }).click()
  await page.getByRole('button', { name: 'Sync now' }).first().click()
  await expect(page.locator('.knowledge-vault [role=status]')).toHaveText('Saved locally · Retry sync')
  await expect(page.locator('.mobile-sync-pill')).toHaveCount(0)
  await page.getByText('From desktop', { exact: true }).click()
  await expect(page.locator('.mobile-sync-pill')).toHaveText('Saved locally · Retry sync')
  await page.unroute(app.api.url + '/api/sync/**')
  await page.locator('.mobile-sync-pill').click()
  await expect(page.locator('.mobile-sync-pill')).toHaveCount(0)
  expect(app.errors).toEqual([])
})
