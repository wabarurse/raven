<script lang="ts">
  // The graph, as a tab in the shared tab strip (NoteScreen hosts it): every
  // note, handwritten note and attachment with their links (or the notes-only
  // / local graph around one note), with Obsidian-style filters, colour
  // groups, display and force settings and saved views in the options
  // popover.
  import { ExternalLink, Maximize, Network, Plus, RotateCcw, Search, SlidersHorizontal, X } from '@lucide/svelte'
  import { buildGraph, normalizeGraphSettings, parseGraphViews, type GraphSettings, type SavedGraph } from '@graph/model'
  import { buildNoteIndex, noteAttachmentReferences } from '@notes-engine/knowledge'
  import type { EntityType } from '@notes-engine/types'
  import { untrack } from 'svelte'
  import { app } from '../../lib/appState.svelte'
  import { createNote, useFiles, useHnotes, useLinks, useNotes } from '../../lib/data.svelte'
  import { platform } from '../../lib/platform'
  import { copySubgraphLink, openGraphLink } from '../../lib/shareLinks'
  import { readString, removeKey, writeJson } from '../../lib/storage'
  import Menu from '../../components/ui/Menu.svelte'
  import OptionSection from '../../components/ui/OptionSection.svelte'
  import OptionSlider from '../../components/ui/OptionSlider.svelte'
  import OptionSwitch from '../../components/ui/OptionSwitch.svelte'
  import Segmented from '../../components/ui/Segmented.svelte'
  import ForceGraph from './ForceGraph.svelte'

  /** "Local graph" from a note: focus the graph on it. A new `token` re-applies the same target. */
  let { focus }: { focus?: { target: string; token: number } } = $props()

  const KEY = 'twozero.saved-graphs'
  function loadSettings(): GraphSettings {
    let value: unknown
    try { value = JSON.parse(readString('twozero.graph.settings') ?? 'null') } catch { value = null }
    const settings = normalizeGraphSettings(value)
    const focus = readString('twozero.graph.pending-focus')
    return focus ? { ...settings, scope: 'notes' as const, focus, orphans: true, query: '' } : settings
  }

  let settings = $state(loadSettings())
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
  let appliedFocus = $state(0)
  $effect(() => {
    if (!focus || focus.token === appliedFocus) return
    appliedFocus = focus.token
    untrack(() => { patch({ scope: 'notes', focus: focus.target, orphans: true, query: '' }); resetToken++ })
  })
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
    ...(hnotes.data ?? []).map((note) => ({ type: 'hnote', id: note.id, label: note.title ?? 'untitled' })),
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
    void platform().contextMenu([{ text: 'copy link', action: () => void copySubgraphLink(note) }])
  }

  type Toggle = 'incoming' | 'outgoing' | 'neighbors' | 'orphans' | 'existingOnly' | 'tags' | 'attachments' | 'arrows'
  type Slider = 'depth' | 'labels' | 'nodeSize' | 'linkWidth' | 'repel'
  const title = $derived(settings.focus ? 'local graph' : 'graph view')
</script>

