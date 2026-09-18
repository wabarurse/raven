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
  // Keep the highlighted row in range as the result set changes.
  $effect(() => { activeIndex = Math.min(activeIndex, Math.max(0, results.length - 1)) })
  $effect(() => { list?.querySelector<HTMLElement>(`[data-index="${activeIndex}"]`)?.scrollIntoView({ block: 'nearest' }) })

  function onkeydown(e: KeyboardEvent) {
    if (e.key === 'ArrowDown') { e.preventDefault(); activeIndex = Math.min(activeIndex + 1, results.length - 1) }
    else if (e.key === 'ArrowUp') { e.preventDefault(); activeIndex = Math.max(activeIndex - 1, 0) }
    else if (e.key === 'Enter') { e.preventDefault(); const r = results[activeIndex]; if (r) app.openEntity(r.type, r.id) }
    else if (e.key === 'Escape') { e.preventDefault(); app.spotlightOpen = false }
  }
</script>

<div class="overlay" role="presentation" onmousedown={() => (app.spotlightOpen = false)}>
  <div class="palette" role="dialog" aria-label="Spotlight" tabindex="-1" onmousedown={(e) => e.stopPropagation()}>
    <div class="palette-input">
      <input bind:this={input} bind:value={query} {onkeydown} aria-label="Search everything" placeholder="search notes and handwritten notes…" autocomplete="off" data-1p-ignore data-lpignore="true" />
    </div>
    <div bind:this={list} class="palette-results">
      {#if results.length === 0}
        <p class="empty-state">no matches</p>
      {:else}
        {#each results as r, i (r.type + '-' + r.id)}
          <button type="button" data-index={i} class="palette-row" class:active={i === activeIndex} onclick={() => app.openEntity(r.type, r.id)} onmousemove={() => (activeIndex = i)}>
            <span class="path">{r.label}</span>
            <span class="badge">{TYPE_LABEL[r.type] ?? r.type}</span>
          </button>
        {/each}
      {/if}
    </div>
    <div class="footer-bar"><span>↑↓ to navigate</span><span>↵ to open</span><span>esc to close</span></div>
  </div>
</div>
