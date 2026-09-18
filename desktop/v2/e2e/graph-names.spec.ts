// Port of v1 graph-names.spec.ts: saved graph names persist across reloads,
// and the graph paints names only for linked notes (and hides them again once
// the reference is removed).
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, setNoteMode, type App } from './harness'

let app: App
let links: Record<string, string>[] = []
test.beforeAll(async () => {
  app = await launch({
    api: ({ method, url, body }) => {
      if (!url.startsWith('/api/links')) return undefined
      if (method === 'POST') {
        const b = JSON.parse(body)
        const link = { id: 'graph-test-link', entityAType: b.entity_a_type, entityAId: b.entity_a_id, entityBType: b.entity_b_type, entityBId: b.entity_b_id }
        links.push(link)
        return link
      }
      const id = new URL(url, 'http://x').searchParams.get('entity_id')
      return links.filter((link) => !id || link.entityAId === id || link.entityBId === id)
    },
  })
})
test.afterAll(async () => { await app?.close(); await closeBrowser() })

test('created graph names persist when the renderer reloads', async () => {
  const { page } = app
  const name = `saved-graph-${Date.now().toString(36)}`
  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await page.getByRole('button', { name: '+ new graph' }).click()
  const nameField = page.getByRole('textbox', { name: /Graph name/ }).last()
  await nameField.fill(name)
  await nameField.press('Enter')

  await app.reload()
  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await expect(page.getByRole('textbox', { name: /Graph name/ }).last()).toHaveValue(name)
})

test('graph paints names only for linked nodes and hides them after unlinking', async () => {
  const { page } = app
  const name = `named-node-${Date.now().toString(36)}`
  const isolated = `isolated-${Date.now().toString(36)}`
  const source = `source-${Date.now().toString(36)}`
  await page.getByRole('button', { name: 'Notes', exact: true }).click()
  const editor = page.locator('.cm-content')
  const title = page.getByRole('textbox', { name: 'Note title' })
  for (const label of [isolated, name, source]) {
    await page.getByRole('button', { name: '+ New' }).click()
    await expect(title).toHaveValue(/^new note \(\d+\)$/)
    await title.fill(label)
    await title.press('Enter')
    await editor.click()
    await page.keyboard.type(label)
    await expect.poll(() => page.evaluate(async (content) => (await window.sync.db.all('SELECT id FROM notes WHERE is_deleted = 0 AND content = ? AND title = ?', [content, content])).length, label)).toBe(1)
  }

  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await expect(page.locator('.knowledge-graph-canvas canvas')).toHaveCount(0)
  await expect(page.getByText(/link items to see them in the graph/i)).toBeVisible()

  await page.getByRole('button', { name: 'Notes', exact: true }).click()
  await editor.click()
  await page.keyboard.press('ControlOrMeta+End')
  await page.keyboard.type(`\n[[${name}`)
  await page.getByRole('option', { name, exact: true }).click()
  expect(links).toEqual([])
  await expect.poll(() => page.evaluate(async (t) => (await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE title = ?', [t]))[0]?.content, source)).toContain(`[[${name}]]`)

  await page.evaluate(() => {
    const labels: string[] = []
    ;(window as unknown as { __graphLabels: string[] }).__graphLabels = labels
    const original = CanvasRenderingContext2D.prototype.fillText
    CanvasRenderingContext2D.prototype.fillText = function (text, x, y, maxWidth) {
      labels.push(String(text))
      return maxWidth === undefined ? original.call(this, text, x, y) : original.call(this, text, x, y, maxWidth)
    }
  })

  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await expect(page.locator('.knowledge-graph-canvas canvas').first()).toBeVisible()
  await expect.poll(() => page.evaluate(() => (window as unknown as { __graphLabels: string[] }).__graphLabels)).toContain(name)
  const labels = await page.evaluate(() => (window as unknown as { __graphLabels: string[] }).__graphLabels)
  expect(labels.some((label) => label.startsWith(source))).toBe(true)
  expect(labels).not.toContain(isolated)

  // Remove the actual Markdown reference, then rebuild the graph from persisted content.
  await page.getByRole('button', { name: 'Notes', exact: true }).click()
  await setNoteMode(page, 'source')
  await editor.click()
  await page.keyboard.press('ControlOrMeta+A')
  await page.keyboard.type(source)
  await expect.poll(() => page.evaluate(async (t) => (await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE title = ?', [t]))[0]?.content, source)).toBe(source)
  await app.reload()
  await page.getByRole('button', { name: 'Graph', exact: true }).click()
  await expect(page.locator('.knowledge-graph-canvas canvas')).toHaveCount(0)
  await expect(page.getByText(/link items to see them in the graph/i)).toBeVisible()

  // Filtering the view never deletes the underlying notes.
  expect(await page.evaluate(async (label) => (await window.sync.db.all('SELECT id FROM notes WHERE is_deleted = 0 AND content = ?', [label])).length, isolated)).toBe(1)
  expect(app.errors).toEqual([])
})
