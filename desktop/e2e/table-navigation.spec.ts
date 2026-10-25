import { expect, test } from '@playwright/test'
import { closeBrowser, launch, noteContent, seedNotes, type App } from './harness'
import { tableNavigationTests, type NavigationPage, type NavigationExpect } from '../../../tests/tableNavigation'

let app: App
test.beforeEach(async () => { app = await launch() })
test.afterEach(async () => { try { expect(app.errors).toEqual([]) } finally { await app.close() } })
test.afterAll(closeBrowser)

tableNavigationTests(test, expect as unknown as NavigationExpect, {
  // The two apps pin different Playwright versions; this suite uses their common API.
  page: () => app.page as unknown as NavigationPage,
  open: async (doc) => {
    await seedNotes(app, [['navigation', 'Table navigation', doc]])
    await app.page.getByText('Table navigation', { exact: true }).first().click()
  },
  content: () => noteContent(app, 'navigation'),
})
