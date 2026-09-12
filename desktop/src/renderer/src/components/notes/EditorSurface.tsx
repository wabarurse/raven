import { useEffect, useMemo, useRef, useState } from 'react'
import { createEditor, createThemeStyles, updateMode, updateReadOnly, mathExtension, tableExtension, type EditorMode } from 'strata-editor'
import { Compartment, Prec, type Extension } from '@codemirror/state'
import { EditorView, keymap, ViewPlugin, type ViewUpdate } from '@codemirror/view'
import { codeFolding, foldGutter, foldKeymap } from '@codemirror/language'
import { search, searchKeymap, openSearchPanel } from '@codemirror/search'
import { autocompletion, closeBrackets, closeBracketsKeymap } from '@codemirror/autocomplete'
import { undo, redo, selectAll } from '@codemirror/commands'
import { taskCheckboxExtension, formattingKeymap, noteSelectAllKeymap, codeLanguageBadgeExtension, maybeAutoCloseFence, exitCodeBlock } from '@notes-engine/NotesEngine'
import { taskListKeymap, toggleTaskListItem } from '@notes-engine/taskListShortcut'
import { listIndentKeymap } from '@notes-engine/listIndentExtension'
import { formattingCommands } from '@notes-engine/formattingCommands'
import { buildNoteIndex, resolveTarget, noteExcerpt, type NoteDocument, type NoteIndex } from '@notes-engine/knowledge'
import { wikiLinkSource, type WikiLinkTarget } from '../wikiLinkExtension'
import { noteSelectAll } from '../noteSelectAll'
import { noteEmbedExtension } from './noteEmbeds'
import { referenceDecorations } from './referenceDecorations'
import { markdownLinkExtension } from '@notes-engine/linkExtension'
import { editableTableExtension } from './editableTables'
import './notes.css'

export type EditorPosition = { anchor: number; head: number; scrollTop: number }
export type EditorSurfaceHandle = { view: EditorView; insert: (text: string) => void; command: (name: string) => void; jump: (offset: number) => void }
type Props = {
  noteId: string; content: string; notes: readonly NoteDocument[]; mode: EditorMode
  onChange: (content: string) => void; onModeChange: (mode: EditorMode) => void
  onNavigate: (id: string, offset?: number) => void; onCreate: (title: string) => Promise<NoteDocument>
  extensions?: Extension; onReady?: (handle: EditorSurfaceHandle) => void
  position?: EditorPosition; onPosition?: (position: EditorPosition) => void
  onEntityNavigate?: (type: string, id: string) => void; onQuickSwitch?: () => void
  toolbar?: boolean; theme?: 'dark' | 'light'; onExternal?: (url: string) => void
}

export const editorCommands = {
  ...formattingCommands, task: toggleTaskListItem, undo, redo, find: openSearchPanel,
  selectAll,
}

