import { defineConfig, loadEnv } from 'vite'
import { svelte } from '@sveltejs/vite-plugin-svelte'
import tailwindcss from '@tailwindcss/vite'
import { realpathSync } from 'fs'
import { resolve } from 'path'
// The screens and data layer are shared/ui (the same components the desktop
// app renders); its resolution rules pin every package it imports to THIS app's
// node_modules. See shared/ui/vite.ts.
import { DEDUPE, uiAliases, uiServeRoots } from '../../shared/ui/vite.ts'
// The server a build bakes in — the same rule and prod URL as the desktop.
import { isLoopbackUrl, loopbackBuildWarning, resolveApiUrl } from '../../shared/ui/src/lib/apiUrl.ts'

export const aliases = [
  { find: /^@mobile\//, replacement: resolve(import.meta.dirname, 'src') + '/' },
  ...uiAliases(import.meta.dirname),
]

export default defineConfig(({ command, mode }) => {
  const env = { ...loadEnv(mode, import.meta.dirname, 'VITE_'), ...process.env }
  // VITE_API_URL → http://localhost:8080 under VITE_IS_DEV=true → production
  // (as the Expo app did). `make dev-mobile` always passes the LAN address: a
  // phone's localhost is not the Mac.
  const apiUrl = resolveApiUrl({ VITE_API_URL: env.VITE_API_URL, IS_DEV: env.VITE_IS_DEV })
  if (command === 'build' && isLoopbackUrl(apiUrl)) console.warn('\n' + loopbackBuildWarning(apiUrl, 'raven mobile') + '\n')
  else if (command === 'build') console.info(`raven mobile: API URL ${apiUrl}`)
  return {
    plugins: [tailwindcss(), svelte()],
    // Capacitor serves dist/ from capacitor://localhost/; keep paths relative
    // so the e2e harness can serve the same build from any origin.
    base: './',
    clearScreen: false,
    resolve: { alias: aliases, dedupe: DEDUPE },
    define: {
      'import.meta.env.VITE_API_URL': JSON.stringify(apiUrl),
      'import.meta.env.VITE_IS_DEV': JSON.stringify(env.VITE_IS_DEV === 'true' ? 'true' : ''),
    },
    server: {
      port: 5175,
      strictPort: true,
      fs: { allow: [...uiServeRoots, realpathSync(resolve(import.meta.dirname, 'node_modules'))] },
    },
    // pdf.js' `pdf.worker.mjs?raw` breaks under dep pre-bundling (see desktop/vite.config.ts).
    optimizeDeps: { exclude: ['pdfjs-dist'] },
    // WKWebView on iOS 16.4+ (the old app's deployment target).
    build: { target: 'safari16', outDir: 'dist', emptyOutDir: true, chunkSizeWarningLimit: 6000 },
  }
})
