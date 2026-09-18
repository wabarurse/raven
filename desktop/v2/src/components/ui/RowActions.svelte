<script lang="ts" module>
  import type { Component } from 'svelte'
  export type RowAction = {
    label: string
    icon?: Component<{ size?: number }>
    onselect: () => void
    destructive?: boolean
    /** Draw a divider above this item (groups destructive actions off on their own). */
    separatorBefore?: boolean
  }
</script>

<script lang="ts">
  // The "…" overflow menu at the end of a sidebar row (v1 ui/row-actions):
  // hidden until the row is hovered or the trigger takes focus.
  import { Ellipsis } from '@lucide/svelte'
  import Menu from './Menu.svelte'
  import MenuItem from './MenuItem.svelte'
  import MenuSeparator from './MenuSeparator.svelte'

  let { name, actions }: { name: string; actions: RowAction[] } = $props()
</script>

{#if actions.length}
  <Menu label={'Actions for ' + name} class="knowledge-icon knowledge-file-more">
    {#snippet trigger()}<Ellipsis size={14} />{/snippet}
    {#each actions as action (action.label)}
      {#if action.separatorBefore}<MenuSeparator />{/if}
      <MenuItem onselect={action.onselect} destructive={action.destructive}>
        {#if action.icon}<action.icon size={14} />{/if}{action.label}
      </MenuItem>
    {/each}
  </Menu>
{/if}
