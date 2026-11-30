export type ChatMessage = {
    role: 'system' | 'user' | 'assistant';
    content: string;
};
export type RefineLoadProgress = {
    progress: number;
    text: string;
};
export type RefineModel = {
    name?: string;
    isInstalled(): Promise<boolean>;
    load(onProgress: (progress: RefineLoadProgress) => void): Promise<void>;
    remove(): Promise<void>;
    complete(messages: ChatMessage[], onDelta: (delta: string) => void, signal: AbortSignal): Promise<string>;
};
export const REFINE_MIN_SELECTION = 40;
export const REFINE_CHUNK_CHARS = 30000;
export const REFINE_SYSTEM_PROMPT = `You rewrite a person's rough notes as clean, well-organized Markdown. The reader is the author, so the notes must say exactly what they said, only tidier.

Rules:
- Keep every fact, name, number, date, link, id and to-do. Fix spelling and grammar. Add nothing: no advice, no examples, no filler, no introduction, no closing line, no title.
- Group related points under short "## " headings, with "### " when a section has parts. Use "- " bullets for lists, "1. " for ordered steps, "- [ ] " for things to do, **bold** for key terms and "> " for quotes.
- Always look for a chance to use a table. Whenever the notes compare things, pair names with values, list options with their pros and cons, or repeat the same kind of detail for several items (people and roles, dates and events, prices, specs, steps and owners), put them in a GFM table with a header row and one row per item. Keep it to a table only when that reads better than a list; cells hold short values, not sentences.
- Keep \`code\`, [[wiki links]], [text](url) links, #tags and @mentions exactly as written. Never invent a link.
- Short notes stay short: a line or two becomes a line or two, not an essay. A few scattered words stay a short list.
- Reply with the Markdown only — no preamble and no code fence around the whole answer.`;
const LOWERCASE_INSTRUCTIONS = ' The author writes everything in lowercase on purpose: write everything in lowercase too, headings and sentence starts included, names as well. Keep only all-caps acronyms (PDF, SQL), code and links as they are.';
function noteInstructions(part: number, parts: number): string {
    const rest = parts > 1 ? ` This is part ${part} of ${parts} of one note; organize just this part.` : '';
    return `Organize these notes into well-structured Markdown.${rest}${LOWERCASE_INSTRUCTIONS}\n\nNotes:\n`;
}
const SELECTION_INSTRUCTIONS = `Break this piece of a note into its separate points and write each as a "- " bullet ("- [ ] " if it is something to do). Fix spelling, keep every detail, add nothing. Do not write a heading or any sentence of your own.${LOWERCASE_INSTRUCTIONS}\n\nText:\n`;
export function refineMessages(text: string, part = 1, parts = 1, selection = false): ChatMessage[] {
    return [
        { role: 'system', content: REFINE_SYSTEM_PROMPT },
        { role: 'user', content: (selection ? SELECTION_INSTRUCTIONS : noteInstructions(part, parts)) + text },
    ];
}
export type RefineSegment = {
    kind: 'text' | 'verbatim';
    text: string;
};
export function segmentForRefine(markdown: string, maxChars = REFINE_CHUNK_CHARS): RefineSegment[] {
    const segments: RefineSegment[] = [];
    const lines = markdown.replace(/\r\n?/g, '\n').split('\n');
    let prose: string[] = [];
    const flushProse = () => {
        for (const chunk of packParagraphs(prose.join('\n'), maxChars))
            segments.push({ kind: 'text', text: chunk });
        prose = [];
    };
    let i = 0;
    if (lines[0] === '---') {
        const end = lines.indexOf('---', 1);
        if (end > 0) {
            segments.push({ kind: 'verbatim', text: lines.slice(0, end + 1).join('\n') });
            i = end + 1;
        }
    }
    for (; i < lines.length; i++) {
        const fence = lines[i].match(/^\s{0,3}(`{3,}|~{3,})/);
        if (!fence) {
            prose.push(lines[i]);
            continue;
        }
        flushProse();
        const close = new RegExp('^\\s{0,3}' + fence[1][0] + '{' + fence[1].length + ',}\\s*$');
        let end = i + 1;
        while (end < lines.length && !close.test(lines[end]))
            end++;
        segments.push({ kind: 'verbatim', text: lines.slice(i, end + 1).join('\n') });
        i = end;
    }
    flushProse();
    return segments;
}
function packParagraphs(text: string, maxChars: number): string[] {
    const pieces = text.split(/\n\s*\n/).map((p) => p.trim()).filter(Boolean).flatMap((p) => splitLong(p, maxChars));
    const chunks: string[] = [];
    let current = '';
    for (const piece of pieces) {
        if (current && current.length + 2 + piece.length > maxChars) {
            chunks.push(current);
            current = '';
        }
        current = current ? current + '\n\n' + piece : piece;
    }
    if (current)
        chunks.push(current);
    return chunks;
}
function splitLong(paragraph: string, maxChars: number): string[] {
    if (paragraph.length <= maxChars)
        return [paragraph];
    for (const separator of [/(?<=\n)/, /(?<=[.!?])\s+/]) {
        const parts = paragraph.split(separator).filter(Boolean);
        if (parts.length > 1) {
            const out: string[] = [];
            let current = '';
            for (const part of parts) {
                if (current && current.length + part.length + 1 > maxChars) {
                    out.push(current.trim());
                    current = '';
                }
                current += (current && !current.endsWith('\n') ? ' ' : '') + part;
            }
            if (current.trim())
                out.push(current.trim());
            return out.flatMap((p) => p.length > maxChars ? splitLong(p, maxChars) : [p]);
        }
    }
    const out: string[] = [];
    for (let at = 0; at < paragraph.length; at += maxChars)
        out.push(paragraph.slice(at, at + maxChars));
    return out;
}
export function cleanModelOutput(output: string, title = ''): string {
    let text = output.trim();
    text = text.replace(/^(here(?:'s| is)|sure|certainly|okay|ok)\b[^\n]*:\s*\n+/i, '');
    const fenced = text.match(/^(`{3,}|~{3,})\s*(?:markdown|md)?\s*\n([\s\S]*?)\n\1\s*$/i);
    if (fenced)
        text = fenced[2];
    const heading = text.match(/^#\s+(.+)\n+/);
    if (heading && title && normalise(heading[1]) === normalise(title))
        text = text.slice(heading[0].length);
    return text.trim();
}
const normalise = (s: string) => s.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, '');
export function polishMarkdown(markdown: string, source = '', selection = false): string {
    const sourceHasH1 = /^# /m.test(source);
    let seenH2 = false;
    const lines: string[] = [];
    let fence = false;
    const all = markdown.split('\n');
    const nextLine = (at: number) => all.slice(at + 1).find((l) => l.trim()) ?? '';
    for (const [at, raw] of all.entries()) {
        let line = raw.replace(/\s+$/, '');
        if (/^\s*(`{3,}|~{3,})/.test(line))
            fence = !fence;
        if (!fence) {
            if (/^#{1,6}\s*$/.test(line))
                continue;
            if (/^\s*([-*+]|\d+[.)])(\s+\[[ x]\])?\s*$/.test(line))
                continue;
            if (/^\s*(-{3,}|\*{3,}|_{3,})\s*$/.test(line))
                continue;
            line = line.replace(/^(#{1,6})\s{2,}/, '$1 ');
            if (/^#{1,6} /.test(line))
                line = line.replace(/\s*:$/, '');
            if (selection && /^#{1,6} /.test(line))
                line = '**' + line.replace(/^#{1,6}\s+/, '') + '**';
            if (!sourceHasH1 && /^# /.test(line))
                line = '#' + line;
            const label = !selection && /^[^\s#>*\-|`][^:]{0,40}:$/.test(line) && /^\s*([-*+] |\d+\. )/.test(nextLine(at)) ? line : null;
            const bold = selection ? null : line.match(/^\*\*([^*]+?)\*\*:?$/) ?? line.match(/^\*\*([^*]+?):\*\*$/) ?? (label !== null && label !== '' ? [label, label.slice(0, -1)] : null);
            if (bold)
                line = (seenH2 ? '### ' : '## ') + bold[1].replace(/:$/, '').trim();
            if (/^## /.test(line)) {
                if (seenH2 && lines.filter((l) => l.trim()).at(-1) !== '---')
                    lines.push('', '---', '');
                seenH2 = true;
            }
            line = line.replace(/^(\s*)[*+] (?!\[)/, '$1- ').replace(/^(\s*)[*+] \[/, '$1- [');
            line = line.replace(/(!?)\[\[([^\]\n]+)\]\]/g, (link: string, bang: string, target: string) => source.includes(link) ? link : bang !== '' ? link : target);
            line = line.replace(/\[([^\]\n]+)\]\((https?:\/\/[^)\s]+)\)/g, (link, text, url) => source.includes(url) ? link : text);
        }
        lines.push(line);
    }
    return tightenBlankLines(dropEmptyHeadings(lines)).join('\n').replace(/^(\s*---\s*\n)+/, '').trim();
}
const isParagraphLine = (line: string) => !!line.trim() && !/^\s*(#{1,6} |[-*+] |\d+[.)] |>|\||---\s*$|`{3,}|~{3,})/.test(line);
function tightenBlankLines(lines: string[]): string[] {
    const out: string[] = [];
    let fence = false;
    for (const [at, line] of lines.entries()) {
        if (/^\s*(`{3,}|~{3,})/.test(line))
            fence = !fence;
        if (fence || line.trim()) {
            out.push(line);
            continue;
        }
        const prev = out.filter((l) => l.trim()).at(-1);
        const next = lines.slice(at + 1).find((l) => l.trim());
        if (prev === undefined || next === undefined || out.at(-1)?.trim() === '')
            continue;
        const opensBlock = !/^\s*(#{1,6} |---\s*$)/.test(prev);
        if ((isParagraphLine(next) && opensBlock) || (isParagraphLine(prev) && /^\s*(---\s*$|\|)/.test(next)))
            out.push('');
    }
    return out;
}
function dropEmptyHeadings(lines: string[]): string[] {
    const out = [...lines];
    const level = (line: string) => line.match(/^(#{1,6}) /)?.[1].length;
    for (let at = out.length - 1; at >= 0; at--) {
        const own = level(out[at]);
        if (own === undefined || own === 0)
            continue;
        const next = out.slice(at + 1).find((line) => line.trim() !== '' && line !== '---');
        const nextLevel = next === undefined ? 0 : level(next);
        if (next === undefined || (nextLevel !== undefined && nextLevel !== 0 && nextLevel <= own))
            out.splice(at, 1);
    }
    const kept: string[] = [];
    for (const line of out) {
        if (line === '---' && (!kept.some((l) => l.trim()) || kept.filter((l) => l.trim()).at(-1) === '---'))
            continue;
        kept.push(line);
    }
    while (kept.length > 0 && ((kept.at(-1) ?? '').trim() === '' || kept.at(-1) === '---'))
        kept.pop();
    return kept;
}
export function forceLowercase(markdown: string): string {
    const acronym = (word: string) => word.length > 1 && word === word.toUpperCase() && /[\p{Lu}]/u.test(word);
    const words = (text: string) => text.replace(/[\p{L}][\p{L}\p{N}']*/gu, (word) => (acronym(word) ? word : word.toLowerCase()));
    const keep = /(`[^`\n]*`|\[\[[^\]\n]*\]\]|https?:\/\/[^\s)>\]]+|(?<![\p{L}\p{N}])#[\p{L}\p{N}_-]+)|\[([^\]\n]*)\]\(([^)\n]*)\)/gu;
    const line = (text: string) => {
        let out = '';
        let at = 0;
        for (const match of text.matchAll(keep)) {
            out += words(text.slice(at, match.index));
            out += match[1] !== undefined ? match[1] : `[${words(match[2])}](${match[3]})`;
            at = match.index + match[0].length;
        }
        return out + words(text.slice(at));
    };
    const lines = markdown.split('\n');
    let fence: string | null = null;
    return lines.map((text) => {
        const open = text.match(/^\s{0,3}(`{3,}|~{3,})/);
        if (fence !== null) {
            if (open && open[1][0] === fence[0] && open[1].length >= fence.length)
                fence = null;
            return text;
        }
        if (open) {
            fence = open[1];
            return text;
        }
        return line(text);
    }).join('\n');
}
export const startsBlock = (markdown: string) => /^\s*(#{1,6} |[-*+] |\d+[.)] |>|\||---)/.test(markdown);
export const hasStructure = (markdown: string) => /^(#{2,6} |\s*[-*+] |\s*\d+\. |\|)/m.test(markdown);
export type RefineReport = {
    missing: string[];
    coverage: number;
};
const PROTECTED = [
    /!?\[\[[^\]\n]+\]\]/g,
    /https?:\/\/[^\s)>\]]+/g,
    /`[^`\n]+`/g,
    /(?<![\p{L}\p{N}_/#])#[\p{L}][\p{L}\p{N}_/-]*/gu,
    /(?<![\p{L}\p{N}.])\d+(?:[.,:/]\d+)*(?![\p{L}\p{N}])/gu,
    /\b[A-Za-z][A-Za-z0-9]*_[A-Za-z0-9]{8,}\b/g,
];
export const REFINE_MIN_COVERAGE = 0.6;
export function refineSummary(report: RefineReport): string {
    if (report.missing.length)
        return `${report.missing.length} item${report.missing.length === 1 ? '' : 's'} may be missing: ${report.missing.slice(0, 3).join(', ')}${report.missing.length > 3 ? '…' : ''}`;
    const kept = Math.round(report.coverage * 100);
    return report.coverage >= REFINE_MIN_COVERAGE ? 'organized · spelling fixed · links and numbers kept' : `only ${kept}% of the original wording is left — check nothing important was lost`;
}
export const refineNeedsCheck = (report: RefineReport) => report.missing.length > 0 || report.coverage < REFINE_MIN_COVERAGE;
export function refineReport(original: string, refined: string): RefineReport {
    const missing = new Set<string>();
    for (const pattern of PROTECTED) {
        for (const match of original.matchAll(pattern)) {
            const token = match[0].replace(/[.,;:!?]+$/, '');
            if (token && !refined.includes(token))
                missing.add(token);
        }
    }
    const words = (s: string) => (s.toLowerCase().match(/[\p{L}\p{N}']+/gu) ?? []).filter((w) => w.length >= 4);
    const source = words(original);
    if (!source.length)
        return { missing: [...missing], coverage: 1 };
    const target = new Set(words(refined));
    const targetList = [...target];
    let kept = 0;
    for (const word of source) {
        if (target.has(word) || targetList.some((t) => Math.abs(t.length - word.length) <= 2 && t[0] === word[0] && editDistance(t, word) <= (word.length >= 6 ? 2 : 1)))
            kept++;
    }
    return { missing: [...missing], coverage: kept / source.length };
}
function editDistance(a: string, b: string): number {
    let prev = Array.from({ length: b.length + 1 }, (_, j) => j);
    for (let i = 1; i <= a.length; i++) {
        const row = [i];
        for (let j = 1; j <= b.length; j++)
            row[j] = Math.min(prev[j] + 1, row[j - 1] + 1, prev[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
        prev = row;
    }
    return prev[b.length];
}
export function copiedShare(original: string, output: string): number {
    const words = original.split(/\s+/).filter(Boolean);
    if (words.length < 12)
        return 0;
    const flat = output.replace(/\s+/g, ' ');
    let runs = 0, copied = 0;
    for (let at = 0; at + 6 <= words.length; at += 3) {
        runs++;
        if (flat.includes(words.slice(at, at + 6).join(' ')))
            copied++;
    }
    return runs ? copied / runs : 0;
}
export function inventedContent(original: string, output: string): boolean {
    const links = (output.match(/https?:\/\/[^\s)>\]]+/g) ?? []).filter((link) => !original.includes(link));
    if (links.length)
        return true;
    const placeholders = (output.match(/\[(?:insert|add|your|example|todo|tbd)[^\]\n]*\]|\[[A-Z][A-Za-z ]{2,30}\](?!\()/gi) ?? []).filter((p) => !original.includes(p));
    const words = (s: string) => s.split(/\s+/).filter((w) => /[\p{L}\p{N}]/u.test(w)).length;
    const source = words(original);
    return placeholders.length > 0 || (source >= 8 && words(output) > Math.max(3 * source, source + 60));
}
async function refineChunk(model: RefineModel, text: string, messages: ChatMessage[], title: string | undefined, selection: boolean, signal: AbortSignal, onText: (text: string) => void): Promise<string> {
    const tidy = (reply: string) => forceLowercase(polishMarkdown(cleanModelOutput(reply, title), text, selection));
    let streamed = '';
    const reply = await model.complete(messages, (delta) => { streamed += delta; onText(tidy(streamed)); }, signal);
    const output = tidy(reply);
    const result = inventedContent(text, output) ? text : output;
    onText(result);
    return result;
}
export async function refineMarkdown(model: RefineModel, source: string, options: {
    title?: string;
    selection?: boolean;
    signal: AbortSignal;
    onOutput?: (text: string) => void;
}): Promise<string> {
    const segments = segmentForRefine(source);
    const parts = segments.filter((s) => s.kind === 'text').length;
    const done: string[] = [];
    let part = 0;
    let kept = 0;
    for (const segment of segments) {
        if (segment.kind === 'verbatim') {
            done.push(segment.text);
            options.onOutput?.(done.join('\n\n'));
            continue;
        }
        part++;
        const messages = refineMessages(segment.text, part, parts, options.selection);
        const output = await refineChunk(model, segment.text, messages, options.title, options.selection === true, options.signal, (text) => options.onOutput?.([...done, text].filter(Boolean).join('\n\n')));
        if (output === segment.text)
            kept++;
        done.push(output);
    }
    if (parts > 0 && kept === parts)
        throw new Error('nothing to organize here — the note is unchanged.');
    const result = done.filter(Boolean).join('\n\n') + '\n';
    options.onOutput?.(result);
    return result;
}
export type RefineState = {
    phase: 'queued';
} | {
    phase: 'loading';
    progress: number;
    text: string;
} | {
    phase: 'refining';
} | {
    phase: 'review';
    output: string;
    report: RefineReport;
} | {
    phase: 'applied';
    before: string;
    range: RefineRange;
    report: RefineReport;
} | {
    phase: 'error';
    message: string;
};
export type RefineRange = {
    from: number;
    to: number;
};
export type RefineJob = {
    noteId: string;
    title: string;
    source: string;
    range?: RefineRange;
    state: RefineState;
};
export type ModelStatus = {
    state: 'checking';
} | {
    state: 'missing';
} | {
    state: 'installing';
    progress: number;
    text: string;
} | {
    state: 'ready';
} | {
    state: 'error';
    message: string;
};
