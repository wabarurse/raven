// How the app MOVES, frame by frame: a push, a pop, a released edge-swipe and
// a sheet each run exactly one transform animation on the shared curve (no
// CSS transition doubling it), the covered screen parallaxes in lockstep with
// the one over it, and back leaves the frame it was tapped in. The numbers
// are sampled with requestAnimationFrame inside the page, so a regression to
// two animation systems (which drift apart by a frame or more) fails here.
import { expect, test, type Page } from '@playwright/test'
import { closeBrowser, launch, seedNotes, type App } from './harness'

let app: App
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

const EASING = 'cubic-bezier(0.32, 0.72, 0, 1)'
const WIDTH = 390

type Motion = {
  /** Running animations on the element that carry a transform keyframe, with their timing. */
  transformAnimations: { duration: number; easing: string }[]
  /** Any CSS `transition` on transform would be a second system on the property. */
  cssTransition: string
}

/** The animations currently driving an element, as the brief defines "one system". */
function motion(page: Page, selector: string): Promise<Motion> {
  return page.locator(selector).first().evaluate((node) => {
    const running = node.getAnimations().filter((a) => a.playState === 'running' || a.playState === 'finished')
    const transformAnimations = running
      .filter((a) => (a.effect as KeyframeEffect).getKeyframes().some((k) => 'transform' in k))
      .map((a) => ({ duration: Number((a.effect as KeyframeEffect).getTiming().duration), easing: (a.effect as KeyframeEffect).getTiming().easing ?? '' }))
    const style = getComputedStyle(node)
    const cssTransition = style.transitionProperty.split(',').map((s) => s.trim()).includes('transform') || style.transitionProperty.trim() === 'all'
      ? `${style.transitionProperty} ${style.transitionDuration}` : ''
    return { transformAnimations, cssTransition: style.transitionDuration === '0s' ? '' : cssTransition }
  })
}

/**
 * Sample the x of the first layer (the tab shell) and the last one (the screen
 * pushed or leaving over it) each frame for `frames` frames. `start()` runs
 * inside the page first, so the very first sample is the frame after the cause.
 */
function sampleLayers(page: Page, frames: number, start: () => void) {
  return page.evaluate(async ([frames, startSource]: [number, string]) => {
    const samples: { t: number; top: number | null; under: number | null }[] = []
    const t0 = performance.now()
    // eslint-disable-next-line no-new-func
    new Function(startSource)()
    const read = (selector: string) => {
      const node = document.querySelector(selector)
      return node ? Math.round(node.getBoundingClientRect().x * 10) / 10 : null
    }
    for (let i = 0; i < frames; i++) {
      await new Promise(requestAnimationFrame)
      samples.push({ t: Math.round(performance.now() - t0), top: read('.mobile-layer:last-child'), under: read('.mobile-layer:first-child') })
    }
    return samples
  }, [frames, `(${start.toString()})()`] as [number, string])
}

/** A finger dragging right from the left edge, released after `dx` (same plain-event trick as feel.spec.ts). */
async function edgeDrag(page: Page, dx: number) {
  await page.locator('.mobile-layer.is-top').evaluate(async (node, dx: number) => {
    const fire = (type: string, cx: number) => {
      const event = new Event(type, { bubbles: true, cancelable: true })
      const point = [{ clientX: cx, clientY: 400 }]
      Object.defineProperty(event, 'touches', { value: type === 'touchend' ? [] : point })
      Object.defineProperty(event, 'changedTouches', { value: point })
      node.dispatchEvent(event)
    }
    fire('touchstart', 6)
    for (let step = 1; step <= 6; step++) {
      fire('touchmove', 6 + (dx * step) / 6)
      await new Promise((r) => setTimeout(r, 30)) // slow enough not to count as a flick
    }
    fire('touchend', 6 + dx)
  }, dx)
}

test.beforeEach(async () => {
  app = await launch()
  await seedNotes(app, [['n1', 'Motion note', 'body text']])
})

