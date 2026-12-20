package share

import "strings"

// NotePath is the public route of a shared note: <public domain>/<note id>.
// The apps' "copy link" builds the same path onto the public base URL, so the
// two must agree. Old links, /share/note/<id>, redirect here (LegacyNotePath).
func NotePath(id string) string { return "/" + id }

// LegacyNotePath is the route shared notes had before the public door: it
// answers 301 to NotePath, so links already pasted somewhere keep working.
const LegacyNotePath = "/share/note"

// NoteURL is the full link the apps copy to the clipboard.
func NoteURL(base, id string) string { return strings.TrimSuffix(base, "/") + NotePath(id) }

// pageCSS mirrors the desktop reading view: the workspace palette from
// the deleted Svelte UI's src/styles/workspace.css and the editor
// typography from global.css (15px/1.75 in the iA Writer stack, headings at
// 1.7 / 1.35 / 1.1em, and a 700px readable column).
const pageCSS = `
:root {
  --workspace-bg: #1e1e1e;
  --workspace-panel: #262626;
  --workspace-text: #dadada;
  --workspace-muted: #999;
  --workspace-border: #303030;
  --workspace-accent: #a88bfa;
}
* { box-sizing: border-box; }
html, body { margin: 0; padding: 0; }
body {
  background: var(--workspace-bg);
  color: var(--workspace-text);
  font-family: 'iA Writer Quattro', 'iA Writer Duospace', ui-monospace, 'Cascadia Code', 'Fira Code', Menlo, monospace;
  font-size: 15px;
  line-height: 1.75;
  -webkit-font-smoothing: antialiased;
}
.share-navigation {
  height: 36px;
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 0 14px;
  font-size: 12px;
  color: var(--workspace-muted);
  background: var(--workspace-panel);
  border-bottom: 1px solid var(--workspace-border);
}
.share-breadcrumb { flex: 1; min-width: 0; text-align: center; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; color: var(--workspace-text); }
.share-breadcrumb > span { color: var(--workspace-muted); }
.share-badge { flex-shrink: 0; border: 1px solid var(--workspace-border); border-radius: 4px; padding: 1px 7px; }
.share-scroll { padding: 0 32px 64px; }
.share-title { width: calc(100% - 64px); max-width: 700px; margin: 26px auto 8px; font-size: 26px; font-weight: 700; line-height: 1.3; letter-spacing: -.5px; }
main { max-width: 700px; margin: 0 auto; }
h1, h2, h3, h4, h5, h6 { line-height: 1.3; margin: 1.4em 0 .5em; font-weight: 600; }
h1 { font-size: 1.7em; font-weight: 700; }
h2 { font-size: 1.35em; }
h3 { font-size: 1.1em; }
h4, h5, h6 { font-size: 1em; }
p { margin: .6em 0; }
a { color: var(--workspace-accent); text-decoration: none; }
a:hover { text-decoration: underline; }
code { font-size: 90%; background: rgba(255,255,255,.08); padding: 1px 4px; border-radius: 3px; }
pre { background: rgba(255,255,255,.04); border: 1px solid var(--workspace-border); border-radius: 6px; padding: 12px; overflow-x: auto; }
pre code { background: none; padding: 0; }
blockquote { margin: .8em 0; padding: 2px 14px; border-left: 3px solid var(--workspace-border); color: var(--workspace-muted); }
ul, ol { margin: .6em 0; padding-left: 1.5em; }
li { margin: .2em 0; }
li.task { list-style: none; margin-left: -1.2em; }
li.task input { accent-color: #eab308; margin-right: 6px; }
hr { border: none; border-top: 1px solid var(--workspace-border); margin: 1.5em 0; }
img { max-width: 100%; height: auto; border-radius: 4px; }
mark { background: rgba(234,179,8,.35); color: inherit; }
table { border-collapse: collapse; width: 100%; margin: 12px 0; font-size: 14px; }
td, th { border: 1px solid var(--workspace-border); padding: 6px 9px; }
th { background: var(--workspace-panel); }
.callout, .note-embed { border-left: 3px solid var(--workspace-accent); background: rgba(168,139,250,.07); padding: 4px 14px; margin: 12px 0; border-radius: 0 6px 6px 0; }
.footnote { font-size: 13px; color: var(--workspace-muted); }
.note-reference { color: var(--workspace-accent); }
.note-reference.is-unresolved { color: var(--workspace-muted); }
video { max-width: 100%; height: auto; }
.note-attachment { color: var(--workspace-accent); }
.share-status { display: flex; justify-content: flex-end; gap: 16px; align-items: center; min-height: 24px; font-size: 11px; color: var(--workspace-muted); padding: 0 14px; border-top: 1px solid var(--workspace-border); }
.share-empty { max-width: 700px; margin: 0 auto; color: var(--workspace-muted); }
@media (max-width: 720px) {
  .share-scroll { padding: 0 16px 48px; }
  .share-title { width: 100%; }
}
`
