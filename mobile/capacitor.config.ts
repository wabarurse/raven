import type { CapacitorConfig } from '@capacitor/cli'
import type { KeyboardResize } from '@capacitor/keyboard'

const config: CapacitorConfig = {
  // Same identity as the Expo app it replaces, so an install upgrades in place
  // and keeps its on-device notes (Documents/SQLite/*.db, Documents/files, …).
  appId: 'com.wabarurse.twozero2',
  appName: 'raven',
  webDir: 'dist',
  backgroundColor: '#1e1e1e',
  ios: {
    // The Xcode build scheme `cap run ios` uses (not a URL scheme). The project's
    // only target/scheme is `App` (scripts/ios.mjs passes `-scheme App` too).
    scheme: 'App',
    backgroundColor: '#1e1e1e',
    // The app draws its own safe-area padding (env(safe-area-inset-*)).
    contentInset: 'never',
    // Links to the web stay out of the app webview (see capacitorBridge openExternal).
    limitsNavigationsToAppBoundDomains: false,
  },
  plugins: {
    // The webview shrinks above the keyboard, so the formatting bar sits on it.
    Keyboard: { resize: 'native' as KeyboardResize, resizeOnFullScreen: true },
  },
}

export default config
