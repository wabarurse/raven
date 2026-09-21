import { describe, expect, it } from 'vitest'
import { cleanModelOutput, refineMarkdown, refineMessages, refineReport, RefineSession, segmentForRefine, type RefineModel, type RefineState } from './refine'

/** A scripted model: replies in order, streamed a few characters at a time. */
function scriptedModel(replies: string[], options: { failLoad?: string } = {}): RefineModel & { prompts: string[] } {
  const prompts: string[] = []
  return {
    prompts,
    async load(onProgress) {
      onProgress({ progress: 0.5, text: 'Downloading Gemma · 50%' })
      if (options.failLoad) throw new Error(options.failLoad)
    },
    async complete(messages, onDelta, signal) {
      prompts.push(messages.at(-1)!.content)
      const reply = replies.shift() ?? ''
      for (let at = 0; at < reply.length; at += 4) {
        if (signal.aborted) throw new DOMException('cancelled', 'AbortError')
        onDelta(reply.slice(at, at + 4))
        await Promise.resolve()
      }
      return reply
    },
  }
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
    expect(model.prompts[0]).toContain('titled "Plan"')
    expect(model.prompts[0].endsWith('ship teh sync rewrite')).toBe(true)
  })

  it('asks the model to keep everything and fix spelling', () => {
    const prompt = refineMessages('x')[0].content
    expect(prompt).toMatch(/Keep ALL of the information/)
    expect(prompt).toMatch(/Fix spelling, grammar/)
  })
})

describe('RefineSession', () => {
  it('goes loading → refining → review and reports what was kept', async () => {
    const session = new RefineSession(scriptedModel(['- Received the notes.']))
    const phases: RefineState['phase'][] = []
    session.subscribe((state) => { if (phases.at(-1) !== state.phase) phases.push(state.phase) })
    await session.start('recieved the notes')
    expect(phases).toEqual(['loading', 'refining', 'review'])
    expect(session.state).toMatchObject({ phase: 'review', output: '- Received the notes.\n', report: { missing: [], coverage: 1 } })
  })

  it('surfaces a load failure and returns to idle on dismiss', async () => {
    const session = new RefineSession(scriptedModel([], { failLoad: 'Refine needs WebGPU' }))
    await session.start('text')
    expect(session.state).toEqual({ phase: 'error', message: 'Refine needs WebGPU' })
    session.dismiss()
    expect(session.state).toEqual({ phase: 'idle' })
  })

  it('cancelling mid-stream stops the run without reaching review', async () => {
    const session = new RefineSession(scriptedModel(['a long reply '.repeat(50)]))
    const run = session.start('text')
    await new Promise((resolve) => setTimeout(resolve, 0))
    session.dismiss()
    await run
    expect(session.state).toEqual({ phase: 'idle' })
  })
})
