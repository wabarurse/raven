// The model behind ✦ Refine on desktop v2: Claude Haiku over the user's own
// Anthropic API key. The key lives on the Rust side (src-tauri/src/refine.rs:
// a private file in the app's data dir, never in the webview, SQLite or sync)
// and so does the HTTP call — the webview only sends the request body and
// receives the text as it streams.
import type { ChatMessage, RefineModel } from '@notes-engine/refine'

export const CLAUDE_MODEL_ID = 'claude-haiku-5-5'
export const CLAUDE_MODEL_NAME = 'Claude Haiku 5.5'
/** Room for the longest chunk (REFINE_CHUNK_CHARS) to come back in full. */
export const CLAUDE_MAX_TOKENS = 16_000

/**
 * The Messages API body for one completion. The system message (the refine
 * rules) goes in `system`; the rest are the turns. Effort stays low: a rewrite
 * is not a reasoning task, and low is the fast, cheap setting on Haiku.
 * No `temperature` — Haiku 5.5 rejects any value but the default.
 */
export function requestBody(messages: ChatMessage[]): Record<string, unknown> {
  const system = messages.filter((m) => m.role === 'system').map((m) => m.content).join('\n\n')
  return {
    model: CLAUDE_MODEL_ID,
    max_tokens: CLAUDE_MAX_TOKENS,
    stream: true,
    ...(system ? { system } : {}),
    messages: messages.filter((m) => m.role !== 'system').map(({ role, content }) => ({ role, content })),
    output_config: { effort: 'low' },
  }
}

/** The saved key was checked once this session (a free request); a new key resets it. */
let verified = false

export const claudeRefineModel: RefineModel = {
  name: CLAUDE_MODEL_NAME,
  async isInstalled() {
    const { invoke } = await import('@tauri-apps/api/core')
    return invoke<boolean>('refine_has_key')
  },
  async load(onProgress) {
    if (verified) return
    const { invoke } = await import('@tauri-apps/api/core')
    onProgress({ progress: 0, text: 'Checking your API key…' })
    await invoke('refine_check_key')
    verified = true
  },
  async remove() {
    verified = false
    const { invoke } = await import('@tauri-apps/api/core')
    await invoke('refine_clear_key')
  },
  async complete(messages, onDelta, signal) {
    const { Channel, invoke } = await import('@tauri-apps/api/core')
    const id = crypto.randomUUID()
    const deltas = new Channel<string>()
    deltas.onmessage = (delta) => { if (!signal.aborted) onDelta(delta) }
    const cancel = () => { void invoke('refine_cancel', { id }) }
    signal.addEventListener('abort', cancel)
    try {
      const reply = await invoke<string>('refine_complete', { id, body: requestBody(messages), onDelta: deltas })
      if (signal.aborted) throw new DOMException('Refine was cancelled', 'AbortError')
      return reply
    } catch (error) {
      if (signal.aborted) throw new DOMException('Refine was cancelled', 'AbortError')
      throw error instanceof Error ? error : new Error(String(error))
    } finally {
      signal.removeEventListener('abort', cancel)
    }
  },
}

/** Settings → Refine: store the key on the native side. */
export async function saveClaudeApiKey(key: string): Promise<void> {
  verified = false
  const { invoke } = await import('@tauri-apps/api/core')
  await invoke('refine_set_key', { key })
}
