#!/usr/bin/env node
// `npm run test:tui:sync` — the terminal app against a real server, with a second device.
//
//   1. the throwaway dev stack (docker-compose.dev.yml: Postgres + MinIO) under a project name
//      of its own, on ephemeral loopback ports;
//   2. the Go API (backend/cmd/api) built and started on a free port, pointed at that stack by
//      explicit variables and requiring a bearer token made up for this run;
//   3. tui/scripts/second-client.ts bundled: the TypeScript sync engine the desktop app runs;
//   4. the Rust round-trip tests (`raven-net/tests/dev_stack.rs`, `raven-tui/tests/pty/roundtrip.rs`),
//      which are `#[ignore]`d everywhere else;
//   5. everything stopped and removed again, volumes included — also when a step fails or the
//      run is interrupted.
//
// Nothing here knows the production address: every URL below is built from 127.0.0.1 and a
// port this script was handed, and the tests refuse an API that is not on this machine.
import { execFileSync, spawn } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { createWriteStream, existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { createRequire } from 'node:module'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repo = join(here, '..', '..')
const say = text => console.log(`test:tui:sync · ${text}`)

const project = `raven-tui-sync-${process.pid}-${randomBytes(3).toString('hex')}`
const compose = ['compose', '-p', project, '-f', join(repo, 'docker-compose.dev.yml')]
// Ephemeral host ports whatever the caller exported (`make dev-infra` pins 5432/9000).
const composeEnv = { ...process.env, DEV_PG_PORT: '0', DEV_MINIO_PORT: '0', DEV_MINIO_CONSOLE_PORT: '0' }
const docker = (args, options = {}) => execFileSync('docker', args, { encoding: 'utf8', env: composeEnv, ...options })

const work = mkdtempSync(join(tmpdir(), 'raven-tui-sync-'))
const apiLog = join(work, 'api.log')
let api = null
let stackStarted = false
let tornDown = false

function teardown() {
  if (tornDown) return
  tornDown = true
  if (api && api.exitCode === null) api.kill('SIGTERM')
  if (stackStarted) {
    try {
      docker([...compose, 'down', '-v', '--remove-orphans'], { stdio: ['ignore', 'ignore', 'inherit'] })
      const left = docker(['ps', '-aq', '--filter', `label=com.docker.compose.project=${project}`]).trim()
      const volumes = docker(['volume', 'ls', '-q', '--filter', `label=com.docker.compose.project=${project}`]).trim()
      if (left || volumes) {
        console.error(`test:tui:sync · LEFT BEHIND in project ${project}: containers [${left}] volumes [${volumes}]`)
        process.exitCode = 1
      } else say(`dev stack ${project} removed (containers and volumes)`)
    } catch (error) {
      console.error(`test:tui:sync · could not remove the dev stack: docker compose -p ${project} down -v --remove-orphans\n${error.message}`)
      process.exitCode = 1
    }
  }
  rmSync(work, { recursive: true, force: true })
}
for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
  process.on(signal, () => {
    teardown()
    process.exit(130)
  })
}

const freePort = () =>
  new Promise((resolve, reject) => {
    const server = createServer()
    server.once('error', reject)
    server.listen(0, '127.0.0.1', () => {
      const { port } = server.address()
      server.close(() => resolve(port))
    })
  })

/** `127.0.0.1:55001` → 55001; anything not on loopback stops the run. */
function loopbackPort(service, containerPort) {
  const published = docker([...compose, 'port', service, String(containerPort)]).trim()
  const match = /^127\.0\.0\.1:(\d+)$/.exec(published)
  if (!match) throw new Error(`${service} is published at ${published}, not on 127.0.0.1`)
  return Number(match[1])
}

/** Runs cargo with the stack in its environment; resolves with how many tests passed. */
function cargoTest(label, args, env) {
  return new Promise((resolve, reject) => {
    say(`${label}: cargo ${args.join(' ')}`)
    const child = spawn('cargo', args, { cwd: repo, env, stdio: ['ignore', 'pipe', 'inherit'] })
    let out = ''
    child.stdout.on('data', chunk => {
      out += chunk
      process.stdout.write(chunk)
    })
    child.on('error', reject)
    child.on('exit', code => {
      const passed = [...out.matchAll(/^test result: ok\. (\d+) passed; 0 failed/gm)].reduce((sum, m) => sum + Number(m[1]), 0)
      if (code !== 0) reject(new Error(`${label} failed (cargo exited ${code})`))
      else resolve(passed)
    })
  })
}

