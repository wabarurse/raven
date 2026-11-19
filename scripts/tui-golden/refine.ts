// What shared/notesEngine/src/refine.ts does with the cases of golden/cases/refine.json: the
// cases of refine.test.ts (plan §6 P10) plus the corners where JavaScript and Rust read a pattern
// differently. The model is scripted the way the unit test scripts it — replies in order,
// streamed four characters at a time — so no case here reaches a network.
import {
  cleanModelOutput, copiedShare, forceLowercase, hasStructure, inventedContent, polishMarkdown, refineMarkdown, refineMessages,
  refineNeedsCheck, refineReport, refineSummary, RefineManager, segmentForRefine, startsBlock,
  REFINE_CHUNK_CHARS, REFINE_MIN_COVERAGE, REFINE_MIN_SELECTION, REFINE_SYSTEM_PROMPT,
  type ChatMessage, type RefineModel, type RefineRange, type RefineSnapshot,
} from '../../shared/notesEngine/src/refine'

type Step =
  | { op: 'check' | 'install' | 'remove' | 'settle' }
  | { op: 'refine'; noteId: string; source: string; title?: string; range?: RefineRange }
  | { op: 'applied'; noteId: string; before: string; range: RefineRange }
  | { op: 'dismiss'; noteId: string }
  | { op: 'until'; noteId: string; phase: string }

type Cases = {
  segment: { text: string; maxChars?: number }[]
  clean: { output: string; title: string }[]
  polish: { markdown: string; source?: string; selection?: boolean }[]
  structure: string[]
  lowercase: string[]
  report: { original: string; refined: string }[]
  copied: { original: string; output: string }[]
  invented: { original: string; output: string }[]
  messages: { text: string; part?: number; parts?: number; selection?: boolean }[]
  markdown: { source: string; title?: string; selection?: boolean; replies: string[] }[]
  manager: { name: string; installed?: boolean; failLoad?: string; replies: string[]; steps: Step[] }[]
}

type Scripted = RefineModel & { calls: ChatMessage[][]; loads: number }

/** refine.test.ts's `scriptedModel`. */
function scriptedModel(replies: string[], options: { failLoad?: string; installed?: boolean } = {}): Scripted {
  const queue = [...replies]
  let installed = options.installed ?? false
  const model: Scripted = {
    name: 'Scripted',
    calls: [],
    loads: 0,
    async isInstalled() { return installed },
    async remove() { installed = false },
    async load(onProgress) {
      model.loads++
      onProgress({ progress: 0.5, text: 'checking your api key…' })
      await Promise.resolve()
      if (options.failLoad) throw new Error(options.failLoad)
      installed = true
    },
    async complete(messages, onDelta, signal) {
      model.calls.push(messages)
      const reply = queue.shift() ?? ''
      for (let at = 0; at < reply.length; at += 4) {
        if (signal.aborted) throw new DOMException('cancelled', 'AbortError')
        onDelta(reply.slice(at, at + 4))
        await Promise.resolve()
      }
      return reply
    },
  }
  return model
}

const settle = () => new Promise((resolve) => setTimeout(resolve, 0))

async function manager(scenario: Cases['manager'][number]): Promise<unknown> {
  const model = scriptedModel(scenario.replies, scenario)
  const refine = new RefineManager(model)
  // Every snapshot the manager publishes, without the ones that say the same as the one before.
  const history: string[] = []
  const record = (snapshot: RefineSnapshot) => {
    const text = JSON.stringify(snapshot)
    if (history.at(-1) !== text) history.push(text)
  }
  refine.subscribe(record)
  const busy = () => refine.snapshot.model.state === 'installing' || Object.values(refine.snapshot.jobs).some((job) => ['queued', 'loading', 'refining'].includes(job.state.phase))
  const installs: Promise<unknown>[] = []
  for (const step of scenario.steps) {
    if (step.op === 'check') await refine.checkModel()
    else if (step.op === 'install') installs.push(refine.install().catch(() => {}))
    else if (step.op === 'remove') await refine.remove()
    else if (step.op === 'refine') refine.refine(step.noteId, step.source, step.title, step.range)
    else if (step.op === 'applied') refine.applied(step.noteId, step.before, step.range)
    else if (step.op === 'dismiss') refine.dismiss(step.noteId)
    else if (step.op === 'until') { for (let i = 0; i < 200 && refine.job(step.noteId)?.state.phase !== step.phase; i++) await Promise.resolve() }
    else { await Promise.all(installs); for (let i = 0; i < 200 && (busy() || i < 3); i++) await settle() }
  }
  return { ...scenario, model: refine.name, loads: model.loads, calls: model.calls.length, history: history.map((text) => JSON.parse(text) as unknown) }
}

async function markdown(input: Cases['markdown'][number]): Promise<unknown> {
  const model = scriptedModel(input.replies)
  const outputs: string[] = []
  const outcome = await refineMarkdown(model, input.source, { title: input.title, selection: input.selection, signal: new AbortController().signal, onOutput: (text) => outputs.push(text) })
    .then((result) => ({ result }), (error: unknown) => ({ error: error instanceof Error ? error.message : String(error) }))
  return { ...input, ...outcome, outputs, calls: model.calls }
}

export async function refine(cases: Cases): Promise<unknown> {
  return {
    constants: { REFINE_CHUNK_CHARS, REFINE_MIN_COVERAGE, REFINE_MIN_SELECTION, REFINE_SYSTEM_PROMPT },
    segment: cases.segment.map((input) => ({ ...input, result: segmentForRefine(input.text, input.maxChars) })),
    clean: cases.clean.map((input) => ({ ...input, result: cleanModelOutput(input.output, input.title) })),
    polish: cases.polish.map((input) => ({ ...input, result: polishMarkdown(input.markdown, input.source, input.selection) })),
    structure: cases.structure.map((markdown) => ({ markdown, hasStructure: hasStructure(markdown), startsBlock: startsBlock(markdown) })),
    lowercase: cases.lowercase.map((markdown) => ({ markdown, result: forceLowercase(markdown), again: forceLowercase(forceLowercase(markdown)) })),
    report: cases.report.map((input) => {
      const result = refineReport(input.original, input.refined)
      return { ...input, result, summary: refineSummary(result), needsCheck: refineNeedsCheck(result) }
    }),
    copied: cases.copied.map((input) => ({ ...input, result: copiedShare(input.original, input.output) })),
    invented: cases.invented.map((input) => ({ ...input, result: inventedContent(input.original, input.output) })),
    messages: cases.messages.map((input) => ({ ...input, result: refineMessages(input.text, input.part, input.parts, input.selection) })),
    markdown: await Promise.all(cases.markdown.map(markdown)),
    manager: await Promise.all(cases.manager.map(manager)),
  }
}
