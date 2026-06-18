# Plan: Swap Milkdown → Silkdown

**Date:** 2026-06-17  
**Scope:** `desktop/` — NoteEditor only

## Steps

1. Install Silkdown + CodeMirror peer deps
   1. `npm install @silkdown/react @silkdown/core @codemirror/state @codemirror/view` in `desktop/`

2. Rewrite `NoteEditor.tsx`
   1. Remove all `@milkdown/*` imports
   2. Import `SilkdownEditor` from `@silkdown/react` and `@silkdown/core/theme.css`
   3. Replace Milkdown Crepe setup with controlled `<SilkdownEditor value={} onChange={} />`
   4. Keep existing debounce (600ms), flushSave on unmount, and key={noteId} remount strategy

3. Uninstall Milkdown packages
   1. `npm uninstall @milkdown/crepe @milkdown/kit @milkdown/react`

4. Verify dev server compiles cleanly
