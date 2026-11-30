export type NoteDocument = {
    id: string;
    title: string;
    content: string;
};
export type Heading = {
    title: string;
    level: number;
    from: number;
    to: number;
};
export type Reference = {
    from: number;
    to: number;
    target: string;
    alias?: string;
    embed: boolean;
};
export type NoteMetadata = {
    headings: Heading[];
    blocks: {
        id: string;
        from: number;
        to: number;
    }[];
    tags: string[];
    aliases: string[];
    references: Reference[];
};
export type ResolvedReference = Reference & {
    sourceId: string;
    targetId?: string;
    destination?: number;
    ambiguous: boolean;
};
export type NoteIndex = {
    notes: readonly NoteDocument[];
    metadata: Map<string, NoteMetadata>;
    references: ResolvedReference[];
};
const normalize = (text: string) => text.trim().normalize('NFC').toLocaleLowerCase();
const unquote = (text: string) => text.trim().replace(/^(['"])(.*)\1$/, '$2');
function headingText(text: string) {
    return text.replace(/`+([^`]+)`+/g, '$1')
        .replace(/\[\[([^|\]]+)(?:\|([^\]]+))?\]\]/g, (_match, target: string, alias?: string) => alias ?? target)
        .replace(/!?\[([^\]]*)\]\([^)]+\)/g, '$1')
        .replace(/(\*\*|__|~~|==)(.*?)\1/g, '$2')
        .replace(/(^|\W)([*_])(?=\S)(.+?)\2(?=\W|$)/g, '$1$3')
        .replace(/\\([\\`*{}[\]()#+.!_>-])/g, '$1').trim();
}
export function proseMask(content: string): string {
    let fence = '';
    const lines = content.split(/(?<=\n)/);
    let masked = lines.map(line => {
        const marker = /^ {0,3}(`{3,}|~{3,})/.exec(line)?.[1];
        if (fence !== '') {
            if (marker !== undefined && marker[0] === fence[0] && marker.length >= fence.length)
                fence = '';
            return line.replace(/[^\n]/g, ' ');
        }
        if (marker !== undefined && marker !== '') {
            fence = marker;
            return line.replace(/[^\n]/g, ' ');
        }
        if (/^( {4}|\t)/.test(line) && !/^\s*[-*+] /.test(line))
            return line.replace(/[^\n]/g, ' ');
        return line;
    }).join('');
    masked = masked.replace(/(`+)([^`]|(?!\1)`)*?\1/g, text => text.replace(/[^\n]/g, ' '));
    masked = masked.replace(/%%[\s\S]*?(?:%%|$)|<!--[\s\S]*?(?:-->|$)/g, text => text.replace(/[^\n]/g, ' '));
    return masked;
}
export function parseNote(content: string): NoteMetadata {
    const metadata: NoteMetadata = { headings: [], blocks: [], tags: [], aliases: [], references: [] };
    let mask = proseMask(content);
    const frontmatter = /^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)/.exec(content);
    if (frontmatter) {
        let key: '' | 'tags' | 'aliases' = '';
        for (const line of frontmatter[1].split('\n')) {
            const field = /^(tags|aliases):\s*(.*)$/.exec(line);
            if (field) {
                key = field[1] === 'tags' ? 'tags' : 'aliases';
                const value = field[2].replace(/^\[|\]$/g, '');
                if (value.trim() !== '')
                    metadata[key].push(...value.split(',').map(unquote).filter((v) => v !== ''));
            }
            else if (key !== '' && /^\s+-\s+/.test(line)) {
                metadata[key].push(unquote(line.replace(/^\s+-\s+/, '')));
            }
            else if (line.trim() !== '')
                key = '';
        }
        mask = frontmatter[0].replace(/[^\n]/g, ' ') + mask.slice(frontmatter[0].length);
    }
    for (const match of mask.matchAll(/^ {0,3}(#{1,6})[\t ]+[^\r\n]*/gm)) {
        const raw = content.slice(match.index, match.index + match[0].length).replace(/^ {0,3}#{1,6}[\t ]+/, '').replace(/[\t ]+#+[\t ]*$/, '');
        const title = headingText(raw);
        if (title !== '')
            metadata.headings.push({ title, level: match[1].length, from: match.index, to: match.index + match[0].length });
    }
    for (const match of mask.matchAll(/^.*\s\^([\w-]+)\s*$/gm)) {
        let from = match.index;
        while (from > 0 && content[from - 1] === '\n' && from > 1 && content[from - 2] !== '\n') {
            from = content.lastIndexOf('\n', from - 2) + 1;
        }
        metadata.blocks.push({ id: match[1], from, to: match.index + match[0].length });
    }
    for (const match of mask.matchAll(/(^|\s)#([\p{L}\p{N}_/-]+)/gu))
        metadata.tags.push(match[2]);
    for (const match of mask.matchAll(/!?\[\[([^\]\n]+)\]\]/g)) {
        const from = match.index;
        if ((content.slice(0, from).match(/\\+$/)?.[0].length ?? 0) % 2)
            continue;
        const [target, ...alias] = match[1].split('|');
        metadata.references.push({ from, to: from + match[0].length, target, alias: alias.length ? alias.join('|') : undefined, embed: match[0][0] === '!' });
    }
    for (const match of mask.matchAll(/(!?)\[([^\]\n]+)\]\(([^\s)]+)\)/g)) {
        const from = match.index;
        if ((content.slice(0, from).match(/\\+$/)?.[0].length ?? 0) % 2)
            continue;
        const href = match[3];
        if (/^[a-z][a-z\d+.-]*:/i.test(href) || href.startsWith('//'))
            continue;
        if (metadata.references.some(ref => from >= ref.from && from < ref.to))
            continue;
        let target = href;
        try {
            target = decodeURIComponent(href);
        }
        catch { }
        if (!target.startsWith('#') && !/\.md(?:#|$)/i.test(target))
            continue;
        metadata.references.push({ from, to: from + match[0].length, target: target.replace(/\.md(?=#|$)/i, ''), alias: match[2], embed: match[1] !== '' });
    }
    metadata.references.sort((a, b) => a.from - b.from);
    metadata.tags = [...new Set(metadata.tags.map(tag => tag.replace(/^#/, '')))];
    metadata.aliases = [...new Set(metadata.aliases)];
    return metadata;
}
export function resolveTarget(index: Pick<NoteIndex, 'notes' | 'metadata'>, sourceId: string, target: string) {
    const hash = target.indexOf('#');
    const name = (hash < 0 ? target : target.slice(0, hash)).replace(/\.md$/i, '');
    const section = hash < 0 ? '' : target.slice(hash + 1);
    const typed = /^note:(.+)$/.exec(name);
    const matches = name === '' ? index.notes.filter(n => n.id === sourceId)
        : typed !== null ? index.notes.filter(n => n.id === typed[1])
            : index.notes.filter(n => normalize(n.title) === normalize(name) || index.metadata.get(n.id)?.aliases.some(alias => normalize(alias) === normalize(name)) === true);
    const note = matches.length === 1 ? matches[0] : undefined;
    const metadata = note === undefined ? undefined : index.metadata.get(note.id);
    const destination = section.startsWith('^') ? metadata?.blocks.find(block => block.id === section.slice(1))?.from
        : section !== '' ? metadata?.headings.find(heading => normalize(heading.title) === normalize(headingText(section)))?.from : 0;
    return { note, destination, ambiguous: matches.length > 1, section };
}
export function buildNoteIndex(notes: readonly NoteDocument[]): NoteIndex {
    const index: NoteIndex = { notes, metadata: new Map(notes.map(note => [note.id, parseNote(note.content)])), references: [] };
    for (const note of notes)
        for (const ref of index.metadata.get(note.id)?.references ?? []) {
            const resolved = resolveTarget(index, note.id, ref.target);
            index.references.push({ ...ref, sourceId: note.id, targetId: resolved.note?.id, destination: resolved.destination, ambiguous: resolved.ambiguous });
        }
    return index;
}
export function noteExcerpt(content: string, offset: number, length = 150): string {
    const lineStart = Math.max(0, content.lastIndexOf('\n', Math.max(0, offset - 1)) + 1);
    const from = offset - lineStart > 60 ? wordBoundary(content, offset - 40) : lineStart;
    const text = stripMarkdown(content.slice(from, from + length * 3));
    const lead = from > lineStart ? '…' : '';
    if (text.length <= length)
        return lead + text;
    const cut = text.lastIndexOf(' ', length);
    return lead + text.slice(0, cut > length * 0.6 ? cut : length).trimEnd() + '…';
}
function wordBoundary(content: string, at: number): number {
    const space = content.lastIndexOf(' ', at);
    return space > at - 20 ? space + 1 : at;
}
export function stripMarkdown(markdown: string): string {
    return markdown
        .replace(/```[\s\S]*?(?:```|$)/g, ' ')
        .replace(/!?\[\[[a-z]+:[^\]|]+(?:\|([^\]]+))?\]\]/gi, (_, alias: string | undefined) => alias ?? ' ')
        .replace(/!?\[\[([^\]|]+)(?:\|([^\]]+))?\]\]/g, (_, target: string, alias?: string) => alias ?? target)
        .replace(/!?\[([^\]]*)\]\([^)]*\)/g, (_, label: string) => label)
        .replace(/<[^>\s][^>]*>/g, ' ')
        .replace(/^\s{0,3}#{1,6}\s+/gm, '')
        .replace(/^\s{0,3}>\s?/gm, '')
        .replace(/^\s*[-*+]\s+(?:\[[ xX]\]\s+)?/gm, '')
        .replace(/[*_~`]/g, '')
        .replace(/\s+/g, ' ')
        .trim();
}
export function embeddedContent(index: NoteIndex, sourceId: string, target: string): {
    note?: NoteDocument;
    content: string;
} {
    const { note, destination, section } = resolveTarget(index, sourceId, target);
    if (note === undefined)
        return { content: 'note not found or title is ambiguous.' };
    if (section !== '' && destination === undefined)
        return { note, content: 'section not found.' };
    const metadata = index.metadata.get(note.id) ?? parseNote(note.content);
    if (section.startsWith('^'))
        return { note, content: note.content.slice(destination, metadata.blocks.find(b => b.from === destination)?.to).replace(/\s\^[\w-]+\s*$/, '') };
    if (section === '')
        return { note, content: note.content };
    const heading = metadata.headings.find(h => h.from === destination);
    if (heading === undefined)
        return { note, content: 'section not found.' };
    const next = metadata.headings.find(h => h.from > heading.from && h.level <= heading.level);
    return { note, content: note.content.slice(heading.from, next?.from) };
}
export function renameReferences(index: NoteIndex, targetId: string, title: string) {
    const updates: {
        id: string;
        content: string;
    }[] = [];
    for (const note of index.notes) {
        let content = note.content;
        for (const ref of index.references.filter(r => r.sourceId === note.id && r.targetId === targetId).reverse()) {
            if (ref.target.startsWith('note:') || ref.target.startsWith('#'))
                continue;
            const hash = ref.target.indexOf('#');
            const target = title + (hash >= 0 ? ref.target.slice(hash) : '');
            const original = content.slice(ref.from, ref.to);
            const replacement = original.includes('[[') ? original.replace(ref.target, target)
                : original.replace(/\]\([^)]+\)/, `](${encodeURI(target.replace(/#/, '.md#') + (hash < 0 ? '.md' : ''))})`);
            content = content.slice(0, ref.from) + replacement + content.slice(ref.to);
        }
        if (content !== note.content)
            updates.push({ id: note.id, content });
    }
    return updates;
}
export type NoteSearchResult = {
    note: NoteDocument;
    offset: number;
    excerpt: string;
    score: number;
};
export function searchNotes(index: NoteIndex, query: string): NoteSearchResult[] {
    const tokens = query.match(/(?:[^\s"]+|"[^"]*")+/g) ?? [];
    return index.notes.flatMap(note => {
        const metadata = index.metadata.get(note.id) ?? parseNote(note.content);
        let offset = 0, score = 0;
        for (const raw of tokens) {
            const token = unquote(raw), q = normalize(token);
            if (q.startsWith('tag:')) {
                if (!metadata.tags.some(t => normalize(t) === q.slice(4).replace(/^#/, '')))
                    return [];
                continue;
            }
            if (q.startsWith('path:')) {
                if (!normalize(note.title).includes(q.slice(5)))
                    return [];
                continue;
            }
            if (q === 'task:todo' || q === 'task:done') {
                if (!(q === 'task:todo' ? /- \[ \]/ : /- \[x\]/i).test(note.content))
                    return [];
                continue;
            }
            const title = normalize(note.title), body = note.content.toLocaleLowerCase();
            const bodyOffset = body.indexOf(q);
            const titleMatch = title.includes(q) || metadata.aliases.some(a => normalize(a).includes(q));
            if (!titleMatch && bodyOffset < 0)
                return [];
            score += title === q ? 100 : titleMatch ? 30 : 10;
            if (bodyOffset >= 0)
                offset = bodyOffset;
        }
        return [{ note, offset, excerpt: noteExcerpt(note.content, offset), score }];
    }).sort((a, b) => b.score - a.score || a.note.title.localeCompare(b.note.title));
}
export function quickSwitchNotes(index: NoteIndex, query: string) {
    const q = normalize(query);
    return index.notes.map(note => {
        const names = [note.title, ...(index.metadata.get(note.id)?.aliases ?? [])];
        const scores = names.map(name => {
            const normalized = normalize(name);
            if (q === '')
                return 0;
            if (normalized === q)
                return 1000;
            if (normalized.includes(q))
                return 500 - normalized.indexOf(q);
            let cursor = 0, gap = 0;
            for (const letter of q) {
                const next = normalized.indexOf(letter, cursor);
                if (next < 0)
                    return -1;
                gap += next - cursor;
                cursor = next + 1;
            }
            return 100 - gap;
        });
        return { note, score: Math.max(...scores) };
    }).filter(result => result.score >= 0).sort((a, b) => b.score - a.score).map(result => result.note);
}
export function noteAttachmentReferences(notes: readonly NoteDocument[], files: readonly {
    id: string;
    url: string;
}[]) {
    return notes.flatMap(note => {
        const prose = proseMask(note.content);
        return files.filter(file => prose.includes(file.url) || [...prose.matchAll(/\/(?:api\/)?files\/([^/\s]+)\/(?:content|thumbnail|original\.[a-z0-9]+)/gi)].some(match => match[1] === file.id))
            .map(file => ({ sourceId: note.id, target: 'file:' + file.id }));
    });
}
