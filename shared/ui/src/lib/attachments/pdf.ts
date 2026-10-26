import { getDocument, GlobalWorkerOptions, TextLayer, type PDFDocumentProxy, type RenderTask } from 'pdfjs-dist/legacy/build/pdf.mjs'
import workerSource from 'pdfjs-dist/legacy/build/pdf.worker.mjs?raw'

// A bundled Blob worker works in both WKWebView (desktop and iOS) and WebView2.
// No CDN, native PDF plugin or network connection is required.
let workerUrl: string | undefined
export function loadPdf(data: Uint8Array | string) {
  workerUrl ??= URL.createObjectURL(new Blob([workerSource], { type: 'text/javascript' }))
  GlobalWorkerOptions.workerSrc = workerUrl
  return getDocument({ ...(typeof data === 'string' ? { url: data } : { data: new Uint8Array(data) }), useWasm: false, useSystemFonts: true })
}
export { TextLayer }
export type { PDFDocumentProxy, RenderTask }
