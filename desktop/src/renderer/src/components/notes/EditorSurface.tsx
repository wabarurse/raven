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
import { listHangingIndent } from '@notes-engine/listHangingIndent'
import { alternatingBullets } from '@notes-engine/listBulletStyle'
import { formattingCommands } from '@notes-engine/formattingCommands'
import { buildNoteIndex, resolveTarget, noteExcerpt, type NoteDocument, type NoteIndex } from '@notes-engine/knowledge'
import { wikiLinkSource, type WikiLinkTarget } from '../wikiLinkExtension'
import { noteSelectAll } from '../noteSelectAll'
import { noteEmbedExtension } from './noteEmbeds'
import { referenceDecorations } from './referenceDecorations'
import { markdownLinkExtension } from '@notes-engine/linkExtension'
import { editableTableExtension } from './editableTables'
import { inlineTitle } from './inlineTitle'
import { Bold, Italic, Strikethrough, Highlighter, Heading2, Quote, Code, FileCode, List, ListOrdered, ListTodo, Link2, ExternalLink, SquarePlus, Undo2, Redo2, Search } from 'lucide-react'
import './notes.css'
import type { FileAsset } from '@notes-engine/types'
import { attachmentId, attachmentTarget } from '@notes-engine/attachments'
import { openAttachment } from '../attachments/preview'

