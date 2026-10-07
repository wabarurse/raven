// The Tauri implementation of the shared platform bridge (shared/ui/src/lib/
// platform.ts) — the counterpart of the Electron preload bridge
// (desktop/src/preload/index.ts). SQLite, the blob cache, PDF export and deep
// links live in Rust (src-tauri/src); everything here is a thin typed `invoke`.
import type { AppConfig, Bridge, DeepLink, SqlParam } from '@ui/lib/platform'
import { claudeRefineModel, saveClaudeApiKey } from './claudeRefine'

declare global {
  interface Window {
    __TAURI_INTERNALS__?: unknown
  }
}

/** Must match src-tauri/src/blobs.rs. Windows' WebView2 maps custom schemes to http://<scheme>.localhost. */
export function blobLocalUri(rel: string, windows = /Windows/.test(navigator.userAgent)): string {
  const path = rel.split('/').map(encodeURIComponent).join('/')
  return windows ? `http://twozero-blob.localhost/${path}` : `twozero-blob://local/${path}`
}

export async function tauriBridge(): Promise<Bridge> {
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
    // Claude Haiku through the Rust side, which holds the user's API key.
    refine: { model: () => claudeRefineModel, setApiKey: saveClaudeApiKey },
  }
}
