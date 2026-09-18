// Port of desktop/e2e/heading-links.spec.ts to the v2 harness (WebKit + built frontend).
// Dropped: the second v1 test drove the React Native WebView bundle
// (mobile/src/generated/notesHtml, built from the v1 renderer) — not part of v2.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, setNoteMode } from './harness'

test.afterAll(closeBrowser)

const targetBody = 'Introductory paragraph.\n\n'.repeat(60) + '# Overview\n\nTop checkpoint.\n\n' + 'More detail.\n\n'.repeat(30) + '## **Plan**\n\nSecond checkpoint.\n\n' + 'Further detail.\n\n'.repeat(30) + '### Use `Cmd K`\n\nThird checkpoint.'
const headings = [['Overview', '# Overview'], ['Plan', '## **Plan**'], ['Use Cmd K', '### Use `Cmd K`']] as const

test('heading links show their section and open the correct position in main and split notes', async () => {
  const app = await launch()
  try {
    const page = app.page
    const errors: string[] = []
    page.on('pageerror', error => errors.push(String(error)))
    const token = String(Date.now()), sourceId = 'heading-source-' + token, targetId = 'heading-target-' + token
    const sourceTitle = 'Heading source ' + token, targetTitle = 'Heading target ' + token
    const sourceBody = headings.map(([label]) => `[[${targetTitle}#${label}]]`).join('\n\n') + '\n\n[[#Local checkpoint]]\n\n[[Missing heading|' + 'bad]]\n\n' + 'Local prose.\n\n'.repeat(50) + '## Local checkpoint\n\nHere.'
    await page.getByRole('button', { name: '+ New', exact: true }).waitFor()
    await page.evaluate(async rows => {
      for (const [id, title, content] of rows) await window.sync.db.run('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, 0, ?, ?, 1)', [id, title, content, new Date().toISOString(), new Date().toISOString()])
    }, [[sourceId, sourceTitle, sourceBody], [targetId, targetTitle, targetBody], [sourceId + '-split', sourceTitle + ' split', sourceBody]])
    await app.reload()
    await page.getByText(sourceTitle, { exact: true }).first().click()
    await setNoteMode(page, 'reading')
    const position = (id: string) => page.evaluate(noteId => JSON.parse(localStorage.getItem('twozero.notes.positions') ?? '{}')[noteId]?.head, id)
    for (const [label, marker] of headings) {
      const link = page.locator('[data-note-target]').filter({ hasText: targetTitle + ' › ' + label })
      await expect(link).toHaveCount(1)
      await link.click()
      await expect(page.getByRole('tab', { name: targetTitle, exact: true })).toHaveAttribute('aria-selected', 'true')
      await expect.poll(() => position(targetId)).toBe(targetBody.indexOf(marker))
      await expect.poll(() => page.locator('.notes-editor > .cm-editor > .cm-scroller').evaluate(el => el.scrollTop)).toBeGreaterThan(100)
      await page.getByRole('button', { name: 'Back', exact: true }).click()
    }
    await page.locator('[data-note-target="#Local checkpoint"]').click()
    await expect.poll(() => position(sourceId)).toBe(sourceBody.indexOf('## Local checkpoint'))
    await page.getByRole('button', { name: 'Note options', exact: true }).click()
    await page.getByRole('menuitem', { name: 'split right', exact: true }).click()
    // v2's Split note control is the style's custom select (combobox → listbox), not a native <select>.
    await page.getByRole('combobox', { name: 'Split note', exact: true }).click()
    await page.getByRole('option', { name: sourceTitle + ' split', exact: true }).click()
    const secondary = page.locator('.notes-surface').nth(1)
    await secondary.locator('.cm-scroller').evaluate(el => { el.scrollTop = 0 })
    await secondary.locator('[data-note-target]').filter({ hasText: targetTitle + ' › Plan' }).click()
    await expect(page.getByRole('tab', { name: sourceTitle, exact: true })).toHaveAttribute('aria-selected', 'true')
    await expect(page.getByRole('combobox', { name: 'Split note', exact: true })).toHaveText(targetTitle)
    await expect.poll(() => position(targetId)).toBe(targetBody.indexOf('## **Plan**'))
    expect(errors).toEqual([])
  } finally {
    await app?.close()
  }
})
