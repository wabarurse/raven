<script lang="ts">
  import type { Snippet } from 'svelte'
  import { menuContext } from './Menu.svelte'

  let {
    onselect,
    disabled = false,
    danger = false,
    checked,
    children,
  }: { onselect: () => void; disabled?: boolean; danger?: boolean; checked?: boolean; children: Snippet } = $props()

  const menu = menuContext()

  function select() {
    if (disabled) return
    menu?.close()
    onselect()
  }
</script>

<button
  type="button"
  role={checked === undefined ? 'menuitem' : 'menuitemradio'}
  aria-checked={checked}
  aria-disabled={disabled}
  tabindex="-1"
  class="menu-item"
  class:danger-text={danger}
  onclick={select}
>{@render children()}</button>