test('push: the new screen and the parallaxing one underneath move as one animation, in lockstep', async () => {
  const { page } = app
  const row = page.getByText('Motion note', { exact: true })
  await expect(row).toBeVisible()

  const samples = await sampleLayers(page, 24, () => {
    ;(document.evaluate("//*[text()='Motion note']", document, null, 9, null).singleNodeValue as HTMLElement).click()
  })
  console.log('push samples', JSON.stringify(samples))
  // The screen is on its way in from the first frame after the tap and never goes backwards. It sits at
  // 100% on that frame; headless WebKit occasionally delivers the first rAF a few ms into the move, so
  // the first sample may already be a little way in (≈20 ms on this curve), never half-way.
  const tops = samples.map((s) => s.top).filter((x): x is number => x !== null)
  expect(tops.length).toBeGreaterThan(10)
  expect(tops[0]).toBeGreaterThanOrEqual(WIDTH - 70)
  expect(tops[1]).toBeLessThan(WIDTH)
  expect(tops[1]).toBeGreaterThan(0)
  for (let i = 1; i < tops.length; i++) expect(tops[i]).toBeLessThanOrEqual(tops[i - 1] + 0.5)
  expect(tops.at(-1)).toBe(0)

  // One system: the covered layer sits at exactly -30% of the distance the top one has come.
  const drift = samples
    .filter((s) => s.top !== null && s.under !== null && s.top > 0)
    .map((s) => Math.abs(s.under! - (-0.3 * (WIDTH - s.top!))))
  expect(drift.length).toBeGreaterThan(5)
  expect(Math.max(...drift)).toBeLessThan(1.5)

  // While it moves: exactly one transform animation on each layer, on the shared timing, and no CSS transition.
  await page.getByRole('button', { name: 'back to notes' }).click()
  await expect(page.getByRole('button', { name: 'notes', exact: true })).toHaveAttribute('aria-current', 'page')
  await row.click()
  const top = await motion(page, '.mobile-layer.is-top')
  const under = await motion(page, '.mobile-layer.is-under')
  expect(top.cssTransition).toBe('')
  expect(under.cssTransition).toBe('')
  expect(top.transformAnimations).toEqual([{ duration: 340, easing: EASING }])
  expect(under.transformAnimations).toEqual([{ duration: 340, easing: EASING }])
  expect(app.errors).toEqual([])
})

