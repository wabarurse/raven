#!/usr/bin/env node
// Golden pipeline for the Swift notes app (mobile/notes): bundle generate.ts (which imports the
// TypeScript originals under shared/) with the rolldown that desktop/node_modules already has, run
// it, and either compare the result with mobile/notes/golden/expected (default; what
// `npm run test:ravennotes:golden` does) or rewrite it (--write). The app's unit tests
// (ravenNotesTests) read golden/expected, so a change in shared/ that the Swift port has not
// followed fails here first and names the file. Same shape as scripts/tui-golden/run.mjs.
import { execFileSync } from 'node:child_process'
import { cpSync, mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, '..', '..')
const golden = join(repo, 'mobile', 'notes', 'golden')
const expected = join(golden, 'expected')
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

const work = mkdtempSync(join(tmpdir(), 'raven-notes-golden-'))
let failed = false
try {
  const bundle = await rolldown({
    input: join(here, 'generate.ts'),
    platform: 'node',
    external: [/^node:/],
    logLevel: 'warn',
    resolve: { alias: { '@notes-engine': join(repo, 'shared', 'notesEngine', 'src') } },
  })
  await bundle.write({ file: join(work, 'generate.mjs'), format: 'esm', codeSplitting: false })
  await bundle.close()
  const out = join(work, 'out')
  execFileSync(process.execPath, ['--no-warnings', join(work, 'generate.mjs'), join(golden, 'cases'), out], { stdio: 'inherit' })

  const produced = readdirSync(out).sort()
  if (write) {
    rmSync(expected, { recursive: true, force: true })
    cpSync(out, expected, { recursive: true })
    console.log(`golden: wrote ${produced.length} file(s) to mobile/notes/golden/expected`)
  } else {
    const committed = readdirSync(expected).sort()
    for (const name of new Set([...produced, ...committed])) {
      const now = produced.includes(name) ? readFileSync(join(out, name), 'utf8') : null
      const then = committed.includes(name) ? readFileSync(join(expected, name), 'utf8') : null
      if (now === then) continue
      failed = true
      console.error(`golden: mobile/notes/golden/expected/${name} ${then === null ? 'is missing' : now === null ? 'is no longer generated' : 'differs from what the TypeScript produces now'}`)
    }
    if (failed) console.error('golden: review the TypeScript change, update the Swift port, then run `node scripts/notes-swift-golden/run.mjs --write`')
    else console.log(`golden: ${produced.length} file(s) match the TypeScript originals`)
  }
} finally {
  rmSync(work, { recursive: true, force: true })
}
process.exit(failed ? 1 : 0)
