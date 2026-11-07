// One-off: reference screenshots of the Capacitor app's Handwritten tab and
// notebook screen (the look ravenh has to match), via the e2e harness.
//   node --experimental-strip-types mobile/raven/e2e/ref-shots.mts <outDir>
import { mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { closeBrowser, launch, type App } from './harness.ts'

const out = process.argv[2]
if (!out) throw new Error('outDir required')
mkdirSync(out, { recursive: true })

const sizes = { phone: { width: 390, height: 844 }, pad: { width: 834, height: 1194 } }

async function sleep(ms: number) { await new Promise((r) => setTimeout(r, ms)) }

async function shoot(app: App, name: string) {
  await sleep(450)
  await app.page.screenshot({ path: join(out, name + '.png') })
  console.log('wrote', name)
}

async function newNotebook(app: App, infinite = false) {
  const { page } = app
  await page.getByRole('button', { name: '+ new', exact: true }).click()
  const sheet = page.getByRole('dialog', { name: 'new handwritten note' })
  if (infinite) await sheet.getByRole('switch', { name: /infinite note/ }).click()
  await sheet.getByRole('button', { name: infinite ? 'create infinite note' : 'create notebook' }).click()
  await page.getByTestId('hnote-title').waitFor()
}

for (const [device, viewport] of Object.entries(sizes)) {
  for (const scheme of ['dark', 'light'] as const) {
    const app = await launch()
    const { page } = app
    await page.setViewportSize(viewport)
    await page.emulateMedia({ colorScheme: scheme })
    const tag = `${device}-${scheme}`
    await page.getByRole('button', { name: 'handwritten', exact: true }).click()
    await page.getByText('no handwritten notes yet. tap + to start one.').waitFor()
    await shoot(app, `list-empty-${tag}`)

    // Three notebooks: two paged (one renamed + bookmarked), one infinite.
    await newNotebook(app)
    const first = (await app.canvas()).props.pages?.[0]?.id
    await app.canvasEmit('drawingChanged', { pageId: first })
    await sleep(1500)
    await page.getByRole('button', { name: 'rename notebook' }).click()
    await page.getByRole('textbox', { name: 'notebook title' }).fill('meeting notes')
    await page.getByRole('textbox', { name: 'notebook title' }).press('Enter')
    // Toolbar + page nav on the notebook screen, with three pages.
    await page.getByRole('button', { name: 'add page', exact: true }).click()
    await page.getByRole('dialog', { name: 'add page', exact: true }).waitFor()
    await shoot(app, `add-page-sheet-${tag}`)
    await page.getByRole('dialog', { name: 'add page', exact: true }).getByRole('button', { name: 'grid dark' }).click()
    await page.getByRole('button', { name: 'add page', exact: true }).click()
    await page.getByRole('dialog', { name: 'add page', exact: true }).getByRole('button', { name: 'grid light' }).click()
    await sleep(300)
    await shoot(app, `notebook-${tag}`)
    await page.getByRole('button', { name: 'pages', exact: true }).click()
    await page.getByRole('dialog', { name: 'pages' }).waitFor()
    await shoot(app, `page-manager-${tag}`)
    await page.getByRole('dialog', { name: 'pages' }).getByRole('button', { name: 'select' }).click()
    await page.getByRole('dialog', { name: 'pages' }).getByRole('button', { name: 'page 2' }).click()
    await shoot(app, `page-manager-select-${tag}`)
    await page.getByRole('dialog', { name: 'pages' }).getByRole('button', { name: 'done' }).click()
    await page.getByRole('dialog', { name: 'pages' }).getByRole('button', { name: 'close' }).click()
    await page.getByRole('button', { name: 'back to handwritten notes' }).click()
    await newNotebook(app)
    await page.getByRole('button', { name: 'back to handwritten notes' }).click()
    await newNotebook(app, true)
    await shoot(app, `notebook-infinite-${tag}`)
    await page.getByRole('button', { name: 'back to handwritten notes' }).click()
    await sleep(400)
    // Bookmark the first one through the row's long-press menu.
    await page.locator('.knowledge-file-row:has-text("meeting notes")').evaluate(async (row) => {
      const fire = (type: string) => {
        const event = new Event(type, { bubbles: true, cancelable: true })
        Object.defineProperty(event, 'touches', { value: type === 'touchend' ? [] : [{ clientX: 50, clientY: 50 }] })
        row.dispatchEvent(event)
      }
      fire('touchstart')
      await new Promise((r) => setTimeout(r, 650))
      fire('touchend')
    })
    await page.getByRole('menuitem').first().waitFor()
    await shoot(app, `list-row-actions-${tag}`)
    await page.getByRole('menuitem', { name: 'bookmark', exact: true }).click()
    await sleep(300)
    await shoot(app, `list-${tag}`)
    await page.getByRole('button', { name: '+ new', exact: true }).click()
    await page.getByRole('dialog', { name: 'new handwritten note' }).waitFor()
    await shoot(app, `create-sheet-${tag}`)
    await page.getByRole('button', { name: 'done' }).click()
    await app.close()
  }
}
await closeBrowser()
