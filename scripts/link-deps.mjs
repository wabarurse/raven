#!/usr/bin/env node
// Worktree dependency links — the `make link-deps` step from CLAUDE.md
// "Checkout rules", as a script so the root npm scripts can run it
// themselves (`pretypecheck` / `pretest` / `pretest:e2e` / `prebuild`).
//
// A git worktree has no node_modules. Instead of reinstalling, symlink the
// main checkout's `desktop/` and `mobile/raven/` node_modules (same lockfile +
// host), plus a root `node_modules` -> `desktop/node_modules` so specs
// under `tests/` resolve `@playwright/test`. Idempotent; skips dirs that
// already have their own. MAIN=/path overrides the main-worktree detection.
import { execSync } from 'node:child_process'
import { existsSync, lstatSync, symlinkSync, unlinkSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')

function mainWorktree() {
  if (process.env.MAIN) return resolve(process.env.MAIN)
  try {
    const out = execSync('git worktree list --porcelain', { cwd: root, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] })
    const m = /^worktree (.+)$/m.exec(out)
    if (m) return m[1].trim()
  } catch {
    // not a git checkout — fall through
  }
  return root
}

function isLink(p) {
  try {
    return lstatSync(p).isSymbolicLink()
  } catch {
    return false
  }
}

// Link `target` -> the first existing `sources` entry unless something usable
// is already at `target`. A dangling symlink (stale worktree, moved main
// checkout) is replaced.
function link(target, sources, label) {
  if (existsSync(target)) {
    console.log(`skip ${label} (has node_modules)`)
    return
  }
  if (isLink(target)) unlinkSync(target)
  const source = sources.find((s) => existsSync(s))
  if (!source) {
    console.log(`no ${sources[0]} to link`)
    return
  }
  symlinkSync(source, target, process.platform === 'win32' ? 'junction' : 'dir')
  console.log(`linked ${label} -> ${source}`)
}

const main = mainWorktree()
link(join(root, 'desktop', 'node_modules'), [join(main, 'desktop', 'node_modules')], 'desktop')
// The Capacitor app moved from mobile/ to mobile/raven/ (2026-11-07). A main
// checkout that still carries its install at the old path works as the
// fallback until `mv mobile/node_modules mobile/raven/node_modules` (or a
// reinstall) there.
link(join(root, 'mobile', 'raven', 'node_modules'), [join(main, 'mobile', 'raven', 'node_modules'), join(main, 'mobile', 'node_modules')], 'mobile/raven')
link(join(root, 'node_modules'), [join(root, 'desktop', 'node_modules')], 'root')
