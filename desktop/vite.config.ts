import { defineConfig, loadEnv } from 'vite'
import { svelte } from '@sveltejs/vite-plugin-svelte'
import tailwindcss from '@tailwindcss/vite'
import { existsSync, realpathSync } from 'fs'
import { execSync } from 'child_process'
import { resolve } from 'path'

// The UI itself lives in shared/ui (reused by the Capacitor mobile app); its
// resolution rules — the @ui/@notes-engine/@graph aliases, the React stub
// and every package pinned to THIS app's node_modules — come from there.
import { DEDUPE, uiAliases, uiServeRoots } from '../shared/ui/vite.ts'
// …and so does the server a build bakes in (one source for the prod URL).
import { isLoopbackUrl, loopbackBuildWarning, resolveApiUrl } from '../shared/ui/src/lib/apiUrl.ts'

// A git worktree has no desktop/.env (see CLAUDE.md); like `make link-deps`,
// fall back to the main checkout's so a worktree run talks to the same server.
function envDir(): string {
  const own = import.meta.dirname
  if (existsSync(resolve(own, '.env'))) return own
  try {
    const main = /^worktree (.+)$/m.exec(execSync('git worktree list --porcelain', { cwd: own, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }))?.[1]
    if (main && existsSync(resolve(main, 'desktop', '.env'))) return resolve(main, 'desktop')
  } catch { /* not a git checkout */ }
  return own
}

export const aliases = [...uiAliases(import.meta.dirname)]
// shared/ and shared/ui sources live outside this package; a worktree's
// node_modules may be a symlink into the main checkout. (vitest.config.ts
// reuses this for the same reason.)
export const serveFs = { allow: [...uiServeRoots, realpathSync(resolve(import.meta.dirname, 'node_modules'))] }

export default defineConfig(({ command, mode }) => {
  const dir = envDir()
  // The server the app talks to, baked in as import.meta.env.VITE_API_URL:
  // VITE_API_URL from the environment or desktop/.env (optional; see
  // .env.example) → http://localhost:8080 under IS_DEV=true → production.
  // Before this a checkout without .env baked localhost into release builds,
  // and the installed app silently never synced.
  const env = { ...loadEnv(mode, dir, 'VITE_'), ...process.env }
  const apiUrl = resolveApiUrl({ VITE_API_URL: env.VITE_API_URL, IS_DEV: env.IS_DEV })
  // Loud, not fatal: a debug build for the e2e suite may legitimately point at
  // loopback; a release (`tauri build`, or a bare `vite build`) should not.
  if (command === 'build' && process.env.TAURI_ENV_DEBUG !== 'true' && isLoopbackUrl(apiUrl)) console.warn('\n' + loopbackBuildWarning(apiUrl, 'raven desktop') + '\n')
  else if (command === 'build') console.info(`raven desktop: API URL ${apiUrl}`)
  return {
    plugins: [tailwindcss(), svelte()],
    // Tauri serves the built files from its own scheme; keep paths relative.
    base: './',
    clearScreen: false,
    resolve: { alias: aliases, dedupe: DEDUPE },
    define: { 'import.meta.env.VITE_API_URL': JSON.stringify(apiUrl) },
    server: { port: 5174, strictPort: true, fs: serveFs },
    // Dev server only: pre-bundling rewrites pdf.js's `pdf.worker.mjs?raw`
    // (imported by shared/ui's PDF reader) into a module with no default
    // export, and the app dies at startup. Serve pdf.js as-is instead.
    optimizeDeps: { exclude: ['pdfjs-dist'] },
    envDir: dir,
    envPrefix: ['VITE_', 'TAURI_ENV_'],
    build: { target: 'safari15', outDir: 'dist', emptyOutDir: true, chunkSizeWarningLimit: 6000 },
  }
})
