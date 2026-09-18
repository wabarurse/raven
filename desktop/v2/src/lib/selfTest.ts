// `twozero --self-test` (see src-tauri/src/lib.rs): run inside the real app,
// check each native seam the browser harness can only imitate, report, exit.
// Loaded on demand, never in a normal launch.
import { invoke } from '@tauri-apps/api/core'
import { getSql } from '@notes-engine/local/adapter'
import type { Bridge } from './platform'

type Check = { name: string; ok: boolean; detail?: string }

export async function runSelfTest(bridge: Bridge): Promise<void> {
  const checks: Check[] = []
  const check = async (name: string, fn: () => Promise<string | void>) => {
    try { checks.push({ name, ok: true, detail: (await fn()) ?? undefined }) } catch (error) { checks.push({ name, ok: false, detail: String(error) }) }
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
  await check('ui mounted', async () => {
    expect(!!document.querySelector('nav[aria-label="TwoZero"]'), 'no app shell')
  })
  await invoke('self_test_report', { report: { ok: checks.every((c) => c.ok), checks } })
}
