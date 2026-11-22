#!/usr/bin/env node
// Builds the native notes app (mobile/notes, "raven native") for the iOS Simulator and runs its
// XCTest bundles there: `npm run test:ravennotes` from the repo root.
//
//   node mobile/notes/scripts/test.mjs            unit + UI tests
//   node mobile/notes/scripts/test.mjs unit       store / sync / engine tests only (fast)
//   node mobile/notes/scripts/test.mjs ui         the simulator UI tests only
//   node mobile/notes/scripts/test.mjs build      just build the app
//
// RAVEN_SIMULATOR picks the device (name or UDID; default: the first available iPhone).
// No server is contacted: the unit tests talk to scripted in-process transports and read the
// golden files generated from shared/ (mobile/notes/golden, tui/golden), and the UI tests pin
// RAVEN_TEST_API_URL to loopback. RAVEN_TEST_VERBOSE=1 prints every passing test case too.
// RAVEN_IOS_VIDEO=<file.mp4> records the simulator screen through the UI tests.
import { execFileSync, spawn } from 'node:child_process'
import { existsSync, mkdirSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const derived = process.env.RAVEN_NOTES_DERIVED_DATA ?? join(root, 'DerivedData')
const project = join(root, 'ravenNotes.xcodeproj')
const app = join(derived, 'Build', 'Products', 'Debug-iphonesimulator', 'ravenNotes.app')
const BUNDLE = { name: 'raven native', id: 'com.twozero.raven.native' }
const sh = (cmd, args, opts = {}) => execFileSync(cmd, args, { encoding: 'utf8', ...opts })

function simulator() {
  const wanted = process.env.RAVEN_SIMULATOR
  const devices = Object.values(JSON.parse(sh('xcrun', ['simctl', 'list', 'devices', 'available', '-j'])).devices).flat()
  const device = wanted ? devices.find((d) => d.udid === wanted || d.name === wanted) : devices.find((d) => /iPhone/.test(d.name))
  if (!device) { console.error('No simulator found' + (wanted ? ' for ' + wanted : '')); process.exit(1) }
  return device
}

async function xcodebuild(action, extra, filter) {
  const args = ['-project', project, '-scheme', 'ravenNotes', '-derivedDataPath', derived, ...extra, action]
  const result = await new Promise((done) => {
    const child = spawn('xcodebuild', args, { stdio: ['ignore', 'pipe', 'pipe'] })
    let stdout = '', stderr = ''
    child.stdout.on('data', (chunk) => (stdout += chunk))
    child.stderr.on('data', (chunk) => (stderr += chunk))
    child.on('exit', (status) => done({ status, stdout, stderr }))
  })
  const log = result.stdout + result.stderr
  const lines = log.split('\n').filter((l) => filter.test(l))
  if (lines.length) console.log(lines.join('\n'))
  if (result.status !== 0) {
    if (!lines.length) console.error(log.slice(-6000))
    process.exit(result.status ?? 1)
  }
  return log
}

async function build(device) {
  // Simulator builds sign with "Sign to Run Locally" (no certificate or profile needed). Keep
  // signing on: without the application-identifier entitlement the Keychain refuses every write
  // (-34018) and the api-token tests cannot pass.
  await xcodebuild('build-for-testing', ['-destination', `platform=iOS Simulator,id=${device.udid}`], /error:|BUILD FAILED|\*\* /)
  // The app icon is desktop/src-tauri/icons/icon.icon (shared with the other apps), compiled into the asset catalog.
  const info = JSON.parse(sh('plutil', ['-convert', 'json', '-o', '-', join(app, 'Info.plist')]))
  const icon = info.CFBundleIcons?.CFBundlePrimaryIcon?.CFBundleIconName
  if (icon !== 'icon' || !existsSync(join(app, 'Assets.car'))) { console.error('App icon missing from the build: ' + JSON.stringify(info.CFBundleIcons)); process.exit(1) }
  if (info.CFBundleDisplayName !== BUNDLE.name || info.CFBundleIdentifier !== BUNDLE.id) { console.error('Unexpected bundle: ' + info.CFBundleDisplayName + ' / ' + info.CFBundleIdentifier); process.exit(1) }
  console.log(`BUILD SUCCEEDED: ${app} (${info.CFBundleIdentifier}, icon: ${icon})`)
}

/// The loopback stand-in for the Go API (scripts/fake-api.mjs) on an ephemeral port, for the UI
/// tests: they seed it, point the app at it and read back what the app pushed. xcodebuild hands
/// `TEST_RUNNER_<NAME>` variables to the test runner as `<NAME>`.
async function fakeApi() {
  const child = spawn(process.execPath, [join(root, 'scripts', 'fake-api.mjs'), '0'], { stdio: ['ignore', 'pipe', 'inherit'] })
  process.once('exit', () => child.kill('SIGTERM'))
  const url = await new Promise((resolveUrl, reject) => {
    let out = ''
    child.stdout.on('data', (chunk) => {
      out += chunk
      const match = /FAKE_API (http:\/\/127\.0\.0\.1:\d+)/.exec(out)
      if (match) resolveUrl(match[1])
    })
    child.on('exit', (code) => reject(new Error('fake api exited early (' + code + ')')))
  })
  process.env.TEST_RUNNER_RAVEN_FAKE_API = url
  process.env.TEST_RUNNER_RAVEN_SEED = join(root, 'scripts', 'demo-seed.json')
  // RAVEN_SHOTS_DIR=<dir>: the UI tests also write screenshots of each screen there.
  if (process.env.RAVEN_SHOTS_DIR) process.env.TEST_RUNNER_RAVEN_SHOTS_DIR = resolve(process.env.RAVEN_SHOTS_DIR)
  console.log(`fake api: ${url} (loopback, in memory)`)
}

async function test(device, targets) {
  // RealApiTests needs the real Go API (scripts/sync-roundtrip.mjs runs it); here it would only skip.
  const only = [...targets.flatMap((t) => ['-only-testing:' + t]), '-skip-testing:ravenNotesUITests/RealApiTests']
  const shown = process.env.RAVEN_TEST_VERBOSE ? /Test Case .* (passed|failed)|error:|Executed \d+ tests?,|\*\* TEST|^EDITOR PERF/ : /Test Case .* failed|error:|Executed \d+ tests?,|\*\* TEST/
  const log = await xcodebuild('test-without-building', ['-destination', `platform=iOS Simulator,id=${device.udid}`, ...only], shown)
  // A bundle that ran nothing is not a pass.
  const ran = [...log.matchAll(/Executed (\d+) tests?, with (\d+) failures?/g)].map((m) => Number(m[1]))
  if (!ran.length || Math.max(...ran) === 0) { console.error('No tests ran.'); process.exit(1) }
}

/// `xcrun simctl io recordVideo` for the duration of `run` (RAVEN_IOS_VIDEO).
async function recording(device, run) {
  const file = process.env.RAVEN_IOS_VIDEO
  if (!file) return run()
  mkdirSync(dirname(resolve(file)), { recursive: true })
  const recorder = spawn('xcrun', ['simctl', 'io', device.udid, 'recordVideo', '--codec', 'h264', '--force', file], { stdio: ['ignore', 'ignore', 'inherit'] })
  let exited = false
  const exit = new Promise((r) => recorder.on('exit', () => { exited = true; r() }))
  // SIGINT lets simctl finalise the file; also on the way out through `process.exit` (a failed step).
  const stop = () => { if (!exited) recorder.kill('SIGINT') }
  process.once('exit', stop)
  await new Promise((r) => setTimeout(r, 1500))
  if (exited) { console.error('video recording did not start (is another recording running on this simulator?)'); process.exit(1) }
  try { return await run() } finally {
    stop()
    await exit
    console.log(`video: ${file}`)
  }
}

const command = process.argv[2] ?? 'all'
const device = simulator()
const booted = device.state === 'Booted'
if (!booted) sh('xcrun', ['simctl', 'boot', device.udid])
try {
  await build(device)
  if (command === 'build') process.exit(0)
  // `ui <Class>[/<test>]` runs one UI test class or case.
  const only = process.argv[3]
  const targets = command === 'unit' ? ['ravenNotesTests'] : command === 'ui' ? [only ? 'ravenNotesUITests/' + only : 'ravenNotesUITests'] : ['ravenNotesTests', 'ravenNotesUITests']
  if (command !== 'unit') await fakeApi()
  await recording(device, () => test(device, targets))
  console.log(`RAVEN NOTES TESTS PASSED on ${device.name} (${targets.join(', ')})`)
} finally {
  if (!booted) sh('xcrun', ['simctl', 'shutdown', device.udid])
}
// The fake API child would keep this process alive: leave explicitly (the exit hook stops it).
process.exit(0)
