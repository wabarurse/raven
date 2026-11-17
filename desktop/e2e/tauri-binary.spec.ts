// The real Tauri app, not the browser harness: `--self-test` boots the built
// Svelte UI in WKWebView and checks the native seams end to end (SQLite +
// migrations, batch transactions, raw-byte blob IPC, the twozero-blob://
// scheme, the tab strip's scroll bar, UI mount), then exits with its verdict. Needs the debug binary
// (`npm run test:e2e` builds it); a missing binary fails, never skips.
//
// The build bakes the PRODUCTION API URL in (no desktop/.env here, see
// shared/ui/src/lib/apiUrl.ts) and the self-test keeps the build's server
// unless RAVEN_TEST_API_URL pins a loopback one — so this spec always pins it
// to the harness's fake API and proves the two server checks landed there.
import { expect, test } from '@playwright/test'
import { execFile } from 'child_process'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join } from 'path'
import { promisify } from 'util'
import { binary, startApi } from './harness'

test('the Tauri binary passes its native self-test', async () => {
  expect(existsSync(binary), `Tauri binary not found at ${binary}. Run \`npm run test:e2e\` (builds first).`).toBe(true)
  const dir = mkdtempSync(join(tmpdir(), 'raven-selftest-'))
  const api = await startApi()
  try {
    const { stdout } = await promisify(execFile)(binary, ['--self-test'], { env: { ...process.env, RAVEN_USER_DATA_DIR: dir, IS_DEV: 'true', RAVEN_TEST_API_URL: api.url }, timeout: 45_000 })
    const report = JSON.parse(stdout.slice(stdout.indexOf('{')))
    expect(report.checks.filter((c: { ok: boolean; optional?: boolean }) => !c.ok && !c.optional)).toEqual([])
    expect(report.checks.map((c: { name: string }) => c.name)).toEqual(['migrated schema', 'sql roundtrip + batch', 'blob raw bytes', 'blob scheme in the webview', 'blob remove', 'server reachable', 'sync endpoint reachable', 'refine key commands', 'tab strip scroll bar', 'ui mounted'])
    expect(report.ok).toBe(true)
    // The server checks went to the loopback API, not the baked-in production URL: the fake
    // API saw both calls and the app reports its server as local, and both checks passed.
    const server = report.checks.filter((c: { name: string }) => c.name === 'server reachable' || c.name === 'sync endpoint reachable')
    expect(server.map((c: { ok: boolean; detail?: string }) => [c.ok, c.detail])).toEqual([[true, 'status 200 (local)'], [true, 'status 200']])
    expect(api.calls.map((c) => c.method + ' ' + c.url.replace(/\?.*$/, ''))).toEqual(['GET /health', 'GET /api/sync/pull'])
    // It ran against the throwaway dir with IS_DEV isolation, never real data.
    expect(existsSync(join(dir, 'twozero-dev.db'))).toBe(true)
    expect(existsSync(join(dir, 'twozero.db'))).toBe(false)
  } finally {
    await new Promise((done) => api.server.close(done))
    rmSync(dir, { recursive: true, force: true })
  }
})
