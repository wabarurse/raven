// The two app-local Capacitor plugins (Swift, ios/App/App/Native/):
//  - TwozeroNative: SQLite, the file blob store, PDF export + share sheet,
//    clipboard and external links — the Capacitor counterpart of desktop v2's
//    src-tauri commands;
//  - HnoteCanvas: the PencilKit handwriting surface (TwozeroHnoteGroundView),
//    laid over the webview at a rect the Svelte screen measures.
// Playwright's WebKit has no native side, so e2e/harness.ts defines
// `window.__RAVEN_NATIVE__` / `window.__RAVEN_HNOTE_CANVAS__` stand-ins
// with the same contract before the app boots.
import { registerPlugin, type PluginListenerHandle } from '@capacitor/core'
import type { SqlParam } from '@ui/lib/platform'

export type ShareResult = { ok: boolean; canceled?: boolean; error?: string }

export interface TwozeroNativePlugin {
  /** Directory URLs (file://…/, trailing slash) plus launch flags. Only the e2e stand-in sets `testApiBaseUrl`. */
  config(): Promise<{ documents: string; cache: string; selfTest: boolean; testApiBaseUrl?: string | null }>
  dbAll(options: { db: string; sql: string; params: SqlParam[] }): Promise<{ rows: Record<string, unknown>[] }>
  dbRun(options: { db: string; sql: string; params: SqlParam[] }): Promise<void>
  dbBatch(options: { db: string; ops: { sql: string; params?: SqlParam[] }[] }): Promise<void>
  dbExec(options: { db: string; sql: string }): Promise<void>
  /** Blob store: files under Documents/, addressed by relative path (the server's object keys). */
  blobHas(options: { rel: string }): Promise<{ exists: boolean }>
  blobWrite(options: { rel: string; base64: string }): Promise<void>
  blobRead(options: { rel: string }): Promise<{ base64: string | null }>
  /** `headers` (the api token for our own API) are sent verbatim; a non-2xx rejects with "blob … failed (<status>): <url>". */
  blobDownload(options: { url: string; rel: string; headers?: Record<string, string> }): Promise<void>
  blobUpload(options: { url: string; rel: string; contentType: string; headers?: Record<string, string> }): Promise<void>
  /** Remove a file or a whole directory. */
  blobRemove(options: { rel: string }): Promise<void>
  /** Move (or copy) an absolute file URL — a temp export, a picked file — into the store. */
  blobImport(options: { from: string; rel: string; copy: boolean }): Promise<void>
  /** Move a file or directory within the store (a page moving to another notebook). */
  blobRename(options: { from: string; to: string }): Promise<void>
  /** Copy a file within the store; resolves false when the source is missing. */
  blobCopy(options: { from: string; to: string }): Promise<{ copied: boolean }>
  /** Write bytes to a temp file and return its file:// URL. */
  tempWrite(options: { name: string; base64: string }): Promise<{ url: string }>
  /** Delete a file or directory by absolute file:// URL (temp exports, PDF import pages). */
  fileRemove(options: { url: string }): Promise<void>
  /** Render print-ready HTML to a paginated A4 PDF and offer it in the share sheet (`share: false` only writes it; self-test). */
  exportPdf(options: { html: string; fileName: string; share?: boolean }): Promise<ShareResult & { url?: string }>
  /** Offer a file (an absolute URL, or bytes written under `name`) in the share sheet. */
  share(options: { url?: string; base64?: string; name?: string; mime?: string }): Promise<ShareResult>
  openExternal(options: { url: string }): Promise<void>
  copyText(options: { text: string }): Promise<void>
  copyImage(options: { base64: string }): Promise<void>
  /** `--raven-self-test` runs only: write the report to Documents/self-test.json. */
  writeReport(options: { json: string }): Promise<void>
}

export type HnoteCanvasTool = 'pen' | 'eraser' | 'lasso' | 'lassoRect'
export type CanvasRect = { x: number; y: number; width: number; height: number }
export type CanvasImage = { id: string; url: string; x: number; y: number; width: number; height: number; rotation: number }
export type CanvasPage = { id: string; drawingUrl: string; backgroundUrl: string; template: string; images: CanvasImage[] }
export type CanvasProps = {
  pages?: CanvasPage[]
  tool?: HnoteCanvasTool
  color?: string
  strokeWidth?: number
  minZoom?: number
  maxZoom?: number
  /** 'pages' (default): US-Letter pages stacked with `pageGap`; 'infinite': the
   * single page is a Freeform-style boundless canvas that fills the note area
   * (no margins/gaps) and pans/zooms freely in every direction; the drawing is
   * persisted in one canvas-space coordinate system (negative coordinates allowed). */
  layout?: 'pages' | 'infinite'
  pageAspectRatio?: number
  pageMargin?: number
  pageGap?: number
}