test('back: the pop starts the frame after the tap even when the save is slow, and the edit still lands', async () => {
  const { page } = app
  await page.getByText('Motion note', { exact: true }).click()
  await expect(page.getByRole('button', { name: 'back to notes' })).toBeVisible()
  // Type so there is a pending autosave for back() to flush.
  await page.getByRole('button', { name: 'edit note', exact: true }).click()
  await page.locator('.notes-editor .cm-content').click()
  await page.keyboard.press('ControlOrMeta+End')
  await page.keyboard.type(' plus edit')
  await expect(page.locator('.notes-editor .cm-content')).toContainText('plus edit')
  // A phone's SQLite write goes over the plugin bridge; make every write take
  // 150ms, as a slow device would, so a back that waits for it is caught.
  await page.evaluate(() => {
    const db = window.sync.db as { run: (...a: unknown[]) => Promise<unknown>; batch: (...a: unknown[]) => Promise<unknown> }
    const slow = <T extends (...a: unknown[]) => Promise<unknown>>(fn: T) => (async (...a: unknown[]) => { await new Promise((r) => setTimeout(r, 150)); return fn(...a) }) as T
    db.run = slow(db.run.bind(db))
    db.batch = slow(db.batch.bind(db))
  })

  const samples = await sampleLayers(page, 30, () => {
    document.querySelector<HTMLElement>('[aria-label="back to notes"]')!.click()
  })
  console.log('pop samples', JSON.stringify(samples))
  // The last layer is the leaving note until Svelte removes it: by the second
  // frame after the tap it must be on its way out (the first may be the move's t=0).
  const leaving = samples.map((s) => s.top)
  expect(leaving[1]).not.toBeNull()
  expect(leaving[1]!).toBeGreaterThan(0)
  expect(samples[1].t).toBeLessThan(50)
  // The tab shell comes back from -30% to 0 in step with it.
  const under = samples.map((s) => s.under).filter((x): x is number => x !== null)
  expect(under[1]).toBeGreaterThan(-0.3 * WIDTH)
  for (let i = 1; i < under.length; i++) expect(under[i]).toBeGreaterThanOrEqual(under[i - 1] - 0.5)
  const drift = samples
    .filter((s) => s.top !== null && s.top > 0 && s.top < WIDTH)
    .map((s) => Math.abs(s.under! - (-0.3 * (WIDTH - s.top!))))
  expect(Math.max(...drift)).toBeLessThan(1.5)
  // And the edit was still saved, after the screen had gone.
  await expect.poll(async () => (await page.evaluate(() => window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE id = ?', ['n1'])))[0]?.content).toContain('plus edit')
  expect(app.errors).toEqual([])
})

test('back twice, quickly, from depth 2 lands on depth 1: the leaving screen takes no input and the revealed one none until it has gone', async () => {
  const { page } = app
  // list → A → (wiki link) B: depth 2.
  await seedNotes(app, [['a', 'Stack A', 'Go to [[Stack B]] now'], ['b', 'Stack B', 'Second page body']])
  const title = page.getByRole('textbox', { name: 'note title', exact: true })
  await page.getByText('Stack A', { exact: true }).click()
  await expect(title).toHaveValue('Stack A')
  await page.locator('.mobile-layer.is-top [data-wikilink-target="Stack B"]').click()
  await expect(title).toHaveValue('Stack B')
  await expect.poll(() => page.locator('.mobile-layer.is-top').evaluate((n) => n.getBoundingClientRect().x)).toBe(0)
  await expect(page.locator('.mobile-layer')).toHaveCount(3)
  await page.waitForTimeout(400) // let the push settle so a back is accepted at all

  // Two taps at the back button's position, ~80ms apart (hit-tested at the
  // point, as a finger is — WebKit's touchscreen.tap synthesises no click): the
  // second lands on whatever is there by then — B sliding off, or A's own back button.
  const box = (await page.getByRole('button', { name: 'back to notes' }).boundingBox())!
  const x = box.x + box.width / 2, y = box.y + box.height / 2
  await page.mouse.click(x, y)
  const during = await page.evaluate(async () => {
    await new Promise(requestAnimationFrame)
    const leaving = document.querySelector<HTMLElement>('.mobile-layer.is-leaving')
    return { layers: document.querySelectorAll('.mobile-layer').length, inert: leaving?.inert ?? null, pointerEvents: leaving ? getComputedStyle(leaving).pointerEvents : null }
  })
  await page.waitForTimeout(60)
  await page.mouse.click(x, y)
  // B was still leaving when the first tap landed, and was out of reach.
  expect(during).toEqual({ layers: 3, inert: true, pointerEvents: 'none' })
  // The outro finishes on A, not the list.
  await expect(page.locator('.mobile-layer')).toHaveCount(2)
  await expect(title).toHaveValue('Stack A')
  await expect(page.locator('.mobile-tab-bar [aria-current="page"]')).toHaveCount(0)
  await page.waitForTimeout(400)
  await expect(title).toHaveValue('Stack A')
  // Once B has gone, back works as before.
  await page.mouse.click(x, y)
  await expect(page.getByRole('button', { name: 'notes', exact: true })).toHaveAttribute('aria-current', 'page')
  expect(app.errors).toEqual([])
})

test('a released edge-swipe eases back as one animation; a committed one pops from where the finger left it', async () => {
  const { page } = app
  await page.getByText('Motion note', { exact: true }).click()
  await expect(page.getByRole('button', { name: 'back to notes' })).toBeVisible()
  await expect.poll(() => page.locator('.mobile-layer.is-top').evaluate((n) => n.getBoundingClientRect().x)).toBe(0)

  // Short: released at ~60px, the screen eases back to 0 along one animation.
  await edgeDrag(page, 60)
  const settling = await motion(page, '.mobile-layer.is-top')
  expect(settling.cssTransition).toBe('')
  expect(settling.transformAnimations).toHaveLength(1)
  expect(settling.transformAnimations[0].easing).toBe(EASING)
  const backToRest = await sampleLayers(page, 20, () => {})
  const xs = backToRest.map((s) => s.top!).filter((x) => x !== null)
  for (let i = 1; i < xs.length; i++) expect(xs[i]).toBeLessThanOrEqual(xs[i - 1] + 0.5)
  expect(xs.at(-1)).toBe(0)
  await expect(page.getByRole('button', { name: 'back to notes' })).toBeVisible()

  // Committed: released past a third of the width, the pop continues from there — no jump back to 0.
  const samples = await sampleLayers(page, 2, () => {
    const node = document.querySelector<HTMLElement>('.mobile-layer.is-top')!
    const fire = (type: string, cx: number) => {
      const event = new Event(type, { bubbles: true, cancelable: true })
      const point = [{ clientX: cx, clientY: 400 }]
      Object.defineProperty(event, 'touches', { value: type === 'touchend' ? [] : point })
      Object.defineProperty(event, 'changedTouches', { value: point })
      node.dispatchEvent(event)
    }
    fire('touchstart', 6)
    for (const x of [40, 80, 120, 160, 200, 240]) fire('touchmove', x)
    fire('touchend', 240)
  })
  expect(samples[0].top).toBeGreaterThan(200)
  await expect(page.getByRole('button', { name: 'notes', exact: true })).toHaveAttribute('aria-current', 'page')
  expect(app.errors).toEqual([])
})

test('a sheet slides up as one transform animation and its backdrop fades on the same clock', async () => {
  const { page } = app
  await page.getByText('Motion note', { exact: true }).click()
  await page.getByRole('button', { name: 'note actions', exact: true }).click()
  const sheet = await motion(page, '.mobile-sheet')
  expect(sheet.cssTransition).toBe('')
  expect(sheet.transformAnimations).toEqual([{ duration: 340, easing: EASING }])
  const backdrop = await page.locator('.mobile-backdrop').evaluate((node) => {
    const a = node.getAnimations().filter((a) => (a.effect as KeyframeEffect).getKeyframes().some((k) => 'opacity' in k))
    return a.map((x) => ({ duration: Number((x.effect as KeyframeEffect).getTiming().duration), easing: (x.effect as KeyframeEffect).getTiming().easing }))
  })
  expect(backdrop).toEqual([{ duration: 340, easing: EASING }])
  // will-change is only held while it moves.
  await expect.poll(() => page.locator('.mobile-sheet').evaluate((n) => n.getAnimations().length)).toBe(0)
  expect(await page.locator('.mobile-sheet').evaluate((n) => (n as HTMLElement).style.willChange)).toBe('')
  await page.getByRole('button', { name: 'done', exact: true }).click()
  await expect(page.locator('.mobile-sheet')).toHaveCount(0)
  expect(app.errors).toEqual([])
})

/**
 * Count anything that animates a list row: CSS animations (`animationstart`)
 * and WAAPI intros (`Element.animate` with a duration; Svelte's zero-length
 * "hold the start frame" call before an intro is not an animation).
 */
async function watchRows(page: Page) {
  await page.evaluate(() => {
    const w = window as unknown as { __rowAnimations: string[] }
    w.__rowAnimations = []
    const name = (row: Element) => row.querySelector('.knowledge-file-name')?.textContent?.trim()
    document.addEventListener('animationstart', (e) => {
      const row = (e.target as Element).closest?.('.knowledge-file-row')
      if (row) w.__rowAnimations.push(`css:${name(row)}`)
    }, true)
    const animate = Element.prototype.animate
    Element.prototype.animate = function (this: Element, ...args: Parameters<Element['animate']>) {
      const row = this.closest('.knowledge-file-row')
      const options = args[1]
      const duration = typeof options === 'number' ? options : Number(options?.duration ?? 0)
      if (row && duration > 0) w.__rowAnimations.push(`waapi:${name(row)}:${duration}ms`)
      return animate.apply(this, args)
    }
  })
}

/** What has animated so far, after letting the frame an intro starts on go by. */
const rowAnimations = async (page: Page) => {
  await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))))
  return page.evaluate(() => (window as unknown as { __rowAnimations: string[] }).__rowAnimations)
}
const rowOrder = (page: Page) => page.evaluate(() => [...document.querySelectorAll('.knowledge-file-row .knowledge-file-name')].map((n) => n.textContent?.trim()))

