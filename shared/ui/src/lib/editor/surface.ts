// The note editor surface: one CodeMirror (strata-editor) view with every
// extension — wiki links + autocompletion, embeds/transclusions, editable
// tables, task checkboxes, list nesting, find, folding, the inline title —
// driven by a plain controller that EditorSurface.svelte feeds prop changes into.

import { createEditor, updateMode, updateReadOnly, mathExtension, tableExtension, type EditorMode } from 'strata-editor'
import { Compartment, Prec, type Extension } from '@codemirror/state'
import { EditorView, keymap, ViewPlugin, type ViewUpdate } from '@codemirror/view'
import { codeFolding, foldGutter, foldKeymap } from '@codemirror/language'
import { search, searchKeymap, openSearchPanel } from '@codemirror/search'
import { autocompletion, closeBrackets, closeBracketsKeymap } from '@codemirror/autocomplete'
import { undo, redo, selectAll } from '@codemirror/commands'
import { taskCheckboxExtension, formattingKeymap, noteSelectAllKeymap, codeLanguageBadgeExtension, maybeAutoCloseFence, exitCodeBlock } from '@notes-engine/editorExtensions'
import { taskListKeymap, toggleTaskListItem } from '@notes-engine/taskListShortcut'
import { listIndentKeymap } from '@notes-engine/listIndentExtension'
import { listHangingIndent } from '@notes-engine/listHangingIndent'
import { alternatingBullets } from '@notes-engine/listBulletStyle'
import { formattingCommands } from '@notes-engine/formattingCommands'
import { markdownLinkExtension } from '@notes-engine/linkExtension'
import { buildNoteIndex, resolveTarget, noteExcerpt, type NoteDocument, type NoteIndex } from '@notes-engine/knowledge'
import { attachmentId, attachmentTarget } from '@notes-engine/attachments'
import type { FileAsset } from '@notes-engine/types'
import { wikiLinkSource, type WikiLinkTarget } from './wikiLinkExtension'
import { noteSelectAll } from './noteSelectAll'
import { noteEmbedExtension } from './noteEmbeds'
import { referenceDecorations } from './referenceDecorations'
import { editableTableExtension, type TableMenuItem } from './editableTables'
import { inlineTitle } from './inlineTitle'
import { orderedListMarkers } from './orderedListMarkers'
import { openAttachment } from '../attachments/preview'
import { platform } from '../platform'

/** A table cell's right-click menu is the app's native one; without a bridge (unit tests) the widget's own DOM menu. */
function nativeMenu(): ((items: TableMenuItem[]) => Promise<void>) | undefined {
  try { const bridge = platform(); return (items) => bridge.contextMenu(items) } catch { return undefined }
}

export type EditorPosition = { anchor: number; head: number; scrollTop: number }
export type EditorSurfaceHandle = { view: EditorView; insert: (text: string) => void; command: (name: string) => void; jump: (offset: number) => void }

export type SurfaceProps = {
  files?: readonly FileAsset[]
  noteId: string
  content: string
  notes: readonly NoteDocument[]
  mode: EditorMode
  onChange: (content: string) => void
  onModeChange: (mode: EditorMode) => void
  onNavigate: (id: string, offset?: number) => void
  onCreate: (title: string) => Promise<NoteDocument>
  extensions?: Extension
  onReady?: (handle: EditorSurfaceHandle) => void
  position?: EditorPosition
  onPosition?: (position: EditorPosition) => void
  onEntityNavigate?: (type: string, id: string) => void
  onQuickSwitch?: () => void
  onExternal?: (url: string) => void
  onEditingChange?: (editing: boolean) => void
  title?: string
  onRename?: (title: string) => void
  onError: (message: string) => void
  /** Heading/list folding and its gutter (default on; the phone leaves it off). */
  folding?: boolean
}

export const editorCommands = {
  ...formattingCommands, task: toggleTaskListItem, undo, redo, find: openSearchPanel,
  selectAll,
}
export type EditorCommand = keyof typeof editorCommands

export class EditorSurface {
  readonly view: EditorView
  private props: SurfaceProps
  private index: NoteIndex
  private readonly modeExtras = new Compartment()
  private readonly extras = new Compartment()
  private readonly titleExtension = new Compartment()
  private suppressChange = false
  private closePreview: (() => void) | undefined
  private editingActive = false
  private editingFrame = 0
  private measurePending = false
  private readonly cleanup: (() => void)[] = []

