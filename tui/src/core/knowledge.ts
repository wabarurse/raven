import {
  noteAttachmentReferences,
  noteExcerpt,
  parseNote,
  proseMask,
  quickSwitchNotes,
  renameReferences as sharedRename,
  searchNotes as sharedSearch,
  stripMarkdown,
  type NoteIndex as SharedIndex,
  type NoteMetadata,
  type Reference,
  type ResolvedReference,
} from "../../../shared/notesEngine/src/knowledge";

export { noteAttachmentReferences, noteExcerpt, parseNote, proseMask, stripMarkdown, type NoteMetadata, type Reference };

export type Note = {
  id: string;
  title: string;
  content: string;
  isBookmarked: boolean;
  isPublic: boolean;
  createdAt: string;
  updatedAt: string;
};

export function normalize(text: string): string {
  return text.trim().normalize("NFC").toLocaleLowerCase();
}

export function headingText(text: string): string {
  return text
    .replace(/`+([^`]+)`+/g, "$1")
    .replace(/\[\[([^|\]]+)(?:\|([^\]]+))?\]\]/g, (_m: string, target: string, alias: string | undefined) => alias ?? target)
    .replace(/!?\[([^\]]*)\]\([^)]+\)/g, "$1")
    .replace(/(\*\*|__|~~|==)(.*?)\1/g, "$2")
    .replace(/(^|\W)([*_])(?=\S)(.+?)\2(?=\W|$)/g, "$1$3")
    .replace(/\\([\\`*{}[\]()#+.!_>-])/g, "$1")
    .trim();
}

const collator = new Intl.Collator("und");

export function compareTitles(a: string, b: string): number {
  return collator.compare(a, b);
}

type Parsed = { content: string; title: string; metadata: NoteMetadata; names: string[]; lower: string };

type Link = { target: number | null; destination: number | null; ambiguous: boolean };

export type Resolved = { note: Note | null; destination: number | null; ambiguous: boolean; section: string };

type TargetKey = { t: "own" } | { t: "id"; id: string } | { t: "name"; name: string };

function splitTarget(target: string): [TargetKey, string] {
  const hash = target.indexOf("#");
  let name = hash < 0 ? target : target.slice(0, hash);
  const section = hash < 0 ? "" : target.slice(hash + 1);
  if (name.length >= 3 && name.slice(-3).toLowerCase() === ".md") {
    name = name.slice(0, -3);
  }
  if (name === "") {
    return [{ t: "own" }, section];
  }
  if (name.startsWith("note:")) {
    const id = name.slice(5);
    if (id !== "" && !/[\n\r\u2028\u2029]/.test(id)) {
      return [{ t: "id", id }, section];
    }
  }
  return [{ t: "name", name: normalize(name) }, section];
}

function parse(note: Note): Parsed {
  const metadata = parseNote(note.content);
  const names = [note.title, ...metadata.aliases].map(normalize);
  return { content: note.content, title: note.title, metadata, names, lower: note.content.toLocaleLowerCase() };
}

export class NoteIndex {
  readonly notes: Note[];
  private parsed: Parsed[];
  private byId = new Map<string, number>();
  private names = new Map<string, number[]>();
  private links: Link[][] = [];
  private backlinkCounts: number[];
  private shared: SharedIndex | null = null;

  constructor(notes: Note[], cache: Map<string, Parsed> = new Map()) {
    this.notes = notes;
    this.parsed = notes.map((note) => {
      const hit = cache.get(note.id);
      if (hit !== undefined && hit.content === note.content && hit.title === note.title) {
        return hit;
      }
      const p = parse(note);
      cache.set(note.id, p);
      return p;
    });
    notes.forEach((note, i) => {
      this.byId.set(note.id, i);
      const p = this.parsed[i];
      if (p === undefined) {
        return;
      }
      for (const name of new Set(p.names)) {
        const list = this.names.get(name);
        if (list === undefined) {
          this.names.set(name, [i]);
        } else {
          list.push(i);
        }
      }
    });
    this.backlinkCounts = new Array<number>(notes.length).fill(0);
    this.links = this.parsed.map((p, i) =>
      p.metadata.references.map((ref) => {
        const [key, section] = splitTarget(ref.target);
        const link = this.resolve(i, key, section);
        if (link.target !== null) {
          this.backlinkCounts[link.target] = (this.backlinkCounts[link.target] ?? 0) + 1;
        }
        return link;
      }),
    );
  }

  static empty(): NoteIndex {
    return new NoteIndex([]);
  }

  len(): number {
    return this.notes.length;
  }

  note(position: number): Note {
    return this.notes[position] ?? { id: "", title: "", content: "", isBookmarked: false, isPublic: false, createdAt: "", updatedAt: "" };
  }

  position(id: string): number | null {
    return this.byId.get(id) ?? null;
  }

  get(id: string): Note | null {
    const at = this.byId.get(id);
    return at === undefined ? null : (this.notes[at] ?? null);
  }

  metadata(id: string): NoteMetadata | null {
    const at = this.byId.get(id);
    return at === undefined ? null : (this.parsed[at]?.metadata ?? null);
  }

  metadataAt(position: number): NoteMetadata {
    return this.parsed[position]?.metadata ?? { headings: [], blocks: [], tags: [], aliases: [], references: [] };
  }

