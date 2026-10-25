import { ViewPlugin, runScopeHandlers } from '@codemirror/view'

// Only the mounted note owns this fallback. Inputs and other editing surfaces
// keep their native selection, while CodeMirror handles its focused shortcuts.
export const noteSelectAll = ViewPlugin.define((view) => {
  const document = view.dom.ownerDocument
  const onKeyDown = (event: KeyboardEvent) => {
    if (event.defaultPrevented || event.isComposing) return
    const target = event.target
    if (target instanceof Element && target.closest(
      'input, textarea, select, [contenteditable]:not([contenteditable="false"]), [role="dialog"], [role="menu"]',
    )) return

    if (runScopeHandlers(view, event, 'note')) {
      event.preventDefault()
      view.focus()
    }
  }
  document.addEventListener('keydown', onKeyDown)
  return { destroy: () => document.removeEventListener('keydown', onKeyDown) }
})
