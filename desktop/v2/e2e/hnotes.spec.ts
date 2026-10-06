// Handwritten notes (view-only mirror of the iPad): list, selection, page
// images in position order, empty states, ⌘J sidebar toggle, and link… opening
// the link picker, which POSTs /api/links.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, seedNotes, type App } from './harness'

const PNG = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='
const A = { id: 'hn-a', title: 'Whiteboard', previewUrl: null, isPinned: false, createdAt: '2026-09-01T00:00:00Z', updatedAt: '2026-09-03T00:00:00Z' }
const B = { id: 'hn-b', title: null, previewUrl: null, isPinned: false, createdAt: '2026-09-01T00:00:00Z', updatedAt: '2026-09-04T00:00:00Z' }
const page = (id: string, position: number, previewUrl: string | null) => ({ id, hnoteId: A.id, position, previewUrl, drawingUrl: null, backgroundUrl: null, template: 'blank', images: [], createdAt: A.createdAt, updatedAt: A.updatedAt })

let hnotes: unknown[] = []
let app: App
test.beforeEach(async () => {
  hnotes = [A, B]
  app = await launch({ api: ({ method, url }) => {
    if (method === 'POST' && url === '/api/links') return { id: 'link-1', entityAType: 'hnote', entityAId: A.id, entityBType: 'note', entityBId: 'n1', createdAt: A.createdAt }
    if (method !== 'GET') return undefined
    if (url === '/api/hnotes') return hnotes
    if (url === `/api/hnotes/${A.id}`) return A
    if (url === `/api/hnotes/${B.id}`) return B
    if (url === `/api/hnotes/${A.id}/pages`) return [page('p2', 1, null), page('p1', 0, PNG)]
    if (url === `/api/hnotes/${B.id}/pages`) return []
    return undefined
  } })
})
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

test('list, select, pages, ⌘J and the link picker', async () => {
  await seedNotes(app, [['n1', 'Linked note', 'body']])
  const p = app.page
  await p.getByRole('button', { name: 'Handwritten', exact: true }).click()
  const list = p.getByRole('complementary', { name: 'Handwritten notes' })
  await expect(list.locator('.knowledge-file-row')).toHaveCount(2)
  await expect(list.getByText('Whiteboard')).toBeVisible()
  await expect(list.getByText('Untitled')).toBeVisible()
  await expect(p.getByText('Select a handwritten note')).toBeVisible()

  await list.getByText('Whiteboard').click()
  await expect(p.getByTestId('hnote-title')).toHaveText('Whiteboard')
  // It opens as a tab in the shared strip, the same strip notes and the graph use.
  await expect(p.getByRole('tablist', { name: 'Open items' }).getByRole('tab', { name: 'Whiteboard', exact: true })).toHaveAttribute('aria-selected', 'true')
  await expect(p.getByRole('img', { name: 'Page 1' })).toBeVisible()
  await expect(p.getByText('Page 2 — no preview yet')).toBeVisible()
  // Pages render in position order.
  await expect(p.getByTestId('hnote-pages').locator('img, div').first()).toHaveAttribute('alt', 'Page 1')

  await list.getByText('Untitled').click()
  await expect(p.getByText('No drawing yet')).toBeVisible()

  await p.keyboard.press('Meta+j')
  await expect(list).toHaveCount(0)
  await p.keyboard.press('Meta+j')
  await expect(list).toBeVisible()

  await list.getByText('Whiteboard').click()
  await p.getByRole('button', { name: 'Link...' }).click()
  const picker = p.getByRole('dialog', { name: 'Link picker' })
  await expect(picker).toBeVisible()
  await picker.getByRole('textbox').fill('Linked')
  await picker.getByRole('button', { name: /Linked note/ }).click()
  await expect.poll(() => app.api.calls.filter((c) => c.method === 'POST' && c.url === '/api/links').map((c) => JSON.parse(c.body)))
    .toEqual([{ entity_a_type: 'hnote', entity_a_id: A.id, entity_b_type: 'note', entity_b_id: 'n1' }])
  await p.keyboard.press('Escape')
  await expect(picker).toHaveCount(0)
  expect(app.errors).toEqual([])
})

test('an empty mirror says where handwritten notes come from', async () => {
  hnotes = []
  await app.page.getByRole('button', { name: 'Handwritten', exact: true }).click()
  await expect(app.page.getByText('No handwritten notes yet. Create one on your iPad.')).toBeVisible()
})
