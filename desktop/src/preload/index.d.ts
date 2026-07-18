import type { SyncBridge, PdfBridge } from './index'

declare global {
  interface Window {
    sync: SyncBridge
    pdf: PdfBridge
  }
}
