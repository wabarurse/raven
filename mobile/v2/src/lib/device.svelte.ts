// Device lifecycle and keyboard state for the screens. On the device these come
// from @capacitor/app and @capacitor/keyboard; in a browser (e2e) the page's
// own visibility stands in for the app state and the keyboard never shows.
import { App as CapacitorApp } from '@capacitor/app'
import { Capacitor } from '@capacitor/core'
import { Keyboard } from '@capacitor/keyboard'

class Device {
  keyboardVisible = $state(false)
}

export const device = new Device()

/** Subscribe to foreground (true) / background (false) transitions. */
export function onAppState(cb: (active: boolean) => void): () => void {
  if (!Capacitor.isNativePlatform()) {
    const listener = () => cb(document.visibilityState === 'visible')
    document.addEventListener('visibilitychange', listener)
    return () => document.removeEventListener('visibilitychange', listener)
  }
  const handle = CapacitorApp.addListener('appStateChange', ({ isActive }) => cb(isActive))
  return () => { void handle.then((h) => h.remove()) }
}

export function installKeyboard(): void {
  if (!Capacitor.isNativePlatform()) return
  // The formatting bar replaces iOS's form accessory bar (as in the Expo app).
  void Keyboard.setAccessoryBarVisible({ isVisible: false }).catch(() => {})
  void Keyboard.addListener('keyboardWillShow', () => (device.keyboardVisible = true))
  void Keyboard.addListener('keyboardWillHide', () => (device.keyboardVisible = false))
}

/** Close the software keyboard (blur whatever has focus). */
export function dismissKeyboard(): void {
  if (document.activeElement instanceof HTMLElement) document.activeElement.blur()
  if (Capacitor.isNativePlatform()) void Keyboard.hide().catch(() => {})
}

/** "TwoZero 2.0.0 (12)" — the native bundle's version, or "development" in a browser. */
export async function appVersion(): Promise<string> {
  if (!Capacitor.isNativePlatform()) return 'development (dev)'
  const info = await CapacitorApp.getInfo().catch(() => null)
  return info ? `${info.version} (${info.build})` : 'development (dev)'
}
