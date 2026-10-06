// The real Tauri app, not the browser harness: `--self-test` boots the built
// Svelte UI in WKWebView and checks the native seams end to end (SQLite +
// migrations, batch transactions, raw-byte blob IPC, the twozero-blob://
// scheme, the tab strip's scroll bar, UI mount), then exits with its verdict. Needs the debug binary
// (`npm run test:e2e` builds it); a missing binary fails, never skips.
import { expect, test } from '@playwright/test'
import { execFile } from 'child_process'
import { existsSync, mkdtempSync, rmSync } from 'fs'
import { tmpdir } from 'os'
import { join } from 'path'
import { promisify } from 'util'
import { binary } from './harness'

test('the Tauri binary passes its native self-test', async () => {
  expect(existsSync(binary), `Tauri binary not found at ${binary}. Run \`npm run test:e2e\` (builds first).`).toBe(true)
  const dir = mkdtempSync(join(tmpdir(), 'twozero-v2-selftest-'))
  try {
    const { stdout } = await promisify(execFile)(binary, ['--self-test'], { env: { ...process.env, TWOZERO_USER_DATA_DIR: dir, IS_DEV: 'true' }, timeout: 45_000 })
    const report = JSON.parse(stdout.slice(stdout.indexOf('{')))
    expect(report.checks.filter((c: { ok: boolean; optional?: boolean }) => !c.ok && !c.optional)).toEqual([])
    expect(report.checks.map((c: { name: string }) => c.name)).toEqual(['migrated schema', 'sql roundtrip + batch', 'blob raw bytes', 'blob scheme in the webview', 'blob remove', 'server reachable', 'sync endpoint reachable', 'webgpu for refine', 'tab strip scroll bar', 'ui mounted'])
    expect(report.ok).toBe(true)
    console.log('[self-test] webgpu for refine:', JSON.stringify(report.checks.find((c: { name: string }) => c.name === 'webgpu for refine')))
    // It ran against the throwaway dir with IS_DEV isolation, never real data.
    expect(existsSync(join(dir, 'twozero-dev.db'))).toBe(true)
    expect(existsSync(join(dir, 'twozero.db'))).toBe(false)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
