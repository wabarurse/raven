// Device lifecycle and keyboard state for the screens. On the device these come
// from @capacitor/app and @capacitor/keyboard; in a browser (e2e) the page's
// own visibility stands in for the app state and the keyboard never shows.
import { App as CapacitorApp } from '@capacitor/app'
import { Capacitor } from '@capacitor/core'
import { Keyboard } from '@capacitor/keyboard'

class Device {
  keyboardVisible = $state(false)
  /** The software keyboard's height over the webview (0 when hidden). */
  keyboardInset = $state(0)
}

export const device = new Device()

/**
 * Publish the keyboard's height to the stylesheet as `--keyboard-inset`: the
 * webview no longer resizes for the keyboard (capacitor.config.ts), so the
 * shell pads its bottom by this much and the formatting bar sits on the keys.
 * Set from keyboardWillShow/Hide, which fire as the keyboard starts to move,
 * so the CSS transition on that padding runs alongside the keyboard itself.
 */
export function setKeyboardInset(height: number): void {
  const inset = Math.max(0, Math.round(height))
  device.keyboardInset = inset
  device.keyboardVisible = inset > 0
  document.documentElement.style.setProperty('--keyboard-inset', `${inset}px`)
}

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
  void Keyboard.addListener('keyboardWillShow', ({ keyboardHeight }) => setKeyboardInset(keyboardHeight))
  void Keyboard.addListener('keyboardWillHide', () => setKeyboardInset(0))
}

/** Close the software keyboard (blur whatever has focus). */
export function dismissKeyboard(): void {
  if (document.activeElement instanceof HTMLElement) document.activeElement.blur()
  if (Capacitor.isNativePlatform()) void Keyboard.hide().catch(() => {})
}

/** "raven 2.0.0 (12)" — the native bundle's version, or "development" in a browser. */
export async function appVersion(): Promise<string> {
  if (!Capacitor.isNativePlatform()) return 'development (dev)'
  const info = await CapacitorApp.getInfo().catch(() => null)
  return info ? `${info.version} (${info.build})` : 'development (dev)'
}
