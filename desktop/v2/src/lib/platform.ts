// The renderer's only door to the native side — the Tauri counterpart of the
// Electron preload bridge (desktop/src/preload/index.ts). SQLite, the blob
// cache, PDF export and deep links live in Rust (src-tauri/src); everything
// here is a thin typed `invoke`.
//
// Browser-driven tests replace the whole bridge before the app boots by
// defining `window.__TWOZERO_BRIDGE__` (see e2e/harness.ts), exactly the seam
// Playwright's `_electron` gave v1 through the real preload.

export type SqlParam = string | number | null
export type DeepLink = { kind: 'connected'; application: string }
export type ExportPdfResult = { ok: boolean; canceled?: boolean; path?: string; error?: string }
export type AppConfig = { testApiBaseUrl?: string | null; headless?: boolean; selfTest?: boolean }

export type Bridge = {
  config: () => Promise<AppConfig>
  db: {
    all: <T>(sql: string, params?: SqlParam[]) => Promise<T[]>
    get: <T>(sql: string, params?: SqlParam[]) => Promise<T | undefined>
    run: (sql: string, params?: SqlParam[]) => Promise<void>
    batch: (ops: { sql: string; params?: SqlParam[] }[]) => Promise<void>
    execScript: (sql: string) => Promise<void>
  }
  blob: {
    has: (rel: string) => Promise<boolean>
    writeBytes: (rel: string, bytes: Uint8Array) => Promise<void>
    readBytes: (rel: string) => Promise<Uint8Array | null>
    downloadFromUrl: (url: string, rel: string) => Promise<void>
    uploadTo: (url: string, rel: string, contentType: string) => Promise<void>
    remove: (rel: string) => Promise<void>
    /** A URL the webview can load directly (the privileged blob scheme). */
    localUri: (rel: string) => string
  }
  pdf: { exportNote: (html: string, defaultFileName: string) => Promise<ExportPdfResult> }
  deepLink: {
    onDeepLink: (cb: (link: DeepLink) => void) => () => void
    consumePending: () => Promise<DeepLink | null>
  }
  /** Open a URL in the system browser (window.open is routed here). */
  openExternal: (url: string) => Promise<void>
  /** Put PNG bytes on the system clipboard ("Copy Image"). */
  copyImage: (png: Uint8Array) => Promise<void>
  copyText: (text: string) => Promise<void>
  /** Ask where to save these bytes and write them there ("Save original"). */
  saveFile: (bytes: Uint8Array, name: string) => Promise<{ ok: boolean; canceled?: boolean; path?: string }>
  /** Show a native context menu with the given items at the pointer. */
  contextMenu: (items: { text: string; enabled?: boolean; action: () => void }[]) => Promise<void>
}

declare global {
  interface Window {
    __TWOZERO_BRIDGE__?: Bridge
    __TAURI_INTERNALS__?: unknown
    /** Same shape v1 exposed; e2e specs seed and read SQLite through it. */
    sync: Pick<Bridge, 'db' | 'blob'>
  }
}

/** Must match src-tauri/src/blobs.rs. Windows' WebView2 maps custom schemes to http://<scheme>.localhost. */
export function blobLocalUri(rel: string, windows = /Windows/.test(navigator.userAgent)): string {
  const path = rel.split('/').map(encodeURIComponent).join('/')
  return windows ? `http://twozero-blob.localhost/${path}` : `twozero-blob://local/${path}`
}

async function tauriBridge(): Promise<Bridge> {
  const { invoke } = await import('@tauri-apps/api/core')
  const { listen } = await import('@tauri-apps/api/event')
  return {
    config: () => invoke<AppConfig>('app_config'),
    db: {
      all: (sql, params) => invoke('db_all', { sql, params: params ?? [] }),
      get: async <T,>(sql: string, params?: SqlParam[]) => ((await invoke<T | null>('db_get', { sql, params: params ?? [] })) ?? undefined),
      run: (sql, params) => invoke('db_run', { sql, params: params ?? [] }),
      batch: (ops) => invoke('db_batch', { ops }),
      execScript: (sql) => invoke('db_exec_script', { sql }),
    },
    blob: {
      has: (rel) => invoke('blob_has', { rel }),
      // Raw-bytes IPC: no JSON number arrays for file contents.
      writeBytes: (rel, bytes) => invoke('blob_write_bytes', bytes, { headers: { 'x-blob-rel': encodeURIComponent(rel) } }),
      readBytes: (rel) => invoke<ArrayBuffer>('blob_read_bytes', { rel }).then((b) => new Uint8Array(b), () => null),
      downloadFromUrl: (url, rel) => invoke('blob_download_from_url', { url, rel }),
      uploadTo: (url, rel, contentType) => invoke('blob_upload_to', { url, rel, contentType }),
      remove: (rel) => invoke('blob_remove', { rel }),
      localUri: (rel) => blobLocalUri(rel),
    },
    pdf: { exportNote: (html, defaultFileName) => invoke('pdf_export_note', { html, defaultFileName }) },
    deepLink: {
      onDeepLink(cb) {
        let off: (() => void) | undefined, disposed = false
        void listen<DeepLink>('deep-link', (event) => cb(event.payload)).then((unlisten) => (disposed ? unlisten() : (off = unlisten)))
        return () => { disposed = true; off?.() }
      },
      consumePending: () => invoke<DeepLink | null>('deep_link_consume_pending'),
    },
    openExternal: async (url) => (await import('@tauri-apps/plugin-opener')).openUrl(url),
    copyImage: async (png) => (await import('@tauri-apps/plugin-clipboard-manager')).writeImage(png),
    copyText: async (text) => (await import('@tauri-apps/plugin-clipboard-manager')).writeText(text),
    saveFile: (bytes, name) => invoke('file_save_as', bytes, { headers: { 'x-file-name': encodeURIComponent(name) } }),
    async contextMenu(items) {
      const { Menu } = await import('@tauri-apps/api/menu')
      const menu = await Menu.new({ items: items.map((item) => ({ text: item.text, enabled: item.enabled ?? true, action: item.action })) })
      await menu.popup()
    },
  }
}

let bridge: Bridge | undefined

/** Resolve the bridge once at startup (Tauri, or the test harness's). */
export async function initBridge(): Promise<Bridge> {
  bridge ??= window.__TWOZERO_BRIDGE__ ?? (await tauriBridge())
  window.sync = { db: bridge.db, blob: bridge.blob }
  return bridge
}

export function platform(): Bridge {
  if (!bridge) throw new Error('platform bridge used before initBridge()')
  return bridge
}
