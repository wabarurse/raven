#!/usr/bin/env node
// Golden pipeline for raven-tui: bundle generate.ts (which imports the TypeScript originals under
// shared/) with the rolldown that desktop/node_modules already has, run it, and either compare the
// result with golden/expected (default; what `npm run test:tui:golden` does) or rewrite it (--write).
// The Rust tests read golden/expected, so a TypeScript change that the port has not followed fails
// here first and names the file.
import { execFileSync } from 'node:child_process'
import { mkdtempSync, readdirSync, readFileSync, rmSync, cpSync } from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, '..', '..')
const expected = join(here, 'expected')
const write = process.argv.includes('--write')

const require = createRequire(join(repo, 'desktop', 'package.json'))
let rolldownPath
try {
  rolldownPath = require.resolve('rolldown')
} catch {
  console.error('golden: rolldown not found in desktop/node_modules — run `npm run link:deps` (or `npm install` in desktop/) first')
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
    // shared/ui modules (shareLinks.ts) are written for Vite: the engine alias, and a build-time
    // server — pinned to loopback here as in the vitest configs, never the production default.
    resolve: { alias: { '@notes-engine': join(repo, 'shared', 'notesEngine', 'src') } },
    transform: { define: { 'import.meta.env.VITE_API_URL': JSON.stringify('http://127.0.0.1:9') } },
  })
  await bundle.write({ file: join(work, 'generate.mjs'), format: 'esm' })
  await bundle.close()
  const out = join(work, 'out')
  execFileSync(process.execPath, ['--no-warnings', join(work, 'generate.mjs'), join(here, 'cases'), out], { stdio: 'inherit' })

  const produced = readdirSync(out).sort()
  if (write) {
    rmSync(expected, { recursive: true, force: true })
    cpSync(out, expected, { recursive: true })
    console.log(`golden: wrote ${produced.length} file(s) to tui/golden/expected`)
  } else {
    const committed = readdirSync(expected).sort()
    for (const name of new Set([...produced, ...committed])) {
      const now = produced.includes(name) ? readFileSync(join(out, name), 'utf8') : null
      const then = committed.includes(name) ? readFileSync(join(expected, name), 'utf8') : null
      if (now === then) continue
      failed = true
      console.error(`golden: tui/golden/expected/${name} ${then === null ? 'is missing' : now === null ? 'is no longer generated' : 'differs from what the TypeScript produces now'}`)
    }
    if (failed) console.error('golden: review the TypeScript change, update the Rust port, then run `node tui/golden/run.mjs --write`')
    else console.log(`golden: ${produced.length} file(s) match the TypeScript originals`)
  }
} finally {
  rmSync(work, { recursive: true, force: true })
}
process.exit(failed ? 1 : 0)