  constructor(private readonly root: HTMLElement, container: HTMLElement, props: SurfaceProps) {
    this.props = props
    this.index = this.buildIndex()
    this.view = createEditor(container, {
      placeholder: 'start writing…', doc: props.content, mode: props.mode, readOnly: props.mode === 'read',
      onChange: (text) => { if (!this.suppressChange) this.props.onChange(text) },
      extensions: this.extensions(),
    })
    const position = props.position
    if (position) {
      this.view.dispatch({ selection: { anchor: Math.min(this.view.state.doc.length, position.anchor), head: Math.min(this.view.state.doc.length, position.head) } })
      this.view.scrollDOM.scrollTop = position.scrollTop
    }
    const view = this.view
    props.onReady?.({
      view,
      insert(text) { if (!view.state.readOnly) { view.dispatch(view.state.replaceSelection(text)); view.focus() } },
      command: (name) => this.run(name as EditorCommand),
      jump(offset) { const at = Math.max(0, Math.min(offset, view.state.doc.length)); view.dispatch({ selection: { anchor: at }, effects: EditorView.scrollIntoView(at, { y: 'start' }) }) },
    })
    const positionChanged = () => this.reportPosition()
    view.scrollDOM.addEventListener('scroll', positionChanged)
    this.cleanup.push(() => view.scrollDOM.removeEventListener('scroll', positionChanged))
    this.watchEditing()
  }

  /** Includes the inline title, table cells and the find input. */
  private watchEditing(): void {
    const refresh = () => {
      const focused = document.activeElement
      const next = this.props.mode !== 'read' && focused instanceof HTMLElement && this.root.contains(focused)
        && focused.matches('[contenteditable="true"], input:not([readonly]):not([type="checkbox"]), textarea:not([readonly])')
      if (next !== this.editingActive) { this.editingActive = next; this.props.onEditingChange?.(next) }
    }
    const blur = () => { cancelAnimationFrame(this.editingFrame); this.editingFrame = requestAnimationFrame(refresh) }
    this.root.addEventListener('focusin', refresh)
    this.root.addEventListener('focusout', blur)
    refresh()
    this.cleanup.push(() => {
      cancelAnimationFrame(this.editingFrame)
      this.root.removeEventListener('focusin', refresh)
      this.root.removeEventListener('focusout', blur)
      if (this.editingActive) this.props.onEditingChange?.(false)
    })
  }

  private buildIndex(): NoteIndex {
    const { notes, noteId, content } = this.props
    return buildNoteIndex(notes.map((n) => (n.id === noteId ? { ...n, content } : n)))
  }

  private reportPosition(): void {
    const { anchor, head } = this.view.state.selection.main
    this.props.onPosition?.({ anchor, head, scrollTop: this.view.scrollDOM.scrollTop })
  }

  private openFile = (url: string): boolean => {
    const id = attachmentId(url)
    if (!id) return false
    const file = this.props.files?.find((f) => f.id === id)
    if (!file) { this.props.onError('this attachment is unavailable. sync and retry.'); return true }
    this.closePreview?.()
    this.closePreview = openAttachment(attachmentTarget(file, url.includes('#') ? '#' + url.split('#')[1] : ''))
    return true
  }

  private openExternal = (url: string): void => {
    if (this.openFile(url)) return
    if (this.props.onExternal) this.props.onExternal(url)
    else window.open(url, '_blank', 'noopener')
  }

  private viewModeExtensions(mode: EditorMode): Extension[] {
    return [
      Prec.high(EditorView.editable.of(mode !== 'read')),
      ...(mode === 'source' ? [] : [markdownLinkExtension({ open: this.openExternal }), taskCheckboxExtension(), codeLanguageBadgeExtension(), mode === 'read' ? tableExtension() : editableTableExtension({ contextMenu: nativeMenu(), openLink: this.openExternal, openWiki: (target) => void this.open(target) })]),
    ]
  }

  private titleExtensions(): Extension {
    return this.props.title !== undefined ? inlineTitle(this.props.title, (title) => this.props.onRename?.(title)) : []
  }

  private targets = (): WikiLinkTarget[] => {
    const data = this.index
    return [...data.notes.flatMap((note) => {
      const unique = data.notes.filter((n) => n.title.toLocaleLowerCase() === note.title.toLocaleLowerCase()).length === 1
      const target = unique ? note.title : 'note:' + note.id
      const aliases = data.metadata.get(note.id)?.aliases ?? []
      return [
        { type: 'note' as const, id: note.id, label: note.title, target, aliases },
        ...(data.metadata.get(note.id)?.headings ?? []).map((h) => ({ type: 'note' as const, id: note.id, label: note.title + '#' + h.title, target: target + '#' + h.title, aliases, section: { name: h.title, level: h.level } })),
        ...(data.metadata.get(note.id)?.blocks ?? []).map((b) => ({ type: 'note' as const, id: note.id, label: note.title + '#^' + b.id, target: target + '#^' + b.id, aliases, section: { name: '^' + b.id } })),
        ...(note.id === this.props.noteId ? (data.metadata.get(note.id)?.headings ?? []).map((h) => ({ type: 'note' as const, id: note.id, label: '#' + h.title, target: '#' + h.title, section: { name: h.title, level: h.level } })) : []),
      ]
    }), ...(this.props.files ?? []).map((file) => ({ type: 'file' as const, id: file.id, label: file.name }))]
  }

