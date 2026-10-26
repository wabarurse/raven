#!/usr/bin/env node
// Compile the Icon Composer file (src-tauri/icons/icon.icon, shared with the
// iOS app's Xcode project) into Assets.car for the bundle (tauri.conf.json →
// bundle.macOS.files, and CFBundleIconName in src-tauri/Info.plist). Runs as
// Tauri's beforeBundleCommand. Needs Xcode 26+ (actool); off macOS it's a no-op.
import { execFileSync } from 'node:child_process'
import { mkdirSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

if (process.platform !== 'darwin') process.exit(0)
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const source = resolve(root, 'src-tauri/icons/icon.icon')
const out = join(root, 'src-tauri/gen/mac-icon')
mkdirSync(out, { recursive: true })
try {
  execFileSync('xcrun', ['actool', source, '--compile', out, '--output-partial-info-plist', join(out, 'partial.plist'),
    '--app-icon', 'icon', '--include-all-app-icons', '--enable-on-demand-resources', 'NO', '--development-region', 'en',
    '--target-device', 'mac', '--minimum-deployment-target', '11.0', '--platform', 'macosx', '--errors', '--warnings'], { stdio: 'inherit' })
} catch {
  console.error('mac-icon: actool could not compile src-tauri/icons/icon.icon (needs Xcode 26+).')
  process.exit(1)
}
