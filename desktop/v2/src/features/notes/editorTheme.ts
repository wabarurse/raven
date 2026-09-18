import { createThemeStyles } from 'strata-editor'

// Strata's colors as CSS variables, in the sheet's neutral grays. Links and
// wiki links read as underlined light text, never a hue.
export function editorThemeStyle(theme: 'dark' | 'light'): string {
  const dark = theme === 'dark'
  const vars = createThemeStyles({
    mode: theme,
    colors: { background: dark ? '#141414' : '#fafafa', foreground: dark ? '#d4d4d4' : '#222222', lineHighlight: 'transparent', selection: dark ? '#ffffff26' : '#0000001f', cursor: dark ? '#d4d4d4' : '#222222' },
    callouts: { info: { background: dark ? '#1c1c1c' : '#f0f0f0', border: 'transparent', header: dark ? '#bdbdbd' : '#444444' } },
    elements: { wikilink: dark ? '#ededed' : '#111111', wikilinkHover: dark ? '#ffffff' : '#000000', tag: dark ? '#bdbdbd' : '#444444', tagBackground: dark ? '#262626' : '#e6e6e6' },
    syntax: {
      code: dark ? '#cfcfcf' : '#444444',
      codeBackground: dark ? '#1f1f1f' : '#efefef',
      highlightBackground: dark ? '#ffffff26' : '#0000001a',
      link: dark ? '#ededed' : '#111111',
      listMarker: dark ? '#969696' : '#777777',
      heading: dark ? '#ededed' : '#111111',
    },
  })
  return Object.entries(vars).map(([k, v]) => `${k}:${v}`).join(';')
}
