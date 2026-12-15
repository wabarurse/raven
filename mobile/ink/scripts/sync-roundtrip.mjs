#!/usr/bin/env node
// `npm run test:ravenink:sync`: ravenink's sync client (InkLibrary) against the REAL Go API.
// Needs Docker, Go and Swift. Starts Postgres and MinIO from docker-compose.dev.yml under a project of its own
// (ephemeral loopback ports), builds and runs backend/cmd/api on a free loopback port with a bearer token (the
// ink notebooks' tables come from migration 0020), runs InkLibraryTests/RealServerTests and InkImportTests/RealImportTests (the importer of ravenh's hnotes, seeded the way ravenh writes them; two devices, push, pull,
// conflict, delete, a wrong token, big blobs, a pasted picture moved and undone through the engine: `swift test` on the Mac, no simulator) against it, and removes the
// stack whatever happens. Never a server that is not on loopback; the database must be empty when the run starts.
import { execFileSync, spawn } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { createWriteStream, existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const repo = resolve(root, '..', '..')
const say = (text) => console.log(`test:ravenink:sync · ${text}`)

const project = `raven-ink-sync-${process.pid}-${randomBytes(3).toString('hex')}`
const compose = ['compose', '-p', project, '-f', join(repo, 'docker-compose.dev.yml')]
const composeEnv = { ...process.env, DEV_PG_PORT: '0', DEV_MINIO_PORT: '0', DEV_MINIO_CONSOLE_PORT: '0' }
const work = mkdtempSync(join(tmpdir(), 'raven-ink-sync-'))
const apiLog = join(work, 'api.log')
let api = null
let stackStarted = false
let tornDown = false

const docker = (args) => execFileSync('docker', args, { env: composeEnv, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] })

function teardown() {
  if (tornDown) return
  tornDown = true
  if (api && api.exitCode === null) api.kill('SIGTERM')
  if (stackStarted) {
    try {
      docker([...compose, 'down', '-v', '--remove-orphans'])
      const left = docker(['ps', '-aq', '--filter', `label=com.docker.compose.project=${project}`]).trim()
      const volumes = docker(['volume', 'ls', '-q', '--filter', `label=com.docker.compose.project=${project}`]).trim()
      if (left || volumes) {
        console.error(`test:ravenink:sync · LEFT BEHIND in project ${project}: containers [${left}] volumes [${volumes}]`)
        process.exitCode = 1
      } else {
        say(`dev stack ${project} removed (containers and volumes)`)
      }
    } catch (error) {
      console.error(`test:ravenink:sync · could not remove the dev stack: docker compose -p ${project} down -v --remove-orphans\n${error}`)
      process.exitCode = 1
    }
  }
  rmSync(work, { recursive: true, force: true })
}
for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(signal, () => { teardown(); process.exit(1) })

const freePort = () => new Promise((done, reject) => {
  const server = createServer()
  server.once('error', reject)
  server.listen(0, '127.0.0.1', () => { const { port } = server.address(); server.close(() => done(port)) })
})

function loopbackPort(service, containerPort) {
  const published = docker([...compose, 'port', service, String(containerPort)]).trim()
  const match = /^127\.0\.0\.1:(\d+)$/.exec(published)
  if (!match) throw new Error(`${service} is published at ${published}, not on 127.0.0.1`)
  return Number(match[1])
}

async function waitHealthy(url) {
  const deadline = Date.now() + 90_000
  for (;;) {
    if (api.exitCode !== null) throw new Error(`the API exited (${api.exitCode}) before it was healthy`)
    if (await fetch(`${url}/health`).then((r) => r.ok, () => false)) return
    if (Date.now() > deadline) throw new Error('the API did not become healthy in 90s')
    await new Promise((r) => setTimeout(r, 200))
  }
}

