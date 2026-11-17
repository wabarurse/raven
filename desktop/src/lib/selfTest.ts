// `raven --self-test` (see src-tauri/src/lib.rs): run inside the real app,
// check each native seam the browser harness can only imitate, report, exit.
// Loaded on demand, never in a normal launch.
import { invoke } from '@tauri-apps/api/core'
import { authHeaders } from '@notes-engine/apiFetch'
import { getSql } from '@notes-engine/local/adapter'
import { apiBaseUrl } from '@ui/lib/config'
import type { Bridge } from '@ui/lib/platform'

/** `optional` checks are reported but never fail the run (the server may be down). */
type Check = { name: string; ok: boolean; detail?: string; optional?: boolean }

export async function runSelfTest(bridge: Bridge): Promise<void> {
  const checks: Check[] = []
  const check = async (name: string, fn: () => Promise<string | void>, optional = false) => {
    try { checks.push({ name, ok: true, detail: (await fn()) ?? undefined, optional }) } catch (error) { checks.push({ name, ok: false, detail: String(error), optional }) }
  }
  const expect = (cond: boolean, message: string) => { if (!cond) throw new Error(message) }

  await check('migrated schema', async () => {
    const tables = await bridge.db.all<{ name: string }>("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
    const names = tables.map((t) => t.name)
    expect(names.includes('notes') && names.includes('files') && names.includes('sync_state'), 'tables: ' + names.join(','))
    return names.join(',')
  })
  await check('sql roundtrip + batch', async () => {
    await getSql().batch([
      { sql: "INSERT INTO sync_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", params: ['self-test', 'one'] },
      { sql: 'UPDATE sync_state SET value = ? WHERE key = ?', params: ['two', 'self-test'] },
    ])
    const row = await bridge.db.get<{ value: string }>('SELECT value FROM sync_state WHERE key = ?', ['self-test'])
    expect(row?.value === 'two', 'got ' + JSON.stringify(row))
  })
  const bytes = new Uint8Array(256).map((_, i) => i)
  const rel = 'files/self test/original.bin'
  await check('blob raw bytes', async () => {
    await bridge.blob.writeBytes(rel, bytes)
    expect(await bridge.blob.has(rel), 'has() false after write')
    const back = await bridge.blob.readBytes(rel)
    expect(!!back && back.length === 256 && back.every((b, i) => b === i), 'read back differs')
  })
  await check('blob scheme in the webview', async () => {
    const res = await fetch(bridge.blob.localUri(rel))
    expect(res.ok, 'status ' + res.status)
    const got = new Uint8Array(await res.arrayBuffer())
    expect(got.length === 256 && got[255] === 255, 'length ' + got.length)
    return bridge.blob.localUri(rel)
  })
  await check('blob remove', async () => {
    await bridge.blob.remove(rel)
    expect(!(await bridge.blob.has(rel)), 'still there')
    expect((await bridge.blob.readBytes(rel)) === null, 'readBytes should be null')
  })
  // The configured server, reached from inside the webview (CORS included).
  // Status only; nothing is synced in self-test mode.
  await check('server reachable', async () => {
    const res = await fetch(apiBaseUrl() + '/health')
    expect(res.ok, 'status ' + res.status)
    return 'status ' + res.status + (/localhost|127\.0\.0\.1/.test(apiBaseUrl()) ? ' (local)' : ' (remote)')
  }, true)
  await check('sync endpoint reachable', async () => {
    // "Changes since now": proves the sync API answers without downloading any notes.
    const res = await fetch(apiBaseUrl() + '/api/sync/pull?since=' + encodeURIComponent(new Date().toISOString()), { headers: authHeaders() })
    expect(res.ok, 'status ' + res.status)
    const body = await res.json()
    expect(typeof body?.data?.serverTime === 'string', 'no serverTime in the pull envelope')
    return 'status ' + res.status
  }, true)
  // WAB-248: Refine's API key lives on the Rust side; a fresh data dir has none. Proves the
  // refine commands are registered without touching Anthropic.
  await check('refine key commands', async () => {
    expect(!!bridge.refine, 'bridge has no refine entry')
    expect((await bridge.refine!.model().isInstalled()) === false, 'a fresh data dir reports a key')
    return 'no key, as expected'
  })
  // The browser harness draws no scroll bars, so only the real webview can show that an
  // overflowing tab strip gets its own thin bar (not a native one half the height of a tab).
  await check('tab strip scroll bar', async () => {
    const strip = document.createElement('div')
    strip.className = 'knowledge-tabs'
    strip.style.cssText = 'width:200px;height:33px'
    strip.innerHTML = '<div style="flex:0 0 600px"></div>'
    document.body.append(strip)
    const bar = strip.offsetHeight - strip.clientHeight
    strip.remove()
    expect(bar === 6, 'bar is ' + bar + 'px')
    return bar + 'px'
  })
  await check('ui mounted', async () => {
    expect(!!document.querySelector('nav[aria-label="raven"]'), 'no app shell')
  })
  await invoke('self_test_report', { report: { ok: checks.every((c) => c.ok || c.optional), checks } })
}
