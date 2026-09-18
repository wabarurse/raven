<script lang="ts">
  // Global spotlight search (WAB-9). Option+Space or Cmd/Ctrl+K opens it; it
  // searches every linkable entity and jumps to it. Arrows move, Enter opens,
  // Escape closes.
  import { app } from '../lib/appState.svelte'
  import { searchableGroups, useHnotes, useNotes } from '../lib/data.svelte'
  import type { EntityType } from '@notes-engine/types'

  const TYPE_LABEL: Partial<Record<EntityType, string>> = { note: 'Note', hnote: 'Handwritten' }
  const notes = useNotes()
  const hnotes = useHnotes()
  let query = $state('')
  let activeIndex = $state(0)
  let list: HTMLDivElement | undefined = $state()
  let input: HTMLInputElement | undefined = $state()

  const results = $derived.by(() => {
    const q = query.trim().toLowerCase()
    return searchableGroups(notes.data ?? [], hnotes.data ?? [])
      .flatMap(({ type, items }) => items.map((item) => ({ type, ...item })))
      .filter((r) => (q ? r.label.toLowerCase().includes(q) : true))
      .slice(0, 50)
  })

  $effect(() => { input?.focus() })
  $effect(() => { activeIndex = Math.min(activeIndex, Math.max(0, results.length - 1)) })
  $effect(() => { list?.querySelector<HTMLElement>(`[data-index="${activeIndex}"]`)?.scrollIntoView({ block: 'nearest' }) })

  function onkeydown(e: KeyboardEvent) {
    if (e.key === 'ArrowDown') { e.preventDefault(); activeIndex = Math.min(activeIndex + 1, results.length - 1) }
    else if (e.key === 'ArrowUp') { e.preventDefault(); activeIndex = Math.max(activeIndex - 1, 0) }
    else if (e.key === 'Enter') { e.preventDefault(); const r = results[activeIndex]; if (r) app.openEntity(r.type, r.id) }
    else if (e.key === 'Escape') { e.preventDefault(); app.spotlightOpen = false }
  }
</script>

<div class="fixed inset-0 z-[100] flex items-start justify-center bg-black/50 pt-[15vh]" role="presentation" onclick={() => (app.spotlightOpen = false)}>
  <div class="flex max-h-[60vh] w-[560px] max-w-[90vw] flex-col overflow-hidden rounded-xl border border-neutral-800 bg-neutral-900 shadow-2xl" role="dialog" aria-label="Spotlight" tabindex="-1" onclick={(e) => e.stopPropagation()} onkeydown={() => {}}>
    <div class="border-b border-neutral-800 px-4 py-3">
      <input bind:this={input} bind:value={query} {onkeydown} aria-label="Search everything" placeholder="Search notes and handwritten notes..." class="w-full bg-transparent text-base text-neutral-100 outline-none placeholder:text-neutral-600" />
    </div>
    <div bind:this={list} class="flex-1 overflow-y-auto p-2">
      {#if results.length === 0}
        <p class="px-2 py-6 text-center text-sm text-neutral-600">No matches</p>
      {:else}
        {#each results as r, i (r.type + '-' + r.id)}
          <button type="button" data-index={i} data-active={i === activeIndex} onclick={() => app.openEntity(r.type, r.id)} onmousemove={() => (activeIndex = i)}
            class="flex w-full items-center justify-between gap-3 rounded-md px-3 py-2 text-left {i === activeIndex ? 'bg-neutral-800' : 'hover:bg-neutral-800/60'}">
            <span class="truncate text-sm text-neutral-200">{r.label}</span>
            <span class="shrink-0 rounded bg-neutral-800 px-1.5 py-0.5 text-[10px] uppercase tracking-wider text-neutral-500">{TYPE_LABEL[r.type] ?? r.type}</span>
          </button>
        {/each}
      {/if}
    </div>
    <div class="flex items-center gap-3 border-t border-neutral-800 px-4 py-2 text-[11px] text-neutral-600"><span>↑↓ to navigate</span><span>↵ to open</span><span>esc to close</span></div>
  </div>
</div>
