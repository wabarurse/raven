import { Menu, type BrowserWindow } from 'electron'

/** Copy decoded image pixels, including offline blobs, without refetching the URL. */
export function installImageContextMenu(window: BrowserWindow): void {
  const contents = window.webContents
  contents.on('context-menu', (_event, params) => {
    if (params.mediaType !== 'image') return

    Menu.buildFromTemplate([
      {
        label: 'Copy Image',
        enabled: params.hasImageContents,
        click: () => {
          if (!contents.isDestroyed()) contents.copyImageAt(params.x, params.y)
        },
      },
    ]).popup({ window })
  })
}
