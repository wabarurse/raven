<script lang="ts" generics="T extends string">
  // A segmented control: one of a few values, every option visible at once.
  // Icons optional; a segment with an icon and no label shows the icon alone.
  import type { LucideIcon } from '@lucide/svelte'

  let { label, options, value, onchange, class: className = '' }: {
    label: string
    options: readonly { value: T; label: string; icon?: LucideIcon }[]
    value: T
    onchange: (next: T) => void
    class?: string
  } = $props()
</script>

<div class="knowledge-seg {className}" role="radiogroup" aria-label={label}>
  {#each options as option (option.value)}
    <button type="button" role="radio" aria-checked={value === option.value} aria-label={option.label} title={option.label} onclick={() => onchange(option.value)}>
      {#if option.icon}<option.icon size={13} />{/if}{option.label}
    </button>
  {/each}
</div>