  namesAt(position: number): string[] {
    return this.parsed[position]?.names ?? [];
  }

  lowerAt(position: number): string {
    return this.parsed[position]?.lower ?? "";
  }

  backlinks(id: string): number {
    const at = this.byId.get(id);
    return at === undefined ? 0 : (this.backlinkCounts[at] ?? 0);
  }

  private resolve(source: number | null, key: TargetKey, section: string): Link {
    let matches: number[];
    if (key.t === "own") {
      matches = source === null ? [] : [source];
    } else if (key.t === "id") {
      const at = this.byId.get(key.id);
      matches = at === undefined ? [] : [at];
    } else {
      matches = this.names.get(key.name) ?? [];
    }
    const target = matches.length === 1 ? (matches[0] ?? null) : null;
    const metadata = target === null ? null : (this.parsed[target]?.metadata ?? null);
    let destination: number | null;
    if (section.startsWith("^")) {
      const id = section.slice(1);
      destination = metadata?.blocks.find((b) => b.id === id)?.from ?? null;
    } else if (section === "") {
      destination = 0;
    } else {
      const wanted = normalize(headingText(section));
      destination = metadata?.headings.find((h) => normalize(h.title) === wanted)?.from ?? null;
    }
    return { target, destination, ambiguous: matches.length > 1 };
  }

  resolveTarget(sourceId: string, target: string): Resolved {
    const [key, section] = splitTarget(target);
    const link = this.resolve(this.byId.get(sourceId) ?? null, key, section);
    return {
      note: link.target === null ? null : (this.notes[link.target] ?? null),
      destination: link.destination,
      ambiguous: link.ambiguous,
      section,
    };
  }

  referencesAt(position: number): ResolvedReference[] {
    const p = this.parsed[position];
    const note = this.notes[position];
    if (p === undefined || note === undefined) {
      return [];
    }
    const links = this.links[position] ?? [];
    return p.metadata.references.map((ref, i) => {
      const link = links[i];
      const targetId = link === undefined || link.target === null ? undefined : this.notes[link.target]?.id;
      const destination = link === undefined || link.destination === null ? undefined : link.destination;
      return { ...ref, sourceId: note.id, targetId, destination, ambiguous: link?.ambiguous ?? false };
    });
  }

  references(): ResolvedReference[] {
    return this.notes.flatMap((_, i) => this.referencesAt(i));
  }

  asShared(): SharedIndex {
    if (this.shared === null) {
      const metadata = new Map<string, NoteMetadata>();
      this.notes.forEach((n, i) => {
        const p = this.parsed[i];
        if (p !== undefined) {
          metadata.set(n.id, p.metadata);
        }
      });
      this.shared = {
        notes: this.notes.map((n) => ({ id: n.id, title: n.title, content: n.content })),
        metadata,
        references: this.references(),
      };
    }
    return this.shared;
  }
}

export class Indexer {
  private cache = new Map<string, Parsed>();
  index: NoteIndex = NoteIndex.empty();

  update(notes: Note[]): NoteIndex {
    const cache = new Map<string, Parsed>();
    for (const n of notes) {
      const hit = this.cache.get(n.id);
      if (hit !== undefined) {
        cache.set(n.id, hit);
      }
    }
    this.cache = cache;
    this.index = new NoteIndex(notes, this.cache);
    return this.index;
  }
}

export type Embedded = { note: Note | null; content: string };

export function embeddedContent(index: NoteIndex, sourceId: string, target: string): Embedded {
  const r = index.resolveTarget(sourceId, target);
  if (r.note === null) {
    return { note: null, content: "note not found or title is ambiguous." };
  }
  if (r.section !== "" && r.destination === null) {
    return { note: r.note, content: "section not found." };
  }
  const metadata = index.metadata(r.note.id);
  if (metadata === null) {
    return { note: r.note, content: r.note.content };
  }
  if (r.section.startsWith("^")) {
    const from = r.destination ?? 0;
    const to = metadata.blocks.find((b) => b.from === from)?.to;
    return { note: r.note, content: r.note.content.slice(from, to).replace(/\s\^[\w-]+\s*$/, "") };
  }
  if (r.section === "") {
    return { note: r.note, content: r.note.content };
  }
  const heading = metadata.headings.find((h) => h.from === r.destination);
  if (heading === undefined) {
    return { note: r.note, content: r.note.content };
  }
  const next = metadata.headings.find((h) => h.from > heading.from && h.level <= heading.level);
  return { note: r.note, content: r.note.content.slice(heading.from, next?.from) };
}

export type ReferenceUpdate = { id: string; content: string };

export function renameReferences(index: NoteIndex, targetId: string, title: string): ReferenceUpdate[] {
  if (index.backlinks(targetId) === 0) {
    return [];
  }
  return sharedRename(index.asShared(), targetId, title);
}

export type SearchHit = { position: number; offset: number; score: number; excerpt: string };

export function searchNotes(index: NoteIndex, query: string): SearchHit[] {
  return sharedSearch(index.asShared(), query).map((r) => ({
    position: index.position(r.note.id) ?? 0,
    offset: r.offset,
    score: r.score,
    excerpt: r.excerpt,
  }));
}

export function quickSwitch(index: NoteIndex, query: string): number[] {
  return quickSwitchNotes(index.asShared(), query).map((n) => index.position(n.id) ?? 0);
}
