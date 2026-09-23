<script lang="ts">
  // WAB-248: what a note's refine shows — a pill while it works (the text
  // itself shimmers in place, see refineHighlight), then "Refined · Revert"
  // once the result is in the note, or the error if it failed. The refine
  // lives in the RefineManager, so it keeps running when this pane shows
  // another note. Port of v1's components/notes/RefineOverlay.tsx.
  import { Sparkles, Undo2, X } from '@lucide/svelte'
  import { refineNeedsCheck, REFINE_MODEL_NAME } from '@notes-engine/refine'
  import { refineSummary } from '@v1/components/notes/refinePreview'
  import '@v1/components/notes/refine.css'
  import { refineManager, refineView } from '../../lib/refine.svelte'

  let { noteId, onrevert }: { noteId: string; onrevert: () => void } = $props()

  const job = $derived(refineView.snapshot.jobs[noteId])
  const phase = $derived(job?.state.phase)
  const working = $derived(phase === 'queued' || phase === 'loading' || phase === 'refining' || phase === 'review')
  const dismiss = () => refineManager()?.dismiss(noteId)

  $effect(() => {
    if (!job || !working) return
    const onKey = (event: KeyboardEvent) => { if (event.key === 'Escape') { event.preventDefault(); dismiss() } }
    window.addEventListener('keydown', onKey, true)
    return () => window.removeEventListener('keydown', onKey, true)
  })
</script>

{#if job}
  {#if working}
    <div class="refine-pill" role="status" data-phase={job.state.phase}>
      <Sparkles size={13} />
      <span>{job.state.phase === 'queued' ? 'Waiting for another refine to finish…' : job.state.phase === 'loading' ? job.state.text : `Refining with ${REFINE_MODEL_NAME}…`}</span>
      <button type="button" aria-label="Cancel refine" onclick={dismiss}><X size={13} /></button>
    </div>
  {:else if job.state.phase === 'applied'}
    <div class="refine-review refine-done" class:is-warning={refineNeedsCheck(job.state.report)} role="group" aria-label="Refined">
      <p title={refineNeedsCheck(job.state.report) ? refineSummary(job.state.report) : undefined}><Sparkles size={13} /><b>Refined</b></p>
      <button type="button" onclick={onrevert}><Undo2 size={13} />Revert</button>
      <button type="button" class="refine-done-close" aria-label="Close" onclick={dismiss}><X size={13} /></button>
    </div>
  {:else if job.state.phase === 'error'}
    <div class="refine-review is-warning" role="alert">
      <p>{job.state.message}</p>
      <button type="button" onclick={dismiss}>Close</button>
    </div>
  {/if}
{/if}