export function EditorSurface(props: Props) {
  const [error, setError] = useState('')
  const container = useRef<HTMLDivElement>(null)
  const viewRef = useRef<EditorView | undefined>(undefined)
  const current = useRef(props)
  current.current = props
  const index = useRef<NoteIndex>(buildNoteIndex(props.notes))
  index.current = useMemo(() => buildNoteIndex(props.notes.map(n => n.id === props.noteId ? { ...n, content: props.content } : n)), [props.notes, props.noteId, props.content])
  const modeExtras = useRef(new Compartment())
  const extras = useRef(new Compartment())
  const suppressChange = useRef(false)
  const viewModeExtensions = (mode: EditorMode) => [Prec.high(EditorView.editable.of(mode !== 'read')), ...(mode === 'source' ? [] : [markdownLinkExtension({ open: url => current.current.onExternal ? current.current.onExternal(url) : window.open(url, '_blank', 'noopener') }), taskCheckboxExtension(), codeLanguageBadgeExtension(), mode === 'read' ? tableExtension() : editableTableExtension()])]
  useEffect(() => {
    if (!container.current) return
    const targets = (): WikiLinkTarget[] => {
      const data = index.current
      return data.notes.flatMap(note => {
        const unique = data.notes.filter(n => n.title.toLocaleLowerCase() === note.title.toLocaleLowerCase()).length === 1
        const target = unique ? note.title : 'note:' + note.id
        return [
          { type: 'note' as const, id: note.id, label: note.title, target },
          ...(data.metadata.get(note.id)?.headings ?? []).map(h => ({ type: 'note' as const, id: note.id, label: note.title + '#' + h.title, target: target + '#' + h.title })),
          ...(data.metadata.get(note.id)?.blocks ?? []).map(b => ({ type: 'note' as const, id: note.id, label: note.title + '#^' + b.id, target: target + '#^' + b.id })),
          ...(note.id === current.current.noteId ? (data.metadata.get(note.id)?.headings ?? []).map(h => ({ type: 'note' as const, id: note.id, label: '#' + h.title, target: '#' + h.title })) : []),
        ]
      })
    }
    const open = async (target: string) => {
      try {
      const entity = /^(hnote|todo|event|habit|file|email):([^#]+)$/.exec(target)
      if (entity) { current.current.onEntityNavigate?.(entity[1], entity[2]); return }
      const resolved = resolveTarget(index.current, current.current.noteId, target)
      if (resolved.note) current.current.onNavigate(resolved.note.id, resolved.destination)
      else if (!resolved.ambiguous && !/^[a-z]+:/.test(target)) {
        const title = target.split('#')[0].trim()
        if (title) { const note = await current.current.onCreate(title); current.current.onNavigate(note.id) }
      }
      } catch { setError('Could not open or create this note. Please retry.') }
    }
    let measurePending = false
    const refreshLabels = (view: EditorView) => {
      if (measurePending) return
      measurePending = true
      view.requestMeasure({ read: () => undefined, write: () => {
        measurePending = false
        view.dom.querySelector<HTMLInputElement>('.cm-search input[name=search]')?.setAttribute('aria-label', 'Find in note')
        for (const node of view.dom.querySelectorAll<HTMLElement>('[data-wikilink-target]')) {
          const raw = node.dataset.wikilinkTarget!
          const resolved = resolveTarget(index.current, current.current.noteId, raw)
          if (!node.dataset.wikilinkAlias && resolved.note) node.textContent = resolved.note.title
          // Strata stores the heading in title rather than its target dataset.
          if (!node.dataset.noteTarget) node.dataset.noteTarget = node.title.startsWith(raw + '#') ? node.title : raw
          node.classList.toggle('note-link-missing', !resolved.note)
          node.title = resolved.note ? noteExcerpt(resolved.note.content, resolved.destination ?? 0) : resolved.ambiguous ? 'Several notes have this name. Use a specific note link.' : 'Create ' + raw
          node.setAttribute('role', 'link')
          node.tabIndex = 0
        }
      } })
    }
    const view = createEditor(container.current, {
      placeholder: 'Start writing…', doc: current.current.content, mode: current.current.mode, readOnly: current.current.mode === 'read',
      onChange: text => { if (!suppressChange.current) current.current.onChange(text) },
      extensions: [
        closeBrackets(), mathExtension(),
        referenceDecorations(() => index.current, () => current.current.noteId),
        modeExtras.current.of(viewModeExtensions(current.current.mode)),
        codeFolding(), foldGutter(),
        search({ top: true }),
        Prec.high(keymap.of([...formattingKeymap, ...taskListKeymap, ...closeBracketsKeymap, ...searchKeymap, ...foldKeymap, ...noteSelectAllKeymap,
          { key: 'Escape', run: exitCodeBlock }, { key: 'Mod-Enter', run: exitCodeBlock },
          { key: 'Mod-o', run: () => { if (!current.current.onQuickSwitch) return false; current.current.onQuickSwitch(); return true } },
          { key: 'Mod-e', run: () => { current.current.onModeChange(current.current.mode === 'read' ? 'live' : 'read'); return true } },
        ])),
        listIndentKeymap(), noteSelectAll,
        autocompletion({ override: [wikiLinkSource({ targets, pick: () => {}, create: async title => {
          const note = await current.current.onCreate(title)
          return { type: 'note', id: note.id, label: note.title, target: note.title }
        } })] }),
        Prec.high(EditorView.domEventHandlers({
          mousedown(event) {
            const element = (event.target as HTMLElement).closest<HTMLElement>('[data-wikilink-target]')
            if (!element || event.button !== 0) return false
            event.preventDefault()
            void open(element.dataset.noteTarget ?? element.dataset.wikilinkTarget!)
            return true
          },
          keydown(event) {
            const element = (event.target as HTMLElement).closest<HTMLElement>('[data-wikilink-target]')
            if (element && event.key === 'Enter') { event.preventDefault(); void open(element.dataset.noteTarget ?? element.dataset.wikilinkTarget!); return true }
            return false
          },
          click(event) {
            const anchor = (event.target as HTMLElement).closest<HTMLAnchorElement>('a[href]')
            if (!anchor) return false
            const href = anchor.getAttribute('href') ?? ''
            if (href.startsWith('#') || /\.md(?:#|$)/i.test(href)) { event.preventDefault(); void open(decodeURIComponent(href).replace(/\.md(?=#|$)/i, '')); return true }
            if (/^https?:\/\//i.test(href) && current.current.onExternal) { event.preventDefault(); current.current.onExternal(href); return true }
            return false
          },
        })),
        noteEmbedExtension(() => index.current, () => current.current.noteId, (id, offset) => current.current.onNavigate(id, offset)),
        ViewPlugin.define(view => { refreshLabels(view); return { update: () => refreshLabels(view) } }),
        EditorView.updateListener.of((update: ViewUpdate) => {
          if (update.docChanged && !update.state.readOnly) queueMicrotask(() => { if (viewRef.current === update.view) maybeAutoCloseFence(update.view) })
          if (update.selectionSet || update.docChanged) {
            const selection = update.state.selection.main
            current.current.onPosition?.({ anchor: selection.anchor, head: selection.head, scrollTop: update.view.scrollDOM.scrollTop })
          }
        }),
        extras.current.of(current.current.extensions ?? []),
      ],
    })
    viewRef.current = view
    const position = current.current.position
    if (position) {
      view.dispatch({ selection: { anchor: Math.min(view.state.doc.length, position.anchor), head: Math.min(view.state.doc.length, position.head) } })
      view.scrollDOM.scrollTop = position.scrollTop
    }
    const handle: EditorSurfaceHandle = {
      view,
      insert(text) { if (!view.state.readOnly) { view.dispatch(view.state.replaceSelection(text)); view.focus() } },
      command(name) { const command = editorCommands[name as keyof typeof editorCommands]; if (command) { command(view); view.focus() } },
      jump(offset) { const at = Math.max(0, Math.min(offset, view.state.doc.length)); view.dispatch({ selection: { anchor: at }, effects: EditorView.scrollIntoView(at, { y: 'start' }) }) },
    }
    current.current.onReady?.(handle)
    const positionChanged = () => {
      const { anchor, head } = view.state.selection.main
      current.current.onPosition?.({ anchor, head, scrollTop: view.scrollDOM.scrollTop })
    }
    view.scrollDOM.addEventListener('scroll', positionChanged)
    return () => { positionChanged(); view.scrollDOM.removeEventListener('scroll', positionChanged); view.destroy(); viewRef.current = undefined }
  }, [])
  useEffect(() => {
    const view = viewRef.current
    if (view && view.state.doc.toString() !== props.content) {
      suppressChange.current = true
      view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: props.content } })
      suppressChange.current = false
    }
  }, [props.content])
  useEffect(() => {
    const view = viewRef.current
    if (!view) return
    updateMode(view, props.mode)
    updateReadOnly(view, props.mode === 'read')
    view.dispatch({ effects: modeExtras.current.reconfigure(viewModeExtensions(props.mode)) })
  }, [props.mode])
  useEffect(() => { viewRef.current?.dispatch({ effects: extras.current.reconfigure(props.extensions ?? []) }) }, [props.extensions])
  useEffect(() => { viewRef.current?.dispatch({}) }, [props.notes])
  const run = (name: keyof typeof editorCommands) => { const view = viewRef.current; if (view) { editorCommands[name](view); view.focus() } }
  return <div className={'notes-surface notes-theme-' + (props.theme ?? 'dark')} style={createThemeStyles({ mode: props.theme ?? 'dark' }) as React.CSSProperties}>
    {error && <p role="alert">{error}</p>}
    {props.toolbar !== false && <div className="notes-formatting" role="toolbar" aria-label="Formatting">
      {([['bold', 'Bold', 'B'], ['italic', 'Italic', 'I'], ['strike', 'Strikethrough', 'S'], ['highlight', 'Highlight', 'H'], ['heading', 'Heading', 'H₂'], ['quote', 'Quote', '❝'], ['code', 'Inline code', '</>'], ['fence', 'Code block', '{ }'], ['bullet', 'Bullet list', '•'], ['ordered', 'Numbered list', '1.'], ['task', 'Checklist', '☑'], ['wiki', 'Internal link', '[[ ]]'], ['link', 'Web link', '↗'], ['callout', 'Callout', '▣'], ['undo', 'Undo', '↶'], ['redo', 'Redo', '↷'], ['find', 'Find in note', '⌕']] as const).map(([name, label, icon]) =>
        <button key={name} title={label} aria-label={label} disabled={props.mode === 'read' && name !== 'find'} onMouseDown={e => e.preventDefault()} onClick={() => run(name)}>{icon}</button>)}
    </div>}
    <div ref={container} className="notes-editor" />
  </div>
}
