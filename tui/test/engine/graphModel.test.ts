import { expect, it } from 'bun:test';
import { buildGraph, DEFAULT_GRAPH_SETTINGS, normalizeGraphSettings, type GraphSettings } from '../../src/engine/graph/model';
const entities = [{ type: 'note', id: 'a', label: 'Alpha', tags: ['work'] }, { type: 'note', id: 'b', label: 'Beta' }, { type: 'note', id: 'c', label: 'Isolated' }, { type: 'hnote', id: 't', label: 'Sketch' }];
const references = [{ sourceId: 'a', targetId: 'b', target: 'Beta' }];
it('derives note edges, keeps unrelated isolated entities hidden and never mutates inputs', () => {
    const before = JSON.stringify({ entities, references });
    const graph = buildGraph(entities, [], references, DEFAULT_GRAPH_SETTINGS);
    expect(graph.nodes.map(n => n.id)).toEqual(['note:a', 'note:b']);
    expect(graph.links).toEqual([{ source: 'note:a', target: 'note:b', directed: true }]);
    expect(JSON.stringify({ entities, references })).toBe(before);
    expect(buildGraph(entities, [], [], DEFAULT_GRAPH_SETTINGS).nodes).toEqual([]);
});
it('notes scope includes optional orphans and excludes explicit cross-entity relations', () => {
    const graph = buildGraph(entities, [{ entityAType: 'note', entityAId: 'a', entityBType: 'hnote', entityBId: 't' }], references, { ...DEFAULT_GRAPH_SETTINGS, scope: 'notes', orphans: true });
    expect(graph.nodes.map(n => n.id)).toEqual(['note:a', 'note:b', 'note:c']);
});
it('follows directed local edges with depth and incoming/outgoing filters', () => {
    const refs = [...references, { sourceId: 'b', targetId: 'c', target: 'Isolated' }];
    const settings = { ...DEFAULT_GRAPH_SETTINGS, focus: 'note:b', incoming: true, outgoing: false };
    expect(buildGraph(entities, [], refs, settings).nodes.map(n => n.id)).toEqual(['note:a', 'note:b']);
    expect(buildGraph(entities, [], refs, { ...settings, incoming: false, outgoing: true }).nodes.map(n => n.id)).toEqual(['note:b', 'note:c']);
    expect(buildGraph(entities, [], refs, { ...settings, focus: 'note:a', incoming: false, outgoing: true, depth: 2 }).nodes).toHaveLength(3);
});
it('filters unresolved targets and groups tags', () => {
    const refs = [...references, { sourceId: 'b', target: 'Absent' }];
    expect(buildGraph(entities, [], refs, DEFAULT_GRAPH_SETTINGS).nodes.some(n => n.missing === true)).toBe(true);
    const settings = { ...DEFAULT_GRAPH_SETTINGS, existingOnly: true, groups: [{ query: 'tag:work', color: '#aabbcc' }] };
    const graph = buildGraph(entities, [], refs, settings);
    expect(graph.nodes.some(n => n.missing === true)).toBe(false);
    expect(graph.nodes[0].color).toBe('#aabbcc');
});
it('validates corrupt stored settings', () => {
    expect(normalizeGraphSettings({ depth: -10, nodeSize: 'bad', groups: [{ query: 'x', color: 'bad' }] })).toMatchObject({ depth: 1, nodeSize: 1, groups: [] });
    expect(normalizeGraphSettings({ scope: 'notes', depth: 3, query: 'Alpha', groups: [{ query: 'A', color: '#aabbcc' }] })).toEqual({ ...DEFAULT_GRAPH_SETTINGS, scope: 'notes', depth: 3, query: 'Alpha', groups: [{ query: 'A', color: '#aabbcc' }] });
    expect(normalizeGraphSettings(null)).toEqual(DEFAULT_GRAPH_SETTINGS);
});
it('hides reverse edges when only outgoing links are requested and preserves filtered connected nodes', () => {
    const bothWays = [...references, { sourceId: 'b', targetId: 'a', target: 'Alpha' }];
    const graph = buildGraph(entities, [], bothWays, { ...DEFAULT_GRAPH_SETTINGS, focus: 'note:a', incoming: false, outgoing: true, depth: 2 });
    expect(graph.links).toEqual([{ source: 'note:a', target: 'note:b', directed: true }]);
    expect(buildGraph(entities, [], references, { ...DEFAULT_GRAPH_SETTINGS, query: 'Alpha' }).nodes.map(n => n.id)).toEqual(['note:a']);
});
it('shows referenced attachments in notes scope and applies the same search filter to them', () => {
    const items = [...entities, { type: 'file', id: 'f', label: 'Photo' }];
    const refs = [{ sourceId: 'a', target: 'file:f' }];
    const settings: GraphSettings = { ...DEFAULT_GRAPH_SETTINGS, scope: "notes", attachments: true };
    expect(buildGraph(items, [], refs, settings).nodes.map(n => n.id)).toEqual(['note:a', 'file:f']);
    expect(buildGraph(items, [], refs, { ...settings, attachments: DEFAULT_GRAPH_SETTINGS.attachments }).nodes).toEqual([]);
    expect(buildGraph(items, [], refs, { ...settings, query: 'Alpha' }).nodes.map(n => n.id)).toEqual(['note:a']);
});
it('keeps attachments off for settings stored before the default flipped, and honours a version-2 choice', () => {
    expect(normalizeGraphSettings({ attachments: true }).attachments).toBe(false);
    expect(normalizeGraphSettings({ attachments: true, version: 2 }).attachments).toBe(true);
    expect(normalizeGraphSettings({ attachments: false, version: 2 }).attachments).toBe(false);
    expect(normalizeGraphSettings({}).version).toBe(2);
});
