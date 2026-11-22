#!/usr/bin/env node
// `npm run test:ravennotes:sync`: the native notes app (mobile/notes) against the REAL Go API.
// Needs Docker, Go and Xcode. Starts Postgres and MinIO from docker-compose.dev.yml under a
// project of its own (ephemeral loopback ports), builds and runs backend/cmd/api on a free
// loopback port with a bearer token, runs ravenNotesUITests/RealApiTests on the simulator against
// it, and removes the stack (containers and volumes) whatever happens. Never a server that is not
// on loopback; the database must be empty when the run starts. Same shape as tui/scripts/sync-roundtrip.ts.
import { execFileSync, spawn } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import { createWriteStream, existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { createServer } from 'node:net'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const repo = resolve(root, '..', '..')
const say = (text) => console.log(`test:ravennotes:sync · ${text}`)

const project = `raven-notes-sync-${process.pid}-${randomBytes(3).toString('hex')}`
const compose = ['compose', '-p', project, '-f', join(repo, 'docker-compose.dev.yml')]
const composeEnv = { ...process.env, DEV_PG_PORT: '0', DEV_MINIO_PORT: '0', DEV_MINIO_CONSOLE_PORT: '0' }
const work = mkdtempSync(join(tmpdir(), 'raven-notes-sync-'))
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
        console.error(`test:ravennotes:sync · LEFT BEHIND in project ${project}: containers [${left}] volumes [${volumes}]`)
        process.exitCode = 1
      } else {
        say(`dev stack ${project} removed (containers and volumes)`)
      }
    } catch (error) {
      console.error(`test:ravennotes:sync · could not remove the dev stack: docker compose -p ${project} down -v --remove-orphans\n${error}`)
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

function simulator() {
  const wanted = process.env.RAVEN_SIMULATOR
  const devices = Object.values(JSON.parse(execFileSync('xcrun', ['simctl', 'list', 'devices', 'available', '-j'], { encoding: 'utf8' })).devices).flat()
  const device = wanted ? devices.find((d) => d.udid === wanted || d.name === wanted) : devices.find((d) => /iPhone/.test(d.name))
  if (!device) throw new Error('no simulator found' + (wanted ? ' for ' + wanted : ''))
  return device
}

/// xcodebuild with its output kept off the terminal; the lines that matter are printed.
function xcodebuild(action, extra, env) {
  const args = ['-project', join(root, 'ravenNotes.xcodeproj'), '-scheme', 'ravenNotes', '-derivedDataPath', process.env.RAVEN_NOTES_DERIVED_DATA ?? join(root, 'DerivedData'), ...extra, action]
  return new Promise((done) => {
    const child = spawn('xcodebuild', args, { stdio: ['ignore', 'pipe', 'pipe'], env })
    let log = ''
    child.stdout.on('data', (chunk) => (log += chunk))
    child.stderr.on('data', (chunk) => (log += chunk))
    child.on('exit', (status) => done({ status, log }))
  })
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
  const token = `notes-sync-${randomBytes(18).toString('hex')}`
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

  const closed = await fetch(`${apiUrl}/api/sync/pull?cursor=0`)
  const open = await fetch(`${apiUrl}/api/sync/pull?cursor=0`, { headers: { Authorization: `Bearer ${token}` } })
  if (closed.status !== 401 || open.status !== 200) throw new Error(`the API at ${apiUrl} answered ${closed.status} without the token and ${open.status} with it (wanted 401 and 200)`)
  const body = await open.text()
  if (!/"notes":\[\]/.test(body) || !/"files":\[\]/.test(body)) throw new Error('the dev stack is not empty: this is not a database this run created')
  say(`API on ${apiUrl} (token required, database empty)`)

  const device = simulator()
  const booted = device.state === 'Booted'
  if (!booted) execFileSync('xcrun', ['simctl', 'boot', device.udid])
  try {
    const destination = ['-destination', `platform=iOS Simulator,id=${device.udid}`]
    const build = await xcodebuild('build-for-testing', destination, process.env)
    if (build.status !== 0) throw new Error('build-for-testing failed:\n' + build.log.split('\n').filter((l) => /error:|BUILD FAILED/.test(l)).join('\n'))
    say(`app built; running RealApiTests on ${device.name}`)
    // xcodebuild hands TEST_RUNNER_<NAME> to the test runner as <NAME>.
    const env = { ...process.env, TEST_RUNNER_RAVEN_REAL_API: apiUrl, TEST_RUNNER_RAVEN_REAL_API_TOKEN: token }
    if (process.env.RAVEN_SHOTS_DIR) env.TEST_RUNNER_RAVEN_SHOTS_DIR = resolve(process.env.RAVEN_SHOTS_DIR)
    const run = await xcodebuild('test-without-building', [...destination, '-only-testing:ravenNotesUITests/RealApiTests'], env)
    const shown = run.log.split('\n').filter((l) => /Test Case .* (passed|failed|skipped)|error:|Executed \d+ tests?,|\*\* TEST/.test(l))
    console.log(shown.join('\n'))
    const executed = [...run.log.matchAll(/Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?/g)].map((m) => ({ ran: Number(m[1]), skipped: Number(m[2] ?? 0), failed: Number(m[3]) }))
    const total = executed.at(-1)
    if (run.status !== 0 || !total || total.ran < 1 || total.skipped > 0 || total.failed > 0) throw new Error(`RealApiTests did not pass (exit ${run.status}, ${JSON.stringify(total ?? null)}); a skip is not a pass`)

    const lines = existsSync(apiLog) ? readFileSync(apiLog, 'utf8').split('\n') : []
    const served = (path) => lines.filter((l) => l.includes(path)).length
    say(`server log: ${served('/api/sync/push')} pushes, ${served('/api/sync/pull')} pulls, ${served('/blob')} blob uploads, ${served('/content')} file downloads, ${lines.filter((l) => / - 401 /.test(l)).length} rejected (401)`)
    say(`PASS: ${total.ran} round trip on the real app, all on ${apiUrl}`)
  } finally {
    if (!booted) execFileSync('xcrun', ['simctl', 'shutdown', device.udid])
  }
}

try {
  await main()
} catch (error) {
  console.error(`test:ravennotes:sync · FAIL: ${error instanceof Error ? error.message : error}`)
  if (existsSync(apiLog)) console.error(`--- last lines of the API log ---\n${readFileSync(apiLog, 'utf8').split('\n').slice(-25).join('\n')}`)
  process.exitCode = 1
} finally {
  teardown()
}
process.exit(process.exitCode ?? 0)