async function main() {
  say(`starting the dev stack as project ${project}`)
  stackStarted = true
  docker([...compose, 'up', '-d', '--wait'])
  const pgPort = loopbackPort('postgres', 5432)
  const minioPort = loopbackPort('minio', 9000)
  say(`postgres on 127.0.0.1:${pgPort}, minio on 127.0.0.1:${minioPort}`)

  const apiBinary = join(work, 'raven-api')
  execFileSync('go', ['build', '-o', apiBinary, './cmd/api'], { cwd: join(repo, 'backend'), stdio: ['ignore', 'inherit', 'inherit'] })
  const port = await freePort()
  const apiUrl = `http://127.0.0.1:${port}`
  const token = `ink-sync-${randomBytes(18).toString('hex')}`
  const minio = `http://127.0.0.1:${minioPort}`
  api = spawn(apiBinary, [], {
    cwd: work,
    stdio: ['ignore', 'pipe', 'pipe'],
    env: {
      PATH: process.env.PATH ?? '', HOME: work, IS_DEV: 'true', PORT: String(port),
      DATABASE_URL: `postgres://twozero:twozero@127.0.0.1:${pgPort}/twozero?sslmode=disable`,
      S3_ENDPOINT: minio, S3_PUBLIC_ENDPOINT: minio, S3_ACCESS_KEY: 'twozero', S3_SECRET_KEY: 'twozero123', S3_BUCKET: 'twozero2',
      API_PUBLIC_BASE_URL: apiUrl, RAVEN_API_TOKEN: token,
    },
  })
  const log = createWriteStream(apiLog)
  api.stdout.pipe(log)
  api.stderr.pipe(log)
  await waitHealthy(apiUrl)

  const closed = await fetch(`${apiUrl}/api/inknotes/sync/pull?since=0`)
  const open = await fetch(`${apiUrl}/api/inknotes/sync/pull?since=0`, { headers: { Authorization: `Bearer ${token}` } })
  if (closed.status !== 401 || open.status !== 200) throw new Error(`the API at ${apiUrl} answered ${closed.status} without the token and ${open.status} with it (wanted 401 and 200)`)
  if (!/"notebooks":\[\]/.test(await open.text())) throw new Error('the dev stack is not empty: this is not a database this run created')
  say(`API on ${apiUrl} (token required, database empty)`)

  let result
  try {
    result = execFileSync('swift', ['test', '--package-path', root, '--filter', 'RealServerTests|RealImportTests'], {
      env: { ...process.env, RAVEN_REAL_API: apiUrl, RAVEN_REAL_API_TOKEN: token }, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], maxBuffer: 256 * 1024 * 1024,
    })
  } catch (error) {
    const out = `${error.stdout ?? ''}\n${error.stderr ?? ''}`.split('\n').filter((l) => /error:|failed|Fatal|XCTAssert/.test(l)).slice(0, 30).join('\n')
    throw new Error(`swift test failed:\n${out}`)
  }
  const shown = result.split('\n').filter((l) => /Test Case .* (passed|failed|skipped)|error:|Executed \d+ tests?,/.test(l))
  console.log(shown.join('\n'))
  const count = (word) => new Set([...result.matchAll(new RegExp(`Test Case '-\\[(\\S+ \\S+)\\]' ${word}`, 'g'))].map((m) => m[1])).size
  const total = { ran: count('passed'), skipped: count('skipped'), failed: count('failed') }
  if (total.ran < 8 || total.skipped > 0 || total.failed > 0) throw new Error(`the real-server tests did not pass (${JSON.stringify(total)}); a skip is not a pass`)

  await new Promise((r) => setTimeout(r, 600))   // the log streams are flushed
  const lines = existsSync(apiLog) ? readFileSync(apiLog, 'utf8').split('\n') : []
  const served = (path) => lines.filter((l) => l.includes(path)).length
  say(`server log: ${served('/api/inknotes/sync/push')} pushes, ${served('/api/inknotes/sync/pull')} pulls, ${served('/blobs/')} blob calls, ${lines.filter((l) => / - 401 /.test(l)).length} rejected (401)`)
  say(`PASS: ${total.ran} real-server tests, all on ${apiUrl}`)
}

try {
  await main()
} catch (error) {
  console.error(`test:ravenink:sync · FAIL: ${error instanceof Error ? error.message : error}`)
  if (existsSync(apiLog)) console.error(`--- last lines of the API log ---\n${readFileSync(apiLog, 'utf8').split('\n').slice(-25).join('\n')}`)
  process.exitCode = 1
} finally {
  teardown()
}
process.exit(process.exitCode ?? 0)
