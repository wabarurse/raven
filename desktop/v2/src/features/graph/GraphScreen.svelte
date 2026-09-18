<script lang="ts">
  // Graph view: every note, handwritten note and attachment with their links
  // (or the notes-only / local graph around one note), with Obsidian-style
  // filters, colour groups, display and force settings and saved views. Port
  // of v1's features/graph/GraphScreen.tsx.
  import { ArrowLeft, ChevronRight, Maximize, Network, PanelLeftOpen, RotateCcw, SlidersHorizontal, X } from '@lucide/svelte'
  import { buildGraph, normalizeGraphSettings, parseGraphViews, type GraphSettings, type SavedGraph } from '@graph/model'
  import { buildNoteIndex, noteAttachmentReferences } from '@notes-engine/knowledge'
  import type { EntityType } from '@notes-engine/types'
  import Select from '../../components/ui/Select.svelte'
  import { app } from '../../lib/appState.svelte'
  import { createNote, useFiles, useHnotes, useLinks, useNotes } from '../../lib/data.svelte'
  import { readString, removeKey, writeJson } from '../../lib/storage'
  import NotesList from '../notes/NotesList.svelte'
  import ForceGraph from './ForceGraph.svelte'

  const KEY = 'twozero.saved-graphs'
  function loadSettings(): GraphSettings {
    let value: unknown
    try { value = JSON.parse(readString('twozero.graph.settings') ?? 'null') } catch { value = null }
    const settings = normalizeGraphSettings(value)
    const focus = readString('twozero.graph.pending-focus')
    return focus ? { ...settings, scope: 'notes' as const, focus, orphans: true, query: '' } : settings
  }

  let settings = $state(loadSettings())
  let controls = $state(true)
  let filesOpen = $state(true)
  let saved = $state<SavedGraph[]>(parseGraphViews(readString(KEY)))
  let active = $state<string | null>(null)
  let resetToken = $state(0)
  const links = useLinks(() => settings.scope === 'all')
  const notes = useNotes()
  const hnotes = useHnotes(() => settings.scope === 'all')
  const files = useFiles()
  const index = $derived(buildNoteIndex(notes.data ?? []))
  const partial = $derived(settings.scope === 'all' && (links.isError || hnotes.isError))

  removeKey('twozero.graph.pending-focus')
  $effect(() => writeJson(KEY, saved))
  $effect(() => writeJson('twozero.graph.settings', settings))

  function patch(change: Partial<GraphSettings>) {
    const next = { ...settings, ...change }
    settings = next
    if (active) saved = saved.map((view) => (view.id === active ? { ...view, settings: next } : view))
  }

  const graph = $derived(buildGraph([
    ...(files.data ?? []).map((file) => ({ type: 'file', id: file.id, label: file.name })),
    ...(notes.data ?? []).map((note) => ({ type: 'note', id: note.id, label: note.title, tags: index.metadata.get(note.id)?.tags })),
    ...(hnotes.data ?? []).map((note) => ({ type: 'hnote', id: note.id, label: note.title ?? 'Untitled' })),
  ], links.data ?? [], [...index.references, ...noteAttachmentReferences(notes.data ?? [], files.data ?? [])], settings))

  function open(id: string) {
    const colon = id.indexOf(':'), type = id.slice(0, colon), target = id.slice(colon + 1)
    if (type === 'tag') { patch({ query: 'tag:' + target }); return }
    if (type === 'missing') { void createNote.run({ title: target }).then((note) => app.openEntity('note', note.id)); return }
    app.openEntity(type as EntityType, target)
  }

  type Toggle = 'incoming' | 'outgoing' | 'neighbors' | 'orphans' | 'existingOnly' | 'tags' | 'attachments' | 'arrows'
  type Slider = 'depth' | 'labels' | 'nodeSize' | 'linkWidth' | 'repel'
  const title = $derived(settings.focus ? 'local graph' : 'graph view')
  const focusOptions = $derived([{ value: '', label: 'global graph' }, ...(notes.data ?? []).map((n) => ({ value: 'note:' + n.id, label: n.title }))])
