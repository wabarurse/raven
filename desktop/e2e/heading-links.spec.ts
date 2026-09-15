import { _electron as electron, expect, test } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'
import { setNoteMode } from './noteActions'
import { NOTES_HTML } from '../../mobile/src/generated/notesHtml'

const targetBody = 'Introductory paragraph.\n\n'.repeat(60) + '# Overview\n\nTop checkpoint.\n\n' + 'More detail.\n\n'.repeat(30) + '## **Plan**\n\nSecond checkpoint.\n\n' + 'Further detail.\n\n'.repeat(30) + '### Use `Cmd K`\n\nThird checkpoint.'
const headings = [['Overview', '# Overview'], ['Plan', '## **Plan**'], ['Use Cmd K', '### Use `Cmd K`']] as const

test('heading links show their section and open the correct position in main and split notes', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-headings-'))
  const server = await startStubApi()
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
  try {
    const page = await app.firstWindow()
    const errors: string[] = []
    page.on('pageerror', error => errors.push(String(error)))
    const token = String(Date.now()), sourceId = 'heading-source-' + token, targetId = 'heading-target-' + token
    const sourceTitle = 'Heading source ' + token, targetTitle = 'Heading target ' + token
    const sourceBody = headings.map(([label]) => `[[${targetTitle}#${label}]]`).join('\n\n') + '\n\n[[#Local checkpoint]]\n\n[[Missing heading|' + 'bad]]\n\n' + 'Local prose.\n\n'.repeat(50) + '## Local checkpoint\n\nHere.'
    await page.getByRole('button', { name: '+ New', exact: true }).waitFor()
    await page.evaluate(async rows => {
      for (const [id, title, content] of rows) await window.sync.db.run('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, 0, ?, ?, 1)', [id, title, content, new Date().toISOString(), new Date().toISOString()])
    }, [[sourceId, sourceTitle, sourceBody], [targetId, targetTitle, targetBody], [sourceId + '-split', sourceTitle + ' split', sourceBody]])
    await page.reload()
    await page.getByText(sourceTitle, { exact: true }).first().click()
    await setNoteMode(page, 'read')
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
    await page.getByRole('menuitem', { name: 'Split right', exact: true }).click()
    await page.getByRole('combobox', { name: 'Split note', exact: true }).selectOption(sourceId + '-split')
    const secondary = page.locator('.notes-surface').nth(1)
    await secondary.locator('.cm-scroller').evaluate(el => { el.scrollTop = 0 })
    await secondary.locator('[data-note-target]').filter({ hasText: targetTitle + ' › Plan' }).click()
    await expect(page.getByRole('tab', { name: sourceTitle, exact: true })).toHaveAttribute('aria-selected', 'true')
    await expect(page.getByRole('combobox', { name: 'Split note', exact: true })).toHaveValue(targetId)
    await expect.poll(() => position(targetId)).toBe(targetBody.indexOf('## **Plan**'))
    expect(errors).toEqual([])
  } finally { await app.close(); await stopStubApi(server); rmSync(userData, { recursive: true, force: true }) }
})

test('mobile heading picker inserts section links and the bridge preserves their destinations', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-mobile-headings-'))
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
  try {
    const page = await app.firstWindow()
    await page.goto('about:blank')
    await page.setViewportSize({ width: 390, height: 720 })
    const errors: string[] = []
    page.on('pageerror', error => errors.push(String(error)))
    await page.evaluate(() => { const messages: Record<string, unknown>[] = []; Object.assign(window, { __messages: messages, ReactNativeWebView: { postMessage: (raw: string) => messages.push(JSON.parse(raw)) } }) })
    await page.setContent(NOTES_HTML)
    const messages = () => page.evaluate(() => (window as unknown as { __messages: Record<string, unknown>[] }).__messages)
    const send = (payload: unknown) => page.evaluate(message => window.dispatchEvent(new MessageEvent('message', { data: JSON.stringify(message) })), payload)
    await expect.poll(messages).toContainEqual({ type: 'ready' })
    const source = { id: 'source', title: 'Source', content: '\n\n## Local checkpoint\n\n' + headings.map(([label]) => `[[Project#${label}]]`).join('\n\n') + '\n\n[[Project#Absent]]' }
    const target = { id: 'target', title: 'Project', content: targetBody }
    const state = { type: 'state', noteId: source.id, title: source.title, content: source.content, notes: [source, target], mode: 'live', theme: 'dark', version: 0 }
    await send(state)
    const editor = page.locator('.notes-editor .cm-content').first()
    await editor.click()
    await page.keyboard.press('ControlOrMeta+Home')
    await page.keyboard.type('[[Project#')
    await expect(page.getByRole('option', { name: /Project#Plan/ })).toBeVisible()
    await expect(page.getByRole('option', { name: /Create new note/ })).toHaveCount(0)
    await page.getByRole('option', { name: /Project#Plan/ }).click()
    await expect.poll(async () => (await messages()).filter(m => m.type === 'change').at(-1)?.content).toMatch(/^\[\[Project#Plan\]\]/)
    await send({ ...state, version: 100, mode: 'read' })
    for (const [label, marker] of headings) {
      const link = page.locator(`[data-note-target="Project#${label}"]`)
      await expect(link).toHaveText('Project › ' + label)
      await link.click()
      await expect.poll(messages).toContainEqual({ type: 'navigate', noteId: target.id, offset: targetBody.indexOf(marker) })
    }
    await page.locator('[data-note-target="Project#Absent"]').click()
    await expect(page.getByRole('alert')).toContainText('Section “Absent” was not found')
    await send({ ...state, content: '[[#Local checkpoint]]\n\n## Local checkpoint', version: 101, mode: 'live' })
    await editor.click()
    await page.keyboard.press('ControlOrMeta+Home')
    await page.keyboard.type('[[#')
    await expect(page.getByRole('option', { name: /#Local checkpoint/ })).toHaveCount(1)
    await expect(page.getByRole('option', { name: /Project#/ })).toHaveCount(0)
    expect(errors).toEqual([])
  } finally { await app.close(); rmSync(userData, { recursive: true, force: true }) }
})
