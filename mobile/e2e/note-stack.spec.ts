// The note stack: a note opened from inside another note (a wiki link) is
// pushed over it, so back — the button or an edge-swipe — returns to the note
// you came from, and only the next back reaches the list.
import { expect, test, type Page } from '@playwright/test'
import { closeBrowser, launch, seedNotes, type App } from './harness'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { await app.close() })
test.afterAll(closeBrowser)

const TOKEN = 'stk' + Date.now().toString(36)
const A = `Page one ${TOKEN}`
const B = `Page two ${TOKEN}`

/** The note title of the screen on top (covered layers are inert and aria-hidden). */
const title = (page: Page) => page.getByRole('textbox', { name: 'note title', exact: true })
const onList = (page: Page) => expect(page.getByRole('button', { name: 'notes', exact: true })).toHaveAttribute('aria-current', 'page')

/** A finger dragging right from the left edge (see feel.spec.ts for why plain events). */
async function edgeSwipe(page: Page, dx = 300) {
  const top = page.locator('.mobile-layer.is-top')
  await expect.poll(() => top.evaluate((node) => node.getBoundingClientRect().x)).toBe(0)
  return top.evaluate(async (node, dx: number) => {
    const fire = (type: string, cx: number) => {
      const event = new Event(type, { bubbles: true, cancelable: true })
      const point = [{ clientX: cx, clientY: 400 }]
      Object.defineProperty(event, 'touches', { value: type === 'touchend' ? [] : point })
      Object.defineProperty(event, 'changedTouches', { value: point })
      node.dispatchEvent(event)
    }
    fire('touchstart', 6)
    for (let step = 1; step <= 8; step++) {
      fire('touchmove', 6 + (dx * step) / 8)
      await new Promise((r) => setTimeout(r, 16))
    }
    // Sample the actual layers during the gesture, before releasing it.
    const under = node.previousElementSibling!
    const during = {
      dragging: node.parentElement!.classList.contains('is-dragging'),
      topX: node.getBoundingClientRect().x,
      underX: under.getBoundingClientRect().x,
      underTitle: under.querySelector<HTMLInputElement>('[aria-label="note title"]')?.value,
    }
    fire('touchend', 6 + dx)
    return during
  }, dx)
}

async function openBFromA(page: Page) {
  await page.getByText(A, { exact: true }).click()
  await expect(title(page)).toHaveValue(A)
  await page.locator('.mobile-layer.is-top [data-wikilink-target="' + B + '"]').click()
  await expect(title(page)).toHaveValue(B)
}

test.beforeEach(async () => {
  await seedNotes(app, [['a', A, `Go to [[${B}]] now`], ['b', B, 'Second page body']])
})

test('back button: note A → link to note B → back shows A → back shows the list', async () => {
  const { page } = app
  await openBFromA(page)
  await page.getByRole('button', { name: 'back to notes' }).click()
  // Svelte keeps the outgoing B layer until its pop animation finishes.
  await expect(page.locator('.mobile-layer')).toHaveCount(2)
  await expect(title(page)).toHaveValue(A)
  await expect(page.locator('.mobile-layer.is-top .cm-content')).toContainText('Go to')
  await page.getByRole('button', { name: 'back to notes' }).click()
  await onList(page)
  expect(app.errors).toEqual([])
})

test('edge-swipe: the previous note is underneath while dragging, and each swipe pops one note', async () => {
  const { page } = app
  await openBFromA(page)
  // The screen under B is note A, not the list.
  const under = page.locator('.mobile-layer.is-under').last()
  await expect(under.locator('.notes-editor .cm-content')).toContainText('Go to')
  const during = await edgeSwipe(page)
  expect(during.dragging).toBe(true)
  expect(during.underTitle).toBe(A)
  expect(during.topX).toBeCloseTo(300, 0)
  expect(during.underX).toBeGreaterThan(-117) // parallax toward the origin
  expect(during.underX).toBeLessThan(0)
  await expect(page.locator('.mobile-layer')).toHaveCount(2)
  await expect(title(page)).toHaveValue(A)
  await edgeSwipe(page)
  await onList(page)
  expect(app.errors).toEqual([])
})

test('tapping a link to the note already open does not stack a duplicate', async () => {
  const { page } = app
  await seedNotes(app, [['self', `Self ${TOKEN}`, `Loop [[Self ${TOKEN}]] here`]])
  await page.getByText(`Self ${TOKEN}`, { exact: true }).click()
  await page.locator(`.mobile-layer.is-top [data-wikilink-target="Self ${TOKEN}"]`).click()
  await expect(page.locator('.mobile-layer')).toHaveCount(2) // tabs + this note
  await page.getByRole('button', { name: 'back to notes' }).click()
  await onList(page)
  expect(app.errors).toEqual([])
})
