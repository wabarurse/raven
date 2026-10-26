<script lang="ts">
  // Mounts the CodeMirror surface (lib/editor/surface.ts) and forwards prop
  // changes to it; renders the optional formatting toolbar and inline errors.
  import { onMount, untrack } from 'svelte'
  import type { EditorMode } from 'strata-editor'
  import { Bold, Code, ExternalLink, FileCode, Heading2, Highlighter, Italic, Link2, List, ListOrdered, ListTodo, Quote, Redo2, Search, SquarePlus, Strikethrough, Undo2 } from '@lucide/svelte'
  import { EditorSurface, type EditorCommand, type SurfaceProps } from '../../lib/editor/surface'
  import { editorThemeStyle } from './editorTheme'
  // The editor stylesheet: layout, WAB-224 click targets, app-link badges.
  import '../../styles/notes.css'

  type Props = Omit<SurfaceProps, 'onError'> & { toolbar?: boolean }
  let props: Props = $props()

  let root: HTMLDivElement | undefined = $state()
  let container: HTMLDivElement | undefined = $state()
  let error = $state('')
  let surface: EditorSurface | undefined

  const surfaceProps = (): SurfaceProps => ({ ...props, onError: (message) => (error = message) })

  onMount(() => {
    surface = new EditorSurface(root!, container!, untrack(surfaceProps))
    return () => { surface?.destroy(); surface = undefined }
  })

  // Every prop read here is a dependency; the controller diffs and re-applies
  // only what changed (content, mode, extensions, title, notes/files).
  $effect(() => {
    const next = surfaceProps()
    void [next.content, next.mode, next.extensions, next.title, next.notes, next.files, next.noteId]
    surface?.update(next)
  })

  const TOOLS: [EditorCommand, string, typeof Bold][] = [
    ['undo', 'undo', Undo2], ['redo', 'redo', Redo2], ['task', 'checklist', ListTodo], ['wiki', 'internal link', Link2], ['heading', 'heading', Heading2],
    ['bold', 'bold', Bold], ['italic', 'italic', Italic], ['strike', 'strikethrough', Strikethrough], ['highlight', 'highlight', Highlighter], ['quote', 'quote', Quote],
    ['code', 'inline code', Code], ['fence', 'code block', FileCode], ['bullet', 'bullet list', List], ['ordered', 'numbered list', ListOrdered],
    ['link', 'web link', ExternalLink], ['callout', 'callout', SquarePlus], ['find', 'find in note', Search],
  ]
  const mode = $derived<EditorMode>(props.mode)
</script>

<div bind:this={root} class="notes-surface notes-theme-dark" data-mode={mode} style={editorThemeStyle()}>
  {#if error}<p role="alert">{error}</p>{/if}
  {#if props.toolbar !== false && mode !== 'read'}
    <div class="notes-formatting" role="toolbar" aria-label="formatting">
      {#each TOOLS as [name, label, Icon] (name)}
        <button type="button" title={label} aria-label={label} onmousedown={(e) => e.preventDefault()} onclick={() => surface?.run(name)}><Icon size={18} strokeWidth={1.7} /></button>
      {/each}
    </div>
  {/if}
  <div bind:this={container} class="notes-editor"></div>
</div>
