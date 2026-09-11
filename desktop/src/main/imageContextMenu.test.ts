import { beforeEach, describe, expect, it, vi } from 'vitest'
import type { BrowserWindow, ContextMenuParams, MenuItemConstructorOptions } from 'electron'
import { installImageContextMenu } from './imageContextMenu'

const { buildFromTemplate, popup } = vi.hoisted(() => ({
  buildFromTemplate: vi.fn(),
  popup: vi.fn(),
}))
vi.mock('electron', () => ({ Menu: { buildFromTemplate } }))

describe('note image context menu', () => {
  beforeEach(() => {
    vi.clearAllMocks()
    buildFromTemplate.mockReturnValue({ popup })
  })

  function setup() {
    const contents = { on: vi.fn(), copyImageAt: vi.fn(), isDestroyed: vi.fn(() => false) }
    const window = { webContents: contents } as unknown as BrowserWindow
    installImageContextMenu(window)
    expect(contents.on).toHaveBeenCalledWith('context-menu', expect.any(Function))
    const open = (params: Partial<ContextMenuParams>) => contents.on.mock.calls[0][1]({}, params)
    return { contents, window, open }
  }

  it('copies the clicked image pixels through Electron without fetching its URL or editing the note', () => {
    const { contents, window, open } = setup()
    open({ mediaType: 'image', hasImageContents: true, x: 123, y: 456 })
    const items = buildFromTemplate.mock.calls[0][0] as MenuItemConstructorOptions[]
    expect(items).toHaveLength(1)
    expect(items[0]).toMatchObject({ label: 'Copy Image', enabled: true })
    expect(popup).toHaveBeenCalledWith({ window })
    expect(contents.copyImageAt).not.toHaveBeenCalled()
    items[0].click!({} as never, window, {} as never)
    expect(contents.copyImageAt).toHaveBeenCalledWith(123, 456)
  })

  it('disables copying an image whose pixels have not loaded', () => {
    const { open } = setup()
    open({ mediaType: 'image', hasImageContents: false, x: 0, y: 0 })
    expect(buildFromTemplate.mock.calls[0][0][0].enabled).toBe(false)
  })

  it.each(['none', 'video', 'audio'])('does not offer image copying for %s', (mediaType) => {
    const { open } = setup()
    open({ mediaType: mediaType as ContextMenuParams['mediaType'] })
    expect(buildFromTemplate).not.toHaveBeenCalled()
  })

  it('ignores a menu action after its web contents have closed', () => {
    const { contents, window, open } = setup()
    open({ mediaType: 'image', hasImageContents: true, x: 10, y: 20 })
    contents.isDestroyed.mockReturnValue(true)
    buildFromTemplate.mock.calls[0][0][0].click({}, window, {})
    expect(contents.copyImageAt).not.toHaveBeenCalled()
  })
})
