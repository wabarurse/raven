import { _electron as electron, expect, test } from '@playwright/test'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'
import { GRAPH_HTML } from '../../shared/graph/src/generated/graphHtml'

// WAB-237: nothing in a force simulation attracts two subgraphs that share no
// link, so the repel used to push every unlinked group out of the viewport —
// the graph settled several times larger than the view it had been fitted to.
// This drives the real canvas: a hub cluster plus six unlinked pairs, and every
// node has to end up inside the canvas with its own spacing intact.
const WIDTH = 900
const HEIGHT = 700
const PAIRS = 6
const SPOKES = 18

function graph() {
  const nodes = [{ id: 'note:hub', type: 'note', label: 'Hub', val: 6 }]
  const links: { source: string; target: string }[] = []
  for (let i = 0; i < SPOKES; i++) {
    nodes.push({ id: 'note:h' + i, type: 'note', label: 'Hub ' + i, val: 2 })
    links.push({ source: i % 5 === 0 ? 'note:hub' : 'note:h' + (i - 1), target: 'note:h' + i })
  }
  for (let p = 0; p < PAIRS; p++) {
    nodes.push({ id: `note:p${p}a`, type: 'note', label: `Pair ${p} A`, val: 2 }, { id: `note:p${p}b`, type: 'note', label: `Pair ${p} B`, val: 2 })
    links.push({ source: `note:p${p}a`, target: `note:p${p}b` })
  }
  return { nodes, links }
}

test('unlinked groups settle beside the rest of the graph instead of off-canvas', async () => {
  const userData = mkdtempSync(join(tmpdir(), 'twozero-graph-groups-'))
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
  try {
    const page = await app.firstWindow()
    await page.goto('about:blank')
    await page.setViewportSize({ width: WIDTH, height: HEIGHT })
    const errors: string[] = []
    page.on('pageerror', error => errors.push(String(error)))
    // Labels are painted on the canvas, so node screen positions are recovered
    // from the arc + fillText pair, as in mobile-web-bundles.spec.ts.
    await page.evaluate(() => {
      const w = window as unknown as { ReactNativeWebView: { postMessage: (message: string) => void }; __messages: Record<string, unknown>[]; __positions: Record<string, { x: number; y: number }> }
      w.__messages = []
      w.__positions = {}
      w.ReactNativeWebView = { postMessage: message => w.__messages.push(JSON.parse(message)) }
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
    await page.setContent(GRAPH_HTML)
    await expect.poll(() => page.evaluate(() => (window as unknown as { __messages: Record<string, unknown>[] }).__messages)).toContainEqual({ type: 'ready' })
    await page.evaluate(payload => window.dispatchEvent(new MessageEvent('message', { data: JSON.stringify(payload) })), {
      type: 'props', ...graph(), width: WIDTH, height: HEIGHT,
      display: { scope: 'notes', arrows: false, labels: 1, nodeSize: 1, linkWidth: 1.5, repel: 240 },
    })
    await expect(page.locator('canvas').first()).toBeVisible()
    // Let the simulation settle, then read only the frames painted afterwards.
    await page.waitForTimeout(12_000)
    await page.evaluate(() => { (window as unknown as { __positions: Record<string, unknown> }).__positions = {} })
    await page.waitForTimeout(1_500)
    const positions = await page.evaluate(() => (window as unknown as { __positions: Record<string, { x: number; y: number }> }).__positions)

    expect(Object.keys(positions)).toHaveLength(SPOKES + 1 + PAIRS * 2)
    const offscreen = Object.entries(positions).filter(([, at]) => at.x < 0 || at.x > WIDTH || at.y < 0 || at.y > HEIGHT).map(([label]) => label)
    expect(offscreen).toEqual([])
    // Cohesion moves whole groups; it must not crush the spacing inside one.
    const gaps = Array.from({ length: PAIRS }, (_, p) => {
      const a = positions[`Pair ${p} A`], b = positions[`Pair ${p} B`]
      return Math.hypot(a.x - b.x, a.y - b.y)
    })
    expect(Math.min(...gaps)).toBeGreaterThan(15)
    expect(errors).toEqual([])
  } finally {
    await app.close()
    rmSync(userData, { recursive: true, force: true })
  }
})
