import { contextBridge, ipcRenderer, type IpcRendererEvent } from 'electron'
import type { DeepLink } from '../main/deepLink'
import { totalmem } from 'os'

// Bridge for the renderer-side local-first sync engine. SQLite + the blob cache
// live in the main process (SQLite can't run in the renderer); the engine's
// SqlAdapter/BlobStore call through here. See src/renderer/src/lib/sync.ts.
type SqlParam = string | number | null

const syncBridge = {
  db: {
    all: (sql: string, params?: SqlParam[]) => ipcRenderer.invoke('db:all', sql, params ?? []),
    get: (sql: string, params?: SqlParam[]) => ipcRenderer.invoke('db:get', sql, params ?? []),
    run: (sql: string, params?: SqlParam[]) => ipcRenderer.invoke('db:run', sql, params ?? []),
    batch: (ops: { sql: string; params?: SqlParam[] }[]) => ipcRenderer.invoke('db:batch', ops),
    execScript: (sql: string) => ipcRenderer.invoke('db:execScript', sql),
  },
  blob: {
    has: (rel: string) => ipcRenderer.invoke('blob:has', rel),
    writeBytes: (rel: string, bytes: Uint8Array) => ipcRenderer.invoke('blob:writeBytes', rel, bytes),
    readBytes: (rel: string) => ipcRenderer.invoke('blob:readBytes', rel),
    downloadFromUrl: (url: string, rel: string) => ipcRenderer.invoke('blob:downloadFromUrl', url, rel),
    uploadTo: (url: string, rel: string, contentType: string) =>
      ipcRenderer.invoke('blob:uploadTo', url, rel, contentType),
    remove: (rel: string) => ipcRenderer.invoke('blob:remove', rel),
  },
}

export type SyncBridge = typeof syncBridge

contextBridge.exposeInMainWorld('sync', syncBridge)
const testApiBaseUrl = process.argv.find(argument => argument.startsWith('--twozero-test-api='))?.slice('--twozero-test-api='.length)
if (testApiBaseUrl) contextBridge.exposeInMainWorld('testApiBaseUrl', testApiBaseUrl)
// WAB-248: installed memory decides which Gemma Refine recommends (TWOZERO_MEMORY_GB overrides it for tests).
contextBridge.exposeInMainWorld('twozeroMemoryGB', Number(process.env.TWOZERO_MEMORY_GB) || Math.round(totalmem() / 1073741824))
// WAB-248: a headless (e2e) run skips first-run prompts such as installing the refine model.
if (process.argv.includes('--twozero-headless')) contextBridge.exposeInMainWorld('twozeroHeadless', true)

// Bridge for exporting a note to a PDF file. Rendering + the save dialog run in the
// main process (see src/main/pdf.ts); the renderer hands over a ready-to-print HTML
// document. Returns { ok, canceled?, path?, error? }.
const pdfBridge = {
  exportNote: (html: string, defaultFileName: string) =>
    ipcRenderer.invoke('pdf:exportNote', html, defaultFileName) as Promise<{
      ok: boolean
      canceled?: boolean
      path?: string
      error?: string
    }>,
}

export type PdfBridge = typeof pdfBridge

contextBridge.exposeInMainWorld('pdf', pdfBridge)

// WAB-179: `twozero://` deep links (see src/main/deepLink.ts). The main process
// parses the URL and pushes a structured message; anything that arrived before
// the renderer mounted is drained once through consumePending().
const deepLinkBridge = {
  onDeepLink: (cb: (link: DeepLink) => void): (() => void) => {
    const handler = (_e: IpcRendererEvent, link: DeepLink) => cb(link)
    ipcRenderer.on('deep-link', handler)
    return () => ipcRenderer.off('deep-link', handler)
  },
  consumePending: () => ipcRenderer.invoke('deepLink:consumePending') as Promise<DeepLink | null>,
}

export type DeepLinkBridge = typeof deepLinkBridge

contextBridge.exposeInMainWorld('deepLink', deepLinkBridge)
