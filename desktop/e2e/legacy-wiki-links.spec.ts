import { _electron as electron, expect, test } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

for (const storage of ['local', 'delayed sync']) {
test(`preserves note text with related items from ${storage} and uses a dark completion menu`, async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-legacy-links-'))
  const server = await startStubApi()
  const app = await electron.launch({
    args: [resolve(__dirname, '../out/main/index.js')],
    env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' },
  })
  try {
    const page = await app.firstWindow()
    const errors: string[] = []
    page.on('pageerror', e => errors.push(String(e)))
    page.on('console', m => {
      if (m.type() === 'error' && !/sync|fetch|ECONNREFUSED|net::ERR|localhost:8080/i.test(m.text())) errors.push(m.text())
    })
    const ids = ['legacy-a', 'legacy-b', 'legacy-c']
    let hydrate = false
    let releasePull!: () => void
    const pullGate = new Promise<void>(resolve => { releasePull = resolve })
    await page.route('**/api/sync/**', async route => {
      const seed = hydrate && storage === 'delayed sync' && route.request().url().includes('/pull')
      if (seed) { hydrate = false; await pullGate }
      await route.fulfill({ json: { data: {
        serverTime: new Date().toISOString(),
        notes: seed ? ids.map((id, i) => ({ id, title: ['Alpha', 'Beta', 'Gamma'][i], content: ['Alpha\n\nOriginal body', 'Beta', 'Gamma'][i],
          isPinned: false, isDeleted: false, createdAt: new Date().toISOString(), updatedAt: new Date().toISOString() })) : [],
        files: [], applied: { notes: 0, files: 0 },
      } } })
    })
    await page.route('**/api/links**', route => route.fulfill({ json: { data: [
      { id: 'ab', entityAType: 'note', entityAId: ids[0], entityBType: 'note', entityBId: ids[1] },
      { id: 'ca', entityAType: 'note', entityAId: ids[2], entityBType: 'note', entityBId: ids[0] },
    ] } }))
    await page.getByRole('button', { name: '+ New', exact: true }).waitFor()
    if (storage === 'local') await page.evaluate(async (ids) => {
      for (const [i, id] of ids.entries()) {
        await window.sync.db.run('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, 0, ?, ?, 1)',
          [id, ['Alpha', 'Beta', 'Gamma'][i], ['Alpha\n\nOriginal body', 'Beta', 'Gamma'][i], new Date().toISOString(), new Date().toISOString()])
      }
    }, ids)
    hydrate = true
    await page.reload()
    if (storage === 'delayed sync') {
      await page.getByRole('button', { name: '+ New', exact: true }).waitFor()
      releasePull()
    }
    const contents = () => page.evaluate(async () => (await window.sync.db.all<{ id: string; content: string }>(
      "SELECT id, content FROM notes WHERE id LIKE 'legacy-%' ORDER BY id")))
    const expected = [
      { id: ids[0], content: 'Alpha\n\nOriginal body' },
      { id: ids[1], content: 'Beta' },
      { id: ids[2], content: 'Gamma' },
    ]
    await expect.poll(contents).toEqual(expected)
    await page.getByText('Alpha', { exact: true }).first().click()
    const editor = page.locator('.cm-content')
    await editor.click()
    await page.keyboard.press('ControlOrMeta+End')
    // WAB-235: the outline/links right sidebar is gone; navigate away through the file explorer instead.
    await page.getByRole('complementary', { name: 'Note files' }).getByRole('button', { name: 'Beta', exact: true }).click()
    await expect(editor).toContainText('Beta')
    await page.getByRole('button', { name: 'Back', exact: true }).click()
    await expect(editor).toContainText('Original body')
    await page.reload()
    await expect.poll(contents).toEqual(expected)
    await page.getByText('Alpha', { exact: true }).first().click()
    await editor.click()
    await page.keyboard.press('ControlOrMeta+End')
    await page.keyboard.press('Enter')
    await page.keyboard.type('[[')
    const menu = page.locator('.cm-tooltip-autocomplete')
    await expect(menu).toBeVisible()
    const colors = await menu.evaluate(element => {
      const style = getComputedStyle(element)
      const luminance = (color: string) => color.match(/[\d.]+/g)!.slice(0, 3).map(Number).map(value => { const v = value / 255; return v <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4 }).reduce((total, value, i) => total + value * [.2126, .7152, .0722][i], 0)
      const background = luminance(style.backgroundColor), foreground = luminance(style.color)
      return { background, contrast: (foreground + .05) / (background + .05), selected: getComputedStyle(element.querySelector('[aria-selected="true"]')!).backgroundColor, panel: style.backgroundColor }
    })
    expect(colors.background).toBeLessThan(.1)
    expect(colors.contrast).toBeGreaterThan(4.5)
    expect(colors.selected).not.toBe(colors.panel)
    await page.screenshot({ path: join(tmpdir(), 'wab201-legacy-links.png') })
    await page.keyboard.press('Escape')
    expect(errors).toEqual([])
  } finally {
    await app.close()
    await stopStubApi(server)
    rmSync(userData, { recursive: true, force: true })
  }
})

}
