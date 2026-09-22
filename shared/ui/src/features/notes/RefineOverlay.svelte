<script lang="ts">
  // WAB-248: one note's refine, over its editor. While it works: the aurora
  // edge, the shimmering original while Gemma loads, the refined markdown
  // streaming in. When it is done the result is already in the note (the
  // parent applies it, editable at once) and all that is left here is a small
  // "Refined · Revert" bar. The refine lives in the RefineManager, so it keeps
  // running when this pane shows another note. Port of v1's
  // components/notes/RefineOverlay.tsx.
  import { onDestroy } from 'svelte'
  import { Sparkles, Undo2, X } from '@lucide/svelte'
  import { refineNeedsCheck, REFINE_MODEL_NAME } from '@notes-engine/refine'
  import { mountRefinePreview, refineSummary, refineThemeVars, type RefinePreview } from '@v1/components/notes/refinePreview'
  import '@v1/components/notes/refine.css'
  import { refineManager, refineView } from '../../lib/refine.svelte'

  let { noteId, theme, onrevert }: { noteId: string; theme: 'dark' | 'light'; onrevert: () => void } = $props()

  const job = $derived(refineView.snapshot.jobs[noteId])
  const phase = $derived(job?.state.phase)
  const working = $derived(phase === 'queued' || phase === 'loading' || phase === 'refining' || phase === 'review')
  const dismiss = () => refineManager()?.dismiss(noteId)

  let host: HTMLDivElement | undefined = $state()
  let preview: RefinePreview | null = null
  const output = $derived(job && (job.state.phase === 'refining' || job.state.phase === 'review') ? job.state.output : undefined)
  const themeStyle = $derived(Object.entries(refineThemeVars(theme)).map(([k, v]) => `${k}:${v}`).join(';'))

  $effect(() => {
    if (output === undefined || !host) return
    preview ??= mountRefinePreview(host)
    preview.set(output, phase === 'refining')
  })
  $effect(() => { if (!working && preview) { preview.destroy(); preview = null } })
  onDestroy(() => { preview?.destroy(); preview = null })
  $effect(() => {
    if (!job || !working) return
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape') { event.preventDefault(); dismiss() } }
    window.addEventListener('keydown', onKey, true)
    return () => window.removeEventListener('keydown', onKey, true)
  })
</script>

{#if job && (working || job.state.phase === 'error')}
  <div class="refine-overlay" data-phase={job.state.phase} role="region" aria-label="Refine note" aria-busy={working}>
    {#if job.state.phase === 'queued' || job.state.phase === 'loading' || job.state.phase === 'refining'}
      <div class="refine-pill" role="status"><Sparkles size={13} /><span>{job.state.phase === 'queued' ? 'Waiting for another refine to finish…' : job.state.phase === 'loading' ? job.state.text : `Refining with ${REFINE_MODEL_NAME}…`}</span></div>
    {/if}
    {#if job.state.phase === 'queued' || job.state.phase === 'loading'}<div class="refine-original" aria-hidden="true">{job.source}</div>{/if}
    <div bind:this={host} hidden={output === undefined} class="refine-preview notes-surface notes-theme-{theme}" data-mode="read" style={themeStyle}></div>
    {#if job.state.phase === 'error'}
      <div class="refine-review is-warning" role="alert">
        <p>Refine failed: {job.state.message}</p>
        <button type="button" onclick={dismiss}>Close</button>
      </div>
    {/if}
  </div>
{:else if job?.state.phase === 'applied'}
  <div class="refine-review refine-done" class:is-warning={refineNeedsCheck(job.state.report)} role="group" aria-label="Refined">
    <p title={refineNeedsCheck(job.state.report) ? refineSummary(job.state.report) : undefined}><Sparkles size={13} /><b>Refined</b></p>
    <button type="button" onclick={onrevert}><Undo2 size={13} />Revert</button>
    <button type="button" class="refine-done-close" aria-label="Close" onclick={dismiss}><X size={13} /></button>
  </div>
{/if}
