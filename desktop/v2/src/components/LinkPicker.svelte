<script lang="ts">
  // Link the current entity to any other note or handwritten note (v1
  // LinkPicker): existing links with a remove button, suggestions by degree.
  import { compareByDegree, entityDegrees } from '@graph/degree'
  import type { EntityType } from '@notes-engine/types'
  import { createLink, deleteLink, labelFor, searchableGroups, useHnotes, useLinks, useLinksForEntity, useNotes } from '../lib/data.svelte'

  let { entityType, entityId, onclose }: { entityType: EntityType; entityId: string; onclose: () => void } = $props()

  let query = $state('')
  const notes = useNotes()
  const hnotes = useHnotes()
  const links = useLinks()
  const existing = useLinksForEntity(() => ({ type: entityType, id: entityId }))
  const searchable = $derived(searchableGroups(notes.data ?? [], hnotes.data ?? []))
  const other = (link: { entityAId: string; entityAType: EntityType; entityBId: string; entityBType: EntityType }) =>
    link.entityAId === entityId ? { type: link.entityBType, id: link.entityBId } : { type: link.entityAType, id: link.entityAId }
  const linked = $derived(new Set((existing.data ?? []).map((link) => { const o = other(link); return `${o.type}:${o.id}` })))
  const degrees = $derived(entityDegrees(links.data ?? []))
  const results = $derived(
    searchable
      .flatMap(({ type, items }) => items
        .filter((item) => item.id !== entityId || type !== entityType)
        .filter((item) => !linked.has(`${type}:${item.id}`))
        .filter((item) => item.label.toLowerCase().includes(query.toLowerCase()))
        .map((item) => ({ type, ...item })))
      .sort((a, b) => compareByDegree(degrees, a, b)),
  )

  function pick(targetType: EntityType, targetId: string) {
    createLink.mutate({ entity_a_type: entityType, entity_a_id: entityId, entity_b_type: targetType, entity_b_id: targetId })
    query = ''
  }
  let input: HTMLInputElement | undefined = $state()
  $effect(() => { input?.focus() })
</script>

<div class="knowledge-quick-backdrop" role="presentation" onmousedown={onclose}>
  <div class="knowledge-quick" role="dialog" aria-label="Link picker" tabindex="-1" onmousedown={(e) => e.stopPropagation()} onkeydown={(e) => { if (e.key === 'Escape') onclose() }}>
    <div class="knowledge-quick-input">
      <input bind:this={input} bind:value={query} aria-label="Search entities to link" placeholder="Search notes and handwritten notes..." />
    </div>
    {#if (existing.data ?? []).length > 0}
      <div class="knowledge-quick-section">Linked</div>
      {#each existing.data ?? [] as link (link.id)}
        {@const o = other(link)}
        <div class="knowledge-quick-linked">
          <span>{labelFor(searchable, o.type, o.id)}</span>
          <button type="button" class="knowledge-icon" onclick={() => deleteLink.mutate(link.id)} title="Remove link" aria-label="Remove link">×</button>
        </div>
      {/each}
      <div class="knowledge-quick-section">Add a link</div>
    {/if}
    <div class="knowledge-quick-results">
      {#if results.length === 0}
        <p class="knowledge-quick-empty">No matches</p>
      {:else}
        {#each results as r (r.type + '-' + r.id)}
          <button type="button" class="knowledge-quick-row" onclick={() => pick(r.type, r.id)}><span>{r.label}</span><span class="knowledge-quick-kind">{r.type}</span></button>
        {/each}
      {/if}
    </div>
    <footer><span>↵ or click to link</span><span>esc to close</span></footer>
  </div>
</div>
