// WAB-248: the refine model runs off the UI thread so the editor and the
// refine animation stay smooth while WebLLM loads weights and decodes.
import { WebWorkerMLCEngineHandler } from '@mlc-ai/web-llm'

const handler = new WebWorkerMLCEngineHandler()
self.onmessage = (message: MessageEvent) => handler.onmessage(message)