async function main() {
  // --- 3 first, because it needs nothing running: the second device's program. ---
  const require = createRequire(join(repo, 'desktop', 'package.json'))
  let rolldownPath
  try {
    rolldownPath = require.resolve('rolldown')
  } catch {
    throw new Error('rolldown not found in desktop/node_modules — run `npm run link:deps` (or `npm install` in desktop/) first')
  }
  const { build } = await import(pathToFileURL(rolldownPath).href)
  const secondClient = join(work, 'second-client.mjs')
  await build({
    input: join(here, 'second-client.ts'),
    platform: 'node',
    external: [/^node:/],
    logLevel: 'warn',
    output: { file: secondClient, format: 'esm' },
  })
  say('second device bundled (shared/notesEngine on node:sqlite)')

  // --- 1. the dev stack ---
  say(`starting the dev stack as project ${project}`)
  stackStarted = true
  docker([...compose, 'up', '-d', '--wait'], { stdio: ['ignore', 'ignore', 'inherit'] })
  const pgPort = loopbackPort('postgres', 5432)
  const minioPort = loopbackPort('minio', 9000)
  say(`postgres on 127.0.0.1:${pgPort}, minio on 127.0.0.1:${minioPort}`)

  // --- 2. the API ---
  const apiBinary = join(work, 'raven-api')
  execFileSync('go', ['build', '-o', apiBinary, './cmd/api'], { cwd: join(repo, 'backend'), stdio: 'inherit' })
  const port = await freePort()
  const apiUrl = `http://127.0.0.1:${port}`
  const token = `tui-sync-${randomBytes(18).toString('hex')}`
  const minio = `http://127.0.0.1:${minioPort}`
  const log = createWriteStream(apiLog)
  // Its whole environment, spelled out: nothing inherited can point it at another database
  // or bucket, and it starts in a directory with no .env to load.
  api = spawn(apiBinary, [], {
    cwd: work,
    env: {
      PATH: process.env.PATH ?? '',
      HOME: work,
      IS_DEV: 'true',
      PORT: String(port),
      DATABASE_URL: `postgres://twozero:twozero@127.0.0.1:${pgPort}/twozero?sslmode=disable`,
      S3_ENDPOINT: minio,
      S3_PUBLIC_ENDPOINT: minio,
      S3_ACCESS_KEY: 'twozero',
      S3_SECRET_KEY: 'twozero123',
      S3_BUCKET: 'twozero2',
      API_PUBLIC_BASE_URL: apiUrl,
      RAVEN_API_TOKEN: token,
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  })
  api.stdout.pipe(log)
  api.stderr.pipe(log)
  const deadline = Date.now() + 90_000
  for (;;) {
    if (api.exitCode !== null) throw new Error(`the API exited (${api.exitCode}) before it was healthy`)
    const healthy = await fetch(`${apiUrl}/health`).then(r => r.ok, () => false)
    if (healthy) break
    if (Date.now() > deadline) throw new Error('the API did not become healthy in 90s')
    await new Promise(resolve => setTimeout(resolve, 200))
  }
  // It is this run's API and it enforces this run's token.
  const closed = await fetch(`${apiUrl}/api/sync/pull?cursor=0`)
  const open = await fetch(`${apiUrl}/api/sync/pull?cursor=0`, { headers: { Authorization: `Bearer ${token}` } })
  if (closed.status !== 401 || open.status !== 200) {
    throw new Error(`the API at ${apiUrl} answered ${closed.status} without the token and ${open.status} with it (wanted 401 and 200)`)
  }
  const empty = (await open.json()).data
  if (empty.notes.length || empty.files.length) throw new Error('the dev stack is not empty: this is not a database this run created')
  say(`API on ${apiUrl} (token required, database empty)`)

  // --- 4. the round trips ---
  const env = { ...process.env }
  // The stack is the only server the tests are told about.
  for (const name of ['RAVEN_API_URL', 'RAVEN_API_TOKEN', 'IS_DEV', 'VITE_API_URL']) delete env[name]
  Object.assign(env, {
    RAVEN_TEST_API_URL: apiUrl,
    SYNC_TEST_API_URL: apiUrl,
    SYNC_TEST_API_TOKEN: token,
    RAVEN_TUI_NODE: process.execPath,
    RAVEN_TUI_SECOND_CLIENT: secondClient,
    RAVEN_TUI_LOOPBACK_ONLY: '1',
  })
  const manifest = ['--manifest-path', join('tui', 'Cargo.toml')]
  const engines = await cargoTest('engine against engine', ['test', ...manifest, '-p', 'raven-net', '--test', 'dev_stack', '--', '--ignored', '--test-threads=1'], env)
  const binary = await cargoTest('the real binary', ['test', ...manifest, '-p', 'raven-tui', '--test', 'pty', '--', '--ignored', '--test-threads=1', 'roundtrip::'], env)
  // A filter that matched nothing would also exit 0.
  if (engines < 6 || binary < 1) throw new Error(`expected 6 engine round trips and 1 on the binary, ran ${engines} and ${binary}`)

  // What the server saw, from its own request log.
  const lines = existsSync(apiLog) ? readFileSync(apiLog, 'utf8').split('\n') : []
  const served = path => lines.filter(line => line.includes(`${apiUrl}${path}`) || line.includes(` ${path}`)).length
  say(`server log: ${served('/api/sync/push')} pushes, ${served('/api/sync/pull')} pulls, ${lines.filter(line => / - 401 /.test(line)).length} rejected (401)`)
  say(`PASS — ${engines} engine round trips, ${binary} on the real binary, all on ${apiUrl}`)
}

try {
  await main()
} catch (error) {
  console.error(`test:tui:sync · FAIL — ${error.message}`)
  if (existsSync(apiLog)) {
    // The request log names paths and statuses only; the token is never in it.
    console.error(`--- last lines of the API log ---\n${readFileSync(apiLog, 'utf8').split('\n').slice(-25).join('\n')}`)
  }
  process.exitCode = 1
} finally {
  teardown()
}