test('list: a save landing during the pop neither re-animates nor reorders the rows under the move; the re-sort waits for it to settle', async () => {
  const { page } = app
  // Three notes with distinct times so the list has a definite order: newest first.
  await page.evaluate(async () => {
    const at = (minutesAgo: number) => new Date(Date.now() - minutesAgo * 60_000).toISOString()
    for (const [id, title, m] of [['c1', 'Churn newest', 1], ['c2', 'Churn middle', 2], ['c3', 'Churn oldest', 3]] as const)
      await window.sync.db.run('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, 0, ?, ?, 1)', [id, title, 'body', at(m), at(m)])
    await window.sync.db.run('DELETE FROM notes WHERE id = ?', ['n1'])
  })
  await app.reload()
  await expect(page.getByText('Churn oldest', { exact: true })).toBeVisible()
  expect(await rowOrder(page)).toEqual(['Churn newest', 'Churn middle', 'Churn oldest'])
  await watchRows(page)

  // Edit the oldest note and come straight back, so the save is flushed by back() and lands mid-pop.
  await page.getByText('Churn oldest', { exact: true }).click()
  await page.getByRole('button', { name: 'edit note', exact: true }).click()
  await page.locator('.notes-editor .cm-content').click()
  await page.keyboard.press('ControlOrMeta+End')
  await page.keyboard.type(' churne')
  await expect(page.locator('.notes-editor .cm-content')).toContainText('churne')
  // The flush's invalidate refetches the list; put that refetch inside the pop by slowing the write.
  await page.evaluate(() => {
    const db = window.sync.db as { run: (...a: unknown[]) => Promise<unknown>; batch: (...a: unknown[]) => Promise<unknown> }
    const slow = <T extends (...a: unknown[]) => Promise<unknown>>(fn: T) => (async (...a: unknown[]) => { await new Promise((r) => setTimeout(r, 60)); return fn(...a) }) as T
    db.run = slow(db.run.bind(db))
    db.batch = slow(db.batch.bind(db))
  })

  await page.keyboard.type('d') // the last keystroke restarts the 800ms autosave clock, so back() is what saves
  const frames = await page.evaluate(async () => {
    document.querySelector<HTMLElement>('[aria-label="back to notes"]')!.click()
    const out: { t: number; order: string[]; leaving: boolean }[] = []
    const t0 = performance.now()
    for (let i = 0; i < 26; i++) {
      await new Promise(requestAnimationFrame)
      out.push({
        t: Math.round(performance.now() - t0),
        order: [...document.querySelectorAll('.knowledge-file-row .knowledge-file-name')].map((n) => n.textContent!.trim()),
        leaving: document.querySelectorAll('.mobile-layer').length > 1,
      })
    }
    return out
  })
  console.log('list frames', JSON.stringify(frames))
  // The save landed while the screen was still leaving …
  const saved = await page.evaluate(() => window.sync.db.all<{ content: string }>('SELECT content FROM notes WHERE id = ?', ['c3']))
  expect(saved[0]?.content).toContain('churned')
  expect(frames.some((f) => f.leaving)).toBe(true)
  // … yet every frame of the move showed the rows in the order they started in.
  for (const f of frames.filter((f) => f.leaving)) expect(f.order).toEqual(['Churn newest', 'Churn middle', 'Churn oldest'])
  // Once the move has settled the edited note takes its new place at the top — a plain move, not a fade.
  await expect.poll(() => rowOrder(page), { timeout: 2000 }).toEqual(['Churn oldest', 'Churn newest', 'Churn middle'])
  expect(await rowAnimations(page)).toEqual([])
  expect(app.errors).toEqual([])
})

