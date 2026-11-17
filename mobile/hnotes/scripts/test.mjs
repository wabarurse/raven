#!/usr/bin/env node
// Builds ravenh (the native handwritten-notes app) for the iOS Simulator and
// runs its XCTest bundles there — `npm run test:ravenh` from the repo root.
//
//   node mobile/hnotes/scripts/test.mjs            unit + UI tests
//   node mobile/hnotes/scripts/test.mjs unit       store / sync / canvas tests only (fast)
//   node mobile/hnotes/scripts/test.mjs ui         the simulator UI tests only (smoke + gesture matrix)
//   node mobile/hnotes/scripts/test.mjs matrix     the gesture regression matrix only (GestureMatrixTests + EraserMatrixTests)
//   node mobile/hnotes/scripts/test.mjs build      just build the app (unsigned)
//
// RAVEN_SIMULATOR picks the device (name or UDID; default: the first available
// iPhone). No server is contacted: the unit tests talk to an in-process
// URLProtocol mock and the UI tests pin RAVEN_TEST_API_URL to a closed port.
// RAVEN_IOS_VIDEO=<file.mp4> records the simulator screen through the UI tests.
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const derived = process.env.RAVENH_DERIVED_DATA ?? join(root, 'DerivedData')
const project = join(root, 'ravenh.xcodeproj')
const app = join(derived, 'Build', 'Products', 'Debug-iphonesimulator', 'ravenh.app')
const sh = (cmd, args, opts = {}) => execFileSync(cmd, args, { encoding: 'utf8', ...opts })

function simulator() {
  const wanted = process.env.RAVEN_SIMULATOR
  const devices = Object.values(JSON.parse(sh('xcrun', ['simctl', 'list', 'devices', 'available', '-j'])).devices).flat()
  const device = wanted ? devices.find((d) => d.udid === wanted || d.name === wanted) : devices.find((d) => /iPhone/.test(d.name))
  if (!device) { console.error('No simulator found' + (wanted ? ' for ' + wanted : '')); process.exit(1) }
  return device
}

function xcodebuild(action, extra, filter) {
  const args = ['-project', project, '-scheme', 'ravenh', '-derivedDataPath', derived, ...extra, action]
  const result = spawnSync('xcodebuild', args, { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8', maxBuffer: 512 * 1024 * 1024 })
  const log = result.stdout + result.stderr
  const lines = log.split('\n').filter((l) => filter.test(l))
  if (lines.length) console.log(lines.join('\n'))
  if (result.status !== 0) {
    if (!lines.length) console.error(log.slice(-6000))
    process.exit(result.status ?? 1)
  }
}

function build(device) {
  // Simulator builds sign with "Sign to Run Locally" (no certificate or profile
  // needed). Keep signing on: without the application-identifier entitlement the
  // Keychain refuses every write (-34018) and the api-token tests cannot pass.
  xcodebuild('build-for-testing', ['-destination', `platform=iOS Simulator,id=${device.udid}`], /error:|BUILD FAILED|\*\* /)
  // The app icon is desktop/src-tauri/icons/icon.icon (shared with the other apps), compiled into the asset catalog.
  const info = JSON.parse(sh('plutil', ['-convert', 'json', '-o', '-', join(app, 'Info.plist')]))
  const icon = info.CFBundleIcons?.CFBundlePrimaryIcon?.CFBundleIconName
  if (icon !== 'icon' || !existsSync(join(app, 'Assets.car'))) { console.error('App icon missing from the build: ' + JSON.stringify(info.CFBundleIcons)); process.exit(1) }
  if (info.CFBundleDisplayName !== 'ravenh' || info.CFBundleIdentifier !== 'com.twozero.ravenh') { console.error('Unexpected bundle: ' + JSON.stringify(info)); process.exit(1) }
  console.log(`BUILD SUCCEEDED: ${app} (${info.CFBundleIdentifier}, icon: ${icon})`)
}

function test(device, targets) {
  const only = targets.flatMap((t) => ['-only-testing:' + t])
  xcodebuild('test-without-building', ['-destination', `platform=iOS Simulator,id=${device.udid}`, ...only], /Test Case .* (passed|failed)|error:|GESTURE_MATRIX|Executed \d+ tests|\*\* TEST/)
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
  build(device)
  if (command === 'build') process.exit(0)
  const targets = command === 'unit' ? ['ravenhTests'] : command === 'ui' ? ['ravenhUITests'] : command === 'matrix' ? ['ravenhUITests/GestureMatrixTests', 'ravenhUITests/EraserMatrixTests'] : ['ravenhTests', 'ravenhUITests']
  await recording(device, async () => test(device, targets))
  console.log(`RAVENH TESTS PASSED on ${device.name} (${targets.join(', ')})`)
} finally {
  if (!booted) sh('xcrun', ['simctl', 'shutdown', device.udid])
}
