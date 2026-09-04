// jsdom has no layout: CodeMirror's measurement pass calls Range.getClientRects /
// getBoundingClientRect on text ranges and throws without these stubs. Keep it
// to exactly what CM6 touches — layout-dependent behaviour is e2e territory.
const emptyRect = () => ({ x: 0, y: 0, top: 0, left: 0, right: 0, bottom: 0, width: 0, height: 0, toJSON: () => ({}) })
const emptyRects = () => Object.assign([] as DOMRect[], { item: () => null }) as unknown as DOMRectList

if (typeof Range !== 'undefined') {
  if (!Range.prototype.getClientRects) Range.prototype.getClientRects = emptyRects
  if (!Range.prototype.getBoundingClientRect) Range.prototype.getBoundingClientRect = emptyRect as () => DOMRect
}
