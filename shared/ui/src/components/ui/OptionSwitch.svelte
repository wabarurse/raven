<script lang="ts">
  // A labelled on/off row inside an options popover. Unlike a MenuItem it
  // does not close the menu: the user flips it and keeps looking.
  import type { LucideIcon } from '@lucide/svelte'
  import { menuContext } from './Menu.svelte'

  let { label, checked, onchange, disabled = false, icon: Icon, closes = false }: {
    label: string
    checked: boolean
    onchange: (next: boolean) => void
    disabled?: boolean
    icon?: LucideIcon
    /** Close the menu after flipping — for a switch that changes the layout (e.g. a split pane) rather than a setting. */
    closes?: boolean
  } = $props()
  const menu = menuContext()

  function flip() {
    onchange(!checked)
    if (closes) menu?.close()
  }
</script>

<button type="button" role="switch" aria-checked={checked} aria-label={label} {disabled} class="knowledge-option-row" onclick={flip}>
  {#if Icon}<Icon size={14} />{/if}<span>{label}</span><i class="knowledge-option-pill" aria-hidden="true"></i>
</button>
