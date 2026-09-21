<script lang="ts">
  // WAB-248: first-launch onboarding. The first time the app opens without the
  // refine model, a full-window welcome asks to download it (a one-time
  // download) — choosing the 2B or 9B Gemma, the one that suits this device
  // preselected. "Skip for now" is remembered; Settings → Local AI keeps the
  // same button, and the download carries on if you continue before it ends.
  import { Check, Lock, Settings, Sparkles } from '@lucide/svelte'
  import { describeModel } from '@notes-engine/refine'
  import RefineModelChoice from './RefineModelChoice.svelte'
  import { finishOnboarding, refineManager, refineView } from '../lib/refine.svelte'
  import '@v1/components/notes/refine.css'

  const model = $derived(refineView.snapshot.model)
  const spec = $derived(refineView.snapshot.spec)
  const percent = $derived(model.state === 'installing' ? Math.round(model.progress * 100) : 0)
  const install = () => void refineManager()?.install().catch(() => {})
</script>

{#if refineView.onboarding}
  <div class="refine-onboarding" role="dialog" aria-modal="true" aria-labelledby="refine-onboarding-title" data-tauri-drag-region>
    <div class="refine-onboarding-card">
      <div class="refine-onboarding-mark"><Sparkles size={26} /></div>
      <p class="refine-onboarding-eyebrow">Welcome to TwoZero</p>
      <h1 id="refine-onboarding-title">Set up Refine</h1>
      <p class="refine-onboarding-lede">Refine turns a quick brain-dump into an organized note — topics, sub-ideas, lists and to-dos — and fixes spelling and grammar along the way.</p>
      <ul class="refine-onboarding-points">
        <li><Lock size={14} /><span>Runs privately on this device with Gemma, Google's open model — your notes never leave it.</span></li>
        <li><Sparkles size={14} /><span>One-time download, then it works offline.</span></li>
        <li><Settings size={14} /><span>Switch or remove it any time in Settings → Local AI.</span></li>
      </ul>
      <RefineModelChoice disabled={model.state === 'installing'} />
      {#if model.state === 'installing'}
        <div class="refine-progress" role="progressbar" aria-label="Model download" aria-valuemin="0" aria-valuemax="100" aria-valuenow={percent}><i style="width: {percent}%"></i></div>
      {/if}
      <p class="refine-onboarding-status" class:is-error={model.state === 'error'} role="status">{#if model.state === 'ready'}<Check size={13} />{/if}{describeModel(model, spec)}</p>
      <div class="refine-onboarding-actions">
        {#if model.state === 'ready'}
          <button type="button" class="is-primary" onclick={finishOnboarding}>Get started</button>
        {:else if model.state === 'installing'}
          <button type="button" onclick={finishOnboarding}>Continue while it downloads</button>
        {:else}
          <button type="button" onclick={finishOnboarding}>Skip for now</button>
          <button type="button" class="is-primary" onclick={install}>{model.state === 'error' ? 'Try again' : `Download ${spec.name} (${spec.size})`}</button>
        {/if}
      </div>
    </div>
  </div>
{/if}
