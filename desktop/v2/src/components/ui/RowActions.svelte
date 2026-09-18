<script lang="ts" module>
  import type { Component } from 'svelte'
  export type RowAction = {
    label: string
    icon?: Component<{ size?: number }>
    onselect: () => void
    danger?: boolean
    /** Draw a divider above this item (groups destructive actions off on their own). */
    separatorBefore?: boolean
  }
</script>

<script lang="ts">
  // The "…" overflow menu at the end of a list row; hidden until the row is
  // hovered or the trigger takes focus, so the list stays quiet at rest.
  import { Ellipsis } from '@lucide/svelte'
  import Menu from './Menu.svelte'
  import MenuItem from './MenuItem.svelte'
  import MenuSeparator from './MenuSeparator.svelte'

  let { name, actions }: { name: string; actions: RowAction[] } = $props()
</script>

{#if actions.length}
  <Menu label={'Actions for ' + name} class="icon-button row-more" align="end">
    {#snippet trigger()}<Ellipsis size={14} />{/snippet}
    {#each actions as action (action.label)}
      {#if action.separatorBefore}<MenuSeparator />{/if}
      <MenuItem onselect={action.onselect} danger={action.danger}>
        {#if action.icon}<action.icon size={13} />{/if}{action.label}
      </MenuItem>
    {/each}
  </Menu>
{/if}