</script>

{#snippet toggle(key: Toggle, label: string)}
  <label class="checkbox graph-toggle"><input type="checkbox" checked={!!settings[key]} onchange={(e) => patch({ [key]: e.currentTarget.checked })} />{label}</label>
{/snippet}

{#snippet slider(key: Slider, label: string, min: number, max: number, step: number)}
  <label class="graph-slider">
    <span>{label}<output>{settings[key].toFixed(key === 'depth' || key === 'repel' ? 0 : 2)}</output></span>
    <input type="range" aria-label={label} {min} {max} {step} value={settings[key]} oninput={(e) => patch({ [key]: Number(e.currentTarget.value) })} />
  </label>
{/snippet}

{#snippet fold(label: string, open: boolean, body: import('svelte').Snippet)}
  <details class="fold" {open}>
    <summary><ChevronRight size={12} class="chevron" /><span class="fold-label">{label}</span></summary>
    <div class="graph-fold-body">{@render body()}</div>
  </details>
{/snippet}

<div class="notes-screen">
  {#if filesOpen}<NotesList selectedNoteId={settings.focus.replace(/^note:/, '')} onselect={(id) => app.openEntity('note', id)} oncollapse={() => (filesOpen = false)} />{/if}
  <div class="notes-main">
    <div class="note-tab-bar">
      {#if !filesOpen}<button type="button" class="icon-button" aria-label="Open file explorer" title="open file explorer" onclick={() => (filesOpen = true)}><PanelLeftOpen size={14} /></button>{/if}
      <div class="note-tabs" role="tablist" aria-label="Open views">
        <div class="note-tab is-active">
          <button type="button" role="tab" aria-selected="true"><Network size={12} /><span>{title}</span></button>
          <button type="button" class="tab-close" aria-label="Close graph" onclick={() => app.setActiveView('notes')}><X size={12} /></button>
        </div>
      </div>
      <div class="tab-space"></div>
    </div>
    <header class="note-nav">
      <button type="button" class="icon-button" aria-label="Back to note" title="back to note" onclick={() => app.setActiveView('notes')}><ArrowLeft size={14} /></button>
      <span class="note-breadcrumb">{title}</span>
      <button type="button" class="icon-button" title="recenter" aria-label="Recenter" onclick={() => resetToken++}><Maximize size={14} /></button>
      <button type="button" class="icon-button" title="graph settings" aria-label="Graph settings" aria-expanded={controls} onclick={() => (controls = !controls)}><SlidersHorizontal size={14} /></button>
    </header>
    {#if partial}<p role="status" class="notice warning">some online items are unavailable. local note links remain available.</p>{/if}
    <div class="graph-canvas">
      {#if graph.nodes.length}
        <ForceGraph nodes={graph.nodes} links={graph.links} display={settings} {resetToken} onNodeClick={open} />
      {:else if notes.isSuccess}
        <div class="empty-pane">{settings.query || settings.scope === 'notes' ? 'no notes match these graph filters.' : 'no linked items yet. link items to see them in the graph.'}</div>
      {/if}
      {#if controls}
        <aside class="graph-settings" aria-label="Graph settings">
          <div class="graph-settings-head">
            <span>settings</span>
            <button type="button" class="icon-button push-right" aria-label="Restore default settings" title="restore default settings" onclick={() => { patch(normalizeGraphSettings({ scope: settings.scope, orphans: settings.scope === 'notes' })); resetToken++ }}><RotateCcw size={13} /></button>
            <button type="button" class="icon-button" aria-label="Close graph settings" onclick={() => (controls = false)}><X size={13} /></button>
          </div>
          {#snippet filters()}
            <Select label="Graph scope" showLabel={false} value={settings.scope} options={[{ value: 'all', label: 'all twozero items' }, { value: 'notes', label: 'notes' }]} onchange={(value) => patch({ scope: value as GraphSettings['scope'], focus: '', orphans: value === 'notes' })} />
            <input aria-label="Search graph" placeholder="search files…" value={settings.query} oninput={(e) => patch({ query: e.currentTarget.value })} autocomplete="off" data-1p-ignore data-lpignore="true" />
            <Select label="Local graph focus" showLabel={false} value={settings.focus} options={focusOptions} onchange={(value) => patch({ focus: value })} />
            {#if settings.focus}
              {@render slider('depth', 'depth', 1, 5, 1)}
              {@render toggle('incoming', 'incoming links')}
              {@render toggle('outgoing', 'outgoing links')}
              {@render toggle('neighbors', 'neighbor links')}
            {/if}
            {@render toggle('orphans', 'orphans')}
            {@render toggle('existingOnly', 'existing notes only')}
            {@render toggle('tags', 'tags')}
            {@render toggle('attachments', 'attachments')}
          {/snippet}
          {#snippet groups()}
            {#each settings.groups as group, i (i)}
              <div class="graph-group">
                <input aria-label={'Group query ' + (i + 1)} value={group.query} placeholder="name or tag:topic" oninput={(e) => { const value = e.currentTarget.value; patch({ groups: settings.groups.map((g, j) => (j === i ? { ...g, query: value } : g)) }) }} autocomplete="off" data-1p-ignore data-lpignore="true" />
                <input aria-label={'Group color ' + (i + 1)} type="color" value={group.color} oninput={(e) => { const value = e.currentTarget.value; patch({ groups: settings.groups.map((g, j) => (j === i ? { ...g, color: value } : g)) }) }} />
                <button type="button" class="icon-button" aria-label="Remove group" onclick={() => patch({ groups: settings.groups.filter((_, j) => i !== j) })}><X size={12} /></button>
              </div>
            {/each}
            <button type="button" class="text-button" onclick={() => patch({ groups: [...settings.groups, { query: '', color: '#c4c4c4' }] })}>+ add group</button>
          {/snippet}
          {#snippet displayBody()}
            {@render toggle('arrows', 'arrows')}
            {@render slider('labels', 'labels', 0, 2, 0.1)}
            {@render slider('nodeSize', 'node size', 0.5, 3, 0.1)}
            {@render slider('linkWidth', 'link thickness', 0.5, 5, 0.5)}
          {/snippet}
          {#snippet forces()}{@render slider('repel', 'repulsion', 20, 800, 10)}{/snippet}
          {@render fold('filters', true, filters)}
          {@render fold('groups', true, groups)}
          {@render fold('display', false, displayBody)}
          {@render fold('forces', false, forces)}
          <div class="graph-saved">
            <button type="button" onclick={() => { const id = crypto.randomUUID(); saved = [...saved, { id, name: 'Untitled graph', settings: structuredClone($state.snapshot(settings)) }]; active = id }}>+ new graph</button>
            {#each saved as view, i (view.id)}
              <div class="graph-view" class:active={active === view.id}>
                <input aria-label={'Graph name ' + (i + 1)} value={view.name} oninput={(e) => { const name = e.currentTarget.value; saved = saved.map((v) => (v.id === view.id ? { ...v, name } : v)) }} onkeydown={(e) => { if (e.key === 'Enter') e.currentTarget.blur() }} autocomplete="off" data-1p-ignore data-lpignore="true" />
                <button type="button" class="text-button" onclick={() => { active = view.id; settings = view.settings; resetToken++ }}>open saved view</button>
                <button type="button" class="icon-button" aria-label={'Remove saved graph ' + view.name} onclick={() => { saved = saved.filter((v) => v.id !== view.id); if (active === view.id) active = null }}><X size={12} /></button>
              </div>
            {/each}
          </div>
        </aside>
      {/if}
    </div>
    <footer class="footer-bar status-bar"><span>{graph.nodes.length} items · {graph.links.length} links</span></footer>
  </div>
</div>
