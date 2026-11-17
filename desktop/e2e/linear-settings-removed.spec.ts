// WAB-230 port: Settings has no Linear login even when the backend still
// reports a Linear row, yet a pasted Linear URL still becomes an issue badge.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, type App } from './harness'

const LINEAR_ROW = { id: 'linear-1', application: 'linear', scopes: ['read'], displayName: 'richard@example.com', tokenExpiresAt: null, workspace: 'wabarurse', createdAt: '2026-09-15T00:00:00Z', updatedAt: '2026-09-15T00:00:00Z' }

let app: App
test.beforeAll(async () => {
  app = await launch({ api: ({ method, url }) => (method === 'GET' && url === '/api/connections' ? [LINEAR_ROW] : undefined) })
  await app.page.route('**/api/connections/linear/issues/**', (route) =>
    route.fulfill({ status: 404, contentType: 'application/json', headers: { 'access-control-allow-origin': '*' }, body: JSON.stringify({ code: 'NOT_FOUND', message: 'no Linear account connected' }) }))
})
test.afterAll(async () => { await app?.close(); await closeBrowser() })

test('Settings has no Linear login, yet a pasted Linear URL still becomes an issue badge', async () => {
  const { page } = app
  await page.getByRole('button', { name: 'settings', exact: true }).click()
  await expect(page.getByRole('heading', { name: 'settings' })).toBeVisible()
  await expect(page.getByText('google', { exact: true })).toBeVisible()
  await expect(page.getByRole('button', { name: 'connect', exact: true })).toBeVisible()

  await expect(page.getByRole('region', { name: 'Linear' })).toHaveCount(0)
  await expect(page.getByRole('button', { name: /connect linear/i })).toHaveCount(0)
  await expect(page.getByLabel(/API key/i)).toHaveCount(0)
  // The one password field left in Settings is the raven api token, not a Linear key.
  await expect(page.locator('input[type="password"]:not([aria-label="api token"])')).toHaveCount(0)
  await expect(page.getByText(/linear/i)).toHaveCount(0)
  await expect(page.getByText('richard@example.com')).toHaveCount(0)
  await expect(page.getByRole('button', { name: /disconnect richard@example\.com/i })).toHaveCount(0)

  await page.getByRole('button', { name: 'notes', exact: true }).click()
  await page.getByRole('button', { name: '+ new' }).click()
  const editor = page.locator('.cm-content')
  await expect(editor).toBeVisible()
  await editor.click()
  const token = `wab230-${Date.now()}`
  await page.keyboard.type(`${token} see `)
  await page.evaluate((t) => {
    const dt = new DataTransfer()
    dt.setData('text/plain', t)
    document.querySelector('.cm-content')!.dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }))
  }, 'https://linear.app/wabarurse/issue/WAB-230/remove-linear-login')
  await expect(editor).toContainText(`${token} see [WAB-230](https://linear.app/wabarurse/issue/WAB-230/remove-linear-login)`)
  await page.keyboard.press('Enter')
  await page.keyboard.type('next')
  const badge = page.locator('.cm-content .cm-linear-link')
  await expect(badge).toHaveCount(1)
  await expect(badge).toHaveText('WAB-230')
  await expect(badge).toHaveAttribute('data-linear-issue', 'WAB-230')
  expect(app.errors).toEqual([])
})
