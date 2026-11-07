#!/usr/bin/env node
// Simulator build + native self-test for the Capacitor app — the mobile
// counterpart of desktop v2's `--self-test` run of the real binary.
//
//   node scripts/ios.mjs build       xcodebuild for the iOS Simulator (unsigned debug)
//   node scripts/ios.mjs self-test   build, install on a simulator, launch with
//                                    --raven-self-test, wait for Documents/self-test.json
//
// `npm run build:ios` / `npm run test:ios` build the web app and `cap sync ios` first.
// RAVEN_SIMULATOR picks the device (name or UDID; default: the first available iPhone).
import { execFileSync, spawnSync } from 'node:child_process'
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

const command = process.argv[2]
if (command === 'build') build()
else if (command === 'self-test') await selfTest()
else { console.error('usage: node scripts/ios.mjs build|self-test'); process.exit(2) }
