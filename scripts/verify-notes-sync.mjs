import { createRequire } from 'node:module'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { spawn } from 'node:child_process'
// Bundle the TypeScript check with rolldown, the bundler vite 8 ships in
// desktop/v2/node_modules (the engine code it reaches imports no packages).
const require = createRequire(new URL('../desktop/v2/package.json', import.meta.url))
const { build } = require('rolldown')
const directory = await mkdtemp(join(tmpdir(), 'twozero-sync-check-'))
try {
  const outfile = join(directory, 'verify.mjs')
  await build({ input: new URL('./verify-notes-sync.ts', import.meta.url).pathname, platform: 'node', external: [/^node:/], define: { 'process.env.NODE_ENV': '"production"' }, output: { file: outfile, format: 'esm' } })
  const child = spawn(process.execPath, [outfile], { stdio: 'inherit', env: process.env })
  const code = await new Promise(resolve => child.on('exit', resolve))
  if (code) process.exitCode = Number(code)
} finally { await rm(directory, { recursive: true, force: true }) }
