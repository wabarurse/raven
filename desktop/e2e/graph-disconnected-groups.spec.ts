import { _electron as electron, expect, test } from '@playwright/test'
import { build } from 'esbuild'
import { mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join, resolve } from 'path'

// WAB-237: nothing in a force simulation attracts two subgraphs that share no
// link, so the repel used to push every unlinked group out of the viewport —
// the graph settled several times larger than the view it had been fitted to.
// This drives the real canvas of v1's React ForceGraph core (shared/graph):
// a hub cluster plus six unlinked pairs, and every node has to end up inside
// the canvas with its own spacing intact. The core used to reach this spec
// through the Expo app's WebView graph bundle; since WAB-243 removed that, the
// spec bundles the same component itself (e2e/fixtures/graphCore.tsx).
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

/** The ForceGraph core as one inline script (React and the graph libs from desktop/node_modules). */
async function graphPage(): Promise<string> {
  const desktop = resolve(__dirname, '..')
  const result = await build({
    entryPoints: [join(__dirname, 'fixtures', 'graphCore.tsx')],
    bundle: true, format: 'iife', jsx: 'automatic', write: false, minify: true,
    nodePaths: [join(desktop, 'node_modules')],
    define: { 'process.env.NODE_ENV': '"production"' },
    logLevel: 'silent',
  })
  const js = result.outputFiles[0].text.replace(/<\/script/gi, '<\\/script')
  return `<!doctype html><html><head><meta charset="utf-8"><style>html,body{margin:0;background:#1e1e1e}</style></head><body><div id="root"></div><script>${js}</script></body></html>`
}

test('unlinked groups settle beside the rest of the graph instead of off-canvas', async () => {
  const html = await graphPage()
  const userData = mkdtempSync(join(tmpdir(), 'twozero-graph-groups-'))
  const app = await electron.launch({ args: [resolve(__dirname, '../out/main/index.js')], env: { ...process.env, IS_DEV: 'true', TWOZERO_USER_DATA_DIR: userData, ELECTRON_RENDERER_URL: '' } })
  try {
    const page = await app.firstWindow()
    await page.goto('about:blank')
    await page.setViewportSize({ width: WIDTH, height: HEIGHT })
    const errors: string[] = []
    page.on('pageerror', error => errors.push(String(error)))
    // Labels are painted on the canvas, so node screen positions are recovered
    // from the arc + fillText pair.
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
          const transform = this.getTransform(), ratio = this.canvas.width / rect.width
          w.__positions[String(text)] = { x: rect.left + (transform.a * center.x + transform.c * center.y + transform.e) / ratio, y: rect.top + (transform.b * center.x + transform.d * center.y + transform.f) / ratio }
        }
        if (maxWidth === undefined) fillText.call(this, text, x, y); else fillText.call(this, text, x, y, maxWidth)
      }
    })
    await page.setContent(html)
    await page.evaluate(props => (window as unknown as { renderGraph: (p: unknown) => void }).renderGraph(props), {
      ...graph(), width: WIDTH, height: HEIGHT,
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
