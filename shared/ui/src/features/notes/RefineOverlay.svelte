<script lang="ts">
  // WAB-248: covers one note's editor while its refine runs — the aurora edge,
  // the shimmering original while Gemma loads, the refined markdown streaming
  // in, then Keep / Discard. The refine itself lives in the RefineManager, so
  // it keeps running when this pane shows another note; coming back shows
  // wherever it got to. Port of v1's components/notes/RefineOverlay.tsx.
  import { onDestroy } from 'svelte'
  import { Sparkles } from '@lucide/svelte'
  import { refineNeedsCheck, REFINE_MODEL_NAME } from '@notes-engine/refine'
  import { mountRefinePreview, refineSummary, refineThemeVars, type RefinePreview } from '@v1/components/notes/refinePreview'
  import '@v1/components/notes/refine.css'
  import { refineManager, refineView } from '../../lib/refine.svelte'

  let { noteId, theme, current, onkeep }: {
    noteId: string
    theme: 'dark' | 'light'
    /** The note's text now — to warn when it changed while the refine ran. */
    current: () => string
    onkeep: (markdown: string) => void
  } = $props()

  const job = $derived(refineView.snapshot.jobs[noteId])
  const phase = $derived(job?.state.phase)
  const dismiss = () => refineManager()?.dismiss(noteId)

  let host: HTMLDivElement | undefined = $state()
  let keep: HTMLButtonElement | undefined = $state()
  let preview: RefinePreview | null = null
  const output = $derived(job && (job.state.phase === 'refining' || job.state.phase === 'review') ? job.state.output : undefined)
  const themeStyle = $derived(Object.entries(refineThemeVars(theme)).map(([k, v]) => `${k}:${v}`).join(';'))
  const changed = $derived(phase === 'review' && !!job && current() !== job.source)

  $effect(() => {
    if (output === undefined || !host) return
    preview ??= mountRefinePreview(host)
    preview.set(output, phase === 'refining')
  })
  onDestroy(() => { preview?.destroy(); preview = null })
  $effect(() => { if (phase === 'review') keep?.focus() })
  $effect(() => {
    if (!job) return
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape') { event.preventDefault(); dismiss() }
      else if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && job.state.phase === 'review') { event.preventDefault(); onkeep(job.state.output) }
    }
    window.addEventListener('keydown', onKey, true)
    return () => window.removeEventListener('keydown', onKey, true)
  })
</script>

{#if job}
  <div class="refine-overlay" data-phase={job.state.phase} role="region" aria-label="Refine note" aria-busy={phase === 'queued' || phase === 'loading' || phase === 'refining'}>
    {#if job.state.phase === 'queued' || job.state.phase === 'loading' || job.state.phase === 'refining'}
      <div class="refine-pill" role="status"><Sparkles size={13} /><span>{job.state.phase === 'queued' ? 'Waiting for another refine to finish…' : job.state.phase === 'loading' ? job.state.text : `Refining with ${REFINE_MODEL_NAME}…`}</span></div>
      <p class="refine-hint">Keeps going in the background — switch notes any time.</p>
    {/if}
    {#if job.state.phase === 'queued' || job.state.phase === 'loading'}<div class="refine-original" aria-hidden="true">{job.source}</div>{/if}
    <div bind:this={host} hidden={output === undefined} class="refine-preview notes-surface notes-theme-{theme}" data-mode="read" style={themeStyle}></div>
    {#if job.state.phase === 'review'}
      <div class="refine-review" class:is-warning={changed || refineNeedsCheck(job.state.report)} role="group" aria-label="Review refined note">
        <p><b>Refined</b> · {changed ? 'The note changed while refining — Keep replaces those edits' : refineSummary(job.state.report)}</p>
        <button type="button" onclick={dismiss}>Discard</button>
        <button type="button" bind:this={keep} class="is-primary" onclick={() => job.state.phase === 'review' && onkeep(job.state.output)}>Keep</button>
      </div>
    {:else if job.state.phase === 'error'}
      <div class="refine-review is-warning" role="alert">
        <p>Refine failed: {job.state.message}</p>
        <button type="button" onclick={dismiss}>Close</button>
      </div>
    {/if}
  </div>
{/if}
