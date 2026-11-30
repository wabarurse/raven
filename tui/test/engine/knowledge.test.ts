import { describe, expect, it } from 'bun:test';
import { buildNoteIndex, embeddedContent, noteExcerpt, parseNote, quickSwitchNotes, renameReferences, resolveTarget, searchNotes } from '../../src/engine/knowledge';
const notes = [
    { id: 'a', title: 'Alpha', content: '---\ntags: [work, audit]\naliases:\n  - First note\n---\n# Intro\nA body-only needle.\n\n[[Beta#Destination|Explicit alias]]\n![[Beta#Destination]]\n\n`[[Fake]]`\n\n```md\n[[Code]]\n```\n%%[[Hidden]]%%\n\\[[Escaped]]' },
    { id: 'b', title: 'Beta', content: '# Destination\nTarget text.\n\nAnother paragraph. ^target\n\n# Other\nOther text.' },
];
describe('local note reference index', () => {
    it('links all heading levels by visible text without treating code or the next line as a heading', () => {
        const content = 'Preamble\n\n# Overview\n\n## **Plan**\n\n### Use `Cmd K`\n\n#### Fine details\n\n##### Five\n\n###### Six\n\n# \nNot a heading\n\n```md\n## Example only\n```';
        const index = buildNoteIndex([{ id: 'sections', title: 'Project', content }]);
        expect(index.metadata.get('sections')?.headings.map(h => [h.title, h.level])).toEqual([['Overview', 1], ['Plan', 2], ['Use Cmd K', 3], ['Fine details', 4], ['Five', 5], ['Six', 6]]);
        for (const [title, marker] of [['Overview', '# Overview'], ['Plan', '## **Plan**'], ['Use Cmd K', '### Use `Cmd K`'], ['Fine details', '#### Fine details'], ['Five', '##### Five'], ['Six', '###### Six']]) {
            expect(resolveTarget(index, 'sections', '#' + title).destination).toBe(content.indexOf(marker));
            expect(resolveTarget(index, 'source', 'Project#' + title).destination).toBe(content.indexOf(marker));
        }
    });
    it('indexes only real links, tags, aliases and headings with source offsets', () => {
        const index = buildNoteIndex(notes);
        expect(index.references).toHaveLength(2);
        expect(index.references.map(r => r.targetId)).toEqual(['b', 'b']);
        const metadata = index.metadata.get('a') ?? parseNote('');
        expect(metadata.tags).toEqual(['work', 'audit']);
        expect(metadata.aliases).toEqual(['First note']);
        expect(metadata.headings[0].title).toBe('Intro');
        expect(notes[0].content.slice(index.references[0].from, index.references[0].to)).toBe('[[Beta#Destination|Explicit alias]]');
    });
    it('resolves typed IDs, aliases, same-note headings, blocks, and missing destinations', () => {
        const index = buildNoteIndex(notes);
        expect(resolveTarget(index, 'a', 'note:b#^target').destination).toBe(notes[1].content.indexOf('Another paragraph'));
        expect(resolveTarget(index, 'a', 'First note').note?.id).toBe('a');
        expect(resolveTarget(index, 'b', '#Destination').destination).toBe(0);
        expect(resolveTarget(index, 'a', 'Beta#Absent').destination).toBeUndefined();
        expect(resolveTarget(index, 'a', 'Missing').note).toBeUndefined();
    });
    it('does not silently choose among duplicate titles', () => {
        const index = buildNoteIndex([...notes, { id: 'c', title: 'Beta', content: '' }]);
        expect(resolveTarget(index, 'a', 'Beta').ambiguous).toBe(true);
        expect(resolveTarget(index, 'a', 'note:b').note?.id).toBe('b');
    });
    it('updates renamed references without changing explicit aliases or code', () => {
        const updates = renameReferences(buildNoteIndex(notes), 'b', 'Renamed');
        expect(updates).toHaveLength(1);
        expect(updates[0].content).toContain('[[Renamed#Destination|Explicit alias]]');
        expect(updates[0].content).toContain('![[Renamed#Destination]]');
        expect(updates[0].content).toContain('[[Code]]');
    });
    it('removing a reference removes its indexed edge without any API record', () => {
        const index = buildNoteIndex(notes);
        const changed = notes.map(n => n.id === 'a' ? { ...n, content: n.content.replace(/!?\[\[Beta[^\]]*\]\]/g, '') } : n);
        expect(index.references).toHaveLength(2);
        expect(buildNoteIndex(changed).references).toHaveLength(0);
    });
    it('embeds exactly one heading section or block', () => {
        const index = buildNoteIndex(notes);
        expect(embeddedContent(index, 'a', 'Beta#Destination').content).toContain('Target text.');
        expect(embeddedContent(index, 'a', 'Beta#Destination').content).not.toContain('# Other');
        expect(embeddedContent(index, 'a', 'Beta#^target').content).toBe('Another paragraph.');
    });
    it('indexes Markdown file links and preserves encoded paths on rename', () => {
        const index = buildNoteIndex([{ id: 'x', title: 'Source', content: '[alias](My%20Note.md#Top) and [web](https://example.com/other.md)' }, { id: 'y', title: 'My Note', content: '# Top' }]);
        expect(index.references).toHaveLength(1);
        expect(index.references[0].targetId).toBe('y');
        expect(renameReferences(index, 'y', 'New Name')[0].content).toContain('[alias](New%20Name.md#Top)');
    });
    it('searches body text with offsets, tags and tasks', () => {
        const index = buildNoteIndex(notes);
        const result = searchNotes(index, '"body-only needle" tag:work')[0];
        expect(result.note.id).toBe('a');
        expect(notes[0].content.slice(result.offset)).toMatch(/^body-only needle/);
        expect(result.excerpt).toContain('body-only needle');
        expect(searchNotes(index, 'tag:missing')).toEqual([]);
        expect(searchNotes(buildNoteIndex([{ id: 'x', title: 'Task', content: '- [ ] pending' }]), 'task:todo')).toHaveLength(1);
    });
    it('fuzzy quick switcher finds aliases', () => {
        expect(quickSwitchNotes(buildNoteIndex(notes), 'frstnt')[0].id).toBe('a');
    });
    it('handles unfinished fences and comments without indexing their text', () => {
        expect(parseNote('```\n[[No]]').references).toEqual([]);
        expect(parseNote('%%[[No]]').references).toEqual([]);
    });
});
it('keeps links after literal comment markers in inline code', () => {
    expect(parseNote('`%%literal` then [[Beta]]').references.map(ref => ref.target)).toEqual(['Beta']);
});
describe('noteExcerpt', () => {
    it('strips markdown and link ids so a search preview reads as prose', () => {
        const content = 'Intro line\nSee [[note:7ed6d20b-1111-2222-3333-444444444444]] and [tau3 bench](https://example.com/x) for **numbers**.';
        const excerpt = noteExcerpt(content, content.indexOf('tau3'));
        expect(excerpt).not.toContain('7ed6d20b');
        expect(excerpt).not.toContain('https://');
        expect(excerpt).not.toContain('**');
        expect(excerpt).toContain('tau3 bench');
        expect(excerpt).toContain('numbers');
    });
    it('centres on a match far into a long line instead of cutting it off', () => {
        const content = 'x'.repeat(400) + ' needle ' + 'y'.repeat(400);
        const excerpt = noteExcerpt(content, content.indexOf('needle'));
        expect(excerpt).toContain('needle');
        expect(excerpt.startsWith('…')).toBe(true);
    });
    it('cuts on a word boundary and marks the cut', () => {
        const content = 'alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo';
        const excerpt = noteExcerpt(content, 0, 40);
        expect(excerpt.endsWith('…')).toBe(true);
        expect(content).toContain(excerpt.slice(0, -1).trim());
    });
});
