import { describe, expect, it } from 'vitest'
import { cleanModelOutput, copiedShare, restoreCasing, hasStructure, inventedContent, lowercaseStyle, polishMarkdown, refineMarkdown, refineMessages, refineReport, RefineManager, segmentForRefine, type RefineModel, type RefineState } from './refine'

/** A scripted model: replies in order, streamed a few characters at a time. */
function scriptedModel(replies: string[], options: { failLoad?: string; installed?: boolean; gate?: Promise<void>; proofread?: (text: string) => string } = {}): RefineModel & { prompts: string[]; temperatures: (number | undefined)[]; loads: number } {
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
      const prompt = messages.at(-1)!.content
      // Pass one (proofread) hands the text back as it is unless the script says otherwise.
      if (prompt.startsWith('Rewrite this text with correct spelling')) {
        const text = prompt.slice(prompt.indexOf('Text:\n') + 6)
        const fixed = options.proofread?.(text) ?? text
        onDelta(fixed)
        return fixed
      }
      prompts.push(prompt)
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
    // Keys and ids are worth flagging when a refine drops them.
    expect(refineReport('my key vcp_0YbNOalXtsiDplth and prj_TsNxKPwjBtIILg0', 'nothing here').missing).toEqual(expect.arrayContaining(['vcp_0YbNOalXtsiDplth', 'prj_TsNxKPwjBtIILg0']))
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

  it('tells the model to break a highlighted excerpt into bullets, with no headings', () => {
    const prompt = refineMessages('x', 1, 1, true)[0].content
    expect(prompt).toMatch(/Break this piece of a note into its separate points/)
    expect(prompt).toMatch(/Do not write a heading/)
  })

  it('asks for organized Markdown, lists the Markdown it can use, nothing added', () => {
    const prompt = refineMessages('x')[0].content
    expect(prompt).toMatch(/Organize these notes into a well-structured, easy-to-read Markdown document/)
    expect(prompt).toMatch(/Markdown you can use:/)
    expect(prompt.length).toBeLessThan(600) // a small model drowns in rules
    expect(prompt).toMatch(/Use only what is in the notes/)
    // A one-liner gets an extra line, or the model turns it into an essay.
    expect(prompt).toMatch(/keep your answer about as short/)
    expect(refineMessages('x'.repeat(500))[0].content).not.toMatch(/keep your answer about as short/)
  })
})

