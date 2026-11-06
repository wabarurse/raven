<script lang="ts">
  // `label` overrides the default "page N" wording (an infinite note is one canvas).
  let { url, number, label: labelOverride }: { url: string | null; number: number; label?: string } = $props()
  const label = $derived(labelOverride ?? `page ${number}`)
  let failed = $state(false)
  let attempt = $state(0)
  const source = $derived(url && attempt && /^https?:/.test(url) ? `${url}${url.includes('?') ? '&' : '?'}retry=${attempt}` : url)
  $effect(() => { void url; failed = false; attempt = 0 })
</script>

{#if source}
  <figure>
    {#if failed}
      <div class="knowledge-hnote-placeholder" role="status">
        <span>{label} — preview could not load</span>
        <button type="button" class="knowledge-button" onclick={() => { failed = false; attempt++ }}>retry {label}</button>
      </div>
    {:else}
      <img src={source} alt={label} loading="lazy" decoding="async" onerror={() => (failed = true)} />
    {/if}
    <figcaption>{label}</figcaption>
  </figure>
{:else}
  <div class="knowledge-hnote-placeholder">{label} — no preview yet</div>
{/if}

<style>
  figure { margin: 0; width: 100%; max-width: 820px; flex-shrink: 0; }
  figure img { display: block; width: 100%; height: auto; }
  figcaption { text-align: center; color: var(--workspace-muted); font-size: 11px; padding-top: 8px; }
  .knowledge-hnote-placeholder { flex-direction: column; gap: 12px; flex-shrink: 0; }
</style>
