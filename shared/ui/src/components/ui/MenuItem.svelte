<script lang="ts">
  import type { Snippet } from 'svelte'
  import { menuContext } from './Menu.svelte'

  let { onselect, disabled = false, destructive = false, children }: { onselect: () => void; disabled?: boolean; destructive?: boolean; children: Snippet } = $props()

  const menu = menuContext()

  function select() {
    if (disabled) return
    menu?.close()
    onselect()
  }
</script>

<div
  role="menuitem"
  tabindex="-1"
  aria-disabled={disabled}
  data-disabled={disabled ? '' : undefined}
  class="relative flex cursor-pointer select-none items-center gap-2 rounded px-2 py-1.5 text-sm outline-none transition-colors hover:bg-neutral-800 focus:bg-neutral-800 data-[disabled]:pointer-events-none data-[disabled]:opacity-50 {destructive ? 'text-red-400 hover:bg-red-500/10 focus:bg-red-500/10 focus:text-red-400' : ''}"
  onclick={select}
  onkeydown={(event) => { if (event.key === 'Enter' || event.key === ' ') { event.preventDefault(); select() } }}
>{@render children()}</div>
