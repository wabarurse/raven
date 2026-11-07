<script lang="ts">
  // The phone's settings: one bottom sheet, not a tab. The server address is
  // baked into the build (VITE_API_URL) and shown for reference; the api token
  // (the server's RAVEN_API_TOKEN) is the one thing a phone needs typed in.
  // Saving hands it to the sync engine at once, so a sync that failed with
  // "api token rejected" recovers on the next pull-to-refresh.
  import { syncNow } from '@notes-engine'
  import { apiBaseUrl, apiToken, saveApiToken } from '@ui/lib/config'
  import { hnoteSync } from '../hnotes/data.svelte'
  import { impact, notify } from '../lib/haptics'
  import Sheet from './Sheet.svelte'

  let { onclose }: { onclose: () => void } = $props()

  let token = $state(apiToken())
  let stored = $state(apiToken())
  let note = $state<string | null>(null)

  function save(value: string | null) {
    impact('light')
    saveApiToken(value)
    token = stored = apiToken()
    note = stored ? 'api token saved — syncing now.' : 'api token cleared — syncs are sent without one.'
    notify('success')
    // Both stores retry at once: the pill clears as soon as the server accepts the token.
    void syncNow().catch(() => {})
    void hnoteSync.now()
  }
</script>

<Sheet title="settings" {onclose}>
  <div class="mobile-row mobile-settings-row">
    <span class="mobile-settings-label">server</span>
    <span class="mobile-muted mobile-settings-value">{apiBaseUrl()}</span>
  </div>
  <form class="mobile-row mobile-settings-row" onsubmit={(e) => { e.preventDefault(); save(token) }}>
    <label class="mobile-settings-label" for="mobile-api-token">api token</label>
    <input id="mobile-api-token" class="mobile-settings-input" type="password" bind:value={token}
      placeholder="the server's RAVEN_API_TOKEN" autocomplete="off" autocapitalize="off" autocorrect="off" spellcheck="false" enterkeyhint="done" />
    <small>{stored ? 'a token is stored on this phone' : 'no token stored on this phone'} · sent with every sync and file transfer; leave empty for a server without one.</small>
  </form>
  <button type="button" class="mobile-row mobile-row-primary" onclick={() => save(token)}>save token</button>
  <button type="button" class="mobile-row" disabled={!stored} onclick={() => save(null)}>clear token</button>
  {#if note}<p class="mobile-row mobile-muted" role="status">{note}</p>{/if}
</Sheet>
