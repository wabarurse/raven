<script lang="ts">
  // Settings → Refine: the Anthropic API key that ✦ Refine uses. Save checks
  // the key with a free request (the manager's install) and reports whether it
  // works; Remove key forgets it. The key itself never comes back to the UI.
  import { refineManager, refineView, saveRefineApiKey } from '../../lib/refine.svelte'

  const model = $derived(refineView.snapshot.model)
  const name = $derived(refineManager()?.name ?? 'Claude')
  let key = $state('')
  let saving = $state(false)
  let removing = $state(false)
  $effect(() => { void refineManager()?.checkModel() })

  const status = $derived.by(() => {
    switch (model.state) {
      case 'checking': return 'checking…'
      case 'missing': return 'no api key yet'
      case 'installing': return model.text
      case 'ready': return `ready · ${name} through your api key`
      case 'error': return 'could not use that key: ' + model.message
    }
  })

  async function save() {
    saving = true
    try { await saveRefineApiKey(key.trim()); key = '' } catch { /* the status line shows it */ } finally { saving = false }
  }

  async function remove() {
    removing = true
    try { await refineManager()?.remove() } finally { removing = false }
  }
</script>

<h2>refine</h2>
<div class="knowledge-setting">
  <div class="knowledge-setting-info">
    <div class="knowledge-setting-name">anthropic api key</div>
    <div class="knowledge-setting-description">the ✦ refine button organizes a note (or just the highlighted text) into headings and lists and fixes spelling and grammar with {name}. it needs an api key from console.anthropic.com. the key stays on this device; the text you refine is sent to anthropic. a refine costs a fraction of a cent.</div>
  </div>
  <div class="knowledge-setting-control">
    {#if model.state === 'ready'}
      <button type="button" class="knowledge-button is-warning" disabled={removing} onclick={remove}>{removing ? 'removing…' : 'remove key'}</button>
    {:else if model.state !== 'checking'}
      <input type="password" aria-label="anthropic api key" placeholder="sk-ant-…" bind:value={key} disabled={saving || model.state === 'installing'} spellcheck="false" autocomplete="off" />
      <button type="button" class="knowledge-button is-cta" disabled={!key.trim() || saving || model.state === 'installing'} onclick={save}>{saving ? 'checking…' : 'save'}</button>
      {#if model.state === 'error'}<button type="button" class="knowledge-button" disabled={removing} onclick={remove}>remove key</button>{/if}
    {/if}
  </div>
</div>
<p class="knowledge-setting-note {model.state === 'error' ? 'is-error' : ''}" role="status" aria-label="refine status">{status}</p>
