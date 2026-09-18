<script lang="ts">
  // Link the current entity to any other note or handwritten note; lists the
  // existing links with a remove button. Suggestions rank by link degree.
  import { X } from '@lucide/svelte'
  import { compareByDegree, entityDegrees } from '@graph/degree'
  import type { EntityType } from '@notes-engine/types'
  import Dialog from './ui/Dialog.svelte'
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
</script>

<Dialog label="Link picker" title="link" {onclose}>
  <input bind:value={query} aria-label="Search entities to link" placeholder="search notes and handwritten notes…" autocomplete="off" data-1p-ignore data-lpignore="true" />
  {#if (existing.data ?? []).length > 0}
    <div class="list-heading">linked <span class="count">{existing.data?.length}</span></div>
    {#each existing.data ?? [] as link (link.id)}
      {@const o = other(link)}
      <div class="picker-row">
        <span class="path">{labelFor(searchable, o.type, o.id)}</span>
        <button type="button" class="icon-button" title="Remove link" aria-label="Remove link" onclick={() => deleteLink.mutate(link.id)}><X size={12} /></button>
      </div>
    {/each}
  {/if}
  <div class="picker-results">
    {#if results.length === 0}
      <p class="empty-state">no matches</p>
    {:else}
      {#each results as r (r.type + '-' + r.id)}
        <button type="button" class="picker-row picker-pick" onclick={() => pick(r.type, r.id)}><span class="path">{r.label}</span><span class="muted">{r.type}</span></button>
      {/each}
    {/if}
  </div>
</Dialog>
