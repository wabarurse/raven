<script lang="ts">
  // WAB-248: covers one note's editor while the local model refines it — the
  // aurora edge, the shimmering original while Gemma loads, the refined
  // markdown streaming in, then Keep / Discard. Port of v1's
  // components/notes/RefineOverlay.tsx; the note is only touched by Keep.
  import { onDestroy } from 'svelte'
  import { Sparkles } from '@lucide/svelte'
  import { refineNeedsCheck, type RefineSession, type RefineState } from '@notes-engine/refine'
  import { mountRefinePreview, refineSummary, refineThemeVars, type RefinePreview } from '@v1/components/notes/refinePreview'
  import '@v1/components/notes/refine.css'

  let { session, original, theme, onkeep }: { session: RefineSession; original: string; theme: 'dark' | 'light'; onkeep: (markdown: string) => void } = $props()

  // svelte-ignore state_referenced_locally
  let current = $state<RefineState>(session.state)
  // svelte-ignore state_referenced_locally
  const unsubscribe = session.subscribe((next) => (current = next))
  onDestroy(unsubscribe)

  let host: HTMLDivElement | undefined = $state()
  let keep: HTMLButtonElement | undefined = $state()
  let preview: RefinePreview | null = null
  const output = $derived(current.phase === 'refining' || current.phase === 'review' ? current.output : undefined)
  const themeStyle = $derived(Object.entries(refineThemeVars(theme)).map(([k, v]) => `${k}:${v}`).join(';'))

  $effect(() => {
    if (output === undefined || !host) return
    preview ??= mountRefinePreview(host)
    preview.set(output, current.phase === 'refining')
  })
  onDestroy(() => { preview?.destroy(); preview = null })
  $effect(() => { if (current.phase === 'review') keep?.focus() })
  $effect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.key === 'Escape') { event.preventDefault(); session.dismiss() }
      else if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && session.state.phase === 'review') { event.preventDefault(); onkeep(session.state.output) }
    }
    window.addEventListener('keydown', onKey, true)
    return () => window.removeEventListener('keydown', onKey, true)
  })
</script>

{#if current.phase !== 'idle'}
  <div class="refine-overlay" data-phase={current.phase} role="region" aria-label="Refine note" aria-busy={current.phase === 'loading' || current.phase === 'refining'}>
    {#if current.phase === 'loading' || current.phase === 'refining'}
      <div class="refine-pill" role="status"><Sparkles size={13} /><span>{current.phase === 'loading' ? current.text : 'Refining with Gemma…'}</span></div>
    {/if}
    {#if current.phase === 'loading'}<div class="refine-original" aria-hidden="true">{original}</div>{/if}
    <div bind:this={host} hidden={output === undefined} class="refine-preview notes-surface notes-theme-{theme}" data-mode="read" style={themeStyle}></div>
    {#if current.phase === 'review'}
      <div class="refine-review" class:is-warning={refineNeedsCheck(current.report)} role="group" aria-label="Review refined note">
        <p><b>Refined</b> · {refineSummary(current.report)}</p>
        <button type="button" onclick={() => session.dismiss()}>Discard</button>
        <button type="button" bind:this={keep} class="is-primary" onclick={() => current.phase === 'review' && onkeep(current.output)}>Keep</button>
      </div>
    {:else if current.phase === 'error'}
      <div class="refine-review is-warning" role="alert">
        <p>Refine failed: {current.message}</p>
        <button type="button" onclick={() => session.dismiss()}>Close</button>
      </div>
    {/if}
  </div>
{/if}
