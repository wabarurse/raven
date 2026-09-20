<script lang="ts" module>
  import { getContext } from 'svelte'

  const KEY = Symbol('menu')
  export type MenuContext = { close: (focusTrigger?: boolean) => void }
  export const menuContext = () => getContext<MenuContext | undefined>(KEY)
</script>

<script lang="ts">
  // v1's shadcn/Radix DropdownMenu, in Svelte: same trigger/content/item
  // classes, aligned to the trigger's end by default, arrow keys move between
  // items, Escape closes and refocuses the trigger, a click outside closes it.
  import { setContext, tick, type Snippet } from 'svelte'

  let {
    label,
    title,
    class: className = '',
    contentClass = '',
    align = 'end',
    trigger,
    children,
  }: {
    label: string
    title?: string
    class?: string
    contentClass?: string
    align?: 'start' | 'end'
    trigger: Snippet
    children: Snippet
  } = $props()

  let open = $state(false)
  let button: HTMLButtonElement | undefined = $state()
  let menu: HTMLDivElement | undefined = $state()

  const items = () => [...(menu?.querySelectorAll<HTMLElement>('[role="menuitem"]:not([data-disabled])') ?? [])]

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
    menu.style.top = `${box.bottom + 4}px`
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

  /** The tap that dismisses the menu must not also reach the row behind it. */
  function swallow(event: MouseEvent) {
    event.preventDefault()
    event.stopPropagation()
    close()
  }

  function onMenuKey(event: KeyboardEvent) {
    if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); close(true); return }
    if ((event.target as HTMLElement).closest('select, input')) return
    const list = items()
    const at = list.indexOf(document.activeElement as HTMLElement)
    if (event.key === 'Tab') close()
    else if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault()
      list[(at + (event.key === 'ArrowDown' ? 1 : -1) + list.length) % list.length]?.focus()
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
  <div class="fixed inset-0 z-40" role="presentation" onmousedown={swallow} onclick={swallow} ontouchend={(e) => e.preventDefault()}></div>
  <div
    bind:this={menu}
    class="fixed z-50 min-w-[10rem] overflow-y-auto rounded-md border border-neutral-800 bg-neutral-900 p-1 text-neutral-200 shadow-xl outline-none {contentClass}"
    role="menu"
    tabindex="-1"
    aria-label={label}
    data-state="open"
    onkeydown={onMenuKey}
  >
    {@render children()}
  </div>
{/if}
