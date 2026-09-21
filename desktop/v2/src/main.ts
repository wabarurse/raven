import './app.css'
// v1's workspace chrome (ribbon, explorer, tabs, panes, dialogs, graph panel).
import '@v1/components/notes/workspace.css'
import '@ui/workspace-extras.css'
import { mount } from 'svelte'
import App from './App.svelte'
import { initBridge, type AppConfig } from '@ui/lib/platform'
import { apiBaseUrl, setApiBaseUrl } from '@ui/lib/config'
import { installNativeIntegration } from '@ui/lib/nativeIntegration'
import { bootstrapSync } from '@ui/lib/sync'
import { startRefineServices } from '@ui/lib/refine.svelte'
import { tauriBridge } from './lib/tauriBridge'

window.onerror = (message, source, lineno, colno, error) => {
  console.error('[renderer] uncaughtError', { message, source, lineno, colno, error })
}
window.addEventListener('unhandledrejection', (event) => {
  console.error('[renderer] unhandledRejection', event.reason)
})

if (/Mac/.test(navigator.platform)) document.documentElement.dataset.platform = 'mac'

async function start(): Promise<void> {
  const bridge = await initBridge(tauriBridge)
  const config: AppConfig = await bridge.config().catch(() => ({ testApiBaseUrl: null }))
  setApiBaseUrl(config.testApiBaseUrl)
  installNativeIntegration(bridge)
  // Migrate the on-device DB before the first render so queries find it
  // ready. Render regardless on failure — the UI works, sync just retries.
  await bootstrapSync(bridge, apiBaseUrl(), !config.selfTest).catch((err) => console.error('[renderer] sync bootstrap failed', err))
  mount(App, { target: document.getElementById('root')! })
  if (config.selfTest) void import('./lib/selfTest').then((m) => m.runSelfTest(bridge))
  // WAB-248: is the refine model installed? The first launch without it asks to install it.
  else void startRefineServices({ headless: config.headless, memoryGB: config.memoryGb })
}

void start()
