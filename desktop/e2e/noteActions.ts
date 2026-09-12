import type { Page } from '@playwright/test'

export async function setNoteMode(page: Page, mode: 'live' | 'source' | 'read') {
  await page.getByRole('button', { name: 'Note options', exact: true }).click()
  await page.getByRole('combobox', { name: 'View mode', exact: true }).selectOption(mode)
  await page.keyboard.press('Escape')
}
