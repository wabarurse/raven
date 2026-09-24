<script lang="ts">
  // Graph view: every note, handwritten note and attachment with their links
  // (or the notes-only / local graph around one note), with Obsidian-style
  // filters, colour groups, display and force settings and saved views. Port
  // of v1's features/graph/GraphScreen.tsx.
  import { ArrowLeft, ExternalLink, Maximize, RotateCcw, SlidersHorizontal, X } from '@lucide/svelte'
  import { buildGraph, normalizeGraphSettings, parseGraphViews, type GraphSettings, type SavedGraph } from '@graph/model'
  import { buildNoteIndex, noteAttachmentReferences } from '@notes-engine/knowledge'
  import type { EntityType } from '@notes-engine/types'
  import { app } from '../../lib/appState.svelte'
  import { createNote, useFiles, useHnotes, useLinks, useNotes } from '../../lib/data.svelte'
  import { platform } from '../../lib/platform'
  import { copySubgraphLink, openGraphLink } from '../../lib/shareLinks'
  import { readString, removeKey, writeJson } from '../../lib/storage'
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
  // The settings panel starts hidden; the sliders button opens it.
  let controls = $state(false)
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

  // WAB-251: right-click a note node for the link to its subgraph page. Only a
  // note has one — a tag, attachment or unresolved target gets no menu. The menu
  // is the platform's own, like "Copy Image" on an attachment.
  function nodeMenu(id: string) {
    const note = id.startsWith('note:') ? (notes.data ?? []).find((n) => n.id === id.slice(5)) : undefined
    if (!note) return
    void platform().contextMenu([{ text: 'Copy link', action: () => void copySubgraphLink(note) }])
  }

  type Toggle = 'incoming' | 'outgoing' | 'neighbors' | 'orphans' | 'existingOnly' | 'tags' | 'attachments' | 'arrows'
  type Slider = 'depth' | 'labels' | 'nodeSize' | 'linkWidth' | 'repel'
  const title = $derived(settings.focus ? 'Local graph' : 'Graph view')
</script>

