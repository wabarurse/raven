import { app, shell, BrowserWindow, ipcMain } from 'electron'
import { join } from 'path'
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
if (HEADLESS && process.platform === 'darwin') app.dock?.hide()

process.on('uncaughtException', (err) => {
  console.error('[main] uncaughtException', err)
})

process.on('unhandledRejection', (reason) => {
  console.error('[main] unhandledRejection', reason)
})

// Raster fallback for the dock/window in dev (unpacked Electron has no Assets.car).
// Packaged macOS uses build/icon.icon via electron-builder (CFBundleIconName + Assets.car).
const iconPath = join(__dirname, '../../build/icon.png')

function createWindow(): void {
  const mainWindow = new BrowserWindow({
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
      // A hidden window's renderer is throttled (rAF stalls); Playwright's
      // actionability checks wait on animation frames, so keep it ticking.
      backgroundThrottling: !HEADLESS,
    },
  })

  mainWindow.on('ready-to-show', () => {
    if (!HEADLESS) mainWindow.show()
  })

  mainWindow.webContents.setWindowOpenHandler((details) => {
    shell.openExternal(details.url)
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
}

app.whenReady().then(() => {
  if (is.dev && process.platform === 'darwin') app.dock?.setIcon(iconPath)

  handleBlobScheme()
  registerSyncIpc()
  createWindow()

  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) createWindow()
  })
})

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit()
})
