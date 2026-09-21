import { describe, expect, it } from 'vitest'
import { cleanModelOutput, copiedShare, hasStructure, polishMarkdown, refineMarkdown, refineMessages, refineReport, RefineManager, segmentForRefine, type RefineModel, type RefineState } from './refine'

/** A scripted model: replies in order, streamed a few characters at a time. */
function scriptedModel(replies: string[], options: { failLoad?: string; installed?: boolean; gate?: Promise<void> } = {}): RefineModel & { prompts: string[]; temperatures: (number | undefined)[]; loads: number } {
  const prompts: string[] = []
  const temperatures: (number | undefined)[] = []
  let installed = options.installed ?? false
  const model = {
    prompts,
    temperatures,
    loads: 0,
    async isInstalled() { return installed },
    async remove() { installed = false },
    async load(onProgress: (p: { progress: number; text: string }) => void) {
      model.loads++
      onProgress({ progress: 0.5, text: 'Downloading Gemma · 50%' })
      await options.gate
      if (options.failLoad) throw new Error(options.failLoad)
      installed = true
    },
    async complete(messages: { content: string }[], onDelta: (d: string) => void, signal: AbortSignal, opts?: { temperature?: number }) {
      prompts.push(messages.at(-1)!.content)
      temperatures.push(opts?.temperature)
      const reply = replies.shift() ?? ''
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

describe('segmentForRefine', () => {
  it('passes front matter and fenced code through untouched', () => {
    const note = '---\ntags: [a]\n---\nsome notes here\n\n```js\nconst x  =  1\n```\nmore notes'
    expect(segmentForRefine(note)).toEqual([
      { kind: 'verbatim', text: '---\ntags: [a]\n---' },
      { kind: 'text', text: 'some notes here' },
      { kind: 'verbatim', text: '```js\nconst x  =  1\n```' },
      { kind: 'text', text: 'more notes' },
    ])
  })

  it('packs paragraphs into chunks no longer than the limit', () => {
    const paragraphs = Array.from({ length: 6 }, (_, i) => `paragraph ${i} `.repeat(8).trim())
    const chunks = segmentForRefine(paragraphs.join('\n\n'), 200)
    expect(chunks.length).toBeGreaterThan(1)
    for (const chunk of chunks) expect(chunk.text.length).toBeLessThanOrEqual(200)
    expect(chunks.map((c) => c.text).join('\n\n')).toBe(paragraphs.join('\n\n'))
  })

  it('splits one huge paragraph at sentence ends', () => {
    const sentence = 'this is one sentence that goes on. '
    const chunks = segmentForRefine(sentence.repeat(40), 300)
    expect(chunks.length).toBeGreaterThan(1)
    for (const chunk of chunks) expect(chunk.text.length).toBeLessThanOrEqual(300)
  })
})

describe('cleanModelOutput', () => {
  it('drops a chatty preamble, a wrapping fence and a repeated title', () => {
    expect(cleanModelOutput("Here's the cleaned-up note:\n\n```markdown\n# Roadmap\n\n## Next\n- ship it\n```", 'roadmap')).toBe('## Next\n- ship it')
  })

  it('keeps a first heading that is not the title', () => {
    expect(cleanModelOutput('# Other\ntext', 'Roadmap')).toBe('# Other\ntext')
  })
})

describe('refineReport', () => {
  it('counts fixed typos as kept and flags lost links and numbers', () => {
    const original = 'recieved feedback from sam, see [[Graph perf]] and https://x.dev/a. costs $15/mo #money'
    const good = refineReport(original, '- Received feedback from Sam — see [[Graph perf]] and https://x.dev/a.\n- Costs: $15/mo #money')
    expect(good.missing).toEqual([])
    expect(good.coverage).toBe(1)
    const lossy = refineReport(original, '- Received feedback.')
    expect(lossy.missing).toEqual(expect.arrayContaining(['[[Graph perf]]', 'https://x.dev/a', '15', '#money']))
    expect(lossy.coverage).toBeLessThan(0.5)
  })
})

describe('refineMarkdown', () => {
  it('refines each prose chunk, keeps code verbatim and streams the growing result', async () => {
    const model = scriptedModel(['## Plan\n- ship the sync rewrite', '```markdown\n- then mobile\n```'])
    const outputs: string[] = []
    const note = 'ship teh sync rewrite\n\n```sh\nmake dev\n```\nthen mobile'
    const result = await refineMarkdown(model, note, { title: 'Plan', signal: new AbortController().signal, onOutput: (text) => outputs.push(text) })
    expect(result).toBe('## Plan\n- ship the sync rewrite\n\n```sh\nmake dev\n```\n\n- then mobile\n')
    expect(outputs.length).toBeGreaterThan(4)
    expect(outputs.at(-1)).toBe(result)
    expect(model.prompts[0]).toContain('part 1 of 2')
    // The title stays out of the prompt: naming it made Gemma echo the note back under it.
    expect(model.prompts[0]).not.toContain('Plan')
    expect(model.prompts[0].endsWith('ship teh sync rewrite')).toBe(true)
  })

  it('asks for topics and sub-ideas, free rewording, nothing added', () => {
    const prompt = refineMessages('x')[0].content
    expect(prompt).toMatch(/"## " headings for the main topics and "### " subheadings/)
    expect(prompt).toMatch(/reword freely, but keep every idea and detail/)
    expect(prompt).toMatch(/do not add explanations, advice/)
  })
})

describe('polishMarkdown', () => {
  it('turns bold-only lines into headings and evens out the markdown', () => {
    const raw = '# Trip\n\n**Flights**\n* $1400 before Feb\n+ check [[Aeroplan]]\n\n\n**Food:**\n- ramen\n##  \n'
    expect(polishMarkdown(raw, 'flights 1400 before feb, check aeroplan, ramen')).toBe('## Trip\n\n### Flights\n- $1400 before Feb\n- check Aeroplan\n\n### Food\n- ramen')
  })

  it('makes a short "Label:" line above a list a sub-heading, but not a sentence', () => {
    expect(polishMarkdown('## Burnout\nThings that help:\n- walking\n\nI think it is because of this: meetings.\n- x')).toBe('## Burnout\n### Things that help\n- walking\n\nI think it is because of this: meetings.\n- x')
  })

  it('puts a separator between main sections, once', () => {
    expect(polishMarkdown('## One\ntext\n## Two\n- a\n\n---\n\n## Three\nb')).toBe('## One\ntext\n\n---\n\n## Two\n- a\n\n---\n\n## Three\nb')
  })

  it('tidies a heading with extra spaces after the hashes', () => {
    expect(polishMarkdown('##  Moving\n\n###  Why\ntext')).toBe('## Moving\n\n### Why\ntext')
  })

  it('keeps wiki links the author wrote and leaves code blocks alone', () => {
    expect(polishMarkdown('- see [[Graph perf]]\n```\n**not a heading**\n```', 'see [[Graph perf]]')).toBe('- see [[Graph perf]]\n```\n**not a heading**\n```')
  })

  it('knows structured output from plain paragraphs', () => {
    expect(hasStructure('## A\ntext')).toBe(true)
    expect(hasStructure('- a')).toBe(true)
    expect(hasStructure('Just a paragraph.\nAnother one.')).toBe(false)
  })
})

describe('refineMarkdown retries', () => {
  const rough = 'went to the market and bought apples and pears then called mom about the party on saturday and we decided on the park'
  it('asks again when the answer has no structure, and keeps the better one', async () => {
    const model = scriptedModel(['Went to the market and bought apples and pears.', '## Market\n- Bought apples and pears.\n\n## Party\n- Called Mom about the party on Saturday; we decided on the park.'])
    const result = await refineMarkdown(model, rough, { signal: new AbortController().signal, onOutput: () => {} })
    expect(model.prompts).toHaveLength(2)
    expect(model.temperatures).toEqual([0.2, 0.6])
    expect(result).toContain('## Party')
  })

  it('asks again when the answer only echoes the rough notes under a heading', async () => {
    const echo = '## Saturday\n\n' + rough
    const model = scriptedModel([echo, '## Market\n- Went to the market and bought apples and pears.\n\n## Party\n- Then called Mom about the party on Saturday, and we decided on the park.'])
    expect(copiedShare(rough, echo)).toBe(1)
    const result = await refineMarkdown(model, rough, { signal: new AbortController().signal, onOutput: () => {} })
    expect(model.prompts).toHaveLength(2)
    expect(result).toContain('## Party')
  })

  it('keeps a structured first answer that kept the content', async () => {
    const model = scriptedModel(['## Market\n- Went to the market and bought apples and pears.\n\n## Party\n- Then called Mom about the party on Saturday, and we decided on the park.'])
    await refineMarkdown(model, rough, { signal: new AbortController().signal, onOutput: () => {} })
    expect(model.prompts).toHaveLength(1)
  })
})

describe('RefineManager', () => {
  const settle = () => new Promise((resolve) => setTimeout(resolve, 0))
  const until = async (check: () => boolean) => { for (let i = 0; i < 200 && !check(); i++) await settle() }

  it('reports the model missing, installs it once for concurrent callers, then ready', async () => {
    const model = scriptedModel([])
    const manager = new RefineManager(model)
    await manager.checkModel()
    expect(manager.snapshot.model).toEqual({ state: 'missing' })
    const states: string[] = []
    manager.subscribe((s) => { if (states.at(-1) !== s.model.state) states.push(s.model.state) })
    await Promise.all([manager.install(), manager.install()])
    expect(model.loads).toBe(1)
    expect(states).toEqual(['installing', 'ready'])
    await manager.remove()
    expect(manager.snapshot.model).toEqual({ state: 'missing' })
  })

  it('refines in the background: queued → loading → refining → review, one job per note', async () => {
    const manager = new RefineManager(scriptedModel(['- Received the notes.'], { installed: true }))
    const phases: RefineState['phase'][] = []
    manager.subscribe((s) => { const phase = s.jobs.a?.state.phase; if (phase && phases.at(-1) !== phase) phases.push(phase) })
    manager.refine('a', 'recieved the notes', 'Inbox')
    manager.refine('a', 'something else')
    await until(() => manager.job('a')?.state.phase === 'review')
    expect(phases).toEqual(['queued', 'loading', 'refining', 'review'])
    expect(manager.job('a')).toMatchObject({ source: 'recieved the notes', state: { phase: 'review', output: '- Received the notes.\n', report: { missing: [], coverage: 1 } } })
    manager.dismiss('a')
    expect(manager.job('a')).toBeUndefined()
  })

  it('runs jobs one at a time, and the first refine installs a missing model', async () => {
    let open!: () => void
    const model = scriptedModel(['- One.', '- Two.'], { gate: new Promise((resolve) => (open = resolve)) })
    const manager = new RefineManager(model)
    manager.refine('a', 'one')
    manager.refine('b', 'two')
    await settle()
    expect(manager.snapshot.model.state).toBe('installing')
    expect(manager.job('a')?.state.phase).toBe('loading')
    expect(manager.job('b')?.state.phase).toBe('queued')
    open()
    await until(() => manager.job('b')?.state.phase === 'review')
    expect(manager.job('a')?.state).toMatchObject({ phase: 'review', output: '- One.\n' })
    expect(manager.snapshot.model.state).toBe('ready')
  })

  it('surfaces a load failure on the job and the model', async () => {
    const manager = new RefineManager(scriptedModel([], { failLoad: 'Refine needs WebGPU' }))
    manager.refine('a', 'text')
    await until(() => manager.job('a')?.state.phase === 'error')
    expect(manager.job('a')?.state).toEqual({ phase: 'error', message: 'Refine needs WebGPU' })
    expect(manager.snapshot.model).toEqual({ state: 'error', message: 'Refine needs WebGPU' })
  })

  it('cancelling mid-stream drops the job without reaching review', async () => {
    const manager = new RefineManager(scriptedModel(['a long reply '.repeat(80)], { installed: true }))
    manager.refine('a', 'text')
    await until(() => manager.job('a')?.state.phase === 'refining')
    manager.dismiss('a')
    await until(() => false)
    expect(manager.job('a')).toBeUndefined()
  })
})
