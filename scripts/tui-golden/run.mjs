#!/usr/bin/env node
// Golden files for raven-tui (tui/golden): tui/test/golden replays golden/cases against the app and
// compares with golden/expected.
//
// Only vim.json is still generated: vim.mjs types every case into the real vim. The rest were generated
// from the TypeScript notes engines until those were removed (2026-11-28); their expected files
// are frozen at that last output (FROZEN) — kept on --write, never regenerated or compared here, and
// still enforced by tui/test/golden.
//
//   node scripts/tui-golden/run.mjs          compare a fresh vim run with golden/expected/vim.json
//   node scripts/tui-golden/run.mjs --write  rewrite golden/expected/vim.json
import { execFileSync } from 'node:child_process'
import { cpSync, mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const golden = join(here, '..', '..', 'tui', 'golden')
const expected = join(golden, 'expected')
const write = process.argv.includes('--write')
const GENERATED = ['vim.json']
const FROZEN = readdirSync(expected).filter((name) => !GENERATED.includes(name))

const work = mkdtempSync(join(tmpdir(), 'raven-tui-golden-'))
let failed = false
try {
  const out = join(work, 'out')
  execFileSync(process.execPath, [join(here, 'vim.mjs'), join(golden, 'cases'), out], { stdio: 'inherit' })
  for (const name of GENERATED) {
    const now = readFileSync(join(out, name), 'utf8')
    if (write) {
      cpSync(join(out, name), join(expected, name))
      continue
    }
    if (now !== readFileSync(join(expected, name), 'utf8')) {
      failed = true
      console.error(`golden: tui/golden/expected/${name} differs from what the real vim produces now; review, then run \`node scripts/tui-golden/run.mjs --write\``)
    }
  }
  if (write) console.log(`golden: wrote ${GENERATED.join(', ')}`)
  else if (!failed) console.log(`golden: ${GENERATED.join(', ')} matches the real vim (${FROZEN.length} frozen: ${FROZEN.join(', ')})`)
} finally {
  rmSync(work, { recursive: true, force: true })
}
process.exit(failed ? 1 : 0)
