// Touch feedback. On the device this is Capacitor's Haptics plugin (the Taptic
// Engine); in a browser (e2e, `npm run dev`) it falls back to the Vibration API
// where there is one and is otherwise a no-op, so no screen has to guard calls.
import { Capacitor } from '@capacitor/core'
import { Haptics, ImpactStyle, NotificationType } from '@capacitor/haptics'

const native = () => Capacitor.isNativePlatform()

/** A tap was acknowledged: a row opened, a tab changed, a toggle flipped. */
export function impact(style: 'light' | 'medium' | 'heavy' = 'light'): void {
  if (!native()) { navigator.vibrate?.(style === 'light' ? 8 : style === 'medium' ? 12 : 18); return }
  const map = { light: ImpactStyle.Light, medium: ImpactStyle.Medium, heavy: ImpactStyle.Heavy }
  void Haptics.impact({ style: map[style] }).catch(() => {})
}

/** Something finished or is about to be irreversible. */
export function notify(type: 'success' | 'warning' | 'error'): void {
  if (!native()) { navigator.vibrate?.(type === 'success' ? [8, 40, 8] : 20); return }
  const map = { success: NotificationType.Success, warning: NotificationType.Warning, error: NotificationType.Error }
  void Haptics.notification({ type: map[type] }).catch(() => {})
}
