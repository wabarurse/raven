<script lang="ts">
  // Global spotlight search (WAB-9). Option+Space or Cmd/Ctrl+K opens it; it
  // searches every linkable entity and jumps to it. Arrows move, Enter opens,
  // Escape closes.
  import { app } from '../lib/appState.svelte'
  import { searchableGroups, useHnotes, useNotes } from '../lib/data.svelte'
  import type { EntityType } from '@notes-engine/types'

  const TYPE_LABEL: Partial<Record<EntityType, string>> = { note: 'note', hnote: 'handwritten' }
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

<div class="knowledge-quick-backdrop" role="presentation" onmousedown={() => (app.spotlightOpen = false)}>
  <div class="knowledge-quick" role="dialog" aria-label="spotlight" tabindex="-1" onmousedown={(e) => e.stopPropagation()}>
    <div class="knowledge-quick-input">
      <input bind:this={input} bind:value={query} {onkeydown} aria-label="search everything" placeholder="search notes and handwritten notes..." />
    </div>
    <div bind:this={list} class="knowledge-quick-results">
      {#if results.length === 0}
        <p class="knowledge-quick-empty">no matches</p>
      {:else}
        {#each results as r, i (r.type + '-' + r.id)}
          <button type="button" data-index={i} data-active={i === activeIndex} class="knowledge-quick-row {i === activeIndex ? 'is-active' : ''}" onclick={() => app.openEntity(r.type, r.id)} onmousemove={() => (activeIndex = i)}>
            <span>{r.label}</span><span class="knowledge-quick-kind">{TYPE_LABEL[r.type] ?? r.type}</span>
          </button>
        {/each}
      {/if}
    </div>
    <footer><span>↑↓ to navigate</span><span>↵ to open</span><span>esc to close</span></footer>
  </div>
</div>
