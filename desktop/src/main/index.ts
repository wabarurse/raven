import { app, shell, BrowserWindow, ipcMain } from 'electron'
import { join, resolve } from 'path'
import { is } from '@electron-toolkit/utils'
import { dbAll, dbBatch, dbExecScript, dbGet, dbRun, type SqlParam } from './db'
import {
  blobDownloadFromUrl,
  blobHas,
  blobReadBytes,
  blobRemove,
  blobUploadTo,
  blobWriteBytes,
  handleBlobScheme,
  registerBlobScheme,
} from './blobs'
import { exportHtmlToPdf } from './pdf'
import { resolveHeadless } from './headless'
import { installImageContextMenu } from './imageContextMenu'
import { DEEP_LINK_SCHEME, findDeepLinkArg, parseDeepLink, type DeepLink } from './deepLink'

// Privileged custom scheme for the local blob cache — must be registered
// before the app is ready.
registerBlobScheme()

// Test hook (e2e): point userData (SQLite mirror + blob cache) at a throwaway
// directory so automated runs never touch real or dev data. Must run before
// `ready` — getDb()/blobs resolve the path lazily from app.getPath('userData').
if (process.env.TWOZERO_USER_DATA_DIR) app.setPath('userData', process.env.TWOZERO_USER_DATA_DIR)

// Test hook (e2e, WAB-178): when an automation harness drives the app (or
// TWOZERO_HEADLESS=1), run it without ever putting it on the user's screen —
// no window, no focus steal, no Dock icon. The renderer still loads and answers
// CDP, so Playwright can click/type/read state exactly as before.
const HEADLESS = resolveHeadless(process.env, (s) => app.commandLine.hasSwitch(s))
let testApiBaseUrl: string | undefined
if (HEADLESS && process.env.TWOZERO_USER_DATA_DIR) {
  try {
    const requested = new URL(process.env.TWOZERO_TEST_API_URL ?? process.env.VITE_API_URL ?? 'http://localhost:8080')
    testApiBaseUrl = ['http:', 'https:'].includes(requested.protocol) && ['localhost', '127.0.0.1', '[::1]'].includes(requested.hostname) ? requested.origin : 'http://localhost:8080'
  } catch { testApiBaseUrl = 'http://localhost:8080' }
}
if (HEADLESS && process.platform === 'darwin') app.dock?.hide()

// WAB-179: own the `twozero://` scheme so the Google OAuth callback page can
// hand the user back to the app (`twozero://connected/google`). Packaged builds
// declare it in electron-builder.yml (`protocols`) too — macOS only honours the
// scheme for a signed, rebuilt bundle. In `electron-vite dev` the OS must be told
// to launch THIS Electron binary with the dev entry script, or the scheme would
// resolve to nothing. Never claim the scheme from a headless (e2e) run: a test
// must not hijack the user's real handler.
if (!HEADLESS) {
  if (process.defaultApp && process.argv.length >= 2) {
    app.setAsDefaultProtocolClient(DEEP_LINK_SCHEME, process.execPath, [resolve(process.argv[1])])
  } else {
    app.setAsDefaultProtocolClient(DEEP_LINK_SCHEME)
  }
}

process.on('uncaughtException', (err) => {
  console.error('[main] uncaughtException', err)
})

process.on('unhandledRejection', (reason) => {
  console.error('[main] unhandledRejection', reason)
})

// Raster fallback for the dock/window in dev (unpacked Electron has no Assets.car).
// Packaged macOS uses build/icon.icon via electron-builder (CFBundleIconName + Assets.car).
const iconPath = join(__dirname, '../../build/icon.png')

let mainWindow: BrowserWindow | null = null

// A deep link that arrived before the renderer subscribed (cold start via
// argv on Windows/Linux, or an `open-url` before `ready` on macOS). The
// renderer pulls it once on mount through `deepLink:consumePending`.
const startupDeepLink = findDeepLinkArg(process.argv)
let pendingDeepLink: DeepLink | null = startupDeepLink ? parseDeepLink(startupDeepLink) : null

// Bring the existing window to the front (the user just came back from the
// browser). Headless runs stay off-screen — same rule as ready-to-show.
function focusMainWindow(): void {
  if (!mainWindow || mainWindow.isDestroyed() || HEADLESS) return
  if (mainWindow.isMinimized()) mainWindow.restore()
  mainWindow.show()
  mainWindow.focus()
}

function handleDeepLink(url: string): void {
  const link = parseDeepLink(url)
  if (!link) {
    console.warn('[main] ignoring unrecognised deep link', url)
    return
  }
  focusMainWindow()
  if (mainWindow && !mainWindow.isDestroyed() && !mainWindow.webContents.isLoading()) {
    mainWindow.webContents.send('deep-link', link)
  } else {
    pendingDeepLink = link
  }
}

