import { _electron as electron, expect, test } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

// WAB-228: dragging a tab out of the tab bar and dropping it on the editor
// opens that note in the split pane; dropping it on another tab reorders.
test('dragging a tab onto the editor splits the screen and dropping on a tab reorders', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-tab-drag-'))
  const server = await startStubApi()
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
  try {
    const page = await app.firstWindow()
    const errors: string[] = []
    page.on('pageerror', error => errors.push(String(error)))
    page.on('console', message => { if (message.type() === 'error') errors.push(message.text()) })
    const token = String(Date.now())
    const alphaId = 'drag-alpha-' + token, betaId = 'drag-beta-' + token, gammaId = 'drag-gamma-' + token
    const alpha = 'Drag alpha ' + token, beta = 'Drag beta ' + token, gamma = 'Drag gamma ' + token
    await page.getByRole('button', { name: '+ New', exact: true }).waitFor()
    await page.evaluate(async rows => {
      for (const [id, title] of rows) await window.sync.db.run('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, 0, ?, ?, 1)', [id, title, 'Body of ' + title, new Date().toISOString(), new Date().toISOString()])
    }, [[alphaId, alpha], [betaId, beta], [gammaId, gamma]])
    await page.reload()
    for (const title of [alpha, beta, gamma]) await page.getByText(title, { exact: true }).first().click()
    const tabs = page.getByRole('tablist', { name: 'Open notes' }).getByRole('tab')
    await expect(tabs).toHaveText([alpha, beta, gamma])
    await expect(page.getByRole('combobox', { name: 'Split note', exact: true })).toHaveCount(0)

    // Drag the inactive "alpha" tab onto the open editor: alpha opens on the right, gamma stays active.
    const editor = page.locator('.notes-editor .cm-content').first()
    await tabs.filter({ hasText: alpha }).dragTo(editor)
    const splitNote = page.getByRole('combobox', { name: 'Split note', exact: true })
    await expect(splitNote).toHaveValue(alphaId)
    await expect(page.locator('.notes-editor .cm-content')).toHaveCount(2)
    await expect(page.getByRole('textbox', { name: 'Note title', exact: true }).first()).toHaveValue(gamma)
    await expect(tabs.filter({ hasText: gamma })).toHaveAttribute('aria-selected', 'true')
    await expect(editor).not.toContainText(alphaId)

    // Drag the ACTIVE "gamma" tab into the split: gamma moves right, alpha takes the main pane.
    await tabs.filter({ hasText: gamma }).dragTo(page.locator('.knowledge-pane-group'))
    await expect(splitNote).toHaveValue(gammaId)
    await expect(tabs.filter({ hasText: alpha })).toHaveAttribute('aria-selected', 'true')
    await expect(page.getByRole('textbox', { name: 'Note title', exact: true }).first()).toHaveValue(alpha)

    // Drop "gamma" on the "alpha" tab: the tab bar reorders, nothing else changes.
    await tabs.filter({ hasText: gamma }).dragTo(tabs.filter({ hasText: alpha }))
    await expect(tabs).toHaveText([gamma, alpha, beta])
    await expect(splitNote).toHaveValue(gammaId)
    await expect.poll(() => page.evaluate(() => JSON.parse(localStorage.getItem('twozero.notes.workspace') ?? '{}').tabs)).toEqual([gammaId, alphaId, betaId])

    await page.getByRole('button', { name: 'Close split', exact: true }).click()
    await expect(splitNote).toHaveCount(0)
    expect(errors).toEqual([])
  } finally {
    await app.close()
    await stopStubApi(server)
    rmSync(userData, { recursive: true, force: true })
  }
})