describe('polishMarkdown', () => {
  it('turns bold-only lines into headings and evens out the markdown', () => {
    const raw = '# Trip\n\n**Flights**\n* $1400 before Feb\n+ check [[Aeroplan]]\n\n\n**Food:**\n- ramen\n##  \n'
    expect(polishMarkdown(raw, 'flights 1400 before feb, check aeroplan, ramen')).toBe('## Trip\n### Flights\n- $1400 before Feb\n- check Aeroplan\n### Food\n- ramen')
  })

  it('makes a short "Label:" line above a list a sub-heading, but not a sentence', () => {
    expect(polishMarkdown('## Burnout\nThings that help:\n- walking\n\nI think it is because of this: meetings.\n- x')).toBe('## Burnout\n### Things that help\n- walking\n\nI think it is because of this: meetings.\n- x')
  })

  it('puts a separator between main sections, once', () => {
    expect(polishMarkdown('## One\ntext\n## Two\n- a\n\n---\n\n## Three\nb')).toBe('## One\ntext\n\n---\n## Two\n- a\n---\n## Three\nb')
  })

  it('places separators itself and drops empty headings, whatever the model did', () => {
    const model = '---\n## Feeling Burnt Out\n\n---\n\n## Causes\n- meetings\n---\n---\n## Solutions\n\n---\n## Addressing All Hands\n- talk to Dana\n\n---\n'
    expect(polishMarkdown(model)).toBe('## Causes\n- meetings\n---\n## Addressing All Hands\n- talk to Dana')
  })

  it('keeps a table and a heading that has sub-headings under it', () => {
    expect(polishMarkdown('## Trip\n### Food\n| a | b |\n|---|---|\n| 1 | 2 |')).toBe('## Trip\n### Food\n| a | b |\n|---|---|\n| 1 | 2 |')
  })

  it('keeps blank lines only where Markdown needs them', () => {
    const model = '## Plan\n\nWe need to ship **sync**.\n\nIt blocks mobile.\n\n- a\n\n- b\n\n## Next\n\n| x | y |\n|---|---|\n| 1 | 2 |\n\nAfter the table.\n\n> quote\n\nAfter the quote.'
    // Between paragraphs, and before a paragraph that would otherwise join a list, table or quote — nowhere else.
    expect(polishMarkdown(model)).toBe('## Plan\nWe need to ship **sync**.\n\nIt blocks mobile.\n- a\n- b\n---\n## Next\n| x | y |\n|---|---|\n| 1 | 2 |\n\nAfter the table.\n> quote\n\nAfter the quote.')
  })

  it('turns a heading inside a highlighted piece into bold text', () => {
    expect(polishMarkdown('## offsite planning\n- book flights', 'for the offsite: book flights', true)).toBe('**offsite planning**\n- book flights')
    expect(polishMarkdown('## offsite planning\n- book flights', 'for the offsite: book flights')).toBe('## offsite planning\n- book flights')
  })

  it('drops empty list items the model leaves behind', () => {
    expect(polishMarkdown('## description\n-\n-  \n- real item')).toBe('## description\n- real item')
  })

  it('drops a closing separator and an empty last heading', () => {
    expect(polishMarkdown('## A\n- x\n\n---\n\n## Notes\n\n---\n')).toBe('## A\n- x')
  })

  it('tidies a heading with extra spaces after the hashes', () => {
    expect(polishMarkdown('##  Moving\n\n###  Why\ntext')).toBe('## Moving\n### Why\ntext')
    expect(polishMarkdown('## Things that help:\n- walking')).toBe('## Things that help\n- walking')
  })

  it('unwraps a [text](url) link the model invented, keeping the words', () => {
    expect(polishMarkdown('- tracked in [PHO-17648](https://linear.app/made/up)', 'tracked in PHO-17648')).toBe('- tracked in PHO-17648')
    expect(polishMarkdown('- see [the plan](https://x.dev/a)', 'see the plan https://x.dev/a')).toBe('- see [the plan](https://x.dev/a)')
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

describe('restoreCasing', () => {
  const note = 'things that help: walking in the morning without my phone. talking to dana about slack at night. and export the PDF on friday'
  it('lowercases what the model capitalized, including headings it invented', () => {
    expect(restoreCasing('## Things That Help\n### Action Items\n- Walking in the morning without my phone', note))
      .toBe('## things that help\n### action items\n- walking in the morning without my phone')
  })

  it("puts back the author's own spelling of a word the model re-cased", () => {
    const note = 'jev is a new classification model. i think we can use jev in the v3 agent. first we need more evals'
    expect(restoreCasing('## jEv\n- JEV is a new model for the V3 agent', note)).toBe('## jev\n- jev is a new model for the v3 agent')
  })

  it('does not treat capitals from an earlier refine as the author\'s style', () => {
    // A note that was refined before is full of sentence-initial capitals; they are not proof of anything.
    const note = 'daytona isnt soc2 compliant, we need to move the evals and workflows.\n- All of it needs to move to the new service.\n- This is tracked in PHO-17648.\ntalked to Dana about it'
    expect(restoreCasing('## Moving Hosts\n- All of it needs to move. This is tracked in PHO-17648. Talked to Dana.', note))
      .toBe('## moving hosts\n- all of it needs to move. this is tracked in PHO-17648. talked to Dana.')
  })

  it('keeps the names the author capitalized and acronyms', () => {
    expect(restoreCasing('- Talking to Dana about Slack\n- Export the PDF', 'talking to Dana about slack. export the PDF on friday. nothing else to do today'))
      .toBe('- talking to Dana about slack\n- export the PDF')
  })

  it('leaves a note that is already written in sentence case alone', () => {
    const proper = 'Met with Sam about the roadmap. We need to ship sync first. Mobile follows after that.'
    expect(restoreCasing('## Roadmap\n- Met with Sam about the roadmap.', proper)).toBe('## Roadmap\n- Met with Sam about the roadmap.')
  })

  it('reads the style from how sentences start, not from the first word', () => {
    expect(restoreCasing('## Notes', 'Dana said this: ' + note)).toBe('## notes')
  })

  it('takes the style from the whole note, so an already-refined chunk does not flip it', () => {
    const wholeNote = note + '\n- All of it needs to move to the new service.\n- This is tracked in PHO-17648.'
    const refinedChunk = '- All of it needs to move to the new service.\n- This is tracked in PHO-17648.'
    expect(restoreCasing('## Action Items', refinedChunk)).toBe('## Action Items') // the chunk alone reads as sentence case
    expect(restoreCasing('## Action Items', refinedChunk, lowercaseStyle(wholeNote))).toBe('## action items')
  })
})

describe('proofreading pass', () => {
  const rough = 'we need to right more tests becuase last release broke prod twice'
  it('fixes spelling first, then structures the corrected text', async () => {
    const model = scriptedModel(['- we need to write more tests because the last release broke prod twice'], {
      proofread: () => 'we need to write more tests because last release broke prod twice',
    })
    const result = await refineMarkdown(model, rough, { signal: new AbortController().signal })
    // The structure pass sees the corrected text, not the typos.
    expect(model.prompts[0]).toContain('we need to write more tests because')
    expect(result).toContain('- we need to write more tests because')
  })

  it('throws away a proofread that drops content', async () => {
    const model = scriptedModel(['- we need to right more tests becuase last release broke prod twice'], {
      proofread: () => 'we need more tests',
    })
    await refineMarkdown(model, rough, { signal: new AbortController().signal })
    expect(model.prompts[0]).toContain('becuase') // the author's text stands
  })
})

describe('refineMarkdown retries', () => {
  const rough = 'went to the market and bought apples and pears then called mom about the party on saturday and we decided on the park'
  it('asks again when the answer has no structure, and keeps the better one — without streaming the second try', async () => {
    const model = scriptedModel(['Went to the market and bought apples and pears.', '## Market\n- Bought apples and pears.\n\n## Party\n- Called Mom about the party on Saturday; we decided on the park.'])
    const streamed: string[] = []
    const result = await refineMarkdown(model, rough, { signal: new AbortController().signal, onOutput: (text) => streamed.push(text) })
    // The first answer streams in; the second only appears once it has won (no second write-out on screen).
    // Every frame showing the second answer is the whole thing — it was never typed out.
    expect(streamed.filter((text) => text.includes('## market')).every((text) => text.trim() === result.trim())).toBe(true)
    expect(model.prompts).toHaveLength(2)
    expect(model.temperatures).toEqual([0.2, 0.6])
    expect(result).toContain('## party')
  })

  it('asks again when the answer only echoes the rough notes under a heading', async () => {
    const echo = '## Saturday\n\n' + rough
    const model = scriptedModel([echo, '## Market\n- Went to the market and bought apples and pears.\n\n## Party\n- Then called Mom about the party on Saturday, and we decided on the park.'])
    expect(copiedShare(rough, echo)).toBe(1)
    const result = await refineMarkdown(model, rough, { signal: new AbortController().signal, onOutput: () => {} })
    expect(model.prompts).toHaveLength(2)
    expect(result).toContain('## party')
  })

  it('asks again when the answer fills in a template instead of organizing', async () => {
    const note = 'plays: stats at the top (summation of all runs), description, cases (auto collapsed), for each case stats, description, rubric info'
    const model = scriptedModel(['## Plays\n- **Case 1:** [Insert stats here]', '## Plays\n- Stats at the top (summation of all runs)\n- Description\n- Cases (auto collapsed): for each case stats, description, rubric info'])
    const result = await refineMarkdown(model, note, { signal: new AbortController().signal, onOutput: () => {} })
    expect(model.prompts).toHaveLength(2)
    expect(result).not.toContain('[Insert')
  })

  it('leaves the text alone when both tries invent a document around it', async () => {
    const fragment = 'and talk to dana about shortening the all hands to 45 min'
    const invented = '## Agenda\n> The all hands is 45 minutes.\n## Topics\n' + '- Review of Q2 performance and the sales figures for the team.\n'.repeat(6)
    const model = scriptedModel([invented, invented])
    await expect(refineMarkdown(model, fragment, { signal: new AbortController().signal, onOutput: () => {} }))
      .rejects.toThrow(/Nothing to organize here/)
    expect(model.prompts).toHaveLength(2)
  })

  it('keeps a structured first answer that kept the content', async () => {
    const model = scriptedModel(['## Market\n- Went to the market and bought apples and pears.\n\n## Party\n- Then called Mom about the party on Saturday, and we decided on the park.'])
    await refineMarkdown(model, rough, { signal: new AbortController().signal, onOutput: () => {} })
    expect(model.prompts).toHaveLength(1)
  })
})

describe('inventedContent', () => {
  const plays = 'plays: stats at the top (summation of all runs), description, cases (auto collapsed), for each case, stats the top (summation of all runs), description, rubric info'
  it('flags template placeholders the author never wrote', () => {
    expect(inventedContent(plays, '## Plays\n- **Stats:** [Insert stats here]')).toBe(true)
    expect(inventedContent(plays, '## Stats\n- **Total Runs:** [Total Runs]')).toBe(true)
    expect(inventedContent('see [[Graph perf]] and [link](https://x.dev)', '- See [[Graph perf]] and [link](https://x.dev)')).toBe(false)
  })

  it('flags a bare link the author never wrote', () => {
    expect(inventedContent('idea: a weekly review note', '- see https://www.example.com/weekly')).toBe(true)
    expect(inventedContent('see https://x.dev/a for the plan', '- See https://x.dev/a for the plan')).toBe(false)
  })

  it('flags an answer padded far beyond the note, not a faithful one', () => {
    expect(inventedContent(plays, '## Plays\n### Stats\n- Summation of all runs\n### Description\n### Cases\n- Auto collapsed\n  - For each case: stats (summation of all runs), description, rubric info')).toBe(false)
    expect(inventedContent(plays, '## Plays\n' + '- The stats include runs, hits, errors and many other useful numbers for the team.\n'.repeat(8))).toBe(true)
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
    manager.applied('a', 'recieved the notes', { from: 0, to: 21 })
    expect(manager.job('a')?.state).toMatchObject({ phase: 'applied', before: 'recieved the notes', range: { from: 0, to: 21 } })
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
