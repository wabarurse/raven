import { createThemeStyles } from 'strata-editor'

// v1's editor colours (EditorSurface.tsx), as a style attribute.
export function editorThemeStyle(theme: 'dark' | 'light'): string {
  const vars = createThemeStyles({
    mode: theme,
    colors: { background: theme === 'light' ? '#fff' : '#1e1e1e', foreground: theme === 'light' ? '#222' : '#dadada', lineHighlight: 'transparent', selection: '#6c4db755' },
    callouts: { info: { background: '#1b2638', border: 'transparent', header: '#448aff' } },
    syntax: { code: theme === 'light' ? '#444' : '#ccc', highlightBackground: '#a1842055', link: '#a88bfa', listMarker: '#999', heading: theme === 'light' ? '#222' : '#dadada', codeBackground: theme === 'light' ? '#f2f2f2' : '#262626' },
  })
  return Object.entries(vars).map(([k, v]) => `${k}:${v}`).join(';')
}
