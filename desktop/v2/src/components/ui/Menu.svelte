<script lang="ts" module>
  import { getContext } from 'svelte'

  const KEY = Symbol('menu')
  export type MenuContext = { close: (focusTrigger?: boolean) => void }
  export const menuContext = () => getContext<MenuContext | undefined>(KEY)
</script>

<script lang="ts">
  // A dropdown of actions (role=menu) drawn with the style's popover tokens.
  // Arrow keys move between items, Escape closes and refocuses the trigger,
  // Tab or a click outside closes it.
  import { setContext, tick, type Snippet } from 'svelte'

  let {
    label,
    title,
    class: className = 'icon-button',
    align = 'start',
    trigger,
    children,
  }: {
    label: string
    title?: string
    class?: string
    align?: 'start' | 'end'
    trigger: Snippet
    children: Snippet
  } = $props()

  let open = $state(false)
  let button: HTMLButtonElement | undefined = $state()
  let menu: HTMLDivElement | undefined = $state()

  const items = () => [...(menu?.querySelectorAll<HTMLElement>('[role^="menuitem"]:not([aria-disabled="true"])') ?? [])]

  function close(focusTrigger = false) {
    open = false
    if (focusTrigger) button?.focus()
  }
  setContext<MenuContext>(KEY, { close })

  async function show(focusFirst = false) {
    open = true
    await tick()
    if (!button || !menu) return
    const box = button.getBoundingClientRect()
    const width = menu.offsetWidth
    const left = align === 'end' ? box.right - width : box.left
    menu.style.left = `${Math.max(4, Math.min(left, window.innerWidth - width - 4))}px`
    menu.style.top = `${box.bottom + 2}px`
    menu.style.maxHeight = `${Math.max(120, window.innerHeight - box.bottom - 16)}px`
    if (focusFirst) items()[0]?.focus()
    else menu.focus()
  }

  $effect(() => {
    if (!open) return
    const dismiss = (event: MouseEvent) => {
      const target = event.target as Node
      if (!menu?.contains(target) && !button?.contains(target)) close()
    }
    document.addEventListener('mousedown', dismiss)
    return () => document.removeEventListener('mousedown', dismiss)
  })

  function onMenuKey(event: KeyboardEvent) {
    const list = items()
    const at = list.indexOf(document.activeElement as HTMLElement)
    if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); close(true) }
    else if (event.key === 'Tab') close()
    else if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault()
      const step = event.key === 'ArrowDown' ? 1 : -1
      list[(at + step + list.length) % list.length]?.focus()
    } else if (event.key === 'Home' || event.key === 'End') {
      event.preventDefault()
      list[event.key === 'Home' ? 0 : list.length - 1]?.focus()
    }
  }
</script>

<button
  bind:this={button}
  type="button"
  class={className}
  aria-label={label}
  title={title ?? label}
  aria-haspopup="menu"
  aria-expanded={open}
  data-state={open ? 'open' : 'closed'}
  onclick={() => (open ? close() : show())}
  onkeydown={(event) => { if (!open && (event.key === 'ArrowDown' || event.key === 'Enter' || event.key === ' ')) { event.preventDefault(); void show(true) } }}
>{@render trigger()}</button>
{#if open}
  <div bind:this={menu} class="menu" role="menu" tabindex="-1" aria-label={label} onkeydown={onMenuKey}>
    {@render children()}
  </div>
{/if}
