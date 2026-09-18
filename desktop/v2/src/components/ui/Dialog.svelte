<script lang="ts">
  // A modal on the native <dialog> (focus trap, Escape, top layer). Clicking
  // the backdrop or pressing Escape calls onclose; the parent unmounts it.
  import type { Snippet } from 'svelte'

  let {
    label,
    title,
    onclose,
    children,
    footer,
    wide = false,
  }: { label: string; title?: string; onclose: () => void; children: Snippet; footer?: Snippet; wide?: boolean } = $props()

  let dialog: HTMLDialogElement | undefined = $state()

  $effect(() => {
    dialog?.showModal()
    return () => dialog?.close()
  })
</script>

<dialog
  bind:this={dialog}
  aria-label={label}
  class:wide
  oncancel={(event) => { event.preventDefault(); onclose() }}
  onmousedown={(event) => { if (event.target === dialog) onclose() }}
>
  {#if title}<div class="dialog-header"><h2>{title}</h2></div>{/if}
  <div class="dialog-body">{@render children()}</div>
  {#if footer}<div class="dialog-footer">{@render footer()}</div>{/if}
</dialog>
