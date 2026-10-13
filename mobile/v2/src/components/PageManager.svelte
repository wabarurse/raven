<script lang="ts">
  // Page overview / manager (the Expo app's PageManagerModal): a thumbnail
  // grid of a notebook's pages. Tap to jump; "Select" enables multi-select —
  // tap, or drag sideways across thumbnails — with duplicate, move to another
  // notebook, export to PDF and delete. "+ Add" appends a page in a template.
  import { useHnotes } from '@ui/lib/data.svelte'
  import { toast } from '@ui/lib/toast.svelte'
  import { actionSheet, confirmDestructive } from '../lib/actionSheet.svelte'
  import { webUrl } from '../lib/files'
  import { PAGE_TEMPLATES } from '../hnotes/constants'
  import { createPage, deletePages, duplicatePages, movePages } from '../hnotes/data.svelte'
  import { listPages } from '../hnotes/repo'
  import { sharePagesAsPdf } from '../hnotes/files'
  import type { HnotePage } from '../hnotes/types'

  let { hnoteId, pages, activePageTemplate = 'blank', onclose, onjump, beforeAction = async () => {} }: {
    beforeAction?: () => Promise<void>
    hnoteId: string
    pages: HnotePage[]
    /** Template of the page currently in view — the default for "+ Add". */
    activePageTemplate?: string
    onclose: () => void
    onjump: (index: number) => void
  } = $props()

  const hnotes = useHnotes()
  let selecting = $state(false)
  let selected = $state(new Set<string>())
  let moving = $state(false)
  let exporting = $state(false)
  const sorted = $derived([...pages].sort((a, b) => a.position - b.position))
  const moveTargets = $derived((hnotes.data ?? []).filter((h) => h.id !== hnoteId))

  function reset() { selecting = false; selected = new Set(); moving = false }
  function toggle(pageId: string) {
    const next = new Set(selected)
    if (next.has(pageId)) next.delete(pageId)
    else next.add(pageId)
    selected = next
  }

  // Drag-to-select: a sideways drag in Select mode toggles every thumbnail the
  // finger crosses, once per drag; vertical drags still scroll the grid.
  let drag: { x: number; y: number; claimed: boolean; visited: Set<string> } | null = null
  const cellAt = (x: number, y: number) => (document.elementFromPoint(x, y) as HTMLElement | null)?.closest<HTMLElement>('[data-page-id]')?.dataset.pageId
  function touchstart(event: TouchEvent) {
    if (!selecting) return
    const t = event.touches[0]
    drag = { x: t.clientX, y: t.clientY, claimed: false, visited: new Set() }
  }
  function touchmove(event: TouchEvent) {
    if (!drag) return
    const t = event.touches[0]
    const dx = t.clientX - drag.x, dy = t.clientY - drag.y
    if (!drag.claimed) {
      if (Math.abs(dx) > Math.abs(dy) && Math.abs(dx) > 8) {
        drag.claimed = true
        const first = cellAt(drag.x, drag.y)
        if (first) { drag.visited.add(first); toggle(first) }
      } else if (Math.abs(dy) > 8) { drag = null; return }
    }
    if (!drag.claimed) return
    event.preventDefault()
    const id = cellAt(t.clientX, t.clientY)
    if (id && !drag.visited.has(id)) { drag.visited.add(id); toggle(id) }
  }
  function touchend(event: TouchEvent) {
    // A claimed drag must not also count as a tap on the last cell.
    if (drag?.claimed) event.preventDefault()
    drag = null
  }

  async function add() {
    const options = [{ text: 'Same as Current' }, ...PAGE_TEMPLATES.map((t) => ({ text: t.label }))]
    const index = await actionSheet.choose('New Page Template', options)
    if (index < 0) return
    const template = index === 0 ? activePageTemplate : PAGE_TEMPLATES[index - 1]?.value
    if (template) createPage.mutate(hnoteId, template)
  }
  async function duplicate() {
    if (!selected.size) return
    try { await beforeAction(); await duplicatePages.run(hnoteId, [...selected]) } catch { return }
    reset()
  }
  async function moveTo(targetId: string) {
    try { await beforeAction(); await movePages.run([...selected], targetId) } catch { return }
    reset()
  }
  async function exportSelected() {
    const chosen = sorted.filter((p) => selected.has(p.id))
    if (!chosen.length) return
    exporting = true
    try { await beforeAction(); const latest = (await listPages(hnoteId)).filter((p) => selected.has(p.id)); await sharePagesAsPdf(latest, `hnote_${hnoteId}_pages.pdf`) } catch (err) { console.warn('Export pages failed', err); toast.error('Export failed — could not export the selected pages.') } finally { exporting = false }
  }
  async function remove() {
    if (!selected.size) return
    if (!(await confirmDestructive('Delete Pages', `Delete ${selected.size} page(s)? This cannot be undone.`, 'Delete'))) return
    try { await beforeAction(); await deletePages.run([...selected]) } catch { return }
    reset()
  }
