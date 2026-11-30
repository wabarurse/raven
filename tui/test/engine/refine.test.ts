import { describe, expect, it } from 'bun:test';
import { cleanModelOutput, copiedShare, forceLowercase, hasStructure, inventedContent, polishMarkdown, refineMarkdown, refineMessages, refineReport, segmentForRefine, type ChatMessage, type RefineModel, type RefineState } from '../../src/engine/refine';
function scriptedModel(replies: string[], options: {
    failLoad?: string;
    installed?: boolean;
    gate?: Promise<void>;
} = {}): RefineModel & {
    calls: ChatMessage[][];
    prompts: string[];
    loads: number;
} {
    const calls: ChatMessage[][] = [];
    const prompts: string[] = [];
    let installed = options.installed ?? false;
    const model = {
        name: 'Scripted',
        calls,
        prompts,
        loads: 0,
        async isInstalled() { return installed; },
        async remove() { installed = false; },
        async load(onProgress: (p: {
            progress: number;
            text: string;
        }) => void) {
            model.loads++;
            onProgress({ progress: 0.5, text: 'checking your api key…' });
            await options.gate;
            if (options.failLoad !== undefined)
                throw new Error(options.failLoad);
            installed = true;
        },
        async complete(messages: ChatMessage[], onDelta: (d: string) => void, signal: AbortSignal) {
            calls.push(messages);
            prompts.push(messages.at(-1)?.content ?? "");
            const reply = replies.shift() ?? '';
            for (let at = 0; at < reply.length; at += 4) {
                if (signal.aborted)
                    throw new DOMException('cancelled', 'AbortError');
                onDelta(reply.slice(at, at + 4));
                await Promise.resolve();
            }
            return reply;
        },
    };
    return model;
}
describe('segmentForRefine', () => {
    it('passes front matter and fenced code through untouched', () => {
        const note = '---\ntags: [a]\n---\nsome notes here\n\n```js\nconst x  =  1\n```\nmore notes';
        expect(segmentForRefine(note)).toEqual([
            { kind: 'verbatim', text: '---\ntags: [a]\n---' },
            { kind: 'text', text: 'some notes here' },
            { kind: 'verbatim', text: '```js\nconst x  =  1\n```' },
            { kind: 'text', text: 'more notes' },
        ]);
    });
    it('packs paragraphs into chunks no longer than the limit', () => {
        const paragraphs = Array.from({ length: 6 }, (_, i) => `paragraph ${i} `.repeat(8).trim());
        const chunks = segmentForRefine(paragraphs.join('\n\n'), 200);
        expect(chunks.length).toBeGreaterThan(1);
        for (const chunk of chunks)
            expect(chunk.text.length).toBeLessThanOrEqual(200);
        expect(chunks.map((c) => c.text).join('\n\n')).toBe(paragraphs.join('\n\n'));
    });
    it('splits one huge paragraph at sentence ends', () => {
        const sentence = 'this is one sentence that goes on. ';
        const chunks = segmentForRefine(sentence.repeat(40), 300);
        expect(chunks.length).toBeGreaterThan(1);
        for (const chunk of chunks)
            expect(chunk.text.length).toBeLessThanOrEqual(300);
    });
});
describe('cleanModelOutput', () => {
    it('drops a chatty preamble, a wrapping fence and a repeated title', () => {
        expect(cleanModelOutput("Here's the cleaned-up note:\n\n```markdown\n# Roadmap\n\n## Next\n- ship it\n```", 'roadmap')).toBe('## Next\n- ship it');
    });
    it('keeps a first heading that is not the title', () => {
        expect(cleanModelOutput('# Other\ntext', 'Roadmap')).toBe('# Other\ntext');
    });
});
describe('refineReport', () => {
    it('counts fixed typos as kept and flags lost links and numbers', () => {
        const original = 'recieved feedback from sam, see [[Graph perf]] and https://x.dev/a. costs $15/mo #money';
        const good = refineReport(original, '- Received feedback from Sam — see [[Graph perf]] and https://x.dev/a.\n- Costs: $15/mo #money');
        expect(good.missing).toEqual([]);
        expect(good.coverage).toBe(1);
        const lossy = refineReport(original, '- Received feedback.');
        expect(lossy.missing).toEqual(expect.arrayContaining(['[[Graph perf]]', 'https://x.dev/a', '15', '#money']));
        expect(refineReport('my key vcp_0YbNOalXtsiDplth and prj_TsNxKPwjBtIILg0', 'nothing here').missing).toEqual(expect.arrayContaining(['vcp_0YbNOalXtsiDplth', 'prj_TsNxKPwjBtIILg0']));
        expect(lossy.coverage).toBeLessThan(0.5);
    });
});
describe('refineMarkdown', () => {
    it('refines each prose chunk, keeps code verbatim and streams the growing result', async () => {
        const model = scriptedModel(['## Plan\n- ship the sync rewrite', '```markdown\n- then mobile\n```']);
        const outputs: string[] = [];
        const note = 'ship teh sync rewrite\n\n```sh\nmake dev\n```\nthen mobile';
        const result = await refineMarkdown(model, note, { title: 'Plan', signal: new AbortController().signal, onOutput: (text) => outputs.push(text) });
        expect(result).toBe('## plan\n- ship the sync rewrite\n\n```sh\nmake dev\n```\n\n- then mobile\n');
        expect(outputs.length).toBeGreaterThan(4);
        expect(outputs.at(-1)).toBe(result);
        expect(model.calls).toHaveLength(2);
        expect(model.calls[0].map((m) => m.role)).toEqual(['system', 'user']);
        expect(model.prompts[0]).toContain('part 1 of 2');
        expect(model.prompts[0].endsWith('ship teh sync rewrite')).toBe(true);
    });
    it('tells the model to break a highlighted excerpt into bullets, with no headings', () => {
        const prompt = refineMessages('x', 1, 1, true).at(-1)?.content;
        expect(prompt).toMatch(/Break this piece of a note into its separate points/);
        expect(prompt).toMatch(/Do not write a heading/);
    });
    it('puts the rules in the system prompt: keep everything, add nothing, Markdown only', () => {
        const [system, user] = refineMessages('x');
        expect(system.role).toBe('system');
        expect(system.content).toMatch(/Keep every fact, name, number, date, link, id and to-do/);
        expect(system.content).toMatch(/Add nothing/);
        expect(system.content).toMatch(/Short notes stay short/);
        expect(system.content).toMatch(/Reply with the Markdown only/);
        expect(system.content).toMatch(/Always look for a chance to use a table/);
        expect(system.content).toMatch(/GFM table with a header row and one row per item/);
        expect(user.role).toBe('user');
        expect(user.content).toMatch(/^Organize these notes into well-structured Markdown\. The author writes everything in lowercase on purpose.*\n\nNotes:\nx$/s);
        expect(refineMessages('x', 2, 3).at(-1)?.content).toContain('part 2 of 3');
    });
    it('always asks for lowercase — for a note and for a highlighted piece — and lowercases the answer anyway', async () => {
        expect(refineMessages('x').at(-1)?.content).toMatch(/write everything in lowercase too, headings and sentence starts included/);
        expect(refineMessages('x', 1, 1, true).at(-1)?.content).toMatch(/write everything in lowercase too/);
        const model = scriptedModel(['## Roadmap\n- Met Sam about the roadmap. Ship Sync first.']);
        const result = await refineMarkdown(model, 'Met Sam about the roadmap. We need to ship sync first. Then mobile.', { signal: new AbortController().signal });
        expect(result).toBe('## roadmap\n- met sam about the roadmap. ship sync first.\n');
    });
    it('keeps a plain answer as it is — no second try, no temperature games', async () => {
        const rough = 'went to the market and bought apples and pears then called mom about the party on saturday and we decided on the park';
        const model = scriptedModel(['Went to the market and bought apples and pears, then called Mom about the party on Saturday; we decided on the park.']);
        const result = await refineMarkdown(model, rough, { signal: new AbortController().signal, onOutput: () => { } });
        expect(model.calls).toHaveLength(1);
        expect(result).toContain('went to the market and bought apples and pears, then called mom');
    });
    it('leaves the text alone when the answer invents a document around it', async () => {
        const fragment = 'and talk to dana about shortening the all hands to 45 min';
        const invented = '## Agenda\n> The all hands is 45 minutes.\n## Topics\n' + '- Review of Q2 performance and the sales figures for the team.\n'.repeat(6);
        const model = scriptedModel([invented]);
        await expect(refineMarkdown(model, fragment, { signal: new AbortController().signal, onOutput: () => { } }))
            .rejects.toThrow(/nothing to organize here/);
        expect(model.calls).toHaveLength(1);
    });
});
describe('polishMarkdown', () => {
    it('turns bold-only lines into headings and evens out the markdown', () => {
        const raw = '# Trip\n\n**Flights**\n* $1400 before Feb\n+ check [[Aeroplan]]\n\n\n**Food:**\n- ramen\n##  \n';
        expect(polishMarkdown(raw, 'flights 1400 before feb, check aeroplan, ramen')).toBe('## Trip\n### Flights\n- $1400 before Feb\n- check Aeroplan\n### Food\n- ramen');
    });
    it('makes a short "Label:" line above a list a sub-heading, but not a sentence', () => {
        expect(polishMarkdown('## Burnout\nThings that help:\n- walking\n\nI think it is because of this: meetings.\n- x')).toBe('## Burnout\n### Things that help\n- walking\n\nI think it is because of this: meetings.\n- x');
    });
    it('puts a separator between main sections, once', () => {
        expect(polishMarkdown('## One\ntext\n## Two\n- a\n\n---\n\n## Three\nb')).toBe('## One\ntext\n\n---\n## Two\n- a\n---\n## Three\nb');
    });
    it('places separators itself and drops empty headings, whatever the model did', () => {
        const model = '---\n## Feeling Burnt Out\n\n---\n\n## Causes\n- meetings\n---\n---\n## Solutions\n\n---\n## Addressing All Hands\n- talk to Dana\n\n---\n';
        expect(polishMarkdown(model)).toBe('## Causes\n- meetings\n---\n## Addressing All Hands\n- talk to Dana');
    });
    it('keeps a table and a heading that has sub-headings under it', () => {
        expect(polishMarkdown('## Trip\n### Food\n| a | b |\n|---|---|\n| 1 | 2 |')).toBe('## Trip\n### Food\n| a | b |\n|---|---|\n| 1 | 2 |');
    });
    it('keeps blank lines only where Markdown needs them', () => {
        const model = '## Plan\n\nWe need to ship **sync**.\n\nIt blocks mobile.\n\n- a\n\n- b\n\n## Next\n\n| x | y |\n|---|---|\n| 1 | 2 |\n\nAfter the table.\n\n> quote\n\nAfter the quote.';
        expect(polishMarkdown(model)).toBe('## Plan\nWe need to ship **sync**.\n\nIt blocks mobile.\n- a\n- b\n---\n## Next\n| x | y |\n|---|---|\n| 1 | 2 |\n\nAfter the table.\n> quote\n\nAfter the quote.');
    });
    it('turns a heading inside a highlighted piece into bold text', () => {
        expect(polishMarkdown('## offsite planning\n- book flights', 'for the offsite: book flights', true)).toBe('**offsite planning**\n- book flights');
        expect(polishMarkdown('## offsite planning\n- book flights', 'for the offsite: book flights')).toBe('## offsite planning\n- book flights');
    });
    it('drops empty list items the model leaves behind', () => {
        expect(polishMarkdown('## description\n-\n-  \n- real item')).toBe('## description\n- real item');
    });
    it('drops a closing separator and an empty last heading', () => {
        expect(polishMarkdown('## A\n- x\n\n---\n\n## Notes\n\n---\n')).toBe('## A\n- x');
    });
    it('tidies a heading with extra spaces after the hashes', () => {
        expect(polishMarkdown('##  Moving\n\n###  Why\ntext')).toBe('## Moving\n### Why\ntext');
        expect(polishMarkdown('## Things that help:\n- walking')).toBe('## Things that help\n- walking');
    });
    it('unwraps a [text](url) link the model invented, keeping the words', () => {
        expect(polishMarkdown('- tracked in [PHO-17648](https://linear.app/made/up)', 'tracked in PHO-17648')).toBe('- tracked in PHO-17648');
        expect(polishMarkdown('- see [the plan](https://x.dev/a)', 'see the plan https://x.dev/a')).toBe('- see [the plan](https://x.dev/a)');
    });
    it('keeps wiki links the author wrote and leaves code blocks alone', () => {
        expect(polishMarkdown('- see [[Graph perf]]\n```\n**not a heading**\n```', 'see [[Graph perf]]')).toBe('- see [[Graph perf]]\n```\n**not a heading**\n```');
    });
    it('knows structured output from plain paragraphs', () => {
        expect(hasStructure('## A\ntext')).toBe(true);
        expect(hasStructure('- a')).toBe(true);
        expect(hasStructure('Just a paragraph.\nAnother one.')).toBe(false);
    });
});
describe('forceLowercase', () => {
    it('lowercases every word, headings and names included, but keeps acronyms', () => {
        expect(forceLowercase('## What It Does\n- On Delete, Postgres reruns the SQL for Dana; the PDF export too. I think so.'))
            .toBe('## what it does\n- on delete, postgres reruns the SQL for dana; the PDF export too. i think so.');
    });
    it('leaves code, URLs, wiki links and tags alone, and only the text of a link', () => {
        expect(forceLowercase('- Run `Make Dev` then see [[Graph Perf]] at https://X.dev/Path and [The Plan](https://x.dev/Plan) #Money\n```sh\nMake Dev\n```\nAfter The Fence'))
            .toBe('- run `Make Dev` then see [[Graph Perf]] at https://X.dev/Path and [the plan](https://x.dev/Plan) #Money\n```sh\nMake Dev\n```\nafter the fence');
    });
    it('is the same the second time, so refining a refined note brings no capitals back', () => {
        const once = forceLowercase('## Roadmap Meeting With Sam\n- We need to ship **Sync** first.');
        expect(forceLowercase(once)).toBe(once);
        expect(once).toBe('## roadmap meeting with sam\n- we need to ship **sync** first.');
    });
});
describe('copiedShare', () => {
    it('scores an echo of the notes near 1 and a real edit lower', () => {
        const rough = 'went to the market and bought apples and pears then called mom about the party on saturday and we decided on the park';
        expect(copiedShare(rough, '## Saturday\n\n' + rough)).toBe(1);
        expect(copiedShare(rough, '## Market\n- Went to the market and bought apples and pears.\n## Party\n- Called Mom about the party on Saturday; we decided on the park.')).toBeLessThan(0.5);
    });
});
describe('inventedContent', () => {
    const plays = 'plays: stats at the top (summation of all runs), description, cases (auto collapsed), for each case, stats the top (summation of all runs), description, rubric info';
    it('flags template placeholders the author never wrote', () => {
        expect(inventedContent(plays, '## Plays\n- **Stats:** [Insert stats here]')).toBe(true);
        expect(inventedContent(plays, '## Stats\n- **Total Runs:** [Total Runs]')).toBe(true);
        expect(inventedContent('see [[Graph perf]] and [link](https://x.dev)', '- See [[Graph perf]] and [link](https://x.dev)')).toBe(false);
    });
    it('flags a bare link the author never wrote', () => {
        expect(inventedContent('idea: a weekly review note', '- see https://www.example.com/weekly')).toBe(true);
        expect(inventedContent('see https://x.dev/a for the plan', '- See https://x.dev/a for the plan')).toBe(false);
    });
    it('flags an answer padded far beyond the note, not a faithful one', () => {
        expect(inventedContent(plays, '## Plays\n### Stats\n- Summation of all runs\n### Description\n### Cases\n- Auto collapsed\n  - For each case: stats (summation of all runs), description, rubric info')).toBe(false);
        expect(inventedContent(plays, '## Plays\n' + '- The stats include runs, hits, errors and many other useful numbers for the team.\n'.repeat(8))).toBe(true);
    });
});
