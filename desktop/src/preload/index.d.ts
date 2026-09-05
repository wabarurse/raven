import type { SyncBridge, PdfBridge, DeepLinkBridge } from './index'

declare global {
  interface Window {
    sync: SyncBridge
    pdf: PdfBridge
    deepLink: DeepLinkBridge
  }
}
