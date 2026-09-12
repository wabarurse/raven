import { createRequire } from 'node:module'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { spawn } from 'node:child_process'
const require = createRequire(new URL('../desktop/package.json', import.meta.url))
const { build } = require('esbuild')
const directory = await mkdtemp(join(tmpdir(), 'twozero-sync-check-'))
try {
  const outfile = join(directory, 'verify.mjs')
  await build({ entryPoints: [new URL('./verify-notes-sync.ts', import.meta.url).pathname], outfile, bundle: true, platform: 'node', format: 'esm', nodePaths: [resolve('desktop/node_modules')], define: { 'process.env.NODE_ENV': '"production"' } })
  const child = spawn(process.execPath, [outfile], { stdio: 'inherit', env: process.env })
  const code = await new Promise(resolve => child.on('exit', resolve))
  if (code) process.exitCode = Number(code)
} finally { await rm(directory, { recursive: true, force: true }) }
