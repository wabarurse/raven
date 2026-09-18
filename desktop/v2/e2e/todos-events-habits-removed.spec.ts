// WAB-234 port: todos, events and habits are gone — no nav tabs, no screens,
// no spotlight results and no API traffic to their old endpoints; markdown
// task checkboxes inside a note survive.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, type App } from './harness'

const REMOVED_ENDPOINT = /\/api\/(todos|events|habits|habit_entries)\b/
let app: App
test.beforeAll(async () => { app = await launch() })
test.afterAll(async () => { await app?.close(); await closeBrowser() })

test('the navigation offers no Todos, Events or Habits', async () => {
  const { page } = app
  const nav = page.getByRole('navigation', { name: 'TwoZero' })
  await expect(nav.getByRole('button', { name: 'Notes', exact: true })).toBeVisible()
  for (const label of ['Todos', 'Events', 'Habits', 'Calendar']) {
    await expect(page.getByRole('button', { name: label, exact: true })).toHaveCount(0)
  }
  for (const label of ['Notes', 'Handwritten', 'Graph', 'Settings']) {
    await expect(nav.getByRole('button', { name: label, exact: true })).toHaveCount(1)
  }
  await nav.getByRole('button', { name: 'Settings', exact: true }).click()
  await expect(page.getByRole('heading', { name: 'Settings', exact: true })).toBeVisible()
  await nav.getByRole('button', { name: 'Notes', exact: true }).click()
})

test('spotlight searches notes only and never mentions the removed entities', async () => {
  const { page } = app
  await page.keyboard.press('Meta+k')
  const search = page.getByPlaceholder(/^Search notes/)
  await expect(search).toBeVisible()
  await expect(search).toHaveAttribute('placeholder', 'Search notes and handwritten notes...')
  await search.fill('a')
  for (const label of ['Todo', 'Event', 'Habit', 'todo', 'event', 'habit']) {
    await expect(page.getByText(label, { exact: true })).toHaveCount(0)
  }
  await page.keyboard.press('Escape')
  await expect(search).toHaveCount(0)
})

test('a note still keeps its markdown task checkboxes, and no removed endpoint is called', async () => {
  const { page } = app
  await page.getByRole('button', { name: 'Notes', exact: true }).click()
  await page.getByRole('button', { name: '+ New' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()
  await page.keyboard.type(`wab234-${Date.now()}\n- [ ] still a task`)
  await expect(editor).toContainText('still a task')
  await expect(page.locator('.cm-content input[type="checkbox"]')).toHaveCount(1)
  expect(app.api.calls.filter((c) => REMOVED_ENDPOINT.test(c.url))).toEqual([])
  expect(app.errors).toEqual([])
})
