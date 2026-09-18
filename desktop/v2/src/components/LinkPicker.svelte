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

<div class="fixed inset-0 z-50 flex items-center justify-center bg-black/50" role="presentation" onclick={onclose}>
  <div class="flex max-h-[70vh] w-[420px] flex-col rounded-lg border border-neutral-800 bg-neutral-900 shadow-xl" role="dialog" aria-label="Link picker" tabindex="-1" onclick={(e) => e.stopPropagation()} onkeydown={(e) => { if (e.key === 'Escape') onclose() }}>
    <div class="border-b border-neutral-800 px-4 py-3">
      <input bind:this={input} bind:value={query} aria-label="Search entities to link" placeholder="Search notes and handwritten notes..." class="w-full rounded bg-neutral-800 px-3 py-1.5 text-sm text-neutral-200 outline-none placeholder:text-neutral-600 focus:ring-1 focus:ring-neutral-600" />
    </div>
    {#if (existing.data ?? []).length > 0}
      <div class="border-b border-neutral-800 px-2 py-2">
        <p class="px-2 pb-1 text-xs font-semibold uppercase tracking-wider text-neutral-500">Linked</p>
        {#each existing.data ?? [] as link (link.id)}
          {@const o = other(link)}
          <div class="flex items-center justify-between rounded px-2 py-1 hover:bg-neutral-800">
            <span class="truncate text-sm text-neutral-300">{labelFor(searchable, o.type, o.id)}</span>
            <button type="button" onclick={() => deleteLink.mutate(link.id)} class="ml-2 rounded p-0.5 text-neutral-500 hover:text-red-400" title="Remove link" aria-label="Remove link">×</button>
          </div>
        {/each}
      </div>
    {/if}
    <div class="flex-1 overflow-y-auto p-2">
      {#if results.length === 0}
        <p class="px-2 py-4 text-center text-xs text-neutral-600">No matches</p>
      {:else}
        {#each results as r (r.type + '-' + r.id)}
          <button type="button" onclick={() => pick(r.type, r.id)} class="block w-full truncate rounded px-2 py-1.5 text-left text-sm text-neutral-300 hover:bg-neutral-800">{r.label}<span class="ml-1.5 text-xs text-neutral-600">{r.type}</span></button>
        {/each}
      {/if}
    </div>
  </div>
</div>
