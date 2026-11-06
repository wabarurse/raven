// `--raven-self-test` (a launch argument; see scripts/ios.mjs): run inside
// the real app on the simulator, check each native seam the Playwright
// harness can only imitate, write Documents/self-test.json, and log it.
// Loaded on demand, never in a normal launch.
import { getSql } from '@notes-engine/local/adapter'
import { apiBaseUrl } from '@ui/lib/config'
import type { Bridge } from '@ui/lib/platform'
import { hnoteStore } from '@mobile/hnotes/store'
import * as repo from '@mobile/hnotes/repo'
import { createNote, hardDeleteNote } from '@ui/lib/data.svelte'
import { device, dismissKeyboard } from './device.svelte'
import { cacheUrl, fileUrl, webUrl } from './files'
import { nav } from './nav.svelte'
import { hnoteCanvas, twozeroNative } from './native'

/** `optional` checks are reported but never fail the run (the server may be down). */
type Check = { name: string; ok: boolean; detail?: string; optional?: boolean }

export async function runSelfTest(bridge: Bridge): Promise<void> {
  const checks: Check[] = []
  const check = async (name: string, fn: () => Promise<string | void>, optional = false) => {
    try { checks.push({ name, ok: true, detail: (await fn()) ?? undefined, optional }) } catch (error) { checks.push({ name, ok: false, detail: String(error), optional }) }
  }
  const expect = (cond: boolean, message: string) => { if (!cond) throw new Error(message) }
  const native = twozeroNative()
  const canvas = hnoteCanvas()

  await check('notes schema migrated', async () => {
    const names = (await bridge.db.all<{ name: string }>("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")).map((t) => t.name)
    expect(names.includes('notes') && names.includes('files') && names.includes('sync_state'), 'tables: ' + names.join(','))
    return names.join(',')
  })
  await check('sql roundtrip + batch + integer binding', async () => {
    await getSql().batch([
      { sql: 'INSERT INTO sync_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value', params: ['self-test', 'one'] },
      { sql: 'UPDATE sync_state SET value = ? WHERE key = ?', params: ['two', 'self-test'] },
    ])
    const row = await bridge.db.get<{ value: string; n: number; r: number }>("SELECT value, typeof(?) AS n, ? AS r FROM sync_state WHERE key = ?", [7, 1.5, 'self-test'])
    expect(row?.value === 'two' && (row.n as unknown) === 'integer' && row.r === 1.5, 'got ' + JSON.stringify(row))
  })
  const bytes = new Uint8Array(256).map((_, i) => i)
  const rel = 'files/self test/original.bin'
  await check('blob raw bytes', async () => {
    await bridge.blob.writeBytes(rel, bytes)
    expect(await bridge.blob.has(rel), 'has() false after write')
    const back = await bridge.blob.readBytes(rel)
    expect(!!back && back.length === 256 && back.every((b, i) => b === i), 'read back differs')
  })
  await check('blob served to the webview', async () => {
    const url = bridge.blob.localUri(rel)
    const res = await fetch(url)
    const got = new Uint8Array(await res.arrayBuffer())
    expect(res.ok && got.length === 256 && got[255] === 255, `${url} → ${res.status} ${got.length}`)
    return url
  })
  await check('blob remove', async () => {
    await bridge.blob.remove(rel)
    expect(!(await bridge.blob.has(rel)), 'still there')
  })
  await check('note PDF export (paginated)', async () => {
    const html = '<html><body>' + Array.from({ length: 120 }, (_, i) => `<p>Self-test line ${i}</p>`).join('') + '</body></html>'
    const result = await native.exportPdf({ html, fileName: 'self-test.pdf', share: false })
    expect(result.ok && !!result.url, JSON.stringify(result))
    const pages = await canvas.rasterizePdf({ path: result.url!, outputDir: cacheUrl('self-test-pdf'), dpi: 20 })
    expect(pages.pageCount >= 2, 'pages: ' + pages.pageCount)
    await native.fileRemove({ url: result.url! })
    await native.fileRemove({ url: cacheUrl('self-test-pdf') })
    return pages.pageCount + ' pages'
  })
  await check('hnote store migrated + transaction', async () => {
    const { sql } = hnoteStore()
    const version = (await sql.get<{ user_version: number }>('PRAGMA user_version'))?.user_version
    expect(version === 5, 'user_version ' + version)
    await sql.tx(async (tx) => { await tx.run("INSERT INTO sync_state (key, value) VALUES ('self-test', '1') ON CONFLICT(key) DO UPDATE SET value = '1'") }).catch(() => {})
    await sql.tx(async (tx) => { await tx.run("UPDATE sync_state SET value = '2' WHERE key = 'self-test'"); throw new Error('rollback') }).catch(() => {})
    const row = await sql.get<{ value: string }>("SELECT value FROM sync_state WHERE key = 'self-test'")
    expect(row?.value === '1', 'rollback lost: ' + JSON.stringify(row))
  })
  await check('PencilKit ink, object eraser, lasso, media, undo and preview', async () => {
    const result = await canvas.testCore()
    expect(result.checks.length >= 10, 'native checks missing')
    return result.checks.join('; ')
  })
  await check('PencilKit canvas: mount, export, save, compose PDF', async () => {
    const hnote = await repo.createHnote({ title: 'Self-test' })
    try {
      const page = await repo.createPage(hnote.id, undefined, 'grid')
      await canvas.mount({ rect: { x: 0, y: 0, width: 320, height: 400 }, pages: [{ id: page.id, drawingUrl: '', backgroundUrl: '', template: 'grid', images: [] }], tool: 'pen', color: '#000000', strokeWidth: 5 })
      await new Promise((r) => setTimeout(r, 500))
      const drawing = cacheUrl('self-test-drawing.bin'), preview = cacheUrl('self-test-preview.png')
      await canvas.exportDrawingToFile({ pageId: page.id, path: drawing })
      await canvas.exportPreviewToFile({ pageId: page.id, scale: 1, path: preview })
      await repo.savePageDrawing(page.id, drawing, preview)
      const [saved] = await repo.listPages(hnote.id)
      expect(!!saved.previewUrl && !!saved.drawingUrl, 'not saved: ' + JSON.stringify(saved))
      const img = await fetch(webUrl(saved.previewUrl!))
      expect(img.ok && (await img.arrayBuffer()).byteLength > 0, 'preview not served: ' + img.status)
      const pdf = await canvas.exportPagesToPdf({ pages: [{ previewPath: fileUrl(`hnotes/${hnote.id}/pages/${page.id}/preview.png`), backgroundPath: '' }], outputPath: cacheUrl('self-test-pages.pdf') })
      const composed = await canvas.rasterizePdf({ path: pdf.url, outputDir: cacheUrl('self-test-pages'), dpi: 20 })
      expect(composed.pageCount === 1, 'composed pages ' + composed.pageCount)
      await native.fileRemove({ url: pdf.url })
      await native.fileRemove({ url: cacheUrl('self-test-pages') })
    } finally {
      await canvas.unmount().catch(() => {})
      await repo.deleteHnote(hnote.id)
      await hnoteStore().sql.run("DELETE FROM tombstones WHERE id = ?", [hnote.id])
    }
  })
  await check('PencilKit infinite canvas: grid-dark template, grows with ink, tiled PDF', async () => {
    const hnote = await repo.createHnote({ title: 'Self-test infinite', layout: 'infinite' })
    try {
      expect(hnote.layout === 'infinite', 'layout ' + hnote.layout)
      const page = await repo.createPage(hnote.id, undefined, 'grid-dark')
      const rect = { x: 0, y: 0, width: 320, height: 400 }
      await canvas.mount({ rect, layout: 'infinite', pageMargin: 16, pageGap: 24, pageAspectRatio: 8.5 / 11, pages: [{ id: page.id, drawingUrl: '', backgroundUrl: '', template: 'grid-dark', images: [] }], tool: 'pen', color: '#ffffff', strokeWidth: 5 })
      await new Promise((r) => setTimeout(r, 500))
      const before = await canvas.contentSize()
      expect(before.height > 0, 'no content size')
      // Ink near the bottom of the one Letter-sized canvas must grow it downward.
      const pageWidth = Math.min(screen.width, screen.height) - 32
      const bottom = pageWidth / (8.5 / 11) - 10
      await canvas.drawStroke({ pageId: page.id, points: [{ x: 20, y: bottom }, { x: pageWidth - 20, y: bottom }] })
      await new Promise((r) => setTimeout(r, 300))
      const after = await canvas.contentSize()
      expect(after.height > before.height + 100, `did not grow: ${before.height} → ${after.height}`)
      expect(Math.abs(after.width - before.width) < 1, `width changed: ${before.width} → ${after.width}`)
      // The tall preview must tile into more than one Letter page, and the
      // dark grid template must render as a dark (not white) image.
      const preview = cacheUrl('self-test-infinite-preview.png')
      await canvas.exportPreviewToFile({ pageId: page.id, scale: 1, path: preview })
      const png = await fetch(webUrl(preview))
      expect(png.ok && (await png.arrayBuffer()).byteLength > 0, 'preview not served: ' + png.status)
      const pdf = await canvas.exportPagesToPdf({ pages: [{ previewPath: preview, backgroundPath: '', tile: true }], outputPath: cacheUrl('self-test-infinite.pdf') })
      const composed = await canvas.rasterizePdf({ path: pdf.url, outputDir: cacheUrl('self-test-infinite-pages'), dpi: 20 })
      expect(composed.pageCount >= 2, 'tiled pages ' + composed.pageCount)
      await native.fileRemove({ url: pdf.url })
      await native.fileRemove({ url: cacheUrl('self-test-infinite-pages') })
      await native.fileRemove({ url: preview })
      return `${Math.round(before.height)} → ${Math.round(after.height)}pt, ${composed.pageCount} pdf pages`
    } finally {
      await canvas.unmount().catch(() => {})
      await repo.deleteHnote(hnote.id)
      await hnoteStore().sql.run("DELETE FROM tombstones WHERE id = ?", [hnote.id])
    }
  })
  await check('keyboard: the shell insets itself under the keyboard, the webview does not resize', async () => {
    // Open a fresh note in edit mode and focus the editor: the software
    // keyboard rises. The simulator shows one unless "connect hardware
    // keyboard" is on (⌘⇧K toggles it).
    const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms))
    const until = async (cond: () => boolean, what: string, ms = 4000) => {
      const end = Date.now() + ms
      while (!cond()) { if (Date.now() > end) throw new Error(`timed out waiting for ${what}`); await sleep(50) }
    }
    const heightBefore = window.innerHeight
    const note = await createNote.run({ title: 'self-test keyboard', content: 'self-test keyboard\n\nbody' })
    try {
      nav.openNote(note.id, undefined, { mode: 'live', focusBody: true })
      await until(() => document.querySelector('.notes-editor .cm-content') !== null, 'the editor')
      // Capacitor lets a programmatic focus raise the keyboard (keyboardShouldRequireUserInteraction = false).
      document.querySelector<HTMLElement>('.notes-editor .cm-content')!.focus()
      await until(() => device.keyboardInset > 0, 'keyboardWillShow (is "connect hardware keyboard" on in the simulator?)')
      const inset = device.keyboardInset
      await sleep(700) // past the keyboard's 250ms slide and past where `resize: native` would have shrunk the webview (~450ms)
      expect(window.innerHeight === heightBefore, `webview resized under the keyboard: ${heightBefore} → ${window.innerHeight}`)
      expect(getComputedStyle(document.documentElement).getPropertyValue('--keyboard-inset').trim() === `${inset}px`, `--keyboard-inset not published (${getComputedStyle(document.documentElement).getPropertyValue('--keyboard-inset')})`)
      const bar = document.querySelector('.mobile-formatting')
      expect(bar !== null, 'formatting bar not shown while editing')
      const bottom = bar!.getBoundingClientRect().bottom
      expect(Math.abs(bottom - (window.innerHeight - inset)) <= 1, `formatting bar bottom ${bottom}, keyboard top ${window.innerHeight - inset}`)
      expect(document.activeElement?.closest('.cm-content') !== null, 'editor lost focus')
      dismissKeyboard()
      await until(() => device.keyboardInset === 0, 'keyboardWillHide')
      await sleep(400)
      expect(getComputedStyle(document.querySelector('.mobile-app')!).paddingBottom === '0px', 'shell still padded after the keyboard hid')
      expect(window.innerHeight === heightBefore, 'webview resized after the keyboard hid')
      return `keyboard ${inset}px over a ${heightBefore}px webview; bar bottom ${bottom}px`
    } finally {
      nav.goTab('notes')
      await hardDeleteNote.run(note.id).catch(() => {})
    }
  })

  await check('server reachable from the webview (/health)', async () => {
    const res = await fetch(apiBaseUrl() + '/health')
    expect(res.ok, `${apiBaseUrl()} → ${res.status}`)
    return apiBaseUrl()
  }, true)

  const ok = checks.every((c) => c.ok || c.optional)
  const json = JSON.stringify({ ok, checks }, null, 2)
  console.log('[self-test] ' + json)
  await native.writeReport({ json })
}
