<script lang="ts">
  // Settings in the workspace layout: a section list like the file explorer,
  // Obsidian-style rows (name + description ⟷ control).
  //  - Server: which raven API this device talks to (build default from
  //    desktop/.env, overridable here; applied by reloading the app).
  //  - Connections: Google (WAB-179 — Connect opens the consent page in the
  //    browser and polls /api/connections until the row appears; the
  //    twozero://connected/google deep link also lands here).
  //    WAB-230: no Linear login; Linear issue links still work.
  //  - Refine (WAB-248): the Anthropic API key the ✦ Refine button uses —
  //    save, check, remove. Only in apps that refine (desktop).
  import { Link2, Server, Sparkles } from '@lucide/svelte'
  import { apiFetch, isApiTokenRejected } from '@notes-engine/apiFetch'
  import SyncStatus from '../../components/SyncStatus.svelte'
  import { apiBaseUrl, apiBaseUrlPinned, apiToken, BUILD_API_URL, parseServerUrl, saveApiToken, saveServerUrl } from '../../lib/config'
  import { CONNECT_POLL_TIMEOUT_MS, deleteConnection, useConnections, type ConnectionWait } from '../../lib/data.svelte'
  import { errorMessage } from '../../lib/query.svelte'
  import { refineManager } from '../../lib/refine.svelte'
  import { toast } from '../../lib/toast.svelte'
  import RefineKeySetting from './RefineKeySetting.svelte'

  type Section = 'server' | 'connections' | 'ai'
  const SECTIONS = [['server', Server, 'server'], ['connections', Link2, 'connections'], ...(refineManager() ? [['ai', Sparkles, 'refine'] as const] : [])] as const
  let section = $state<Section>('connections')

  let wait = $state<ConnectionWait | null>(null)
  const connections = useConnections(() => wait)
  const google = $derived((connections.data ?? []).find((c) => c.application === 'google'))

  // Stop waiting once the row is there (so a later Disconnect does not
  // restart polling) or when the backend's OAuth state would have expired.
  $effect(() => {
    if (!wait) return
    if (google) { wait = null; return }
    const remaining = wait.startedAt + CONNECT_POLL_TIMEOUT_MS - Date.now()
    const timer = window.setTimeout(() => (wait = null), Math.max(0, remaining))
    return () => window.clearTimeout(timer)
  })

  async function connectGoogle() {
    wait = { application: 'google', startedAt: Date.now() }
    // Ask for the consent URL with the api token attached (window.open cannot
    // send a header), then open it in the system browser (window.open is
    // routed to the OS).
    try {
      const { url } = await apiFetch<{ url: string }>(apiBaseUrl(), '/api/connections/google/start', { headers: { Accept: 'application/json' } })
      window.open(url)
    } catch (e) {
      wait = null
      toast.error(isApiTokenRejected(e) ? 'api token rejected · check the api token below' : 'could not start google sign-in: ' + (e as Error).message)
    }
  }

  // ── Server ──
  let server = $state(apiBaseUrl())
  let serverNote = $state<{ text: string; error?: boolean } | null>(null)
  let testing = $state(false)

  async function testServer() {
    testing = true
    serverNote = null
    try {
      const url = parseServerUrl(server)
      const res = await fetch(url + '/health')
      if (!res.ok) { serverNote = { text: `the server answered ${res.status}.`, error: true }; return }
      // /health is public; the sync API is what needs the token. "Changes since
      // now" proves the token (as typed, saved or not) without downloading notes.
      const typed = token.trim()
      const probe = await fetch(url + '/api/sync/pull?since=' + encodeURIComponent(new Date().toISOString()), { headers: typed ? { Authorization: `Bearer ${typed}` } : {} })
      serverNote = probe.ok
        ? { text: typed ? 'connected — the server accepted the api token.' : 'connected — the server answered without an api token.' }
        : probe.status === 401
          ? { text: typed ? 'the server rejected this api token.' : 'this server requires an api token.', error: true }
          : { text: `the sync api answered ${probe.status}.`, error: true }
    } catch (error) {
      serverNote = { text: error instanceof TypeError && !/URL/.test(error.message) ? 'could not reach that server.' : errorMessage(error, 'could not reach that server.'), error: true }
    } finally {
      testing = false
    }
  }

  function saveServer(url: string | null) {
    try {
      saveServerUrl(url === null ? null : parseServerUrl(url))
      // The sync engine is configured once at startup; restart the renderer.
      window.location.reload()
    } catch (error) {
      serverNote = { text: errorMessage(error, 'enter a full address, e.g. https://api.example.com'), error: true }
    }
  }

  // ── Api token ──
  // The server's RAVEN_API_TOKEN. Saving hands it to the engine at once, so a
  // sync that failed with "api token rejected" recovers on the next run.
  let token = $state(apiToken())
  let storedToken = $state(apiToken())
  let tokenNote = $state<string | null>(null)

  function saveToken(value: string | null) {
    saveApiToken(value)
    token = storedToken = apiToken()
    tokenNote = storedToken ? 'api token saved — it is sent with every sync from now on.' : 'api token cleared — syncs are sent without one.'
  }
</script>

