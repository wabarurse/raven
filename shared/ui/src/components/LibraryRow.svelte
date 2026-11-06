<script lang="ts">
  import type { Snippet } from 'svelte'
  import type { TransitionConfig } from 'svelte/transition'
  import { Bookmark } from '@lucide/svelte'
  import RowActions, { type RowAction } from './ui/RowActions.svelte'

  /**
   * On the phone's full-width list a row that arrives (first load, a pull
   * that brings new notes) fades in rather than popping. An intro, not a CSS
   * animation: it plays once when the row is created and never again when a
   * refetch re-sorts it (a CSS animation restarts every time the row moves).
   */
  const arrive = (node: Element): TransitionConfig =>
    node.closest('.knowledge-files.is-full') && !matchMedia('(prefers-reduced-motion: reduce)').matches
      ? { duration: 180, css: (t) => `opacity: ${t}` }
      : { duration: 0 }
  let { title, selected = false, bookmarked = false, date, onselect, actions = [], children, trailing }: {
    title: string; selected?: boolean; bookmarked?: boolean; date?: string; onselect: () => void
    actions?: RowAction[]; children?: Snippet; trailing?: Snippet
  } = $props()
</script>

<div class="knowledge-file-row {selected ? 'is-selected' : ''}" style="padding-left: 12px" in:arrive|global>
  <button type="button" class="knowledge-file-name" title={title} aria-current={selected ? 'true' : undefined} onclick={onselect}>
    {#if bookmarked}<Bookmark size={11} fill="currentColor" />{/if}<span>{title}</span>
    {@render children?.()}
  </button>
  {#if date}<span class="knowledge-file-meta">{new Date(date).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })}</span>{/if}
  {@render trailing?.()}
  <RowActions name={title} {actions} />
</div>
