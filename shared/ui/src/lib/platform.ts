// The UI's only door to the native side. Each app supplies an implementation
// of this contract — the desktop over Tauri `invoke` (desktop/src/lib/
// tauriBridge.ts), mobile over Capacitor plugins (mobile/raven/src/lib/
// capacitorBridge.ts) — and registers it once at startup with initBridge().
//
// Browser-driven tests replace the whole bridge before the app boots by
// defining `window.__RAVEN_BRIDGE__` (see desktop/e2e/harness.ts and
// mobile/raven/e2e/harness.ts).

import type { RefineModel } from '@notes-engine/refine'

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
    /** `headers` carries the api token (`authHeadersFor`) when the URL is on our API; the native side sends them verbatim. */
    downloadFromUrl: (url: string, rel: string, headers?: Record<string, string>) => Promise<void>
    uploadTo: (url: string, rel: string, contentType: string, headers?: Record<string, string>) => Promise<void>
    remove: (rel: string) => Promise<void>
    /** A URL the webview can load directly (the privileged blob scheme). */
    localUri: (rel: string) => string
  }
  /** Render print-ready HTML to a PDF and hand it to the user (save dialog on desktop, share sheet on mobile). */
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
  /** Hand these bytes to the user: a save dialog on desktop, the share sheet on mobile ("Save original"). */
  saveFile: (bytes: Uint8Array, name: string, mime?: string) => Promise<{ ok: boolean; canceled?: boolean; path?: string }>
  /** Show a native context menu with the given items at the pointer. */
  contextMenu: (items: { text: string; enabled?: boolean; action: () => void }[]) => Promise<void>
  /**
   * WAB-248: the model behind a note's Refine button (desktop v2: Claude Haiku
   * over the user's Anthropic API key, kept on the native side) and where
   * Settings saves that key. Absent (mobile) hides the button.
   */
  refine?: { model: () => RefineModel; setApiKey: (key: string) => Promise<void> }
}

declare global {
  interface Window {
    __RAVEN_BRIDGE__?: Bridge
    /** e2e specs seed and read SQLite through it. */
    sync: Pick<Bridge, 'db' | 'blob'>
  }
}

let bridge: Bridge | undefined

/** Resolve the bridge once at startup: the test harness's if present, else the app's native one. */
export async function initBridge(native: () => Promise<Bridge>): Promise<Bridge> {
  bridge ??= window.__RAVEN_BRIDGE__ ?? (await native())
  window.sync = { db: bridge.db, blob: bridge.blob }
  return bridge
}

export function platform(): Bridge {
  if (!bridge) throw new Error('platform bridge used before initBridge()')
  return bridge
}
