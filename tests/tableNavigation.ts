// One behavioral matrix for the built Electron and WebKit apps. Runtime test
// objects are injected because the apps own separate Playwright installations.
import type { Page } from '@playwright/test'
export type NavigationPage = Page
export type NavigationExpect = typeof import('@playwright/test').expect

type Fixture = { page: () => Page; open: (doc: string) => Promise<void>; content: () => Promise<string | undefined> }
export function tableNavigationTests(test: (title: string, body: () => Promise<void>) => void, expect: typeof import('@playwright/test').expect, fixture: Fixture) {
  const app = { get page() { return fixture.page() } }
  const TABLE = '| Header | Second |\n| --- | --- |\n| alpha | bravo |\n| charlie | delta |'
  const open = async (doc: string) => { await fixture.open(doc); await expect(app.page.locator('.notes-table-widget').first()).toBeVisible() }
  const cell = (at: string) => app.page.locator(`[data-cell="${at}"]`)
  const line = (text: string) => app.page.locator('.cm-line').filter({ hasText: new RegExp('^' + text + '$') })

  const clickBelowTable = async (gap: number) => {
    const point = await app.page.locator('.notes-table-widget table').last().evaluate((el, gap) => {
      const rect = el.getBoundingClientRect()
      return { x: rect.left + 20, y: rect.bottom + gap }
    }, gap)
    await app.page.mouse.click(point.x, point.y)
  }

  for (const [name, prefix, gap] of [['bottom padding', 'before\n\n', 4], ['blank space', 'before\n\n', 40], ['table-only note', '', 40], ['far below', 'before\n\n', 320]] as const) {
    test(`clicking below a final table creates an editable line: ${name}`, async () => {
      const doc = prefix + TABLE
      await open(doc)
      await clickBelowTable(gap)
      await expect(app.page.locator('.cm-content')).toBeFocused()
      await app.page.keyboard.type('paragraph')
      await expect.poll(() => fixture.content()).toBe(doc + '\nparagraph')
      await expect(app.page.locator('.notes-table-widget tr')).toHaveCount(3)
    })
  }

  test('clicking below a final table commits the cell before placing the new text', async () => {
    const doc = `before\n\n${TABLE}`
    await open(doc)
    await cell('2:1').click()
    await app.page.keyboard.press('End')
    await app.page.keyboard.type(' edited')
    await clickBelowTable(40)
    await app.page.keyboard.type('paragraph')
    await expect.poll(() => fixture.content()).toBe(doc.replace('delta', 'delta edited') + '\nparagraph')
  })

  for (const suffix of ['\n', '\n\n', '\n\nafter']) {
    test(`clicking below a table reuses existing trailing text or lines: ${JSON.stringify(suffix)}`, async () => {
      const doc = `before\n\n${TABLE}${suffix}`
      await open(doc)
      await clickBelowTable(120)
      await app.page.keyboard.type('paragraph')
      await expect.poll(() => fixture.content()).toBe(doc + 'paragraph')
    })
  }

  test('clicking another cell after editing retains the clicked cell and saves both edits', async () => {
    await open(`before\n\n${TABLE}\n\nafter`)
    await cell('1:0').click()
    await app.page.keyboard.press('End')
    await app.page.keyboard.type(' one')
    await cell('1:1').click()
    await expect(cell('1:1')).toBeFocused()
    await app.page.keyboard.press('End')
    await app.page.keyboard.type(' two')
    await line('after').click()
    await app.page.keyboard.press('End')
    await app.page.keyboard.type(' three')
    await expect.poll(() => fixture.content()).toBe(`before\n\n${TABLE.replace('alpha', 'alpha one').replace('bravo', 'bravo two')}\n\nafter three`)
  })

  for (const [direction, at, text] of [ ['ArrowUp', '0:0', 'before'], ['ArrowDown', '2:0', 'after'], ['ArrowLeft', '0:0', 'before'], ['ArrowRight', '2:1', 'after'] ]) {
    test(`${direction} leaves the table for surrounding text`, async () => {
      await open(`before\n${TABLE}\nafter`)
      await cell(at).click()
      await app.page.keyboard.press(direction === 'ArrowLeft' ? 'Home' : 'End')
      await app.page.keyboard.press(direction)
      await expect(app.page.locator('.cm-content')).toBeFocused()
      await app.page.keyboard.press('End')
      await app.page.keyboard.type(' edited')
      await expect.poll(() => fixture.content()).toBe(`before\n${TABLE}\nafter`.replace(text, text + ' edited'))
    })
  }

  for (const [direction, text, target] of [['ArrowDown', 'before', '0:0'], ['ArrowUp', 'after', '2:0']]) {
    test(`${direction} enters the table from surrounding text`, async () => {
      await open(`before\n${TABLE}\nafter`)
      await line(text).click({ position: { x: 1, y: 5 } })
      await app.page.keyboard.press('Home')
      await app.page.keyboard.press(direction)
      await expect(cell(target)).toBeFocused()
    })
  }

  test('right enters the next cell at its start; left enters the previous cell at its end', async () => {
    await open(`before\n\n${TABLE}\n\nafter`)
    await cell('1:0').click()
    await app.page.keyboard.press('End')
    await app.page.keyboard.press('ArrowRight')
    await expect(cell('1:1')).toBeFocused()
    await app.page.keyboard.type('X')
    await app.page.keyboard.press('Home')
    await app.page.keyboard.press('ArrowLeft')
    await expect(cell('1:0')).toBeFocused()
    await app.page.keyboard.type('Y')
    await line('after').click()
    await expect.poll(() => fixture.content()).toBe(`before\n\n${TABLE.replace('alpha', 'alphaY').replace('bravo', 'Xbravo')}\n\nafter`)
  })

  for (const direction of ['ArrowUp', 'ArrowDown', 'Shift+Tab', 'Escape']) {
    test(`${direction} can leave a table-only note without changing the table`, async () => {
      await open(TABLE)
      const before = direction === 'ArrowUp' || direction === 'Shift+Tab'
      await cell(before ? '0:0' : '2:0').click()
      await app.page.keyboard.press(direction)
      await expect(app.page.locator('.cm-content')).toBeFocused()
      await app.page.keyboard.type('paragraph')
      await expect.poll(() => fixture.content()).toBe(before ? `paragraph\n${TABLE}` : `${TABLE}\nparagraph`)
      await expect(app.page.locator('.notes-table-widget tr')).toHaveCount(3)
    })
  }

  test('clicks in formatted text place the source caret at the clicked character', async () => {
    const doc = `before\n\n${TABLE.replace('alpha', '**alphabet** and a \\| b')}\n\nafter`
    await open(doc)
    const point = await cell('1:0').locator('strong').evaluate((el) => {
      const range = document.createRange(); range.setStart(el.firstChild!, 3); range.setEnd(el.firstChild!, 4)
      const rect = range.getBoundingClientRect(); return { x: rect.left + 1, y: rect.top + rect.height / 2 }
    })
    await app.page.mouse.click(point.x, point.y)
    await app.page.keyboard.type('X')
    await line('after').click()
    await expect.poll(() => fixture.content()).toBe(doc.replace('alphabet', 'alpXhabet'))
  })

  test('Up and Down traverse wrapped text inside a cell before changing rows', async () => {
    const long = 'one two three four five six seven eight nine ten '.repeat(6)
    await open(`before\n\n${TABLE.replace('alpha', long.trim())}\n\nafter`)
    await cell('1:0').click()
    await app.page.keyboard.press('Home')
    await app.page.keyboard.press('ArrowDown')
    await expect(cell('1:0')).toBeFocused()
    await app.page.keyboard.press('End')
    await app.page.keyboard.press('ArrowUp')
    await expect(cell('1:0')).toBeFocused()
    await app.page.keyboard.press('End')
    await app.page.keyboard.press('ArrowDown')
    await expect(cell('2:0')).toBeFocused()
    await app.page.keyboard.press('ArrowUp')
    await expect(cell('1:0')).toBeFocused()
    // Coming from below lands on the last wrapped line, so one Down exits again.
    await app.page.keyboard.press('ArrowDown')
    await expect(cell('2:0')).toBeFocused()
  })

  test('selection and modified arrow keys stay within a cell', async () => {
    await open(`before\n\n${TABLE}\n\nafter`)
    await cell('1:0').click()
    await app.page.keyboard.press('Home')
    await app.page.keyboard.press('Shift+End')
    expect(await app.page.evaluate(() => window.getSelection()?.toString())).toBe('alpha')
    await app.page.keyboard.press('ArrowRight')
    await expect(cell('1:0')).toBeFocused()
    await app.page.keyboard.press('Meta+ArrowLeft')
    await expect(cell('1:0')).toBeFocused()
    await app.page.keyboard.press('Meta+ArrowRight')
    await expect(cell('1:0')).toBeFocused()
  })

  const IMAGE = '![pixel|80](data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=)'
  for (const layout of ['text-table-text', 'image-text-table-image-text', 'table-text-table']) {
    test(`click and arrow navigation through ${layout}`, async () => {
      const doc = layout === 'text-table-text' ? `before\n\n${TABLE}\n\nafter\nlast` : layout === 'image-text-table-image-text' ? `${IMAGE}\n\nbefore\n\n${TABLE}\n\n${IMAGE}\n\nafter\nlast` : `${TABLE}\n\nbefore\n\n${TABLE}\n\nafter\nlast`
      await open(doc)
      if (layout.includes('image')) {
        await expect(app.page.locator('.attachment-image[data-ready="true"]')).toHaveCount(2)
        await app.page.locator('.cm-file-embed').first().getByRole('button', { name: 'Open preview', exact: true }).click()
        await expect(app.page.locator('.cm-embed-lightbox')).toBeVisible()
        await app.page.keyboard.press('Escape')
        await expect(app.page.locator('.cm-embed-lightbox')).toHaveCount(0)
      }
      for (const text of ['after', 'before', 'last']) {
        await line(text).click({ position: { x: 1, y: 5 } })
        await app.page.keyboard.press('Home')
        await app.page.keyboard.type('X')
        await expect(line('X' + text)).toBeVisible()
      }
      await line('Xafter').click()
      await app.page.keyboard.press('Home')
      await app.page.keyboard.press('ArrowDown')
      await app.page.keyboard.type('Y')
      await expect.poll(() => fixture.content()).toBe(doc.replace('after', 'Xafter').replace('before', 'Xbefore').replace('last', 'YXlast'))
    })
  }

  test('clicking text after a tall edited cell uses the clicked line and character', async () => {
    const doc = `before words\n\n${TABLE}\n\nafter words\nlast words`
    await open(doc)
    await cell('1:0').click()
    await app.page.keyboard.press('End')
    const extra = ' long text'.repeat(45)
    await app.page.keyboard.type(extra)
    const after = line('after words')
    await after.scrollIntoViewIfNeeded()
    const point = await after.evaluate((el) => {
      const node = document.createTreeWalker(el, NodeFilter.SHOW_TEXT).nextNode()!
      const range = document.createRange(); range.setStart(node, 3); range.setEnd(node, 4)
      const rect = range.getBoundingClientRect(); return { x: rect.left + 1, y: rect.top + rect.height / 2 }
    })
    await app.page.mouse.click(point.x, point.y)
    await app.page.keyboard.type('X')
    await expect.poll(() => fixture.content()).toBe(doc.replace('alpha', 'alpha' + extra).replace('after words', 'aftXer words'))
    await line('before words').click({ position: { x: 1, y: 5 } })
    await app.page.keyboard.press('Home')
    await app.page.keyboard.type('Y')
    await expect(line('Ybefore words')).toBeVisible()
  })

  test('empty cells and row boundaries remain editable in both directions', async () => {
    const table = '| A | B |\n| --- | --- |\n|  |  |\n| C | D |'
    await open(`before\n\n${table}\n\nafter`)
    await cell('1:0').click()
    await app.page.keyboard.press('ArrowRight')
    await expect(cell('1:1')).toBeFocused()
    await app.page.keyboard.type('empty')
    await app.page.keyboard.press('End')
    await app.page.keyboard.press('ArrowRight')
    await expect(cell('2:0')).toBeFocused()
    await app.page.keyboard.type('X')
    await app.page.keyboard.press('Home')
    await app.page.keyboard.press('ArrowLeft')
    await expect(cell('1:1')).toBeFocused()
    await app.page.keyboard.type('Y')
    await app.page.keyboard.press('Shift+Enter')
    await app.page.keyboard.type('line')
    await line('after').click()
    await expect.poll(() => fixture.content()).toBe(`before\n\n${table.replace('|  |  |', '|  | emptyY<br>line |').replace('| C |', '| XC |')}\n\nafter`)
  })

}
