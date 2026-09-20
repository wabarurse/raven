// strata-editor ships its React wrapper (MarkdownEditor, EditorErrorBoundary)
// in the same module as the framework-free `createEditor` this app uses. Those
// wrappers are defined at import time but never rendered here, so the React
// surface they touch only has to exist, not work. See vite.config.ts.
const unused = (): never => {
  throw new Error('React is not available in the Svelte desktop app')
}
export const forwardRef = <T>(render: T): T => render
export const useRef = unused
export const useEffect = unused
export const useCallback = unused
export const useImperativeHandle = unused
export const useMemo = unused
export const useState = unused
export class Component {}
export const Fragment = Symbol('Fragment')
export const jsx = unused
export const jsxs = unused
export default { forwardRef, Component, Fragment }
