#!/usr/bin/env node
// Builds ravenink (the ink-engine host app) for the iOS Simulator and runs its tests —
// `npm run test:ravenink` from the repo root.
//
//   node mobile/ink/scripts/test.mjs            core unit tests, then the app build, then the UI gesture matrix
//   node mobile/ink/scripts/test.mjs core       InkCore unit tests only (`swift test`, on the Mac: no simulator, a few seconds)
//   node mobile/ink/scripts/test.mjs ui         the simulator UI tests only (the gesture matrix)
//   node mobile/ink/scripts/test.mjs build      just build the app for the simulator (unsigned)
//
// RAVEN_SIMULATOR picks the device (name or UDID; default: the first available iPad, else iPhone).
// RAVENINK_FRAME_BUDGET_MS / RAVENINK_WORK_BUDGET_MS override the UI tests' frame budgets (see
// raveninkUITests/GestureMatrixTests.swift; use 12 and 5 on an iPad Pro). No server exists: the
// app has no network code.
// RAVEN_IOS_VIDEO=<file.mp4> records the simulator screen through the UI tests.
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { mkdirSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const derived = process.env.RAVENINK_DERIVED_DATA ?? join(root, 'DerivedData')
const project = join(root, 'ravenink.xcodeproj')
const sh = (cmd, args, opts = {}) => execFileSync(cmd, args, { encoding: 'utf8', ...opts })

function simulator() {
  const wanted = process.env.RAVEN_SIMULATOR
  const devices = Object.values(JSON.parse(sh('xcrun', ['simctl', 'list', 'devices', 'available', '-j'])).devices).flat()
  const device = wanted
    ? devices.find((d) => d.udid === wanted || d.name === wanted)
    : devices.find((d) => /iPad/.test(d.name)) ?? devices.find((d) => /iPhone/.test(d.name))
  if (!device) { console.error('No simulator found' + (wanted ? ' for ' + wanted : '')); process.exit(1) }
  return device
}

function xcodebuild(action, extra, filter) {
  const args = ['-project', project, '-scheme', 'ravenink', '-derivedDataPath', derived, ...extra, action]
  const result = spawnSync('xcodebuild', args, { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8', maxBuffer: 512 * 1024 * 1024 })
  const log = result.stdout + result.stderr
  const lines = log.split('\n').filter((l) => filter.test(l))
  if (lines.length) console.log(lines.join('\n'))
  if (result.status !== 0) {
    if (!lines.length) console.error(log.slice(-6000))
    process.exit(result.status ?? 1)
  }
}

function core() {
  const result = spawnSync('swift', ['test', '--package-path', root], { stdio: 'inherit' })
  if (result.status !== 0) process.exit(result.status ?? 1)
  console.log('INK CORE TESTS PASSED')
}

function build(device) {
  xcodebuild('build-for-testing', ['-destination', `platform=iOS Simulator,id=${device.udid}`], /error:|BUILD FAILED|\*\* /)
  const app = join(derived, 'Build', 'Products', 'Debug-iphonesimulator', 'ravenink.app')
  const info = JSON.parse(sh('plutil', ['-convert', 'json', '-o', '-', join(app, 'Info.plist')]))
  if (info.CFBundleDisplayName !== 'ravenink' || info.CFBundleIdentifier !== 'com.twozero.ravenink') { console.error('Unexpected bundle: ' + JSON.stringify(info)); process.exit(1) }
  console.log(`BUILD SUCCEEDED: ${app} (${info.CFBundleIdentifier})`)
}

function ui(device) {
  xcodebuild('test-without-building', ['-destination', `platform=iOS Simulator,id=${device.udid}`, '-only-testing:raveninkUITests'], /Test Case .* (passed|failed)|error:|Executed \d+ tests|\*\* TEST/)
}

/// `xcrun simctl io recordVideo` for the duration of `run` (RAVEN_IOS_VIDEO).
async function recording(device, run) {
  const file = process.env.RAVEN_IOS_VIDEO
  if (!file) return run()
  mkdirSync(dirname(resolve(file)), { recursive: true })
  const recorder = spawn('xcrun', ['simctl', 'io', device.udid, 'recordVideo', '--codec', 'h264', '--force', file], { stdio: ['ignore', 'ignore', 'inherit'] })
  let exited = false
  const exit = new Promise((r) => recorder.on('exit', () => { exited = true; r() }))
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
if (command === 'core') { core(); process.exit(0) }
if (command === 'all') core()

const device = simulator()
const booted = device.state === 'Booted'
if (!booted) sh('xcrun', ['simctl', 'boot', device.udid])
try {
  build(device)
  if (command === 'build') process.exit(0)
  await recording(device, async () => ui(device))
  console.log(`RAVENINK TESTS PASSED on ${device.name}`)
} finally {
  if (!booted) sh('xcrun', ['simctl', 'shutdown', device.udid])
}
