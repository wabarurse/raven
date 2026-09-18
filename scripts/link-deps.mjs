#!/usr/bin/env node
// Worktree dependency links — the `make link-deps` step from CLAUDE.md
// "Checkout rules", as a script so the root npm scripts can run it
// themselves (`pretypecheck` / `pretest` / `pretest:e2e` / `prebuild`).
//
// A git worktree has no node_modules. Instead of reinstalling, symlink the
// main checkout's `desktop/`, `desktop/v2/`, `shared/graph/` and `mobile/` node_modules
// (same lockfile + host, better-sqlite3 already rebuilt for Electron there),
// plus a root `node_modules` -> `desktop/node_modules` so specs under
// `tests/` resolve `@playwright/test`. Idempotent; skips dirs that already
// have their own. MAIN=/path overrides the main-worktree detection.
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

// Link `target` -> `source` unless something usable is already at `target`.
// A dangling symlink (stale worktree, moved main checkout) is replaced.
function link(target, source, label) {
  if (existsSync(target)) {
    console.log(`skip ${label} (has node_modules)`)
    return
  }
  if (isLink(target)) unlinkSync(target)
  if (!existsSync(source)) {
    console.log(`no ${source} to link`)
    return
  }
  symlinkSync(source, target, process.platform === 'win32' ? 'junction' : 'dir')
  console.log(`linked ${label} -> ${source}`)
}

const main = mainWorktree()
for (const d of ['desktop', 'desktop/v2', 'shared/graph', 'mobile']) {
  link(join(root, d, 'node_modules'), join(main, d, 'node_modules'), d)
}
link(join(root, 'node_modules'), join(root, 'desktop', 'node_modules'), 'root')
