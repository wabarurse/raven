// WAB-248: the local model behind "Refine" — Google's Gemma 2 (2B or 9B,
// 4-bit; the user picks in onboarding/Settings, the device recommends) on
// WebGPU through WebLLM, inside the app's own renderer (a web worker). The
// weights download from Hugging Face once — from onboarding, Settings, or the
// first refine — and are cached in IndexedDB (the
// Cache API is not reliable on v1's file:// or v2's tauri:// origin). v2
// reuses this module through its bridge.
import type { WebWorkerMLCEngine } from '@mlc-ai/web-llm'
import type { ChatMessage, RefineLoadProgress, RefineModel, RefineModelSpec } from '@notes-engine/refine'

/** Free the model's GPU memory (2–6 GB) once refine has been idle this long. */
const IDLE_UNLOAD_MS = 10 * 60_000

let engine: Promise<WebWorkerMLCEngine> | undefined
/** Which model `engine` holds. */
let loaded: RefineModelSpec | undefined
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
  loaded = undefined
}

async function start(spec: RefineModelSpec): Promise<WebWorkerMLCEngine> {
  if (!('gpu' in navigator) || !(await (navigator as Navigator & { gpu: { requestAdapter(): Promise<unknown> } }).gpu.requestAdapter())) {
    throw new Error('Refine needs WebGPU, which this device does not offer.')
  }
  const { webllm, config } = await appConfig()
  worker = new Worker(new URL('./refine.worker.ts', import.meta.url), { type: 'module' })
  return webllm.CreateWebWorkerMLCEngine(worker, spec.id, {
    appConfig: config,
    initProgressCallback: (report) => progressListener?.({ progress: report.progress, text: loadText(spec, report.text, report.progress) }),
  })
}

/** WebLLM's own progress lines are long and technical; the pill only needs the gist. */
function loadText(spec: RefineModelSpec, text: string, progress: number): string {
  if (/fetching/i.test(text)) return `Downloading ${spec.name} · ${Math.round(progress * 100)}%`
  if (/shader|finish/i.test(text)) return `Warming up ${spec.name}…`
  return `Loading ${spec.name} · ${Math.round(progress * 100)}%`
}

export const webLlmRefineModel: RefineModel = {
  async isInstalled(spec) {
    const { webllm, config } = await appConfig()
    return webllm.hasModelInCache(spec.id, config)
  },
  async remove(spec) {
    if (loaded?.id === spec.id) stop()
    const { webllm, config } = await appConfig()
    await webllm.deleteModelAllInfoInCache(spec.id, config)
  },
  async load(spec, onProgress) {
    clearTimeout(idleTimer)
    if (loaded && loaded.id !== spec.id) stop()
    progressListener = onProgress
    loaded = spec
    engine ??= start(spec)
    try { await engine } catch (error) { stop(); throw error }
    finally { progressListener = undefined; scheduleUnload() }
  },
  async complete(messages: ChatMessage[], onDelta, signal, options) {
    const ready = await (engine ?? Promise.reject(new Error('Refine model is not loaded')))
    clearTimeout(idleTimer)
    const stop = () => ready.interruptGenerate()
    signal.addEventListener('abort', stop)
    try {
      await ready.resetChat()
      const stream = await ready.chat.completions.create({ messages, stream: true, temperature: options?.temperature ?? 0.2, max_tokens: 3072 })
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
