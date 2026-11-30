import type { GraphLink, GraphNode } from './types';
import type { EntityLink } from './degree';
export type GraphSettings = {
    scope: 'all' | 'notes';
    query: string;
    orphans: boolean;
    existingOnly: boolean;
    focus: string;
    depth: number;
    incoming: boolean;
    outgoing: boolean;
    neighbors: boolean;
    tags: boolean;
    attachments: boolean;
    arrows: boolean;
    labels: number;
    nodeSize: number;
    linkWidth: number;
    repel: number;
    groups: {
        query: string;
        color: string;
    }[];
    version: 2;
};
export const DEFAULT_GRAPH_SETTINGS: GraphSettings = {
    scope: 'all', query: '', orphans: false, existingOnly: false, focus: '', depth: 1,
    incoming: true, outgoing: true, neighbors: false, tags: false, attachments: false,
    arrows: false, labels: 1, nodeSize: 1, linkWidth: 1.5, repel: 240, groups: [], version: 2,
};
type Group = GraphSettings["groups"][number];
function entries(value: unknown): Map<string, unknown> | null {
    if (typeof value !== "object" || value === null) {
        return null;
    }
    return new Map<string, unknown>(Object.entries(value));
}
function group(value: unknown): Group | null {
    const fields = entries(value);
    const query = fields?.get("query");
    const color = fields?.get("color");
    if (typeof query !== "string" || typeof color !== "string" || !/^#[0-9a-f]{6}$/i.test(color)) {
        return null;
    }
    return { query, color };
}
const clamp = (value: unknown, low: number, high: number, fallback: number): number =>
    typeof value === "number" && Number.isFinite(value) ? Math.max(low, Math.min(high, value)) : fallback;
