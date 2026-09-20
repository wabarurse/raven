// WAB-237 port: unlinked subgraphs must settle inside the canvas instead of
// being repelled out of view. v1 drove the mobile WebView bundle; v2 drives
// its own ForceGraph in the Graph screen with a hub cluster plus six unlinked
// pairs (wiki links between seeded notes, notes-only scope).
import { expect, test } from '@playwright/test'
import { closeBrowser, launch, seedNotes } from './harness'

const PAIRS = 6
const SPOKES = 18

test.afterAll(closeBrowser)

test('unlinked groups settle beside the rest of the graph instead of off-canvas', async () => {
  const app = await launch()
  try {
    const { page } = app
    // Positions are read from painted labels, and v2 only names vertices with more than one
    // link — so every edge here is a two-way reference (degree 2 on both ends).
    const notes: [string, string, string][] = [['hub', 'Hub', Array.from({ length: SPOKES }, (_, i) => `[[Hub ${i}]]`).join(' ')]]
    for (let i = 0; i < SPOKES; i++) notes.push([`h${i}`, `Hub ${i}`, '[[Hub]]'])
    for (let p = 0; p < PAIRS; p++) notes.push([`p${p}a`, `Pair ${p} A`, `[[Pair ${p} B]]`], [`p${p}b`, `Pair ${p} B`, `[[Pair ${p} A]]`])
    await page.evaluate(() => localStorage.setItem('twozero.graph.settings', JSON.stringify({ scope: 'notes', orphans: false })))
    await seedNotes(app, notes)
    await page.evaluate(() => {
      const w = window as unknown as { __positions: Record<string, { x: number; y: number }> }
      w.__positions = {}
      const arcs = new WeakMap<CanvasRenderingContext2D, { x: number; y: number }>()
      const arc = CanvasRenderingContext2D.prototype.arc
      CanvasRenderingContext2D.prototype.arc = function (x, y, radius, start, end, counter) { arcs.set(this, { x, y }); arc.call(this, x, y, radius, start, end, counter) }
      const fillText = CanvasRenderingContext2D.prototype.fillText
      CanvasRenderingContext2D.prototype.fillText = function (text, x, y, maxWidth) {
        const center = arcs.get(this), rect = this.canvas.getBoundingClientRect()
        if (center && rect.width > 0) {
          const t = this.getTransform(), ratio = this.canvas.width / rect.width
          w.__positions[String(text)] = { x: (t.a * center.x + t.c * center.y + t.e) / ratio, y: (t.b * center.x + t.d * center.y + t.f) / ratio }
        }
        if (maxWidth === undefined) fillText.call(this, text, x, y); else fillText.call(this, text, x, y, maxWidth)
      }
    })
    await page.getByRole('button', { name: 'Graph', exact: true }).click()
    // The settings panel starts closed, so the whole canvas is visible.
    await expect(page.getByRole('complementary', { name: 'Graph settings' })).toHaveCount(0)
    const canvas = page.locator('.knowledge-graph-canvas canvas').first()
    await expect(canvas).toBeVisible()
    const box = (await canvas.boundingBox())!
    await page.waitForTimeout(12_000)
    await page.evaluate(() => { (window as unknown as { __positions: Record<string, unknown> }).__positions = {} })
    await page.waitForTimeout(1_500)
    const positions = await page.evaluate(() => (window as unknown as { __positions: Record<string, { x: number; y: number }> }).__positions)

    expect(Object.keys(positions)).toHaveLength(SPOKES + 1 + PAIRS * 2)
    const offscreen = Object.entries(positions).filter(([, at]) => at.x < 0 || at.x > box.width || at.y < 0 || at.y > box.height).map(([label]) => label)
    expect(offscreen).toEqual([])
    const gaps = Array.from({ length: PAIRS }, (_, p) => {
      const a = positions[`Pair ${p} A`], b = positions[`Pair ${p} B`]
      return Math.hypot(a.x - b.x, a.y - b.y)
    })
    expect(Math.min(...gaps)).toBeGreaterThan(15)
    expect(app.errors).toEqual([])
  } finally {
    await app.close()
  }
})
