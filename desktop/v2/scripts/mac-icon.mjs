#!/usr/bin/env node
// Same macOS icon as v1: compile v1's Icon Composer file (desktop/build/icon.icon)
// into Assets.car for the bundle (tauri.conf.json → bundle.macOS.files, and
// CFBundleIconName in src-tauri/Info.plist). Runs as Tauri's beforeBundleCommand.
// Like v1's electron-builder setup it needs Xcode 26+ (actool); off macOS it's a no-op.
import { execFileSync } from 'node:child_process'
import { mkdirSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

if (process.platform !== 'darwin') process.exit(0)
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const source = resolve(root, '../build/icon.icon')
const out = join(root, 'src-tauri/gen/mac-icon')
mkdirSync(out, { recursive: true })
try {
  execFileSync('xcrun', ['actool', source, '--compile', out, '--output-partial-info-plist', join(out, 'partial.plist'),
    '--app-icon', 'icon', '--include-all-app-icons', '--enable-on-demand-resources', 'NO', '--development-region', 'en',
    '--target-device', 'mac', '--minimum-deployment-target', '11.0', '--platform', 'macosx', '--errors', '--warnings'], { stdio: 'inherit' })
} catch {
  console.error('mac-icon: actool could not compile desktop/build/icon.icon (needs Xcode 26+, as v1 does).')
  process.exit(1)
}