function createWindow(): void {
  mainWindow = new BrowserWindow({
    width: 1280,
    height: 800,
    minWidth: 800,
    minHeight: 600,
    show: false,
    titleBarStyle: 'hiddenInset',
    icon: iconPath,
    webPreferences: {
      preload: join(__dirname, '../preload/index.js'),
      sandbox: false,
      additionalArguments: [...(testApiBaseUrl ? ['--twozero-test-api=' + testApiBaseUrl] : []), ...(HEADLESS ? ['--twozero-headless'] : [])],
      // A hidden window's renderer is throttled (rAF stalls); Playwright's
      // actionability checks wait on animation frames, so keep it ticking.
      backgroundThrottling: !HEADLESS,
    },
  })

  installImageContextMenu(mainWindow)

  mainWindow.on('ready-to-show', () => {
    if (!HEADLESS) mainWindow?.show()
  })
  mainWindow.on('closed', () => {
    mainWindow = null
  })

  // `window.open()` from the renderer (e.g. the Google Connect link) goes to the
  // system browser. A headless (e2e) run must not open the user's browser either,
  // so it only records the intent.
  mainWindow.webContents.setWindowOpenHandler((details) => {
    if (HEADLESS) console.log('[main] headless: not opening external URL', details.url)
    else shell.openExternal(details.url)
    return { action: 'deny' }
  })

  if (is.dev && process.env['ELECTRON_RENDERER_URL']) {
    mainWindow.loadURL(process.env['ELECTRON_RENDERER_URL'])
  } else {
    mainWindow.loadFile(join(__dirname, '../renderer/index.html'))
  }
}

// IPC bridge for the renderer-side sync engine: on-device SQLite (better-sqlite3
// lives here in the main process) + the local blob cache.
function registerSyncIpc(): void {
  ipcMain.handle('db:all', (_e, sql: string, params: SqlParam[]) => dbAll(sql, params))
  ipcMain.handle('db:get', (_e, sql: string, params: SqlParam[]) => dbGet(sql, params))
  ipcMain.handle('db:run', (_e, sql: string, params: SqlParam[]) => dbRun(sql, params))
  ipcMain.handle('db:batch', (_e, ops: { sql: string; params?: SqlParam[] }[]) => dbBatch(ops))
  ipcMain.handle('db:execScript', (_e, sql: string) => dbExecScript(sql))

  ipcMain.handle('blob:has', (_e, rel: string) => blobHas(rel))
  ipcMain.handle('blob:writeBytes', (_e, rel: string, bytes: Uint8Array) => blobWriteBytes(rel, bytes))
  ipcMain.handle('blob:readBytes', (_e, rel: string) => blobReadBytes(rel))
  ipcMain.handle('blob:downloadFromUrl', (_e, url: string, rel: string) => blobDownloadFromUrl(url, rel))
  ipcMain.handle('blob:uploadTo', (_e, url: string, rel: string, ct: string) => blobUploadTo(url, rel, ct))
  ipcMain.handle('blob:remove', (_e, rel: string) => blobRemove(rel))

  ipcMain.handle('pdf:exportNote', (_e, html: string, defaultFileName: string) =>
    exportHtmlToPdf(html, defaultFileName)
  )

  // WAB-179: the renderer drains any deep link that arrived before it mounted.
  ipcMain.handle('deepLink:consumePending', () => {
    const link = pendingDeepLink
    pendingDeepLink = null
    return link
  })
}

// WAB-179: one running instance per userData dir. On Windows/Linux the OS
// launches a NEW process for a `twozero://` URL; the lock forwards its argv to
// the running instance as `second-instance` and the newcomer quits. The lock is
// keyed on the userData path, so e2e runs (each with its own temp dir) and a
// developer's `make dev` never contend with each other.
if (!app.requestSingleInstanceLock()) {
  app.quit()
} else {
  app.on('second-instance', (_event, argv) => {
    const url = findDeepLinkArg(argv)
    if (url) handleDeepLink(url)
    else focusMainWindow()
  })

  // macOS delivers the URL here (also before `ready` on a cold start).
  app.on('open-url', (event, url) => {
    event.preventDefault()
    handleDeepLink(url)
  })

  app.whenReady().then(() => {
    if (is.dev && process.platform === 'darwin') app.dock?.setIcon(iconPath)

    handleBlobScheme()
    registerSyncIpc()
    createWindow()

    app.on('activate', () => {
      if (BrowserWindow.getAllWindows().length === 0) createWindow()
    })
  })
}

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit()
})
