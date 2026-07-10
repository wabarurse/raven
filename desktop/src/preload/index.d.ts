import type { SyncBridge } from './index'

declare global {
  interface Window {
    sync: SyncBridge
  }
}
