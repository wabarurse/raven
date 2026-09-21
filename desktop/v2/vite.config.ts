import { defineConfig } from 'vite'
import { svelte } from '@sveltejs/vite-plugin-svelte'
import tailwindcss from '@tailwindcss/vite'
import { existsSync, realpathSync } from 'fs'
import { execSync } from 'child_process'
import { resolve } from 'path'

// The UI itself lives in shared/ui (reused by the Capacitor mobile app); its
// resolution rules — the @ui/@v1/@notes-engine/@graph aliases, the React stub
// and every package pinned to THIS app's node_modules — come from there.
import { DEDUPE, uiAliases, uiServeRoots } from '../../shared/ui/vite.ts'

// A git worktree has no desktop/.env (see CLAUDE.md); like `make link-deps`,
// fall back to the main checkout's so a worktree run talks to the same server.
function envDir(): string {
  const own = resolve(import.meta.dirname, '..')
  if (existsSync(resolve(own, '.env'))) return own
  try {
    const main = /^worktree (.+)$/m.exec(execSync('git worktree list --porcelain', { cwd: own, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }))?.[1]
    if (main && existsSync(resolve(main, 'desktop', '.env'))) return resolve(main, 'desktop')
  } catch { /* not a git checkout */ }
  return own
}

export const aliases = [
  ...uiAliases(import.meta.dirname),
  // WAB-248: the refine model (v1's lib/refine) — desktop only, so not one of shared/ui's pins.
  { find: '@mlc-ai/web-llm', replacement: resolve(import.meta.dirname, 'node_modules/@mlc-ai/web-llm') },
]

export default defineConfig({
  plugins: [tailwindcss(), svelte()],
  // Tauri serves the built files from its own scheme; keep paths relative.
  base: './',
  clearScreen: false,
  resolve: { alias: aliases, dedupe: DEDUPE },
  server: {
    port: 5174,
    strictPort: true,
    // Shared, shared/ui and v1 sources live outside this package; a worktree's
    // node_modules may be a symlink into the main checkout.
    fs: { allow: [...uiServeRoots, realpathSync(resolve(import.meta.dirname, 'node_modules'))] },
  },
  // Dev server only: pre-bundling rewrites pdf.js's `pdf.worker.mjs?raw`
  // (imported by the reused v1 PDF reader) into a module with no default
  // export, and the app dies at startup. Serve pdf.js as-is instead.
  optimizeDeps: { exclude: ['pdfjs-dist'] },
  // Same env files as v1 (desktop/.env etc.): VITE_API_URL there is the
  // server the app talks to, and a build bakes it in.
  envDir: envDir(),
  envPrefix: ['VITE_', 'TAURI_ENV_'],
  build: { target: 'safari15', outDir: 'dist', emptyOutDir: true, chunkSizeWarningLimit: 6000 },
})
