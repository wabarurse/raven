#!/usr/bin/env node
// Simulator build + native self-test for the Capacitor app — the mobile
// counterpart of desktop v2's `--self-test` run of the real binary.
//
//   node scripts/ios.mjs build       xcodebuild for the iOS Simulator (unsigned debug)
//   node scripts/ios.mjs self-test   build, install on a simulator, launch with
//                                    --raven-self-test, wait for Documents/self-test.json
//   node scripts/ios.mjs ui-test     the XCUITest gesture matrix (ios/App/ravenUITests:
//                                    real pans / pinches on the PencilKit canvas)
//   node scripts/ios.mjs test        self-test, then ui-test (what `npm run test:ios` runs)
//
// `npm run build:ios` / `npm run test:ios` build the web app and `cap sync ios` first.
// RAVEN_SIMULATOR picks the device (name or UDID; default: the first available iPhone).
// RAVEN_IOS_VIDEO=<file.mp4> records the simulator screen through the UI tests.
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, rmSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const derived = join(root, 'ios', 'DerivedData')
// Target, shared scheme and product are `raven`; the project/dir names around them
// (`ios/App/App.xcodeproj`, `ios/App/App/`) are fixed by @capacitor/cli.
const scheme = 'raven'
const app = join(derived, 'Build', 'Products', 'Debug-iphonesimulator', `${scheme}.app`)
const bundleId = 'com.wabarurse.twozero2'
const sh = (cmd, args, opts = {}) => execFileSync(cmd, args, { encoding: 'utf8', ...opts })

function build() {
  const result = spawnSync('xcodebuild', [
    '-project', join(root, 'ios', 'App', 'App.xcodeproj'), '-scheme', scheme, '-configuration', 'Debug',
    '-sdk', 'iphonesimulator', '-destination', 'generic/platform=iOS Simulator', '-derivedDataPath', derived,
    'CODE_SIGNING_ALLOWED=NO', 'build',
  ], { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8', maxBuffer: 256 * 1024 * 1024 })
  const log = result.stdout + result.stderr
  if (result.status !== 0) {
    console.error(log.split('\n').filter((l) => /error:|warning: .*deprecated|BUILD FAILED/.test(l)).slice(0, 80).join('\n') || log.slice(-6000))
    process.exit(result.status ?? 1)
  }
  // The app icon is desktop/src-tauri/icons/icon.icon (shared with the desktop app), compiled into the asset catalog.
  const info = JSON.parse(sh('plutil', ['-convert', 'json', '-o', '-', join(app, 'Info.plist')]))
  const icon = info.CFBundleIcons?.CFBundlePrimaryIcon?.CFBundleIconName
  if (icon !== 'icon' || !existsSync(join(app, 'Assets.car'))) { console.error('App icon missing from the build: ' + JSON.stringify(info.CFBundleIcons)); process.exit(1) }
  console.log(`BUILD SUCCEEDED: ${app} (icon: ${icon})`)
}

function simulator() {
  const wanted = process.env.RAVEN_SIMULATOR
  const devices = Object.values(JSON.parse(sh('xcrun', ['simctl', 'list', 'devices', 'available', '-j'])).devices).flat()
  const device = wanted ? devices.find((d) => d.udid === wanted || d.name === wanted) : devices.find((d) => /iPhone/.test(d.name))
  if (!device) { console.error('No simulator found' + (wanted ? ' for ' + wanted : '')); process.exit(1) }
  return device
}

async function selfTest() {
  build()
  const device = simulator()
  const booted = device.state === 'Booted'
  if (!booted) sh('xcrun', ['simctl', 'boot', device.udid])
  try {
    sh('xcrun', ['simctl', 'install', device.udid, app])
    const container = sh('xcrun', ['simctl', 'get_app_container', device.udid, bundleId, 'data']).trim()
    const report = join(container, 'Documents', 'self-test.json')
    rmSync(report, { force: true })
    sh('xcrun', ['simctl', 'launch', '--terminate-running-process', device.udid, bundleId, '--raven-self-test'])
    // RAVEN_IOS_SCREENSHOTS=<dir>: grab the simulator screen twice a second while the
    // self-test runs (to eyeball e.g. the formatting bar sitting on the keyboard).
    const shots = process.env.RAVEN_IOS_SCREENSHOTS
    if (shots) mkdirSync(shots, { recursive: true })
    const deadline = Date.now() + 120_000
    for (let i = 0; !existsSync(report) && Date.now() < deadline; i++) {
      if (shots) spawnSync('xcrun', ['simctl', 'io', device.udid, 'screenshot', join(shots, `${String(i).padStart(4, '0')}.png`)], { stdio: 'ignore' })
      await new Promise((r) => setTimeout(r, shots ? 500 : 1000))
    }
    if (!existsSync(report)) { console.error('self-test timed out (no Documents/self-test.json)'); process.exit(1) }
    const result = JSON.parse(readFileSync(report, 'utf8'))
    for (const c of result.checks) console.log(`${c.ok ? '✓' : c.optional ? '○' : '✗'} ${c.name}${c.detail ? ' — ' + c.detail : ''}`)
    console.log(result.ok ? `SELF-TEST PASSED on ${device.name}` : `SELF-TEST FAILED on ${device.name}`)
    sh('xcrun', ['simctl', 'terminate', device.udid, bundleId])
    if (!result.ok) process.exit(1)
  } finally {
    if (!booted) sh('xcrun', ['simctl', 'shutdown', device.udid])
  }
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

/// The XCUITest target: `build-for-testing`, then `test-without-building` on
/// the simulator. The matrix (GestureMatrixTests) synthesizes real multi-finger
/// touches, so it is the regression gate for every change to the shared canvas.
async function uiTest() {
  const device = simulator()
  const booted = device.state === 'Booted'
  if (!booted) sh('xcrun', ['simctl', 'boot', device.udid])
  try {
    const base = ['-project', join(root, 'ios', 'App', 'App.xcodeproj'), '-scheme', scheme, '-configuration', 'Debug', '-derivedDataPath', derived,
      '-destination', `platform=iOS Simulator,id=${device.udid}`, 'CODE_SIGNING_ALLOWED=NO']
    const xcodebuild = (action, extra, filter) => {
      const result = spawnSync('xcodebuild', [...base, ...extra, action], { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8', maxBuffer: 512 * 1024 * 1024 })
      const log = result.stdout + result.stderr
      const lines = log.split('\n').filter((l) => filter.test(l))
      if (lines.length) console.log(lines.join('\n'))
      if (result.status !== 0) { if (!lines.length) console.error(log.slice(-6000)); process.exit(result.status ?? 1) }
    }
    xcodebuild('build-for-testing', [], /error:|BUILD FAILED|\*\* /)
    await recording(device, async () => xcodebuild('test-without-building', ['-only-testing:ravenUITests'], /Test Case .* (passed|failed)|error:|GESTURE_MATRIX|Executed \d+ tests|\*\* TEST/))
    console.log(`UI TESTS PASSED on ${device.name} (ravenUITests)`)
  } finally {
    if (!booted) sh('xcrun', ['simctl', 'shutdown', device.udid])
  }
}

const command = process.argv[2]
if (command === 'build') build()
else if (command === 'self-test') await selfTest()
else if (command === 'ui-test') await uiTest()
else if (command === 'test') { await selfTest(); await uiTest() }
else { console.error('usage: node scripts/ios.mjs build|self-test|ui-test|test'); process.exit(2) }