  private open = async (target: string): Promise<void> => {
    try {
      this.props.onError('')
      if (this.openFile(target)) return
      const entity = /^(hnote|file|email):([^#]+)$/.exec(target)
      if (entity) { this.props.onEntityNavigate?.(entity[1], entity[2]); return }
      const resolved = resolveTarget(this.index, this.props.noteId, target)
      if (resolved.note && resolved.section && resolved.destination === undefined) this.props.onError(`section “${resolved.section}” was not found in “${resolved.note.title}”.`)
      else if (resolved.note) this.props.onNavigate(resolved.note.id, resolved.destination)
      else if (!resolved.ambiguous && !/^[a-z]+:/.test(target)) {
        const title = target.split('#')[0].trim()
        if (title) { const note = await this.props.onCreate(title); this.props.onNavigate(note.id) }
      }
    } catch {
      this.props.onError('could not open or create this note. please retry.')
    }
  }

  /** Resolve every rendered wiki link's label, title tooltip and missing state. */
  private refreshLabels(view: EditorView): void {
    if (this.measurePending) return
    this.measurePending = true
    view.requestMeasure({ read: () => undefined, write: () => {
      this.measurePending = false
      view.dom.querySelector<HTMLInputElement>('.cm-search input[name=search]')?.setAttribute('aria-label', 'find in note')
      for (const node of view.dom.querySelectorAll<HTMLElement>('[data-wikilink-target]')) {
        const raw = node.dataset.wikilinkTarget!
        const fileId = attachmentId(raw)
        if (fileId) {
          const file = this.props.files?.find((f) => f.id === fileId)
          if (!node.dataset.wikilinkAlias && file) node.textContent = file.name
          node.dataset.noteTarget ??= node.title.startsWith(raw + '#') ? node.title : raw
          node.classList.toggle('note-link-missing', !file); node.title = file?.name ?? 'attachment unavailable'
          node.setAttribute('role', 'link'); node.tabIndex = 0; continue
        }
        // Strata stores the heading in title rather than its target dataset.
        if (!node.dataset.noteTarget) node.dataset.noteTarget = node.title.startsWith(raw + '#') ? node.title : raw
        const target = node.dataset.noteTarget
        const resolved = resolveTarget(this.index, this.props.noteId, target)
        const missingSection = !!resolved.note && !!resolved.section && resolved.destination === undefined
        if (!node.dataset.wikilinkAlias && resolved.note) node.textContent = target.startsWith('#') ? resolved.section! : resolved.note.title + (resolved.section ? ' › ' + resolved.section : '')
        node.classList.toggle('note-link-missing', !resolved.note || missingSection)
        node.title = missingSection ? `section “${resolved.section}” was not found in “${resolved.note!.title}”.` : resolved.note ? noteExcerpt(resolved.note.content, resolved.destination ?? 0) : resolved.ambiguous ? 'several notes have this name. use a specific note link.' : 'create ' + raw
        node.setAttribute('role', 'link')
        node.tabIndex = 0
      }
    } })
  }

  private extensions(): Extension[] {
    return [
      this.titleExtension.of(this.titleExtensions()),
      closeBrackets(), mathExtension(),
      referenceDecorations(() => this.index, () => this.props.noteId),
      this.modeExtras.of(this.viewModeExtensions(this.props.mode)),
      ...(this.props.folding === false ? [] : [codeFolding(), foldGutter()]),
      search({ top: true }),
      Prec.high(keymap.of([...formattingKeymap, ...taskListKeymap, ...closeBracketsKeymap, ...searchKeymap, ...foldKeymap, ...noteSelectAllKeymap,
        { key: 'Escape', run: exitCodeBlock }, { key: 'Mod-Enter', run: exitCodeBlock },
        { key: 'Mod-o', run: () => { if (!this.props.onQuickSwitch) return false; this.props.onQuickSwitch(); return true } },
        { key: 'Mod-e', run: () => { this.props.onModeChange(this.props.mode === 'read' ? 'live' : 'read'); return true } },
      ])),
      listIndentKeymap(), noteSelectAll,
      // WAB-229: a wrapped bullet continues under its text, not under the marker.
      listHangingIndent(),
      // Bullets alternate solid / hollow with nesting depth.
      alternatingBullets(),
      // Nested numbered items read 1. → a. → i. by depth (source keeps digits).
      orderedListMarkers(),
      autocompletion({ override: [wikiLinkSource({ targets: this.targets, pick: () => {}, create: async (title) => {
        const note = await this.props.onCreate(title)
        return { type: 'note', id: note.id, label: note.title, target: note.title }
      } })] }),
      Prec.high(EditorView.domEventHandlers({
        mousedown: (event) => {
          const element = (event.target as HTMLElement).closest<HTMLElement>('[data-wikilink-target]')
          if (!element || event.button !== 0) return false
          event.preventDefault()
          void this.open(element.dataset.noteTarget ?? element.dataset.wikilinkTarget!)
          return true
        },
        keydown: (event) => {
          const element = (event.target as HTMLElement).closest<HTMLElement>('[data-wikilink-target]')
          if (element && event.key === 'Enter') { event.preventDefault(); void this.open(element.dataset.noteTarget ?? element.dataset.wikilinkTarget!); return true }
          return false
        },
        click: (event) => {
          const anchor = (event.target as HTMLElement).closest<HTMLAnchorElement>('a[href]')
          if (!anchor) return false
          const href = anchor.getAttribute('href') ?? ''
          if (attachmentId(href)) { event.preventDefault(); this.openFile(href); return true }
          if (href.startsWith('#') || /\.md(?:#|$)/i.test(href)) { event.preventDefault(); void this.open(decodeURIComponent(href).replace(/\.md(?=#|$)/i, '')); return true }
          if (/^https?:\/\//i.test(href) && this.props.onExternal) { event.preventDefault(); this.props.onExternal(href); return true }
          return false
        },
      })),
      noteEmbedExtension(() => this.index, () => this.props.noteId, (id, offset) => this.props.onNavigate(id, offset)),
      ViewPlugin.define((view) => { this.refreshLabels(view); return { update: () => this.refreshLabels(view) } }),
      EditorView.updateListener.of((update: ViewUpdate) => {
        if (update.docChanged && !update.state.readOnly) queueMicrotask(() => { if (!this.destroyed) maybeAutoCloseFence(update.view) })
        if (update.selectionSet || update.docChanged) {
          const selection = update.state.selection.main
          this.props.onPosition?.({ anchor: selection.anchor, head: selection.head, scrollTop: update.view.scrollDOM.scrollTop })
        }
      }),
      this.extras.of(this.props.extensions ?? []),
    ]
  }

  private destroyed = false

  /** Feed new props in; only what changed is re-applied. */
  update(next: SurfaceProps): void {
    const previous = this.props
    this.props = next
    // A refetch that only carries this note's own save (new array, same other
    // notes) changes nothing the editor shows: the index already holds the
    // local text, so neither it nor the view is rebuilt for that.
    const othersChanged = next.notes !== previous.notes && !sameOtherNotes(previous.notes, next.notes, next.noteId)
    if (othersChanged || next.noteId !== previous.noteId || next.content !== previous.content) this.index = this.buildIndex()
    const view = this.view
    if (next.content !== previous.content && view.state.doc.toString() !== next.content) {
      this.suppressChange = true
      view.dispatch({ changes: { from: 0, to: view.state.doc.length, insert: next.content } })
      this.suppressChange = false
    }
    if (next.mode !== previous.mode) {
      updateMode(view, next.mode)
      updateReadOnly(view, next.mode === 'read')
      view.dispatch({ effects: this.modeExtras.reconfigure(this.viewModeExtensions(next.mode)) })
    }
    if (next.extensions !== previous.extensions) view.dispatch({ effects: this.extras.reconfigure(next.extensions ?? []) })
    if (next.title !== previous.title) view.dispatch({ effects: this.titleExtension.reconfigure(this.titleExtensions()) })
    if (othersChanged || next.files !== previous.files) view.dispatch({})
  }

  run(name: EditorCommand): void {
    editorCommands[name](this.view)
    this.view.focus()
  }

  destroy(): void {
    this.destroyed = true
    this.closePreview?.()
    this.reportPosition()
    for (const fn of this.cleanup) fn()
    this.view.destroy()
  }
}

/** Every note except `noteId` is the same (id, title, text) in both lists, in any order. */
function sameOtherNotes(previous: readonly NoteDocument[], next: readonly NoteDocument[], noteId: string): boolean {
  if (previous.length !== next.length) return false
  const before = new Map(previous.map((n) => [n.id, n]))
  for (const note of next) {
    if (note.id === noteId) { if (!before.has(note.id)) return false; continue }
    const old = before.get(note.id)
    if (!old || old.title !== note.title || old.content !== note.content) return false
  }
  return true
}
