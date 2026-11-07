import './app.css'
// The workspace chrome (explorer, tabs, dialogs, graph panel) + the shared extras.
import '@ui/styles/workspace.css'
import '@ui/styles/workspace-extras.css'
import './mobile.css'
import { mount } from 'svelte'
import { apiBaseUrl, setApiBaseUrl } from '@ui/lib/config'
import { app } from '@ui/lib/appState.svelte'
import { configureHnoteSource } from '@ui/lib/data.svelte'
import { installNativeIntegration } from '@ui/lib/nativeIntegration'
import { initBridge, type AppConfig } from '@ui/lib/platform'
import { bootstrapSync } from '@ui/lib/sync'
import { toast } from '@ui/lib/toast.svelte'
import { configureImageLightbox } from '@notes-engine/imageLightbox'
import { syncNow } from '@notes-engine/sync/scheduler'
import App from './App.svelte'
import { hnotesChanged } from './hnotes/data.svelte'
import { listHnotes } from './hnotes/repo'
import { configureHnoteStore, migrateHnotes } from './hnotes/store'
import { onAppState as hnoteLifecycle } from './hnotes/sync'
import { capacitorBridge } from './lib/capacitorBridge'
import { installKeyboard, onAppState } from './lib/device.svelte'
import { HNOTES_DB } from './lib/files'
import { nativeHnoteBlobs } from './lib/hnoteBlobs'
import { navigator } from './lib/nav.svelte'
import { nativeSql, serialSql } from './lib/sql'

window.onerror = (message, source, lineno, colno, error) => {
  console.error('[mobile] uncaughtError', { message, source, lineno, colno, error })
}
window.addEventListener('unhandledrejection', (event) => {
  console.error('[mobile] unhandledRejection', event.reason)
})

async function start(): Promise<void> {
  const bridge = await initBridge(capacitorBridge)
  const config: AppConfig = await bridge.config().catch(() => ({ testApiBaseUrl: null }))
  setApiBaseUrl(config.testApiBaseUrl)
  installNativeIntegration(bridge)
  installKeyboard()
  // Screens and entity links open on mobile's screen stack, not desktop's view switcher.
  app.navigator = navigator
  // The image preview's top-right buttons sit under the notch and can't be tapped on a phone.
  configureImageLightbox({ toolbar: false })

  // Handwritten notes are local-first on the phone (it is their only writer):
  // their own SQLite file + Documents/hnotes, synced by src/hnotes/sync.ts.
  configureHnoteStore({ sql: serialSql(nativeSql(HNOTES_DB)), blobs: nativeHnoteBlobs(), randomUUID: () => crypto.randomUUID() })
  configureHnoteSource({ list: listHnotes, staleTime: Infinity, refetchOnFocus: false })
  // A failed migration leaves hnotes.db at its last good version; the app still
  // renders (notes are unaffected) but every hnote write would fail, so say so.
  const hnoteMigrationError = await migrateHnotes().then(() => null, (err: unknown) => (console.error('[mobile] hnote migration failed', err), err))

  // Notes/files: migrate the on-device mirror before the first render so
  // queries find it ready; render regardless on failure — sync just retries.
  await bootstrapSync(bridge, apiBaseUrl(), !config.selfTest).catch((err) => console.error('[mobile] sync bootstrap failed', err))

  if (!config.selfTest) {
    // Catch up whenever the app returns to the foreground; push hnotes on the way out.
    const lifecycle = (active: boolean) => {
      if (active) void syncNow()
      void hnoteLifecycle(active, apiBaseUrl(), () => void hnotesChanged())
    }
    onAppState(lifecycle)
    lifecycle(true) // the launch itself is a foreground
  }

  mount(App, { target: document.getElementById('root')! })
  if (hnoteMigrationError) toast.error(`handwritten notes database upgrade failed — ${hnoteMigrationError instanceof Error ? hnoteMigrationError.message : String(hnoteMigrationError)}`)
  if (config.selfTest) void import('./lib/selfTest').then((m) => m.runSelfTest(bridge))
}

void start()
