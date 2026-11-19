#!/usr/bin/env node
// Golden pipeline for raven-tui: bundle generate.ts (which imports the TypeScript originals under
// shared/) with the rolldown that desktop/node_modules already has, run it, and either compare the
// result with golden/expected (default; what `npm run test:tui:golden` does) or rewrite it (--write).
// The terminal app's tests (tui/test/golden) read golden/expected, so a change in shared/ that the
// app has not followed fails here first and names the file.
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
  // exportHtml.ts loads shared/ui/src/lib/exportNotePdf.ts, a Vite module with a browser behind it.
  // What node cannot load is stood in for, for that one module: stylesheet and `?raw` imports, the
  // pdf.js readers (attachments are not exported here), and the editor that typesets math in a DOM
  // (left inert, so `renderMath` takes its own no-`<math>` branch — see exportHtml.ts).
  const exportModule = join(repo, 'shared', 'ui', 'src', 'lib', 'exportNotePdf.ts')
  const stubs = new Map([
    [join(repo, 'shared', 'ui', 'src', 'lib', 'attachments', 'pdf.ts'), 'export const loadPdf = undefined'],
    [join(repo, 'shared', 'ui', 'src', 'lib', 'attachments', 'pdfReader.ts'), 'export const pdfPosition = undefined'],
    ['\0inert-editor.js', 'export const createEditor = () => ({ destroy() {} })\nexport const mathExtension = () => []'],
    ['\0vite-only.js', 'export default ""'],
  ])
  const browserOnly = {
    name: 'browser-only-imports',
    resolveId(source, importer) {
      if (/\.css$|\?raw$/.test(source)) return '\0vite-only.js'
      return source === 'strata-editor' && importer === exportModule ? '\0inert-editor.js' : null
    },
    load: id => stubs.get(id) ?? null,
  }
  const bundle = await rolldown({
    input: join(here, 'generate.ts'),
    plugins: [browserOnly],
    platform: 'node',
    external: [/^node:/],
    logLevel: 'warn',
    // shared/ui modules (shareLinks.ts) are written for Vite: the engine alias, and a build-time
    // server — pinned to loopback here as in the vitest configs, never the production default.
    // d3-force-3d (graphSim.ts) is the simulation force-graph runs on the desktop; it lives in
    // desktop/node_modules, which a bare import from tui/ would not find.
    resolve: { alias: { '@notes-engine': join(repo, 'shared', 'notesEngine', 'src'), 'd3-force-3d': require.resolve('d3-force-3d') } },
    transform: { define: { 'import.meta.env.VITE_API_URL': JSON.stringify('http://127.0.0.1:9') } },
  })
  await bundle.write({ file: join(work, 'generate.mjs'), format: 'esm', codeSplitting: false })
  await bundle.close()
  const out = join(work, 'out')
  execFileSync(process.execPath, ['--no-warnings', join(work, 'generate.mjs'), join(golden, 'cases'), out], { stdio: 'inherit' })
  // The vim engine's golden comes from the real vim, not from TypeScript (vim.mjs).
  execFileSync(process.execPath, [join(here, 'vim.mjs'), join(golden, 'cases'), out], { stdio: 'inherit' })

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
      console.error(`golden: tui/golden/expected/${name} ${then === null ? 'is missing' : now === null ? 'is no longer generated' : 'differs from what the TypeScript (or, for vim.json, the real vim) produces now'}`)
    }
    if (failed) console.error('golden: review the TypeScript change, update the TypeScript port, then run `node scripts/tui-golden/run.mjs --write`')
    else console.log(`golden: ${produced.length} file(s) match the TypeScript originals`)
  }
} finally {
  rmSync(work, { recursive: true, force: true })
}
process.exit(failed ? 1 : 0)