test('list: rows fade in once when they first appear, not again when a refetch moves them', async () => {
  const { page } = app
  // The seeded row's own intro is not under test: let it land before counting.
  await expect(page.getByText('Motion note', { exact: true })).toBeVisible()
  await watchRows(page)
  const editAndBack = async (title: string) => {
    await page.getByText(title, { exact: true }).click()
    const edit = page.getByRole('button', { name: 'edit note', exact: true })
    if (await edit.isVisible()) await edit.click() // the note remembers its mode; the second open is already editable
    await page.locator('.notes-editor .cm-content').click()
    await page.keyboard.press('ControlOrMeta+End')
    await page.keyboard.type(' x')
    await page.getByRole('button', { name: 'back to notes' }).click()
    await expect(page.getByRole('button', { name: 'notes', exact: true })).toHaveAttribute('aria-current', 'page')
  }
  // A note that arrived behind the list's back (as a pull would bring it) shows up on the next refetch: a new row, it fades in.
  await page.evaluate(async () => {
    const soon = new Date(Date.now() + 60_000).toISOString()
    await window.sync.db.run('INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, ?, ?, 0, 0, ?, ?, 1)', ['n2', 'Arrived note', 'body', soon, soon])
  })
  await editAndBack('Motion note')
  await expect.poll(() => rowOrder(page)).toEqual(['Arrived note', 'Motion note'])
  expect(await rowAnimations(page)).toEqual(['waapi:Arrived note:180ms'])
  // Now a refetch that only moves rows: the edited note goes back above the other. Nothing fades.
  await page.evaluate(async () => {
    await window.sync.db.run('UPDATE notes SET updated_at = ? WHERE id = ?', [new Date(Date.now() - 600_000).toISOString(), 'n2'])
  })
  await editAndBack('Motion note')
  await expect.poll(() => rowOrder(page)).toEqual(['Motion note', 'Arrived note'])
  expect(await rowAnimations(page)).toEqual(['waapi:Arrived note:180ms'])
  expect(app.errors).toEqual([])
})
