// The Capacitor implementation of the shared platform bridge
// (shared/ui/src/lib/platform.ts) — the mobile counterpart of desktop v2's
// tauriBridge.ts. SQLite, blobs, PDF export and sharing go through the
// TwozeroNative plugin (ios/App/App/Native/TwozeroNativePlugin.swift).
import { App as CapacitorApp } from '@capacitor/app'
import type { Bridge, DeepLink } from '@ui/lib/platform'
import { actionSheet } from './actionSheet.svelte'
import { fileUrl, NOTES_DB, setDirectories, webUrl } from './files'
import { fromBase64, toBase64, twozeroNative } from './native'
import { nativeSql } from './sql'

/** `twozero2://connected/<app>` (or the desktop's `twozero://`) → the shared DeepLink shape. */
export function parseDeepLink(url: string | undefined | null): DeepLink | null {
  const match = /^[a-z][a-z0-9+.-]*:\/\/connected\/([^/?#]+)/i.exec(url ?? '')
  return match ? { kind: 'connected', application: decodeURIComponent(match[1]) } : null
}

export async function capacitorBridge(): Promise<Bridge> {
  const native = twozeroNative()
  const config = await native.config()
  setDirectories(config)
  const sql = nativeSql(NOTES_DB)
  let pending: DeepLink | null | undefined
  return {
    config: async () => ({ testApiBaseUrl: config.testApiBaseUrl ?? null, selfTest: config.selfTest }),
    db: sql,
    blob: {
      has: async (rel) => (await native.blobHas({ rel })).exists,
      writeBytes: (rel, bytes) => native.blobWrite({ rel, base64: toBase64(bytes) }),
      readBytes: async (rel) => { const { base64 } = await native.blobRead({ rel }); return base64 === null ? null : fromBase64(base64) },
      downloadFromUrl: (url, rel, headers) => native.blobDownload({ url, rel, headers }),
      uploadTo: (url, rel, contentType, headers) => native.blobUpload({ url, rel, contentType, headers }),
      remove: (rel) => native.blobRemove({ rel }),
      localUri: (rel) => webUrl(fileUrl(rel)),
    },
    pdf: { exportNote: (html, defaultFileName) => native.exportPdf({ html, fileName: defaultFileName }) },
    deepLink: {
      onDeepLink(cb) {
        const handle = CapacitorApp.addListener('appUrlOpen', ({ url }) => { const link = parseDeepLink(url); if (link) { pending = link; cb(link) } })
        return () => { void handle.then((h) => h.remove()) }
      },
      async consumePending() {
        if (pending === undefined) pending = parseDeepLink((await CapacitorApp.getLaunchUrl().catch(() => undefined))?.url)
        const link = pending
        pending = null
        return link
      },
    },
    openExternal: (url) => native.openExternal({ url }),
    copyImage: (png) => native.copyImage({ base64: toBase64(png) }),
    copyText: (text) => native.copyText({ text }),
    // Mobile has no save dialog: "Save original" opens the share sheet, as the Expo app did.
    saveFile: async (bytes, name, mime) => {
      const result = await native.share({ base64: toBase64(bytes), name, mime })
      return { ok: result.ok, canceled: result.canceled }
    },
    async contextMenu(items) {
      const index = await actionSheet.choose(undefined, items.map((item) => ({ text: item.text, disabled: item.enabled === false })))
      items[index]?.action()
    },
  }
}