<div class="knowledge-workspace knowledge-theme-dark">
  <aside class="knowledge-files" aria-label="settings sections">
    <div class="knowledge-file-tabs" data-tauri-drag-region><span class="knowledge-pane-title" data-tauri-drag-region>settings</span></div>
    <div class="knowledge-file-scroll">
      {#each SECTIONS as [id, Icon, label] (id)}
        <div class="knowledge-file-row {section === id ? 'is-selected' : ''}" style="padding-left: 12px">
          <button type="button" class="knowledge-file-name" aria-current={section === id ? 'page' : undefined} onclick={() => (section = id)}><Icon size={14} /><span>{label}</span></button>
        </div>
      {/each}
    </div>
    <div class="knowledge-vault"><span>raven</span><SyncStatus compact /></div>
  </aside>
  <div class="knowledge-main">
    <div class="knowledge-tab-bar" data-tauri-drag-region>
      <div class="knowledge-tabs" role="tablist" aria-label="settings">
        <div class="knowledge-tab is-active"><button type="button" role="tab" aria-selected="true"><span>settings</span></button></div>
      </div>
      <div class="knowledge-tab-space" data-tauri-drag-region></div>
    </div>
    <div class="knowledge-settings">
      {#if section === 'connections'}
        <h1>settings</h1>
        <h2>connections</h2>
        <div class="knowledge-setting">
          <div class="knowledge-setting-info">
            <div class="knowledge-setting-name">google</div>
            <div class="knowledge-setting-description">calendar + tasks sync</div>
          </div>
          <div class="knowledge-setting-control">
            {#if google}
              <button type="button" class="knowledge-button is-warning" onclick={() => deleteConnection.mutate(google.id)}>disconnect</button>
            {:else}
              <button type="button" class="knowledge-button is-cta" onclick={connectGoogle}>connect</button>
            {/if}
          </div>
        </div>
        {#if !google && wait}<p class="knowledge-setting-note" role="status">waiting for you to finish signing in with google in your browser…</p>{/if}
        {#if google}
          <div class="knowledge-setting-note">
            <p>connected as {google.displayName ?? 'unknown account'}</p>
            <p>scopes: {google.scopes.join(', ')}</p>
          </div>
        {/if}
        {#if connections.isError}
          <p class="knowledge-setting-note is-error" role="alert">{errorMessage(connections.error, 'could not load connections.')}</p>
          <button type="button" class="knowledge-button" onclick={() => connections.refetch()}>try again</button>
        {/if}
      {:else if section === 'ai'}
        <h1>settings</h1>
        <RefineKeySetting />
      {:else}
        <h1>settings</h1>
        <h2>server</h2>
        <div class="knowledge-setting">
          <div class="knowledge-setting-info">
            <div class="knowledge-setting-name">raven server</div>
            <div class="knowledge-setting-description">notes sync with this address. the default comes from the build ({BUILD_API_URL}); a change applies to this device and restarts the app.</div>
          </div>
          <div class="knowledge-setting-control">
            <input type="url" aria-label="server address" bind:value={server} disabled={apiBaseUrlPinned()} spellcheck="false" />
          </div>
        </div>
        <div class="knowledge-setting">
          <div class="knowledge-setting-info"><div class="knowledge-setting-description">now using {apiBaseUrl()}</div></div>
          <div class="knowledge-setting-control">
            <button type="button" class="knowledge-button" disabled={testing} onclick={testServer}>{testing ? 'testing…' : 'test connection'}</button>
            <button type="button" class="knowledge-button" disabled={apiBaseUrlPinned() || apiBaseUrl() === BUILD_API_URL} onclick={() => saveServer(null)}>use default</button>
            <button type="button" class="knowledge-button is-cta" disabled={apiBaseUrlPinned()} onclick={() => saveServer(server)}>save</button>
          </div>
        </div>
        {#if serverNote}<p class="knowledge-setting-note {serverNote.error ? 'is-error' : ''}" role={serverNote.error ? 'alert' : 'status'}>{serverNote.text}</p>{/if}
        <div class="knowledge-setting">
          <div class="knowledge-setting-info">
            <div class="knowledge-setting-name">api token</div>
            <div class="knowledge-setting-description">the server's RAVEN_API_TOKEN, sent with every sync and file transfer. leave empty for a server without one; the same token goes on each device.</div>
          </div>
          <div class="knowledge-setting-control">
            <input type="password" aria-label="api token" bind:value={token} autocomplete="off" spellcheck="false" />
          </div>
        </div>
        <div class="knowledge-setting">
          <div class="knowledge-setting-info"><div class="knowledge-setting-description">{storedToken ? 'a token is stored on this device' : 'no token stored on this device'}</div></div>
          <div class="knowledge-setting-control">
            <button type="button" class="knowledge-button" disabled={!storedToken} onclick={() => saveToken(null)}>clear</button>
            <button type="button" class="knowledge-button is-cta" onclick={() => saveToken(token)}>save token</button>
          </div>
        </div>
        {#if tokenNote}<p class="knowledge-setting-note" role="status">{tokenNote}</p>{/if}
      {/if}
    </div>
  </div>
</div>
