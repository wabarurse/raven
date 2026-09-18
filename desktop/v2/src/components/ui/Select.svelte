<script lang="ts">
  // The style's select (terminal-dark-ui select.tsx, in Svelte): a combobox
  // button that opens a listbox drawn with the sheet's tokens instead of the
  // OS popup. ArrowDown/Enter opens, arrows + Home/End move, printable keys
  // do typeahead, Enter picks, Escape closes and refocuses, Tab closes.
  import { Check, ChevronDown } from '@lucide/svelte'
  import { tick } from 'svelte'

  export type Option = { value: string; label: string; hint?: string }

  let {
    label,
    value,
    options,
    onchange,
    showLabel = true,
    class: className = '',
  }: { label: string; value: string; options: readonly Option[]; onchange: (value: string) => void; showLabel?: boolean; class?: string } = $props()

  const TYPEAHEAD_RESET_MS = 900
  const listId = `select-${Math.random().toString(36).slice(2)}`
  let open = $state(false)
  let active = $state(0)
  let trigger: HTMLButtonElement | undefined = $state()
  let menu: HTMLDivElement | undefined = $state()
  let typed = { text: '', at: 0 }
  const selected = $derived(options.find((option) => option.value === value))

  function close(focus: boolean) {
    open = false
    if (focus) trigger?.focus()
  }

  async function show() {
    active = Math.max(0, options.findIndex((option) => option.value === value))
    open = true
    await tick()
    const box = trigger?.getBoundingClientRect()
    if (box && menu) {
      menu.style.left = `${box.left}px`
      menu.style.top = `${box.bottom + 2}px`
      menu.style.minWidth = `${box.width}px`
      menu.style.maxHeight = `${Math.max(120, window.innerHeight - box.bottom - 24)}px`
    }
  }

  $effect(() => {
    if (!open) return
    const dismiss = (event: MouseEvent) => {
      const target = event.target as Node
      if (!menu?.contains(target) && !trigger?.contains(target)) open = false
    }
    document.addEventListener('mousedown', dismiss)
    return () => document.removeEventListener('mousedown', dismiss)
  })

  $effect(() => {
    if (open) menu?.querySelector(`[data-index="${active}"]`)?.scrollIntoView({ block: 'nearest' })
  })

  function choose(index: number) {
    const option = options[index]
    if (option) onchange(option.value)
    close(true)
  }

  function onkeydown(event: KeyboardEvent) {
    if (!open && (event.key === 'ArrowDown' || event.key === 'Enter')) { event.preventDefault(); void show(); return }
    if (!open) return
    if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); close(true); return }
    if (event.key === 'Tab') { open = false; return }
    if (event.key === 'Enter') { event.preventDefault(); choose(active); return }
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault()
      active = Math.min(options.length - 1, Math.max(0, active + (event.key === 'ArrowDown' ? 1 : -1)))
      return
    }
    if (event.key === 'Home' || event.key === 'End') { event.preventDefault(); active = event.key === 'Home' ? 0 : options.length - 1; return }
    if (event.key.length === 1) {
      const now = Date.now()
      const text = (now - typed.at < TYPEAHEAD_RESET_MS ? typed.text : '') + event.key.toLowerCase()
      typed = { text, at: now }
      const match = options.findIndex((option) => option.label.toLowerCase().startsWith(text))
      if (match >= 0) active = match
    }
  }
</script>

<div class="select {className}">
  {#if showLabel}<span class="select-label">{label}</span>{/if}
  <button
    bind:this={trigger}
    type="button"
    class="select-trigger"
    role="combobox"
    aria-label={label}
    aria-expanded={open}
    aria-controls={listId}
    aria-haspopup="listbox"
    onclick={() => (open ? close(false) : show())}
    {onkeydown}
  >
    <span class="path">{selected?.label ?? value}</span>
    <ChevronDown size={12} />
  </button>
  {#if open}
    <div bind:this={menu} id={listId} role="listbox" aria-label={label} class="select-menu" tabindex="-1">
      {#each options as option, index (option.value)}
        <div
          role="option"
          tabindex="-1"
          data-index={index}
          aria-selected={option.value === value}
          class={index === active ? 'select-option active' : 'select-option'}
          onmouseenter={() => (active = index)}
          onmousedown={(event) => { event.preventDefault(); choose(index) }}
        >
          <Check size={12} style="visibility: {option.value === value ? 'visible' : 'hidden'}" />
          <span class="path">{option.label}</span>
          {#if option.hint}<span class="muted">{option.hint}</span>{/if}
        </div>
      {/each}
    </div>
  {/if}
</div>
