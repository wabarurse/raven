// WAB-248: the local model behind "Refine" — Google's Gemma 2 (2B, 4-bit) on
// WebGPU through WebLLM, inside the app's own renderer (a web worker). The
// weights (~1.5 GB) download from Hugging Face once — from the first-run
// prompt, Settings, or the first refine — and are cached in IndexedDB (the
// Cache API is not reliable on v1's file:// origin). v2 refines with Claude
// instead (desktop/v2/src/lib/claudeRefine.ts).
import type { WebWorkerMLCEngine } from '@mlc-ai/web-llm'
import type { ChatMessage, RefineLoadProgress, RefineModel } from '@notes-engine/refine'
import { REFINE_MODEL_NAME } from '@notes-engine/refine'

export const REFINE_MODEL_ID = 'gemma-2-2b-it-q4f16_1-MLC'
/** Weights earlier builds could download (a 9B option, since dropped); deleted once the 2B runs. */
const RETIRED_MODEL_IDS = ['gemma-2-9b-it-q4f16_1-MLC']
/** Free the ~2 GB of GPU memory once refine has been idle this long. */
const IDLE_UNLOAD_MS = 10 * 60_000

let engine: Promise<WebWorkerMLCEngine> | undefined
let worker: Worker | undefined
let progressListener: ((progress: RefineLoadProgress) => void) | undefined
let idleTimer: ReturnType<typeof setTimeout> | undefined

function scheduleUnload() {
  clearTimeout(idleTimer)
  idleTimer = setTimeout(stop, IDLE_UNLOAD_MS)
}

const appConfig = async () => { const webllm = await import('@mlc-ai/web-llm'); return { webllm, config: { ...webllm.prebuiltAppConfig, cacheBackend: 'indexeddb' as const } } }

function stop() {
  clearTimeout(idleTimer)
  worker?.terminate()
  worker = undefined
  engine = undefined
}

async function start(): Promise<WebWorkerMLCEngine> {
  if (!('gpu' in navigator) || !(await (navigator as Navigator & { gpu: { requestAdapter(): Promise<unknown> } }).gpu.requestAdapter())) {
    throw new Error('Refine needs WebGPU, which this device does not offer.')
  }
  const { webllm, config } = await appConfig()
  worker = new Worker(new URL('./refine.worker.ts', import.meta.url), { type: 'module' })
  return webllm.CreateWebWorkerMLCEngine(worker, REFINE_MODEL_ID, {
    appConfig: config,
    initProgressCallback: (report) => progressListener?.({ progress: report.progress, text: loadText(report.text, report.progress) }),
  })
}

/** WebLLM's own progress lines are long and technical; the pill only needs the gist. */
function loadText(text: string, progress: number): string {
  if (/fetching/i.test(text)) return `Downloading Gemma · ${Math.round(progress * 100)}%`
  if (/shader|finish/i.test(text)) return 'Warming up Gemma…'
  return `Loading Gemma · ${Math.round(progress * 100)}%`
}

async function deleteRetiredModels() {
  const { webllm, config } = await appConfig()
  for (const id of RETIRED_MODEL_IDS) if (await webllm.hasModelInCache(id, config).catch(() => false)) await webllm.deleteModelAllInfoInCache(id, config).catch(() => {})
}

/** Gemma's chat template has no system role: the rules lead the first user turn instead. */
export function foldSystem(messages: ChatMessage[]): { role: 'user' | 'assistant'; content: string }[] {
  const system = messages.filter((m) => m.role === 'system').map((m) => m.content).join('\n\n')
  const rest = messages.filter((m): m is ChatMessage & { role: 'user' | 'assistant' } => m.role !== 'system')
  if (!system) return rest
  const first = rest.findIndex((m) => m.role === 'user')
  return first < 0 ? [{ role: 'user', content: system }, ...rest] : rest.map((m, i) => (i === first ? { ...m, content: system + '\n\n' + m.content } : m))
}

export const webLlmRefineModel: RefineModel = {
  name: REFINE_MODEL_NAME,
  async isInstalled() {
    const { webllm, config } = await appConfig()
    return webllm.hasModelInCache(REFINE_MODEL_ID, config)
  },
  async remove() {
    stop()
    const { webllm, config } = await appConfig()
    await webllm.deleteModelAllInfoInCache(REFINE_MODEL_ID, config)
  },
  async load(onProgress) {
    clearTimeout(idleTimer)
    progressListener = onProgress
    engine ??= start()
    try { await engine } catch (error) { stop(); throw error }
    finally { progressListener = undefined; scheduleUnload() }
    void deleteRetiredModels()
  },
  async complete(messages: ChatMessage[], onDelta, signal) {
    const ready = await (engine ?? Promise.reject(new Error('Refine model is not loaded')))
    clearTimeout(idleTimer)
    const stop = () => ready.interruptGenerate()
    signal.addEventListener('abort', stop)
    try {
      await ready.resetChat()
      const stream = await ready.chat.completions.create({ messages: foldSystem(messages), stream: true, temperature: 0.2, max_tokens: 3072 })
      let reply = ''
      for await (const chunk of stream) {
        const delta = chunk.choices[0]?.delta?.content ?? ''
        if (delta) { reply += delta; onDelta(delta) }
      }
      if (signal.aborted) throw new DOMException('Refine was cancelled', 'AbortError')
      return reply
    } finally {
      signal.removeEventListener('abort', stop)
      scheduleUnload()
    }
  },
}

declare global {
  interface Window {
    /** e2e seam: specs swap in a scripted model instead of downloading Gemma. */
    __TWOZERO_REFINE_MODEL__?: RefineModel
  }
}

/** The model a refine run uses: the e2e stand-in when a spec installed one, Gemma otherwise. */
export const refineModel = (): RefineModel => window.__TWOZERO_REFINE_MODEL__ ?? webLlmRefineModel
