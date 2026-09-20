// WAB-45 port: "Copy link" on a note and on the graph. A note's uuid is its
// share token, so the note link is that uuid on the API origin the app is
// pointed at; the graph gets one link of its own, to a page that draws the
// shape with every note name hidden. Both copy through the native clipboard,
// which the harness records as `window.__native.copiedText`.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, seedNotes } from './harness'

test.afterAll(closeBrowser)

const copied = (app: Awaited<ReturnType<typeof launch>>) =>
  app.page.evaluate(() => (window as unknown as { __native: { copiedText: string[] } }).__native.copiedText)

test('Note options copies the note’s read-only link', async () => {
  const app = await launch()
  try {
    const { page } = app
    await seedNotes(app, [['11111111-1111-1111-1111-111111111111', 'Shared subject', 'body']])
    await app.reload()

    await page.getByRole('button', { name: 'Shared subject', exact: true }).first().click()
    await page.getByRole('button', { name: 'Note options', exact: true }).click()
    await page.getByRole('menuitem', { name: 'Copy link', exact: true }).click()

    await expect(page.getByText('read-only view', { exact: false })).toBeVisible()
    await expect
      .poll(() => copied(app))
      .toEqual([`${app.api.url}/share/note/11111111-1111-1111-1111-111111111111`])

    expect(app.errors, app.errors.join('\n')).toEqual([])
  } finally {
    await app.close()
  }
})

test('the graph header copies a link to the anonymous graph', async () => {
  const app = await launch()
  try {
    const { page } = app
    await page.getByRole('button', { name: 'Graph', exact: true }).click()
    await page.getByRole('button', { name: 'Copy link', exact: true }).click()

    await expect(page.getByText('names are hidden', { exact: false })).toBeVisible()
    // One link for the whole graph — it carries no note id, because the page it
    // opens carries no note names or ids either.
    await expect.poll(() => copied(app)).toEqual([`${app.api.url}/share/graph`])

    expect(app.errors, app.errors.join('\n')).toEqual([])
  } finally {
    await app.close()
  }
})