export type EditorPosition = { anchor: number; head: number; scrollTop: number }
export type EditorSurfaceHandle = { view: EditorView; insert: (text: string) => void; command: (name: string) => void; jump: (offset: number) => void }
type Props = {
  files?: readonly FileAsset[]; noteId: string; content: string; notes: readonly NoteDocument[]; mode: EditorMode
  onChange: (content: string) => void; onModeChange: (mode: EditorMode) => void
  onNavigate: (id: string, offset?: number) => void; onCreate: (title: string) => Promise<NoteDocument>
  extensions?: Extension; onReady?: (handle: EditorSurfaceHandle) => void
  position?: EditorPosition; onPosition?: (position: EditorPosition) => void
  onEntityNavigate?: (type: string, id: string) => void; onQuickSwitch?: () => void
  toolbar?: boolean; theme?: 'dark' | 'light'; onExternal?: (url: string) => void
  onEditingChange?: (editing: boolean) => void
  title?: string; onRename?: (title: string) => void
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
  const titleExtension = useRef(new Compartment())
  const suppressChange = useRef(false)
  const closePreview = useRef<(() => void) | undefined>(undefined)
  useEffect(() => {
    const root = container.current
    if (!root) return
    let frame = 0, active = false
    // Includes the inline title, table cells and Find input, even with a hardware
    // keyboard. A viewport/keyboard resize is not an editing-state signal.
    const refresh = () => {
      const focused = document.activeElement
      const next = current.current.mode !== 'read' && focused instanceof HTMLElement && root.contains(focused)
        && focused.matches('[contenteditable="true"], input:not([readonly]):not([type="checkbox"]), textarea:not([readonly])')
      if (next !== active) { active = next; current.current.onEditingChange?.(next) }
    }
    const blur = () => { cancelAnimationFrame(frame); frame = requestAnimationFrame(refresh) }
    root.addEventListener('focusin', refresh)
    root.addEventListener('focusout', blur)
    refresh()
    return () => { cancelAnimationFrame(frame); root.removeEventListener('focusin', refresh); root.removeEventListener('focusout', blur); if (active) current.current.onEditingChange?.(false) }
  }, [props.mode])
  const openFile = (url: string) => {
    const id = attachmentId(url)
    if (!id) return false
    const file = current.current.files?.find(file => file.id === id)
    if (!file) { setError('This attachment is unavailable. Sync and retry.'); return true }
    closePreview.current?.()
    closePreview.current = openAttachment(attachmentTarget(file, url.includes('#') ? '#' + url.split('#')[1] : ''))
    return true
  }
  const openExternal = (url: string) => { if (!openFile(url)) { if (current.current.onExternal) current.current.onExternal(url); else window.open(url, '_blank', 'noopener') } }

  const viewModeExtensions = (mode: EditorMode) => [Prec.high(EditorView.editable.of(mode !== 'read')), ...(mode === 'source' ? [] : [markdownLinkExtension({ open: openExternal }), taskCheckboxExtension(), codeLanguageBadgeExtension(), mode === 'read' ? tableExtension() : editableTableExtension()])]
  useEffect(() => {
    if (!container.current) return
    const targets = (): WikiLinkTarget[] => {
      const data = index.current
      return [...data.notes.flatMap(note => {
        const unique = data.notes.filter(n => n.title.toLocaleLowerCase() === note.title.toLocaleLowerCase()).length === 1
        const target = unique ? note.title : 'note:' + note.id
        const aliases = data.metadata.get(note.id)?.aliases ?? []
        return [
          { type: 'note' as const, id: note.id, label: note.title, target, aliases },
          ...(data.metadata.get(note.id)?.headings ?? []).map(h => ({ type: 'note' as const, id: note.id, label: note.title + '#' + h.title, target: target + '#' + h.title, aliases, section: { name: h.title, level: h.level } })),
          ...(data.metadata.get(note.id)?.blocks ?? []).map(b => ({ type: 'note' as const, id: note.id, label: note.title + '#^' + b.id, target: target + '#^' + b.id, aliases, section: { name: '^' + b.id } })),
          ...(note.id === current.current.noteId ? (data.metadata.get(note.id)?.headings ?? []).map(h => ({ type: 'note' as const, id: note.id, label: '#' + h.title, target: '#' + h.title, section: { name: h.title, level: h.level } })) : []),
        ]
      }), ...(current.current.files ?? []).map(file => ({ type: 'file' as const, id: file.id, label: file.name }))]
    }
    const open = async (target: string) => {
      try {
      setError('')
      if (openFile(target)) return
      const entity = /^(hnote|file|email):([^#]+)$/.exec(target)
      if (entity) { current.current.onEntityNavigate?.(entity[1], entity[2]); return }
      const resolved = resolveTarget(index.current, current.current.noteId, target)
      if (resolved.note && resolved.section && resolved.destination === undefined) setError(`Section “${resolved.section}” was not found in “${resolved.note.title}”.`)
      else if (resolved.note) current.current.onNavigate(resolved.note.id, resolved.destination)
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
          const fileId = attachmentId(raw)
          if (fileId) {
            const file = current.current.files?.find(file => file.id === fileId)
            if (!node.dataset.wikilinkAlias && file) node.textContent = file.name
            node.dataset.noteTarget ??= node.title.startsWith(raw + '#') ? node.title : raw
            node.classList.toggle('note-link-missing', !file); node.title = file?.name ?? 'Attachment unavailable'
            node.setAttribute('role', 'link'); node.tabIndex = 0; continue
          }
          // Strata stores the heading in title rather than its target dataset.
          if (!node.dataset.noteTarget) node.dataset.noteTarget = node.title.startsWith(raw + '#') ? node.title : raw
          const target = node.dataset.noteTarget
          const resolved = resolveTarget(index.current, current.current.noteId, target)
          const missingSection = !!resolved.note && !!resolved.section && resolved.destination === undefined
          if (!node.dataset.wikilinkAlias && resolved.note) node.textContent = target.startsWith('#') ? resolved.section : resolved.note.title + (resolved.section ? ' › ' + resolved.section : '')
          node.classList.toggle('note-link-missing', !resolved.note || missingSection)
          node.title = missingSection ? `Section “${resolved.section}” was not found in “${resolved.note!.title}”.` : resolved.note ? noteExcerpt(resolved.note.content, resolved.destination ?? 0) : resolved.ambiguous ? 'Several notes have this name. Use a specific note link.' : 'Create ' + raw
          node.setAttribute('role', 'link')
          node.tabIndex = 0
        }
      } })
    }
    const view = createEditor(container.current, {
      placeholder: 'Start writing…', doc: current.current.content, mode: current.current.mode, readOnly: current.current.mode === 'read',
      onChange: text => { if (!suppressChange.current) current.current.onChange(text) },
      extensions: [
        titleExtension.current.of(current.current.title !== undefined ? inlineTitle(current.current.title, title => current.current.onRename?.(title)) : []),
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
        // WAB-229: a wrapped bullet continues under its text, not under the marker.
        listHangingIndent(),
        // Bullets alternate solid / hollow with nesting depth.
        alternatingBullets(),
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
            if (attachmentId(href)) { event.preventDefault(); openFile(href); return true }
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
    return () => { closePreview.current?.(); positionChanged(); view.scrollDOM.removeEventListener('scroll', positionChanged); view.destroy(); viewRef.current = undefined }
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
  useEffect(() => { viewRef.current?.dispatch({ effects: titleExtension.current.reconfigure(props.title !== undefined ? inlineTitle(props.title, title => current.current.onRename?.(title)) : []) }) }, [props.title])
  useEffect(() => { viewRef.current?.dispatch({}) }, [props.notes, props.files])
  const run = (name: keyof typeof editorCommands) => { const view = viewRef.current; if (view) { editorCommands[name](view); view.focus() } }
  return <div className={'notes-surface notes-theme-' + (props.theme ?? 'dark')} data-mode={props.mode} style={createThemeStyles({ mode: props.theme ?? 'dark', colors: { background: props.theme === 'light' ? '#fff' : '#1e1e1e', foreground: props.theme === 'light' ? '#222' : '#dadada', lineHighlight: 'transparent', selection: '#6c4db755' }, callouts: { info: { background: '#1b2638', border: 'transparent', header: '#448aff' } }, syntax: { code: props.theme === 'light' ? '#444' : '#ccc', highlightBackground: '#a1842055', link: '#a88bfa', listMarker: '#999', heading: props.theme === 'light' ? '#222' : '#dadada', codeBackground: props.theme === 'light' ? '#f2f2f2' : '#262626' } }) as React.CSSProperties}>
    {error && <p role="alert">{error}</p>}
    {props.toolbar !== false && props.mode !== 'read' && <div className="notes-formatting" role="toolbar" aria-label="Formatting">
      {([['undo', 'Undo', Undo2], ['redo', 'Redo', Redo2], ['task', 'Checklist', ListTodo], ['wiki', 'Internal link', Link2], ['heading', 'Heading', Heading2], ['bold', 'Bold', Bold], ['italic', 'Italic', Italic], ['strike', 'Strikethrough', Strikethrough], ['highlight', 'Highlight', Highlighter], ['quote', 'Quote', Quote], ['code', 'Inline code', Code], ['fence', 'Code block', FileCode], ['bullet', 'Bullet list', List], ['ordered', 'Numbered list', ListOrdered], ['link', 'Web link', ExternalLink], ['callout', 'Callout', SquarePlus], ['find', 'Find in note', Search]] as const).map(([name, label, Icon]) =>
        <button key={name} title={label} aria-label={label} disabled={props.mode === 'read' && name !== 'find'} onMouseDown={e => e.preventDefault()} onClick={() => run(name)}><Icon size={18} strokeWidth={1.7} /></button>)}
    </div>}
    <div ref={container} className="notes-editor" />
  </div>
}