const text = (value: unknown, fallback: string): string => (typeof value === "string" ? value : fallback);
const flag = (value: unknown, fallback: boolean): boolean => (typeof value === "boolean" ? value : fallback);
export function normalizeGraphSettings(value: unknown): GraphSettings {
    const d = DEFAULT_GRAPH_SETTINGS;
    const source = value === null || value === undefined || value === false || value === 0 || value === "" ? null : entries(value);
    if (source === null) {
        return { ...d, groups: [] };
    }
    const groups = source.get("groups");
    return {
        ...d,
        scope: source.get("scope") === "notes" ? "notes" : d.scope,
        query: text(source.get("query"), d.query),
        focus: text(source.get("focus"), d.focus),
        orphans: flag(source.get("orphans"), d.orphans),
        existingOnly: flag(source.get("existingOnly"), d.existingOnly),
        incoming: flag(source.get("incoming"), d.incoming),
        outgoing: flag(source.get("outgoing"), d.outgoing),
        neighbors: flag(source.get("neighbors"), d.neighbors),
        tags: flag(source.get("tags"), d.tags),
        arrows: flag(source.get("arrows"), d.arrows),
        attachments: source.get("version") === 2 ? flag(source.get("attachments"), d.attachments) : d.attachments,
        depth: Math.round(clamp(source.get("depth"), 1, 5, d.depth)),
        labels: clamp(source.get("labels"), 0, 2, d.labels),
        nodeSize: clamp(source.get("nodeSize"), 0.5, 3, d.nodeSize),
        linkWidth: clamp(source.get("linkWidth"), 0.5, 5, d.linkWidth),
        repel: clamp(source.get("repel"), 20, 800, d.repel),
        groups: Array.isArray(groups) ? groups.map(group).filter((g) => g !== null) : [],
    };
}
export type GraphEntity = {
    type: string;
    id: string;
    label: string;
    tags?: string[];
};
export type NoteGraphReference = {
    sourceId: string;
    targetId?: string;
    target: string;
    ambiguous?: boolean;
};
export function buildGraph(entities: readonly GraphEntity[], relationships: readonly EntityLink[], references: readonly NoteGraphReference[], settings: GraphSettings) {
    const nodes = new Map<string, GraphNode>();
    const links: GraphLink[] = [];
    for (const entity of entities)
        nodes.set(`${entity.type}:${entity.id}`, { id: `${entity.type}:${entity.id}`, label: entity.label, type: entity.type, val: 1, tags: entity.tags });
    const add = (source: string, target: string, directed: boolean) => {
        if ((source === target && directed) || links.some(l => l.source === source && l.target === target && l.directed === directed))
            return;
        links.push({ source, target, directed });
        for (const id of [source, target])
            if (!nodes.has(id))
                nodes.set(id, { id, type: id.split(':')[0] ?? '', label: id.slice(id.indexOf(':') + 1), val: 1, missing: true });
    };
    if (settings.scope === 'all')
        for (const edge of relationships)
            add(`${edge.entityAType}:${edge.entityAId}`, `${edge.entityBType}:${edge.entityBId}`, false);
    for (const ref of references) {
        if (/^(hnote|file|email):/.test(ref.target)) {
            if (settings.scope === 'all' || (ref.target.startsWith('file:') && settings.attachments))
                add(`note:${ref.sourceId}`, ref.target.split('#')[0] ?? '', true);
        }
        else
            add(`note:${ref.sourceId}`, ref.targetId !== undefined && ref.targetId !== '' ? `note:${ref.targetId}` : `missing:${ref.target.split('#')[0] ?? ''}`, true);
    }
    if (settings.tags)
        for (const entity of entities.filter(e => e.type === 'note'))
            for (const tag of entity.tags ?? []) {
                const id = `tag:${tag}`;
                nodes.set(id, { id, type: 'tag', label: `#${tag}`, val: 1 });
                add(`note:${entity.id}`, id, true);
            }
    let allowed = new Set([...nodes.values()].filter(n => {
        if (settings.existingOnly && n.missing === true)
            return false;
        if (n.type === 'file' && !settings.attachments)
            return false;
        if (settings.scope === 'notes' && !['note', 'missing', 'tag', 'file'].includes(n.type))
            return false;
        const query = settings.query.trim().toLocaleLowerCase();
        return query === '' || (query.startsWith('tag:') ? n.tags?.some(t => t.toLocaleLowerCase() === query.slice(4).replace(/^#/, '')) === true : n.label.toLocaleLowerCase().includes(query));
    }).map(n => n.id));
    const traversed = new Set<GraphLink>();
    const connected = new Set(links.flatMap(link => [link.source, link.target]));
    if (settings.focus !== '') {
        const included = new Set([settings.focus]);
        let frontier = [settings.focus];
        for (let depth = 0; depth < settings.depth; depth++) {
            const next = new Set<string>();
            for (const id of frontier)
                for (const link of links) {
                    if (link.source === id && (settings.outgoing || link.directed !== true)) {
                        next.add(link.target);
                        traversed.add(link);
                    }
                    if (link.target === id && (settings.incoming || link.directed !== true)) {
                        next.add(link.source);
                        traversed.add(link);
                    }
                }
            frontier = [...next].filter(id => !included.has(id));
            frontier.forEach(id => included.add(id));
        }
        allowed = new Set([...allowed].filter(id => included.has(id)));
    }
    const visibleLinks = links.filter(link => {
        if (!allowed.has(link.source) || !allowed.has(link.target))
            return false;
        if (settings.focus === '')
            return true;
        if (link.source === settings.focus)
            return settings.outgoing || link.directed !== true;
        if (link.target === settings.focus)
            return settings.incoming || link.directed !== true;
        return settings.neighbors || traversed.has(link);
    });
    const degree = new Map<string, number>();
    for (const l of visibleLinks)
        for (const id of [l.source, l.target])
            degree.set(id, (degree.get(id) ?? 0) + 1);
    const visibleNodes = [...nodes.values()].filter(n => allowed.has(n.id) && (settings.orphans || connected.has(n.id) || n.id === settings.focus)).map(n => {
        const match = settings.groups.find(g => g.query !== '' && (g.query.startsWith('tag:') ? n.tags?.includes(g.query.slice(4).replace(/^#/, '')) === true : n.label.toLocaleLowerCase().includes(g.query.toLocaleLowerCase())));
        return { ...n, val: 1 + (degree.get(n.id) ?? 0), degree: degree.get(n.id) ?? 0, color: match?.color };
    });
    return { nodes: visibleNodes, links: visibleLinks };
}
