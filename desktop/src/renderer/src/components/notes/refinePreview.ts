// WAB-248: the refined note as it streams in, drawn by the same strata-editor
// reading view the note itself uses, so what you review is what you keep.
// Plain TS: v1's RefineOverlay.tsx and the shared RefineOverlay.svelte mount it.
import { createEditor, createThemeStyles, mathExtension, tableExtension } from 'strata-editor'
import { EditorView } from '@codemirror/view'
import { REFINE_MIN_COVERAGE, type RefineReport } from '@notes-engine/refine'

/** Shown after the last streamed token while the model is still writing. */
export const STREAM_CARET = '▍'

export type RefinePreview = { set: (markdown: string, streaming: boolean) => void; destroy: () => void }

export function mountRefinePreview(parent: HTMLElement): RefinePreview {
  const view = createEditor(parent, { doc: '', mode: 'read', extensions: [mathExtension(), tableExtension(), EditorView.editable.of(false)] })
  return {
    set(markdown, streaming) {
      const doc = streaming ? markdown + STREAM_CARET : markdown
      if (doc === view.state.doc.toString()) return
      // Follow the stream unless the reader scrolled up to look at something.
      const scroller = view.scrollDOM
      const following = scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 48
      view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: doc } })
      if (following) requestAnimationFrame(() => { scroller.scrollTop = scroller.scrollHeight })
    },
    destroy: () => view.destroy(),
  }
}

/** The note editor's colours (EditorSurface.tsx) as CSS variables for the preview's wrapper. */
export function refineThemeVars(theme: 'dark' | 'light'): Record<string, string> {
  return createThemeStyles({
    mode: theme,
    colors: { background: theme === 'light' ? '#fff' : '#1e1e1e', foreground: theme === 'light' ? '#222' : '#dadada', lineHighlight: 'transparent', selection: '#6c4db755' },
    callouts: { info: { background: '#1b2638', border: 'transparent', header: '#448aff' } },
    syntax: { code: theme === 'light' ? '#444' : '#ccc', highlightBackground: '#a1842055', link: '#a88bfa', listMarker: '#999', heading: theme === 'light' ? '#222' : '#dadada', codeBackground: theme === 'light' ? '#f2f2f2' : '#262626' },
  }) as Record<string, string>
}

/** One line for the review bar: what changed and whether anything went missing. */
export function refineSummary(report: RefineReport): string {
  const kept = Math.round(report.coverage * 100)
  if (report.missing.length) return `${report.missing.length} item${report.missing.length === 1 ? '' : 's'} may be missing: ${report.missing.slice(0, 3).join(', ')}${report.missing.length > 3 ? '…' : ''}`
  return report.coverage >= REFINE_MIN_COVERAGE ? 'Organized · spelling fixed · links and numbers kept' : `Only ${kept}% of the original wording is left — check nothing important was lost`
}
