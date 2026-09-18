import { defineConfig } from 'vite'
import { svelte } from '@sveltejs/vite-plugin-svelte'
import tailwindcss from '@tailwindcss/vite'
import { existsSync, realpathSync } from 'fs'
import { execSync } from 'child_process'
import { resolve } from 'path'

// v2 reuses, never forks, the framework-free code: the shared engines under
// ../../shared and the plain-TypeScript CodeMirror/attachment modules of the
// v1 renderer (../src/renderer/src, alias `@v1`). Every external package those
// files import is pinned to THIS app's node_modules — otherwise a file outside
// desktop/v2 would resolve its own copy of @codemirror/state and extensions
// from two copies silently stop recognising each other.
const nm = (p: string) => resolve(import.meta.dirname, 'node_modules', p)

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
  // The bare barrel resolves to the framework-free re-export (no React hooks).
  { find: /^@notes-engine$/, replacement: resolve(import.meta.dirname, 'src/lib/notesEngine.ts') },
  ...Object.entries({
  '@v1': resolve(import.meta.dirname, '../src/renderer/src'),
  '@notes-engine': resolve(import.meta.dirname, '../../shared/notesEngine/src'),
  '@graph': resolve(import.meta.dirname, '../../shared/graph/src'),
  // strata-editor bundles an (unused here) React wrapper beside createEditor;
  // point its React imports at an inert stub instead of shipping React.
  'react/jsx-runtime': resolve(import.meta.dirname, 'src/lib/stubs/react.ts'),
  react: resolve(import.meta.dirname, 'src/lib/stubs/react.ts'),
  // v1's exportNotePdf reports through sonner; route it to v2's toaster.
  sonner: resolve(import.meta.dirname, 'src/lib/toast.svelte.ts'),
  'strata-editor': nm('strata-editor'),
  'pdfjs-dist': nm('pdfjs-dist'),
  '@codemirror/autocomplete': nm('@codemirror/autocomplete'),
  '@codemirror/commands': nm('@codemirror/commands'),
  '@codemirror/lang-markdown': nm('@codemirror/lang-markdown'),
  '@codemirror/language': nm('@codemirror/language'),
  '@codemirror/language-data': nm('@codemirror/language-data'),
  '@codemirror/search': nm('@codemirror/search'),
  '@codemirror/state': nm('@codemirror/state'),
  '@codemirror/view': nm('@codemirror/view'),
  '@lezer/common': nm('@lezer/common'),
  '@lezer/highlight': nm('@lezer/highlight'),
  '@lezer/lr': nm('@lezer/lr'),
  '@lezer/markdown': nm('@lezer/markdown'),
  }).map(([find, replacement]) => ({ find, replacement })),
]

export default defineConfig({
  plugins: [tailwindcss(), svelte()],
  // Tauri serves the built files from its own scheme; keep paths relative.
  base: './',
  clearScreen: false,
  resolve: { alias: aliases },
  server: {
    port: 5174,
    strictPort: true,
    // Shared + v1 sources live outside this package; a worktree's
    // node_modules may be a symlink into the main checkout.
    fs: { allow: [resolve(import.meta.dirname, '../..'), realpathSync(resolve(import.meta.dirname, 'node_modules'))] },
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
