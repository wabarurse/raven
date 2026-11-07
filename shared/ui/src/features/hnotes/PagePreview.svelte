<script lang="ts">
  import { fetchApiImage, isApiUrl } from '../../lib/apiImage'

  // `label` overrides the default "page N" wording (an infinite note is one canvas).
  let { url, number, label: labelOverride }: { url: string | null; number: number; label?: string } = $props()
  const label = $derived(labelOverride ?? `page ${number}`)
  let failed = $state(false)
  let attempt = $state(0)
  // The URL that goes to the network: the server's `?v=` buster as given, plus
  // `retry=N` after a failure so a retry is a fresh request, not a cached miss.
  const requestUrl = $derived(url && attempt && /^https?:/.test(url) ? `${url}${url.includes('?') ? '&' : '?'}retry=${attempt}` : url)
  // An image on our API origin needs the api token, which an <img> cannot
  // send: fetch it with the header and show an object URL. blob:/data:/
  // twozero-blob: and other origins stay a plain <img> (and never see the token).
  const viaApi = $derived(!!url && isApiUrl(url))
  let objectUrl = $state<string | null>(null)
  const source = $derived(viaApi ? objectUrl : requestUrl)
  $effect(() => { void url; failed = false; attempt = 0 })
  $effect(() => {
    if (!viaApi || !requestUrl) return
    const controller = new AbortController()
    let created: string | null = null
    objectUrl = null
    fetchApiImage(requestUrl, controller.signal).then(
      (next) => { created = next; objectUrl = next },
      () => { if (!controller.signal.aborted) failed = true },
    )
    // Revoked when the URL changes (new ?v=), on retry, and when the pane closes.
    return () => { controller.abort(); if (created) URL.revokeObjectURL(created) }
  })
</script>

{#if url}
  <figure>
    {#if failed}
      <div class="knowledge-hnote-placeholder" role="status">
        <span>{label} — preview could not load</span>
        <button type="button" class="knowledge-button" onclick={() => { failed = false; attempt++ }}>retry {label}</button>
      </div>
    {:else if source}
      <img src={source} alt={label} loading="lazy" decoding="async" onerror={() => (failed = true)} />
    {:else}
      <div class="knowledge-hnote-placeholder" role="status"><span>{label} — loading…</span></div>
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
