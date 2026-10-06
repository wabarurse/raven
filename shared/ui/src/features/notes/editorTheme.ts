import { createThemeStyles } from 'strata-editor'

// v1's editor colours (EditorSurface.tsx), as a style attribute.
export function editorThemeStyle(): string {
  const vars = createThemeStyles({
    mode: 'dark',
    colors: { background: '#1e1e1e', foreground: '#dadada', lineHighlight: 'transparent', selection: '#6c4db755' },
    callouts: { info: { background: '#1b2638', border: 'transparent', header: '#448aff' } },
    syntax: { code: '#ccc', highlightBackground: '#a1842055', link: '#a88bfa', listMarker: '#999', heading: '#dadada', codeBackground: '#262626' },
  })
  return Object.entries(vars).map(([k, v]) => `${k}:${v}`).join(';')
}
