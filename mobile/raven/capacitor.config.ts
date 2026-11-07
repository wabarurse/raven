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
    // The Xcode build scheme `cap run ios` / `cap build ios` use (not a URL scheme).
    // The project's only target, its shared scheme and the .app product are all
    // named `raven` (scripts/ios.mjs passes `-scheme raven` too). The surrounding
    // paths stay `ios/App/App.xcodeproj` + `ios/App/App/`: @capacitor/cli 8.5.2
    // hardcodes them (config.js loadIOSConfig) and only `ios.path` / `ios.scheme`
    // are configurable.
    scheme: 'raven',
    backgroundColor: '#1e1e1e',
    // The app draws its own safe-area padding (env(safe-area-inset-*)).
    contentInset: 'never',
    // Links to the web stay out of the app webview (see capacitorBridge openExternal).
    limitsNavigationsToAppBoundDomains: false,
  },
  plugins: {
    // The webview keeps its size; the app insets itself by the keyboard's
    // height (src/lib/device.svelte.ts → --keyboard-inset), riding the
    // keyboard's own 250ms animation. `native` would instead snap the webview
    // frame ~0.45s after the keyboard started rising (and back the instant it
    // starts to hide), so the formatting bar jumped twice per keyboard.
    Keyboard: { resize: 'none' as KeyboardResize },
  },
}

export default config
