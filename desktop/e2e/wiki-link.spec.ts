import { _electron as electron, expect, test, type ElectronApplication } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { startStubApi, stopStubApi } from './stubApi'

test('double brackets search entities, persist a graph link, and navigate', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-wiki-'))
  const server = await startStubApi()
  let app: ElectronApplication | undefined
  try {
    app = await electron.launch({
      args: [resolve(__dirname, '../out/main/index.js')],
      env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' },
    })
    const page = await app.firstWindow()
    const errors: string[] = []
    page.on('pageerror', (error) => errors.push(String(error)))
    page.on('console', (message) => {
      if (message.type() === 'error' && !/sync|fetch|ECONNREFUSED|net::ERR|localhost:8080/i.test(message.text())) errors.push(message.text())
    })
    const links: Record<string, string>[] = []
    await page.route('**/api/links**', async (route) => {
      if (route.request().method() === 'POST') {
        const body = route.request().postDataJSON()
        const link = { id: `link-${links.length}`, entityAType: body.entity_a_type, entityAId: body.entity_a_id, entityBType: body.entity_b_type, entityBId: body.entity_b_id }
        links.push(link)
        await route.fulfill({ json: { data: link } })
      } else await route.fulfill({ json: { data: links } })
    })
    const token = `wiki-${Date.now()}`
    const editor = page.locator('.cm-content')
    await page.getByRole('button', { name: '+ New' }).click()
    await expect(page.getByRole('button', { name: 'Link...', exact: true })).toHaveCount(0)
    await expect(page.getByRole('button', { name: 'Back', exact: true })).toBeDisabled()
    await editor.click()
    await page.keyboard.type(token)
    await page.getByRole('textbox', { name: 'Note title' }).fill(token)
    await page.getByRole('textbox', { name: 'Note title' }).press('Enter')
    await page.getByRole('button', { name: '+ New' }).click()
    await editor.click()
    await page.getByRole('textbox', { name: 'Note title' }).fill('Source note')
    await page.getByRole('textbox', { name: 'Note title' }).press('Enter')
    await editor.click()
    await page.keyboard.type('Source [[')
    await page.keyboard.type(token)
    const option = page.getByRole('option', { name: token, exact: true })
    await expect(option).toBeVisible()
    await option.click()
    await expect.poll(() => links.length).toBe(1)
    expect(links[0].entityAType).toBe('note')
    expect(links[0].entityBType).toBe('note')
    expect(links[0].entityAId).not.toBe(links[0].entityBId)
    await page.keyboard.press('Enter')
    await page.keyboard.type('next')
    const reference = page.locator('.cm-content [data-wikilink-target]')
    await expect(reference).toHaveText(token)
    await expect.poll(() => page.evaluate(async (id) => {
      const rows = await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE id = ?', [id])
      return rows[0]?.content
    }, links[0].entityAId)).toBe(`Source [[note:${links[0].entityBId}|${token}]]\nnext`)
    await page.screenshot({ path: join(tmpdir(), 'wab200-wiki-link.png') })
    await reference.click()
    await expect(editor).toHaveText(token)
    await expect(page.getByRole('button', { name: 'Back', exact: true })).toBeEnabled()
    await editor.click()
    await page.keyboard.press('ControlOrMeta+End')
    await page.keyboard.press('Enter')
    await page.keyboard.type('[[Source')
    await page.getByRole('option', { name: /^Source / }).click()
    await page.keyboard.press('Enter')
    await page.keyboard.type('return')
    await reference.click()
    await expect(editor).toContainText('Source')
    await page.getByRole('button', { name: 'Back', exact: true }).click()
    await expect(editor).toContainText('return')
    await page.getByRole('button', { name: 'Back', exact: true }).click()
    await expect(editor).toContainText('Source')
    await expect(editor).not.toContainText('return')
    await expect(page.getByRole('button', { name: 'Back', exact: true })).toBeDisabled()
    expect(errors).toEqual([])
  } finally {
    await app?.close()
    await stopStubApi(server)
    rmSync(userData, { recursive: true, force: true })
  }
})

test('creates a local note from the wiki dropdown and inserts a navigable link', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-wiki-create-'))
  const server = await startStubApi()
  let app: ElectronApplication | undefined
  try {
    app = await electron.launch({
      args: [resolve(__dirname, '../out/main/index.js')],
      env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' },
    })
    const page = await app.firstWindow()
    const errors: string[] = []
    page.on('pageerror', (error) => errors.push(String(error)))
    page.on('console', (message) => {
      if (message.type() === 'error' && !/sync|fetch|ECONNREFUSED|net::ERR|localhost:8080/i.test(message.text())) errors.push(message.text())
    })
    const links: Record<string, string>[] = []
    await page.route('**/api/links**', async (route) => {
      if (route.request().method() === 'POST') {
        const body = route.request().postDataJSON()
        const link = { id: `link-${links.length}`, entityAType: body.entity_a_type, entityAId: body.entity_a_id, entityBType: body.entity_b_type, entityBId: body.entity_b_id }
        links.push(link)
        await route.fulfill({ json: { data: link } })
      } else await route.fulfill({ json: { data: links } })
    })
    const title = `New project ${Date.now()}`
    await page.getByRole('button', { name: '+ New' }).click()
    const editor = page.locator('.cm-content')
    await editor.click()
    await page.keyboard.type('Source [[')
    await expect(page.getByRole('option', { name: 'Create new note', exact: true })).toBeVisible()
    await page.keyboard.type(title)
    await expect(page.getByRole('option', { name: `Create new note: ${title}`, exact: true })).toBeVisible()
    await page.screenshot({ path: join(tmpdir(), 'wab200-create-note.png') })
    await page.getByRole('option', { name: `Create new note: ${title}`, exact: true }).click()
    await expect.poll(() => links.length).toBe(1)
    await expect.poll(() => page.evaluate(async (id) => {
      const rows = await window.sync.db.all<{ title: string; content: string }>('SELECT title, content FROM notes WHERE id = ? AND is_deleted = 0', [id])
      return rows[0]
    }, links[0].entityBId)).toEqual({ title, content: '' })
    await page.keyboard.press('Enter')
    await page.keyboard.type('next')
    await expect.poll(() => page.evaluate(async (id) => {
      const rows = await window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE id = ?', [id])
      return rows[0]?.content
    }, links[0].entityAId)).toBe(`Source [[note:${links[0].entityBId}|${title}]]\nnext`)
    await page.locator('.cm-content [data-wikilink-target]').click()
    await expect(editor.locator('.cm-placeholder')).toBeVisible()
    await expect(page.getByRole('textbox', { name: 'Note title' })).toHaveValue(title)
    await page.getByRole('button', { name: 'Back', exact: true }).click()
    await expect(editor).toContainText('Source')
    expect(errors).toEqual([])
  } finally {
    await app?.close()
    await stopStubApi(server)
    rmSync(userData, { recursive: true, force: true })
  }
})
