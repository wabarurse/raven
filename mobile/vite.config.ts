import { defineConfig, loadEnv } from 'vite'
import { svelte } from '@sveltejs/vite-plugin-svelte'
import tailwindcss from '@tailwindcss/vite'
import { realpathSync } from 'fs'
import { resolve } from 'path'
// The screens and data layer are shared/ui (the same components the desktop
// app renders); its resolution rules pin every package it imports to THIS app's
// node_modules. See shared/ui/vite.ts.
import { DEDUPE, uiAliases, uiServeRoots } from '../shared/ui/vite.ts'

/** The mobile app talks to production unless a build says otherwise (as the Expo app did). */
export const PROD_API_URL = 'https://twozero-api.wq0x2e82a.com'

export const aliases = [
  { find: /^@mobile\//, replacement: resolve(import.meta.dirname, 'src') + '/' },
  ...uiAliases(import.meta.dirname),
]

export default defineConfig(({ mode }) => {
  const env = { ...loadEnv(mode, import.meta.dirname, 'VITE_'), ...process.env }
  return {
    plugins: [tailwindcss(), svelte()],
    // Capacitor serves dist/ from capacitor://localhost/; keep paths relative
    // so the e2e harness can serve the same build from any origin.
    base: './',
    clearScreen: false,
    resolve: { alias: aliases, dedupe: DEDUPE },
    define: {
      'import.meta.env.VITE_API_URL': JSON.stringify(env.VITE_API_URL || PROD_API_URL),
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
