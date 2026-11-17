#!/usr/bin/env node
// `npm run test:tui:pdf` — the terminal app's "export pdf…" through the REAL desktop binary
// (`raven-desktop --print-pdf`), with the lines read back out of the PDF by pdf.js: the
// scenario of desktop/e2e/export-pdf-newlines.spec.ts on the real raven-tui binary in a pty.
//
// The desktop binary is `RAVEN_TUI_TEST_DESKTOP_BIN` when set, otherwise this checkout's debug
// build (`npm run test:e2e` or `cd desktop && npx tauri build --debug --no-bundle` makes it).
// A missing binary FAILS — a skipped export test proves nothing. The installed app is never
// picked up by itself: name it explicitly if that is the one to test.
//
// The print run gets a scratch data dir of its own, which pins the desktop binary to loopback
// (`test_api_override` in desktop/src-tauri/src/lib.rs): no server is contacted.
import { spawnSync } from 'node:child_process'
import { existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const repo = join(dirname(fileURLToPath(import.meta.url)), '..', '..')
const binary = process.env.RAVEN_TUI_TEST_DESKTOP_BIN ?? join(repo, 'desktop', 'src-tauri', 'target', 'debug', 'raven-desktop')
if (!existsSync(binary)) {
  console.error(`test:tui:pdf · no desktop binary at ${binary}.`)
  console.error('  build it (cd desktop && npx tauri build --debug --no-bundle) or set RAVEN_TUI_TEST_DESKTOP_BIN.')
  process.exit(1)
}
console.log(`test:tui:pdf · printing with ${binary}`)
const run = spawnSync(
  'cargo',
  ['test', '--manifest-path', join(repo, 'tui', 'Cargo.toml'), '-p', 'raven-tui', '--test', 'pty', 'export_pdf', '--', '--ignored', '--nocapture', '--test-threads=1'],
  { stdio: 'inherit', env: { ...process.env, RAVEN_TUI_TEST_DESKTOP_BIN: binary, INSTA_UPDATE: 'no' } },
)
process.exit(run.status ?? 1)