export type CanvasEvents = {
  drawingChanged: { pageId: string }
  imagesRestored: { pageId: string; images: CanvasImage[] }
  historyChanged: { pageId: string; canUndo: boolean; canRedo: boolean }
  activePageChange: { pageId: string; index: number }
  requestCreatePage: Record<string, never>
  requestPenTool: Record<string, never>
  pageLongPress: { pageId: string }
  imageTransformChanged: { pageId: string; imageId: string; x: number; y: number; width: number; height: number; rotation: number }
  selectionScreenshot: { pageId: string; path: string }
  imageDeleteRequested: { pageId: string; imageId: string }
  pasteImage: { pageId: string; path: string; aspectRatio: number; x: number; y: number }
  /** The Apple Pencil touched (`true`) or left (`false`) the native canvas. */
  pencilContact: { active: boolean }
  /** The page under the viewport (the only page of an infinite note) and whether its
   * drawing, background and media are decoded and laid out. `failed`: a blob could not
   * be read and nothing else is loading (the next `pages` push retries). */
  readyChanged: { pageId: string; state: 'loading' | 'ready' | 'failed'; ready: boolean; elapsedMs: number }
}

export interface HnoteCanvasPlugin {
  testCore(): Promise<{ checks: string[] }>
  /** Create the native canvas over the webview at `rect` (CSS px from the viewport's top-left).
   * Mount with `hidden: true` to keep it invisible until `readyChanged` reports the page loaded. */
  mount(options: { rect: CanvasRect; hidden?: boolean } & CanvasProps): Promise<void>
  update(options: CanvasProps & { rect?: CanvasRect; hidden?: boolean }): Promise<void>
  unmount(): Promise<void>
  exportDrawingToFile(options: { pageId: string; path: string }): Promise<void>
  exportPreviewToFile(options: { pageId: string; scale: number; path: string }): Promise<void>
  undo(options: { pageId: string }): Promise<void>
  redo(options: { pageId: string }): Promise<void>
  scrollToPage(options: { index: number; animated: boolean }): Promise<void>
  /** PDFKit: every page of a PDF to page-0001.png … in `outputDir`; returns file:// URLs in order. */
  rasterizePdf(options: { path: string; outputDir: string; dpi: number }): Promise<{ pageCount: number; pagePaths: string[] }>
  /** Compose page previews (or backgrounds) into one US-Letter PDF at `outputPath`.
   * `tile` (an infinite note's content-bounding-box preview) cuts the image into a
   * grid of Letter pages (rows for a tall canvas, columns for a wide one), one PDF
   * page each, instead of shrinking it to fit a single page. */
  exportPagesToPdf(options: { pages: { previewPath: string; backgroundPath: string; tile?: boolean }[]; outputPath: string }): Promise<{ url: string }>
  /** The document's laid-out size in points (× live zoom) — how the self-test checks an infinite canvas fills the viewport. */
  contentSize(): Promise<{ width: number; height: number }>
  /** Append a pen stroke through `points` (natural page points, 1× zoom) as if drawn — the self-test's ink. */
  drawStroke(options: { pageId: string; points: { x: number; y: number }[] }): Promise<void>
  /** The natural canvas area reachable so far (negative x/y after panning left/up on an infinite canvas) — self-test only. */
  canvasRect(): Promise<{ x: number; y: number; width: number; height: number }>
  /** Pans the viewport by screen points as if dragged — self-test only. */
  panBy(options: { dx: number; dy: number }): Promise<void>
  addListener<E extends keyof CanvasEvents>(event: E, listener: (data: CanvasEvents[E]) => void): Promise<PluginListenerHandle>
}

declare global {
  interface Window {
    __RAVEN_NATIVE__?: TwozeroNativePlugin
    __RAVEN_HNOTE_CANVAS__?: HnoteCanvasPlugin
  }
}

let nativePlugin: TwozeroNativePlugin | undefined
let canvasPlugin: HnoteCanvasPlugin | undefined

export function twozeroNative(): TwozeroNativePlugin {
  return (nativePlugin ??= window.__RAVEN_NATIVE__ ?? registerPlugin<TwozeroNativePlugin>('TwozeroNative'))
}

export function hnoteCanvas(): HnoteCanvasPlugin {
  return (canvasPlugin ??= window.__RAVEN_HNOTE_CANVAS__ ?? registerPlugin<HnoteCanvasPlugin>('HnoteCanvas'))
}

// ── bytes ↔ base64 (the Capacitor bridge is JSON) ─────────────────────────

export function toBase64(bytes: Uint8Array): string {
  let binary = ''
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000))
  return btoa(binary)
}

export function fromBase64(base64: string): Uint8Array {
  const binary = atob(base64)
  const bytes = new Uint8Array(binary.length)
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i)
  return bytes
}