</script>

<div class="mobile-page-manager mobile-safe-top" role="dialog" aria-label="Pages">
  <header class="mobile-list-header">
    <h1>Pages</h1>
    <button type="button" class="mobile-pill-button" onclick={() => void add()}>+ Add</button>
    <button type="button" class="mobile-pill-button" aria-pressed={selecting} onclick={() => (selecting ? reset() : (selecting = true))}>{selecting ? 'Done' : 'Select'}</button>
    <button type="button" class="mobile-pill-button" onclick={onclose}>Close</button>
  </header>
  <div class="mobile-page-grid" role="group" aria-label="Page thumbnails" ontouchstart={touchstart} ontouchmove={touchmove} ontouchend={touchend}>
    {#each sorted as page, i (page.id)}
      <button type="button" class="mobile-page-thumb" data-page-id={page.id} aria-label={'Page ' + (i + 1)} aria-pressed={selecting ? selected.has(page.id) : undefined}
        onclick={() => { if (selecting) toggle(page.id); else { onjump(i); onclose() } }}>
        <span class="mobile-page-image" class:is-selected={selected.has(page.id)} data-template={page.template}>
          {#if page.previewUrl}<img src={webUrl(page.previewUrl)} alt="" />{:else if page.backgroundUrl}<img src={webUrl(page.backgroundUrl)} alt="" />{/if}
          {#if selecting}<span class="mobile-check" class:is-on={selected.has(page.id)}>{selected.has(page.id) ? '✓' : ''}</span>{/if}
        </span>
        <small>{i + 1}</small>
      </button>
    {/each}
  </div>
  {#if selecting}
    <div class="mobile-page-actions">
      <span>{selected.size} selected</span>
      <button type="button" class="mobile-chip" disabled={!selected.size} onclick={duplicate}>Duplicate</button>
      <button type="button" class="mobile-chip" disabled={!selected.size || !moveTargets.length} onclick={() => (moving = true)}>Move to…</button>
      <button type="button" class="mobile-chip" disabled={!selected.size || exporting} onclick={() => void exportSelected()}>{exporting ? 'Exporting…' : 'Export'}</button>
      <button type="button" class="mobile-chip is-destructive" disabled={!selected.size} onclick={() => void remove()}>Delete</button>
    </div>
  {/if}
  {#if moving}
    <div class="mobile-backdrop" role="presentation" onclick={() => (moving = false)}>
      <div class="mobile-sheet" role="dialog" aria-label="Move pages to" tabindex="-1" onclick={(e) => e.stopPropagation()} onkeydown={(e) => { if (e.key === 'Escape') moving = false }}>
        <div class="mobile-sheet-header"><h2>Move {selected.size} page(s) to…</h2><button type="button" class="mobile-text-button" onclick={() => (moving = false)}>Cancel</button></div>
        <div class="mobile-sheet-body">
          {#each moveTargets as target (target.id)}<button type="button" class="mobile-row" onclick={() => moveTo(target.id)}>{target.title ?? 'Untitled'}</button>{/each}
        </div>
      </div>
    </div>
  {/if}
</div>
