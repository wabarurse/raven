// WAB-251 port — right-click a note's node on the graph for "copy link": the
// link to that note's local graph on the web (/share/graph/{uuid}). v2 shows
// the platform's own context menu through the bridge (the harness records the
// items on window.__menuItems) and copies through bridge.copyText (recorded as
// window.__native.copiedText). The page exists only for a PUBLISHED note, so a
// private note gets an explanation instead of a dead link. Node positions come
// from the canvas (arc + fillText); v2 names a node only once it has more than
// one link, so each note we right-click is given two.
import { expect, test } from '@playwright/test'
import { closeBrowser, launch } from './harness'

test.afterAll(closeBrowser)

type Positions = Record<string, { x: number; y: number }>
type MenuItem = { text: string; enabled?: boolean; action: () => void }

test('right-click a graph node to copy the link to its subgraph page', async () => {
  const app = await launch()
  try {
    const { page } = app
    const sharedId = '11111111-1111-1111-1111-111111111111'
    const hiddenId = '22222222-2222-2222-2222-222222222222'
    // Seeded straight into SQLite (as the harness's seedNotes does), the first
    // one already published, so a single reload shows the graph.
    await page.evaluate(async (rows) => {
      const now = new Date().toISOString()
      for (const [id, title, body, isPublic] of rows) {
        await window.sync.db.run('INSERT INTO notes (id, title, content, is_pinned, is_public, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, ?, 0, ?, ?, 1)', [id, title, body, isPublic, now, now])
      }
    }, [
      [sharedId, 'Shared hub', 'see [[Hidden hub]] and [[Spoke]]', 1],
      [hiddenId, 'Hidden hub', 'see [[Shared hub]] and [[Spoke]]', 0],
      ['33333333-3333-3333-3333-333333333333', 'Spoke', '', 0],
    ] as [string, string, string, number][])
    await app.reload()

    await page.evaluate(() => {
      const w = window as unknown as { __positions: Positions }
      w.__positions = {}
      const arcs = new WeakMap<CanvasRenderingContext2D, { x: number; y: number }>()
      const arc = CanvasRenderingContext2D.prototype.arc
      CanvasRenderingContext2D.prototype.arc = function (x, y, radius, start, end, counter) { arcs.set(this, { x, y }); arc.call(this, x, y, radius, start, end, counter) }
      const fillText = CanvasRenderingContext2D.prototype.fillText
      CanvasRenderingContext2D.prototype.fillText = function (text, x, y, maxWidth) {
        const center = arcs.get(this), rect = this.canvas.getBoundingClientRect()
        if (center && rect.width > 0) {
          const transform = this.getTransform(), ratio = this.canvas.width / rect.width
          w.__positions[String(text)] = { x: rect.left + (transform.a * center.x + transform.c * center.y + transform.e) / ratio, y: rect.top + (transform.b * center.x + transform.d * center.y + transform.f) / ratio }
        }
        if (maxWidth === undefined) fillText.call(this, text, x, y); else fillText.call(this, text, x, y, maxWidth)
      }
    })
    const positions = async (): Promise<Positions> => {
      await page.evaluate(() => { (window as unknown as { __positions: Positions }).__positions = {} })
      await page.waitForTimeout(700)
      return page.evaluate(() => (window as unknown as { __positions: Positions }).__positions)
    }
    const native = () => page.evaluate(() => (window as unknown as { __native: { copiedText: string[]; menus: string[][] } }).__native)
    const rightClick = async (label: string) => {
      const at = (await positions())[label]
      expect(at, `no node painted for ${label}`).toBeTruthy()
      await page.mouse.move(at.x, at.y)
      await page.waitForTimeout(200)
      await page.mouse.click(at.x, at.y, { button: 'right' })
    }
    const chooseCopyLink = () => page.evaluate(() => {
      const items = (window as unknown as { __menuItems: MenuItem[] }).__menuItems
      const item = items.find((i) => i.text === 'copy link')
      if (!item) throw new Error('no Copy link item in ' + items.map((i) => i.text).join(', '))
      item.action()
    })

    await page.getByRole('button', { name: 'graph', exact: true }).click()
    await expect(page.locator('.knowledge-graph-canvas canvas').first()).toBeVisible()
    await page.waitForTimeout(6_000) // let the simulation settle

    // A public note: the native menu offers Copy link, and it copies the subgraph URL.
    await rightClick('Shared hub')
    await expect.poll(async () => (await native()).menus.at(-1)).toEqual(['copy link'])
    await chooseCopyLink()
    await expect.poll(async () => (await native()).copiedText).toEqual([`${app.api.url}/share/graph/${sharedId}`])
    await expect(page.getByRole('status').filter({ hasText: 'link copied' })).toBeVisible()

    // A private note: the menu appears, but choosing it explains instead of copying.
    await rightClick('Hidden hub')
    await expect.poll(async () => (await native()).menus.length).toBe(2)
    await chooseCopyLink()
    await expect(page.getByRole('alert').filter({ hasText: /private.*make it public/i })).toBeVisible()
    expect((await native()).copiedText).toEqual([`${app.api.url}/share/graph/${sharedId}`])

    expect(app.errors, app.errors.join('\n')).toEqual([])
  } finally {
    await app.close()
  }
})