{#snippet toggle(key: Toggle, label: string)}
  <OptionSwitch {label} checked={!!settings[key]} onchange={(on) => patch({ [key]: on })} />
{/snippet}

{#snippet slider(key: Slider, label: string, min: number, max: number, step: number)}
  <OptionSlider {label} value={settings[key]} {min} {max} {step} onchange={(v) => patch({ [key]: v })} format={(v) => v.toFixed(key === 'depth' || key === 'repel' ? 0 : 2)} />
{/snippet}

<div class="knowledge-note-pane">
    <header class="knowledge-note-navigation">
      <span class="knowledge-breadcrumb">{title}</span>
      <button type="button" class="knowledge-icon" title="recenter" aria-label="recenter" onclick={() => resetToken++}><Maximize size={16} /></button>
      <button type="button" class="knowledge-icon" title="open the read-only graph — note names are hidden" aria-label="open in browser" onclick={() => void openGraphLink()}><ExternalLink size={16} /></button>
      <!-- Graph settings (picked from 6 mockups, 2026-10-06, option A): the same
           options popover and parts as the note's ⋯ menu. -->
      <Menu label="graph settings" title="graph settings" class="knowledge-icon" contentClass="knowledge-options">
        {#snippet trigger()}<SlidersHorizontal size={16} />{/snippet}
        <OptionSection label="scope" />
        <Segmented class="is-full" label="graph scope" options={[{ value: 'all', label: 'everything' }, { value: 'notes', label: 'notes only' }]} value={settings.scope} onchange={(scope) => patch({ scope, focus: '', orphans: scope === 'notes' })} />
        <div class="knowledge-option-field"><Search size={13} /><input aria-label="search graph" placeholder="filter by name or tag:topic" value={settings.query} oninput={(e) => patch({ query: e.currentTarget.value })} /></div>
        <div class="knowledge-option-field"><Network size={13} /><select aria-label="local graph focus" value={settings.focus} onchange={(e) => patch({ focus: e.currentTarget.value })}><option value="">global graph</option>{#each notes.data ?? [] as n (n.id)}<option value={n.id}>around: {n.title}</option>{/each}</select></div>
        {#if settings.focus}{@render slider('depth', 'depth', 1, 5, 1)}{@render toggle('incoming', 'incoming links')}{@render toggle('outgoing', 'outgoing links')}{@render toggle('neighbors', 'neighbor links')}{/if}
        <OptionSection label="filters" />
        {@render toggle('orphans', 'orphans')}{@render toggle('existingOnly', 'existing notes only')}{@render toggle('tags', 'tags')}{@render toggle('attachments', 'attachments')}
        <OptionSection label="groups" />
        {#each settings.groups as group, i (i)}
          <div class="knowledge-option-group">
            <input aria-label={'group color ' + (i + 1)} type="color" value={group.color} oninput={(e) => { const value = e.currentTarget.value; patch({ groups: settings.groups.map((g, j) => (j === i ? { ...g, color: value } : g)) }) }} />
            <input aria-label={'group query ' + (i + 1)} type="text" value={group.query} placeholder="name or tag:topic" oninput={(e) => { const value = e.currentTarget.value; patch({ groups: settings.groups.map((g, j) => (j === i ? { ...g, query: value } : g)) }) }} />
            <button type="button" class="knowledge-icon" aria-label="remove group" onclick={() => patch({ groups: settings.groups.filter((_, j) => i !== j) })}><X size={13} /></button>
          </div>
        {/each}
        <button type="button" class="knowledge-option-row is-accent" onclick={() => patch({ groups: [...settings.groups, { query: '', color: '#a78bfa' }] })}><Plus size={14} /><span>add group</span></button>
        <OptionSection label="display" />
        {@render toggle('arrows', 'arrows')}{@render slider('labels', 'labels', 0, 2, 0.1)}{@render slider('nodeSize', 'node size', 0.5, 3, 0.1)}{@render slider('linkWidth', 'link thickness', 0.5, 3, 0.1)}
        <OptionSection label="forces" />
        {@render slider('repel', 'repulsion', 20, 800, 10)}
        <OptionSection label="saved views" />
        {#each saved as view, i (view.id)}
          <div class="knowledge-option-group" class:is-active={active === view.id}>
            <input aria-label={'graph name ' + (i + 1)} type="text" value={view.name} oninput={(e) => { const name = e.currentTarget.value; saved = saved.map((v) => (v.id === view.id ? { ...v, name } : v)) }} />
            <button type="button" class="knowledge-icon" aria-label={'open saved graph ' + view.name} title="open saved view" onclick={() => { active = view.id; settings = view.settings; resetToken++ }}><Network size={13} /></button>
            <button type="button" class="knowledge-icon" aria-label={'remove saved graph ' + view.name} title="remove" onclick={() => { saved = saved.filter((v) => v.id !== view.id); if (active === view.id) active = null }}><X size={13} /></button>
          </div>
        {/each}
        <button type="button" class="knowledge-option-row is-accent" onclick={() => { const id = crypto.randomUUID(); saved = [...saved, { id, name: 'untitled graph', settings: structuredClone($state.snapshot(settings)) }]; active = id }}><Plus size={14} /><span>new graph</span></button>
        <button type="button" class="knowledge-option-row" onclick={() => { patch(normalizeGraphSettings({ scope: settings.scope, orphans: settings.scope === 'notes' })); resetToken++ }}><RotateCcw size={14} /><span>restore default settings</span></button>
      </Menu>
    </header>
    {#if partial}<p role="status" class="px-4 py-2 text-xs text-amber-200">some online items are unavailable. local note links remain available.</p>{/if}
    <div class="knowledge-graph-canvas">
      {#if graph.nodes.length}
        <ForceGraph nodes={graph.nodes} links={graph.links} display={settings} {resetToken} onNodeClick={open} onNodeRightClick={nodeMenu} />
      {:else}
        <div class="knowledge-empty">{settings.query || settings.scope === 'notes' ? 'no notes match these graph filters.' : 'no linked items yet. link items to see them in the graph.'}</div>
      {/if}
    </div>
    <footer class="knowledge-status"><span>{graph.nodes.length} items · {graph.links.length} links</span></footer>
</div>
