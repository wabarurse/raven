#!/usr/bin/env node
// Golden pipeline for raven-tui: bundle generate.ts (which imports the TypeScript originals under
// shared/) with the rolldown in shared/node_modules (`cd shared && bun install`), run it, and either
// compare the result with golden/expected (default; what `npm run test:tui:golden` does) or rewrite it
// (--write). The terminal app's tests (tui/test/golden) read golden/expected, so a change in shared/
// that the app has not followed fails here first and names the file.
import { execFileSync } from 'node:child_process'
import { mkdtempSync, readdirSync, readFileSync, rmSync, cpSync } from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, '..', '..')
const golden = join(repo, 'tui', 'golden')
const expected = join(golden, 'expected')
const write = process.argv.includes('--write')
// Generated from the Svelte UI until it was deleted with the desktop app (2026-11-28):
// the HTML a note exports as and the share-link wording. Their expected files are frozen at the last
// generated output; they are kept on --write and never compared.
const FROZEN = new Set(['exportHtml.json', 'shareLinks.json'])

const sharedModules = join(repo, 'shared', 'node_modules')
const require = createRequire(join(repo, 'shared', 'package.json'))
let rolldownPath
try {
  rolldownPath = require.resolve('rolldown')
} catch {
  console.error('golden: rolldown not found in shared/node_modules — run `cd shared && bun install --frozen-lockfile` first')
  process.exit(1)
}
const { rolldown } = await import(pathToFileURL(rolldownPath).href)

const work = mkdtempSync(join(tmpdir(), 'raven-tui-golden-'))
let failed = false
try {
  const bundle = await rolldown({
    input: join(here, 'generate.ts'),
    platform: 'node',
    external: [/^node:/],
    logLevel: 'warn',
    // Bare imports (CodeMirror in editor.ts, d3-force-3d in graphSim.ts — the simulation force-graph
    // ran on the desktop) resolve from shared/node_modules, wherever the importing file lives.
    resolve: { alias: { '@notes-engine': join(repo, 'shared', 'notesEngine', 'src') }, modules: ['node_modules', sharedModules] },
  })
  await bundle.write({ file: join(work, 'generate.mjs'), format: 'esm', codeSplitting: false })
  await bundle.close()
  const out = join(work, 'out')
  execFileSync(process.execPath, ['--no-warnings', join(work, 'generate.mjs'), join(golden, 'cases'), out], { stdio: 'inherit' })
  // The vim engine's golden comes from the real vim, not from TypeScript (vim.mjs).
  execFileSync(process.execPath, [join(here, 'vim.mjs'), join(golden, 'cases'), out], { stdio: 'inherit' })

  const produced = readdirSync(out).sort()
  if (write) {
    for (const name of readdirSync(expected)) if (!FROZEN.has(name)) rmSync(join(expected, name), { force: true })
    cpSync(out, expected, { recursive: true })
    console.log(`golden: wrote ${produced.length} file(s) to tui/golden/expected`)
  } else {
    const committed = readdirSync(expected).filter(name => !FROZEN.has(name)).sort()
    for (const name of new Set([...produced, ...committed])) {
      const now = produced.includes(name) ? readFileSync(join(out, name), 'utf8') : null
      const then = committed.includes(name) ? readFileSync(join(expected, name), 'utf8') : null
      if (now === then) continue
      failed = true
      console.error(`golden: tui/golden/expected/${name} ${then === null ? 'is missing' : now === null ? 'is no longer generated' : 'differs from what the TypeScript (or, for vim.json, the real vim) produces now'}`)
    }
    if (failed) console.error('golden: review the TypeScript change, update the TypeScript port, then run `node scripts/tui-golden/run.mjs --write`')
    else console.log(`golden: ${produced.length} file(s) match the TypeScript originals (${FROZEN.size} frozen: ${[...FROZEN].join(', ')})`)
  }
} finally {
  rmSync(work, { recursive: true, force: true })
}
process.exit(failed ? 1 : 0)
