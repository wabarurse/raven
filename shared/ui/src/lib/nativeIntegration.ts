// Desktop behaviours the Electron main process (or Chromium) provided for free:
//  - `window.open(url)` and plain web links go to the system browser (the
//    Google Connect link, `[text](https://…)` links), never into the app's
//    own webview;
//  - right-clicking an image offers "Copy Image", including offline blob
//    images, copying the decoded pixels rather than refetching the URL;
//  - attachment "Save original" asks where to save (Chromium's download
//    sheet), and attachment text copies go to the system clipboard.
import { configureAttachments } from '@v1/components/attachments/runtime'
import { attachmentBytes } from '@notes-engine/attachments'
import type { Bridge } from './platform'
import { toast } from './toast.svelte'

export function installNativeIntegration(bridge: Bridge): void {
  window.open = ((url?: string | URL) => {
    if (url) void bridge.openExternal(String(url)).catch((error) => console.error('[open]', error))
    return null
  }) as typeof window.open

  document.addEventListener('click', (event) => {
    if (event.defaultPrevented || event.button !== 0) return
    const anchor = (event.target as HTMLElement | null)?.closest?.('a[href]') as HTMLAnchorElement | null
    if (!anchor || anchor.hasAttribute('download')) return
    const href = anchor.getAttribute('href') ?? ''
    if (!/^(https?:|mailto:)/i.test(href)) return
    event.preventDefault()
    void bridge.openExternal(href)
  })

  configureAttachments({
    load: attachmentBytes,
    share: async (target) => {
      const data = await attachmentBytes(target)
      const result = await bridge.saveFile(new Uint8Array(data.bytes), data.name, data.mime)
      if (result.ok) toast.success('Saved ' + data.name)
    },
    copy: (text) => bridge.copyText(text),
  })

  document.addEventListener('contextmenu', (event) => {
    const image = (event.target as HTMLElement | null)?.closest?.('img')
    if (!image) return
    event.preventDefault()
    void bridge.contextMenu([{ text: 'Copy Image', enabled: image.complete && image.naturalWidth > 0, action: () => void copyImage(bridge, image) }])
  })
}

export async function imagePng(image: HTMLImageElement): Promise<Uint8Array> {
  const canvas = document.createElement('canvas')
  canvas.width = image.naturalWidth
  canvas.height = image.naturalHeight
  canvas.getContext('2d')!.drawImage(image, 0, 0)
  const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/png'))
  if (!blob) throw new Error('Could not read the image')
  return new Uint8Array(await blob.arrayBuffer())
}

async function copyImage(bridge: Bridge, image: HTMLImageElement): Promise<void> {
  try {
    await bridge.copyImage(await imagePng(image))
  } catch (error) {
    toast.error(error instanceof Error ? error.message : 'Could not copy the image')
  }
}
