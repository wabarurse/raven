// Resolution rules every app that renders shared/ui shares (desktop/v2 and
// mobile). The UI reuses, never forks, the framework-free code: the shared
// engines under shared/ and the plain-TypeScript CodeMirror/attachment modules
// of the v1 renderer (desktop/src/renderer/src, alias `@v1`). Every external
// package those files import is pinned to the APP's node_modules — otherwise a
// file outside the app would resolve its own copy of @codemirror/state and
// extensions from two copies silently stop recognising each other. Keep the
// app tsconfig `paths` in sync (see uiTsPaths in each app's tsconfig.json).
import { resolve } from 'path'

const here = import.meta.dirname
const repo = resolve(here, '../..')

/** Packages the shared UI and the modules it reuses import; each app pins them to its own copy. */
export const PINNED_PACKAGES = [
  'strata-editor', 'pdfjs-dist', 'force-graph', '@lucide/svelte',
  '@codemirror/autocomplete', '@codemirror/commands', '@codemirror/lang-markdown', '@codemirror/language',
  '@codemirror/language-data', '@codemirror/search', '@codemirror/state', '@codemirror/view',
  '@lezer/common', '@lezer/highlight', '@lezer/lr', '@lezer/markdown',
]

/** `svelte` has deep subpath exports (svelte/internal/client …): dedupe it rather than alias it. */
export const DEDUPE = ['svelte']

export function uiAliases(appRoot: string): { find: string | RegExp; replacement: string }[] {
  const nm = (p: string) => resolve(appRoot, 'node_modules', p)
  return [
    // The bare barrel resolves to the framework-free re-export (no React hooks).
    { find: /^@notes-engine$/, replacement: resolve(here, 'src/lib/notesEngine.ts') },
    ...Object.entries({
      '@ui': resolve(here, 'src'),
      '@v1': resolve(repo, 'desktop/src/renderer/src'),
      '@notes-engine': resolve(repo, 'shared/notesEngine/src'),
      '@graph': resolve(repo, 'shared/graph/src'),
      // strata-editor bundles an (unused here) React wrapper beside createEditor;
      // point its React imports at an inert stub instead of shipping React.
      'react/jsx-runtime': resolve(here, 'src/lib/stubs/react.ts'),
      react: resolve(here, 'src/lib/stubs/react.ts'),
      // v1's exportNotePdf reports through sonner; route it to the shared toaster.
      sonner: resolve(here, 'src/lib/toast.svelte.ts'),
      ...Object.fromEntries(PINNED_PACKAGES.map((name) => [name, nm(name)])),
    }).map(([find, replacement]) => ({ find, replacement })),
  ]
}

/** Directories outside the app that its dev server must be allowed to serve. */
export const uiServeRoots = [repo]