{#snippet toggle(key: Toggle, label: string)}
  <label class="knowledge-graph-toggle">{label}<input class="knowledge-switch" type="checkbox" checked={!!settings[key]} onchange={(e) => patch({ [key]: e.currentTarget.checked })} /></label>
{/snippet}

{#snippet slider(key: Slider, label: string, min: number, max: number, step: number)}
  <label class="knowledge-graph-slider">{label}<div><output>{settings[key].toFixed(key === 'depth' || key === 'repel' ? 0 : 2)}</output><input type="range" aria-label={label} {min} {max} {step} value={settings[key]} oninput={(e) => patch({ [key]: Number(e.currentTarget.value) })} /></div></label>
{/snippet}

<div class="knowledge-workspace knowledge-theme-dark">
  <div class="knowledge-main">
    <header class="knowledge-note-navigation knowledge-graph-header" data-tauri-drag-region>
      <button type="button" class="knowledge-icon" aria-label="Back to note" onclick={() => app.setActiveView('notes')}><ArrowLeft size={16} /></button>
      <span class="knowledge-breadcrumb">{title}</span>
      <button type="button" class="knowledge-icon" title="Recenter" aria-label="Recenter" onclick={() => resetToken++}><Maximize size={16} /></button>
      <button type="button" class="knowledge-icon" title="Open the read-only graph — note names are hidden" aria-label="Open in browser" onclick={() => void openGraphLink()}><ExternalLink size={16} /></button>
      <button type="button" class="knowledge-icon" title="Graph settings" aria-label="Graph settings" aria-expanded={controls} onclick={() => (controls = !controls)}><SlidersHorizontal size={16} /></button>
    </header>
    {#if partial}<p role="status" class="px-4 py-2 text-xs text-amber-200">Some online items are unavailable. Local note links remain available.</p>{/if}
    <div class="knowledge-graph-canvas">
      {#if graph.nodes.length}
        <ForceGraph nodes={graph.nodes} links={graph.links} display={settings} {resetToken} onNodeClick={open} onNodeRightClick={nodeMenu} />
      {:else}
        <div class="knowledge-empty">{settings.query || settings.scope === 'notes' ? 'No notes match these graph filters.' : 'No linked items yet. Link items to see them in the graph.'}</div>
      {/if}
      {#if controls}
        <aside class="knowledge-graph-settings" aria-label="Graph settings">
          <div class="knowledge-graph-settings-actions">
            <button type="button" class="knowledge-icon" aria-label="Restore default settings" title="Restore default settings" onclick={() => { patch(normalizeGraphSettings({ scope: settings.scope, orphans: settings.scope === 'notes' })); resetToken++ }}><RotateCcw size={15} /></button>
            <button type="button" class="knowledge-icon" aria-label="Close graph settings" onclick={() => (controls = false)}><X size={16} /></button>
          </div>
          <details open><summary class="cursor-pointer py-2 font-semibold">Filters</summary>
            <select aria-label="Graph scope" class="mb-2 w-full rounded bg-neutral-800 p-2" value={settings.scope} onchange={(e) => patch({ scope: e.currentTarget.value as GraphSettings['scope'], focus: '', orphans: e.currentTarget.value === 'notes' })}><option value="all">All TwoZero items</option><option value="notes">Notes</option></select>
            <input aria-label="Search graph" placeholder="Search files..." class="mb-2 w-full rounded bg-neutral-800 p-2" value={settings.query} oninput={(e) => patch({ query: e.currentTarget.value })} />
            <select aria-label="Local graph focus" class="mb-2 w-full rounded bg-neutral-800 p-2" value={settings.focus} onchange={(e) => patch({ focus: e.currentTarget.value })}><option value="">Global graph</option>{#each notes.data ?? [] as n (n.id)}<option value={'note:' + n.id}>{n.title}</option>{/each}</select>
            {#if settings.focus}{@render slider('depth', 'Depth', 1, 5, 1)}{@render toggle('incoming', 'Incoming links')}{@render toggle('outgoing', 'Outgoing links')}{@render toggle('neighbors', 'Neighbor links')}{/if}
            {@render toggle('orphans', 'Orphans')}{@render toggle('existingOnly', 'Existing notes only')}{@render toggle('tags', 'Tags')}{@render toggle('attachments', 'Attachments')}
          </details>
          <details open><summary class="cursor-pointer py-2 font-semibold">Groups</summary>
            {#each settings.groups as group, i (i)}
              <div class="mb-2 flex gap-1">
                <input aria-label={'Group query ' + (i + 1)} value={group.query} placeholder="Name or tag:topic" class="min-w-0 flex-1 rounded bg-neutral-800 p-1" oninput={(e) => { const value = e.currentTarget.value; patch({ groups: settings.groups.map((g, j) => (j === i ? { ...g, query: value } : g)) }) }} />
                <input aria-label={'Group color ' + (i + 1)} type="color" class="w-7" value={group.color} oninput={(e) => { const value = e.currentTarget.value; patch({ groups: settings.groups.map((g, j) => (j === i ? { ...g, color: value } : g)) }) }} />
                <button type="button" aria-label="Remove group" onclick={() => patch({ groups: settings.groups.filter((_, j) => i !== j) })}>×</button>
              </div>
            {/each}
            <button type="button" class="py-2 text-violet-300" onclick={() => patch({ groups: [...settings.groups, { query: '', color: '#a78bfa' }] })}>Add group</button>
          </details>
          <details><summary class="cursor-pointer py-2 font-semibold">Display</summary>{@render toggle('arrows', 'Arrows')}{@render slider('labels', 'Labels', 0, 2, 0.1)}{@render slider('nodeSize', 'Node size', 0.5, 3, 0.1)}{@render slider('linkWidth', 'Link thickness', 0.5, 5, 0.5)}</details>
          <details><summary class="cursor-pointer py-2 font-semibold">Forces</summary>{@render slider('repel', 'Repulsion', 20, 800, 10)}</details>
          <hr class="my-3 border-neutral-800" />
          <button type="button" class="w-full rounded bg-neutral-800 p-2 text-left" onclick={() => { const id = crypto.randomUUID(); saved = [...saved, { id, name: 'Untitled graph', settings: structuredClone($state.snapshot(settings)) }]; active = id }}>+ New graph</button>
          {#each saved as view, i (view.id)}
            <div class="mt-2 rounded p-1 {active === view.id ? 'ring-1 ring-violet-500' : ''}">
              <input aria-label={'Graph name ' + (i + 1)} class="w-full rounded bg-neutral-900 p-2" value={view.name} oninput={(e) => { const name = e.currentTarget.value; saved = saved.map((v) => (v.id === view.id ? { ...v, name } : v)) }} onkeydown={(e) => { if (e.key === 'Enter') e.currentTarget.blur() }} />
              <button type="button" class="px-2 py-1 text-violet-300" onclick={() => { active = view.id; settings = view.settings; resetToken++ }}>Open saved view</button>
              <button type="button" aria-label={'Remove saved graph ' + view.name} class="float-right px-2 py-1" onclick={() => { saved = saved.filter((v) => v.id !== view.id); if (active === view.id) active = null }}>×</button>
            </div>
          {/each}
        </aside>
      {/if}
    </div>
    <footer class="knowledge-status"><span>{graph.nodes.length} items · {graph.links.length} links</span></footer>
  </div>
</div>
