<script lang="ts">
  // An attachment on its own screen (the Expo app's app/files/[id].tsx): the
  // shared viewer (image lightbox / PDF reader with search, page links and
  // "Save original" → share sheet) below a header with back and rename.
  import { ChevronLeft } from '@lucide/svelte'
  import { attachmentTarget } from '@notes-engine/attachments'
  import { openAttachment } from '@v1/components/attachments/preview'
  import { untrack } from 'svelte'
  import { renameFile, useFiles } from '@ui/lib/data.svelte'
  import { errorMessage } from '@ui/lib/query.svelte'
  import { nav } from '../lib/nav.svelte'
  import { SCREEN_MS } from '../lib/screenTransition'

  let { id }: { id: string } = $props()

  const files = useFiles()
  const file = $derived((files.data ?? []).find((f) => f.id === id))
  const fileId = $derived(file?.id)
  let editing = $state(false)
  let name = $state('')
  let error = $state('')
  let attempt = $state(0)
  let chrome: HTMLDivElement | undefined = $state()

  // The shared viewer is a full-screen overlay on <body>; keep it below this
  // screen's header (back, name, rename), as the Expo app's WebView sat below
  // it. Placed before the viewer opens so it lays out once.
  $effect(() => {
    const root = document.documentElement
    const place = () => {
      const top = `${chrome?.getBoundingClientRect().bottom ?? 0}px`
      if (root.style.getPropertyValue('--mobile-file-top') !== top) root.style.setProperty('--mobile-file-top', top)
    }
    root.classList.add('mobile-file-open')
    place()
    // Next frame, not inside this observer's callback: moving the viewer there
    // would resize the PDF reader mid-delivery of its own ResizeObserver.
    let frame = 0
    const observer = new ResizeObserver(() => { cancelAnimationFrame(frame); frame = requestAnimationFrame(place) })
    if (chrome) observer.observe(chrome)
    // The screen slides in over the list, so its first measurement is taken
    // mid-transform. Measure again once the push has settled.
    const settled = setTimeout(place, SCREEN_MS + 20)
    return () => { clearTimeout(settled); cancelAnimationFrame(frame); observer.disconnect(); root.classList.remove('mobile-file-open'); root.style.removeProperty('--mobile-file-top') }
  })

  // Re-open only when the file (or a retry) changes, not when a refetch returns a new object.
  $effect(() => {
    void attempt
    if (!fileId) return
    const current = untrack(() => file)
    if (!current) return
    let closedByUs = false
    const close = openAttachment(attachmentTarget(current), () => { if (!closedByUs) nav.back() })
    return () => { closedByUs = true; close() }
  })

  async function save() {
    try {
      await renameFile.run(id, name)
      editing = false
      attempt++
    } catch (e) {
      error = errorMessage(e, 'Could not rename attachment.')
    }
  }
</script>

<div class="mobile-screen mobile-safe-top mobile-file">
  <div bind:this={chrome}>
    <header class="mobile-header is-sticky">
      <button type="button" class="mobile-text-button" aria-label="Back to notes" onpointerdown={(e) => e.preventDefault()} onclick={() => nav.back()}><ChevronLeft size={20} />Notes</button>
      <span class="mobile-header-title">{file?.name ?? 'Attachment'}</span>
      <button type="button" class="mobile-text-button" aria-label="Rename attachment" onclick={() => { name = file?.name ?? ''; editing = true }}>Rename</button>
    </header>
    {#if editing}
      <form class="mobile-rename" onsubmit={(e) => { e.preventDefault(); void save() }}>
        <input aria-label="Attachment name" bind:value={name} />
        <button type="button" class="mobile-text-button" onclick={() => (editing = false)}>Cancel</button>
        <button type="submit" class="mobile-text-button">Save</button>
      </form>
    {/if}
    {#if error}<button type="button" class="mobile-error" onclick={() => { error = ''; attempt++ }}>{error} Tap to retry.</button>{/if}
  </div>
  <div class="mobile-center">
    {#if files.isLoading}<p>Opening attachment…</p>{:else if !file}<p>This attachment is unavailable. Sync and retry.</p>{/if}
  </div>
</div>
