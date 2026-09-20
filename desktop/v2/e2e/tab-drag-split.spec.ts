// WAB-228 port: dragging a tab onto the editor opens that note in the split
// pane; dropping it on another tab reorders.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, seedNotes } from './harness'

test.afterAll(closeBrowser)

test('dragging a tab onto the editor splits the screen and dropping on a tab reorders', async () => {
  const app = await launch()
  try {
    const { page } = app
    const token = String(Date.now())
    const alphaId = 'drag-alpha-' + token, betaId = 'drag-beta-' + token, gammaId = 'drag-gamma-' + token
    const alpha = 'Drag alpha ' + token, beta = 'Drag beta ' + token, gamma = 'Drag gamma ' + token
    await seedNotes(app, [[alphaId, alpha, 'Body of ' + alpha], [betaId, beta, 'Body of ' + beta], [gammaId, gamma, 'Body of ' + gamma]])
    const files = page.getByRole('complementary', { name: 'Note files' })
    for (const title of [alpha, beta, gamma]) await files.getByText(title, { exact: true }).click()
    const tabs = page.getByRole('tablist', { name: 'Open notes' }).getByRole('tab')
    await expect(tabs).toHaveText([alpha, beta, gamma])
    const splitNote = page.getByRole('combobox', { name: 'Split note', exact: true })
    await expect(splitNote).toHaveCount(0)

    // Drag the inactive "alpha" tab onto the open editor: alpha opens on the right, gamma stays active.
    const editor = page.locator('.notes-editor .cm-content').first()
    await tabs.filter({ hasText: alpha }).dragTo(editor)
    await expect(splitNote.locator('option:checked')).toHaveText(alpha)
    await expect(page.locator('.notes-editor .cm-content')).toHaveCount(2)
    await expect(page.getByRole('textbox', { name: 'Note title', exact: true }).first()).toHaveValue(gamma)
    await expect(tabs.filter({ hasText: gamma })).toHaveAttribute('aria-selected', 'true')
    await expect(editor).not.toContainText(alphaId)

    // Drag the ACTIVE "gamma" tab into the split: gamma moves right, alpha takes the main pane.
    await tabs.filter({ hasText: gamma }).dragTo(page.locator('.knowledge-pane-group'))
    await expect(splitNote.locator('option:checked')).toHaveText(gamma)
    await expect(tabs.filter({ hasText: alpha })).toHaveAttribute('aria-selected', 'true')
    await expect(page.getByRole('textbox', { name: 'Note title', exact: true }).first()).toHaveValue(alpha)

    // Drop "gamma" on the "alpha" tab: the tab bar reorders, nothing else changes.
    await tabs.filter({ hasText: gamma }).dragTo(tabs.filter({ hasText: alpha }))
    await expect(tabs).toHaveText([gamma, alpha, beta])
    await expect(splitNote.locator('option:checked')).toHaveText(gamma)
    await expect.poll(() => page.evaluate(() => JSON.parse(localStorage.getItem('twozero.notes.workspace') ?? '{}').tabs)).toEqual([gammaId, alphaId, betaId])

    await page.getByRole('button', { name: 'Close split', exact: true }).click()
    await expect(splitNote).toHaveCount(0)
    expect(app.errors).toEqual([])
  } finally {
    await app.close()
  }
})
