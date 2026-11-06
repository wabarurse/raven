<script lang="ts">
  import type { Snippet } from 'svelte'
  import { Bookmark } from '@lucide/svelte'
  import RowActions, { type RowAction } from './ui/RowActions.svelte'
  let { title, selected = false, bookmarked = false, date, onselect, actions = [], children, trailing }: {
    title: string; selected?: boolean; bookmarked?: boolean; date?: string; onselect: () => void
    actions?: RowAction[]; children?: Snippet; trailing?: Snippet
  } = $props()
</script>

<div class="knowledge-file-row {selected ? 'is-selected' : ''}" style="padding-left: 12px">
  <button type="button" class="knowledge-file-name" title={title} aria-current={selected ? 'true' : undefined} onclick={onselect}>
    {#if bookmarked}<Bookmark size={11} fill="currentColor" />{/if}<span>{title}</span>
    {@render children?.()}
  </button>
  {#if date}<span class="knowledge-file-meta">{new Date(date).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })}</span>{/if}
  {@render trailing?.()}
  <RowActions name={title} {actions} />
</div>
