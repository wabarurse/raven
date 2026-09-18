import '@fontsource/geist-mono/400.css'
import '@fontsource/geist-sans/400.css'
import '@fontsource/geist-sans/500.css'
import '@fontsource/geist-sans/600.css'
import './app.css'
import { mount } from 'svelte'
import App from './App.svelte'
import { initBridge, type AppConfig } from './lib/platform'
import { apiBaseUrl, setApiBaseUrl } from './lib/config'
import { installNativeIntegration } from './lib/nativeIntegration'
import { bootstrapSync } from './lib/sync'

window.onerror = (message, source, lineno, colno, error) => {
  console.error('[renderer] uncaughtError', { message, source, lineno, colno, error })
}
window.addEventListener('unhandledrejection', (event) => {
  console.error('[renderer] unhandledRejection', event.reason)
})

if (/Mac/.test(navigator.platform)) document.documentElement.dataset.platform = 'mac'

async function start(): Promise<void> {
  const bridge = await initBridge()
  const config: AppConfig = await bridge.config().catch(() => ({ testApiBaseUrl: null }))
  setApiBaseUrl(config.testApiBaseUrl)
  installNativeIntegration(bridge)
  // Migrate the on-device DB before the first render so queries find it
  // ready. Render regardless on failure — the UI works, sync just retries.
  await bootstrapSync(bridge, apiBaseUrl()).catch((err) => console.error('[renderer] sync bootstrap failed', err))
  mount(App, { target: document.getElementById('app')! })
  if (config.selfTest) void import('./lib/selfTest').then((m) => m.runSelfTest(bridge))
}

void start()
