<script lang="ts">
  // WAB-248: the first time the app opens without the refine model, offer to
  // install it (a one-time download). "Not now" is remembered; Settings → Local
  // AI keeps the same button. The download carries on if this is closed.
  import { Sparkles } from '@lucide/svelte'
  import { describeModel, REFINE_MODEL_NAME, REFINE_MODEL_SIZE } from '@notes-engine/refine'
  import { finishOnboarding, refineManager, refineView } from '../lib/refine.svelte'
  import '@v1/components/notes/refine.css'

  const model = $derived(refineView.snapshot.model)
  const install = () => void refineManager()?.install().catch(() => {})
</script>

{#if refineView.onboarding}
  <div class="knowledge-dialog-backdrop" role="presentation">
    <div role="dialog" aria-modal="true" aria-labelledby="refine-setup-title" class="knowledge-dialog refine-setup">
      <div class="refine-setup-icon"><Sparkles size={22} /></div>
      <h2 id="refine-setup-title">Install the Refine model</h2>
      <p>Refine turns a quick brain-dump into an organized note — headings, bullet points, to-dos — and fixes spelling and grammar, without changing what you wrote.</p>
      <p class="refine-setup-muted">It uses {REFINE_MODEL_NAME}, a small AI model from Google that runs privately on this device. One-time {REFINE_MODEL_SIZE} download; you can remove it any time in Settings.</p>
      {#if model.state === 'installing'}
        <div class="refine-progress" role="progressbar" aria-label="Model download" aria-valuemin="0" aria-valuemax="100" aria-valuenow={Math.round(model.progress * 100)}><i style="width: {Math.round(model.progress * 100)}%"></i></div>
      {/if}
      <p class="refine-setup-status" role="status">{describeModel(model)}</p>
      <div class="knowledge-dialog-actions">
        {#if model.state === 'ready'}
          <button type="button" onclick={finishOnboarding}>Done</button>
        {:else if model.state === 'installing'}
          <button type="button" onclick={finishOnboarding}>Continue in background</button>
        {:else}
          <button type="button" onclick={finishOnboarding}>Not now</button>
          <button type="button" onclick={install}>{model.state === 'error' ? 'Try again' : `Install (${REFINE_MODEL_SIZE})`}</button>
        {/if}
      </div>
    </div>
  </div>
{/if}
