// Runs the TypeScript originals under shared/ and writes what they produce; the Swift notes app
// (mobile/notes) is tested against these files. Bundled and run by run.mjs, never imported by an
// app. One section per ported module: add a function and a line in `main` when a phase ports
// another one. (Pure functions the terminal app already has expectations for — knowledge, date
// groups, titles, schema, rename — are read by the Swift tests straight from tui/golden/expected.)
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { sync } from './sync'

const [casesDir, outDir] = process.argv.slice(2)
if (!casesDir || !outDir) throw new Error('usage: generate <cases dir> <output dir>')
mkdirSync(outDir, { recursive: true })

const cases = <T>(name: string): T => JSON.parse(readFileSync(join(casesDir, `${name}.json`), 'utf8')) as T
const write = (name: string, value: unknown): void =>
  writeFileSync(join(outDir, `${name}.json`), `${JSON.stringify(value, null, 2)}\n`)

async function main(): Promise<void> {
  write('sync', await sync(cases('sync')))
}

await main()
