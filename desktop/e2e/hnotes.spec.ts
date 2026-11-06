// Handwritten notes (view-only mirror of the iPad): list, selection, page
// images in position order, empty states, ⌘J sidebar toggle, and link… opening
// the link picker, which POSTs /api/links.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, seedNotes, type App } from './harness'

const PNG = 'data:image/svg+xml,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" width="612" height="792" viewBox="0 0 612 792">
<defs><pattern id="lines" width="612" height="30" patternUnits="userSpaceOnUse"><path d="M0 29H612" stroke="#dde5ef"/></pattern></defs>
<rect width="612" height="792" fill="white"/><rect width="612" height="792" fill="url(#lines)"/>
<text x="48" y="85" font-family="cursive" font-size="30" fill="#172b4d">Notebook preview</text>
<path d="M48 125Q100 95 135 125T220 122M50 156Q80 130 130 160T265 155M50 210L160 230L220 195L270 215" fill="none" stroke="#172b4d" stroke-width="3" stroke-linecap="round"/>
<rect x="55" y="280" width="210" height="130" rx="10" fill="#e1ece4"/><path d="M75 385L125 315L165 350L198 330L245 385" fill="none" stroke="#54806a" stroke-width="4"/>
</svg>`)

const A = { id: 'hn-a', title: 'Whiteboard', previewUrl: null, isPinned: false, createdAt: '2026-09-01T00:00:00Z', updatedAt: '2026-09-03T00:00:00Z' }
const B = { id: 'hn-b', title: null, previewUrl: null, isPinned: false, createdAt: '2026-09-01T00:00:00Z', updatedAt: '2026-09-04T00:00:00Z' }
const page = (id: string, position: number, previewUrl: string | null) => ({ id, hnoteId: A.id, position, previewUrl, drawingUrl: null, backgroundUrl: null, template: 'blank', images: [], createdAt: A.createdAt, updatedAt: A.updatedAt })

let hnotes: unknown[] = []
let app: App
test.beforeEach(async () => {
  hnotes = [{ ...A }, { ...B }]
  app = await launch({ api: ({ method, url, body }) => {
    if (method === 'POST' && url === '/api/links') return { id: 'link-1', entityAType: 'hnote', entityAId: A.id, entityBType: 'note', entityBId: 'n1', createdAt: A.createdAt }
    if (method === 'PATCH' && url === `/api/hnotes/${A.id}`) { hnotes = hnotes.map((h: any) => h.id === A.id ? { ...h, isPinned: JSON.parse(body).is_pinned } : h); return hnotes[0] }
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
  await p.getByRole('button', { name: 'handwritten', exact: true }).click()
  const list = p.getByRole('complementary', { name: 'handwritten notes' })
  await expect(list.locator('.knowledge-file-row')).toHaveCount(2)
  await expect(list.getByText('Whiteboard')).toBeVisible()
  await expect(list.getByText('untitled')).toBeVisible()
  await expect(p.getByText('select a handwritten note')).toBeVisible()

  await list.getByText('Whiteboard').click()
  await expect(p.getByTestId('hnote-title')).toHaveText('Whiteboard')
  // It opens as a tab in the shared strip, the same strip notes and the graph use.
  await expect(p.getByRole('tablist', { name: 'open items' }).getByRole('tab', { name: 'Whiteboard', exact: true })).toHaveAttribute('aria-selected', 'true')
  await expect(p.getByRole('img', { name: 'page 1' })).toBeVisible()
  await expect(p.getByText('page 2 — no preview yet')).toBeVisible()
  // Pages render in position order.
  await expect(p.getByTestId('hnote-pages').locator('img, div').first()).toHaveAttribute('alt', 'page 1')

  await list.getByText('untitled').click()
  await expect(p.getByText('no drawing yet')).toBeVisible()

  await p.keyboard.press('Meta+j')
  await expect(list).toHaveCount(0)
  await p.keyboard.press('Meta+j')
  await expect(list).toBeVisible()

  await list.getByText('Whiteboard').click()
  await p.getByRole('button', { name: 'link...' }).click()
  const picker = p.getByRole('dialog', { name: 'link picker' })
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
  await app.page.getByRole('button', { name: 'handwritten', exact: true }).click()
  await expect(app.page.getByText('no handwritten notes yet. create one on your ipad.')).toBeVisible()
})


test('handwritten bookmarks and search use their own list, separate from Notes', async () => {
  const p = app.page
  await seedNotes(app, [['text-only', 'Text notebook', 'body']])
  await p.getByRole('button', { name: 'handwritten', exact: true }).click()
  const list = p.getByRole('complementary', { name: 'handwritten notes' })
  await list.getByRole('button', { name: 'actions for Whiteboard' }).click()
  await p.getByRole('menuitem', { name: 'bookmark', exact: true }).click()
  await list.getByRole('tab', { name: 'bookmarks' }).click()
  await expect(list.locator('.knowledge-file-row')).toHaveCount(1)
  await expect(list.getByText('Whiteboard')).toBeVisible()
  await list.getByRole('tab', { name: 'search', exact: true }).click()
  await list.getByRole('searchbox').fill('Text notebook')
  await expect(list.locator('.knowledge-file-row')).toHaveCount(0)
  await list.getByRole('searchbox').fill('white')
  await expect(list.locator('.knowledge-file-row')).toHaveCount(1)
  await p.getByRole('button', { name: 'notes', exact: true }).click()
  const notes = p.getByRole('complementary', { name: 'note files' })
  await expect(notes.getByText('Text notebook')).toBeVisible()
  await expect(notes.getByText('Whiteboard')).toHaveCount(0)
  expect(app.errors).toEqual([])
})

test('desktop preview refreshes while open and retries a failed image', async () => {
  const p = app.page
  await p.getByRole('button', { name: 'handwritten', exact: true }).click()
  await p.getByRole('complementary', { name: 'handwritten notes' }).getByText('Whiteboard').click()
  const image = p.getByRole('img', { name: 'page 1' })
  await expect(image).toBeVisible()
  await image.dispatchEvent('error')
  await expect(p.getByText('page 1 — preview could not load')).toBeVisible()
  await p.getByRole('button', { name: 'retry page 1' }).click()
  await expect(image).toBeVisible()
  const before = app.api.calls.filter((c) => c.url === `/api/hnotes/${A.id}/pages`).length
  await p.evaluate(() => window.dispatchEvent(new Event('focus')))
  await expect.poll(() => app.api.calls.filter((c) => c.url === `/api/hnotes/${A.id}/pages`).length).toBeGreaterThan(before)
  await p.screenshot({ path: 'test-results/hnotes-desktop.png' })
})
