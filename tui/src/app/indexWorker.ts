import { Indexer, NoteIndex, quickSwitch, searchNotes, type Note, type SearchHit } from "../core/knowledge";

export type IndexRequest =
  | { t: "notes"; generation: number; notes: Note[] }
  | { t: "search"; generation: number; query: string }
  | { t: "quickSwitch"; generation: number; query: string };

export type IndexEvent =
  | { t: "indexed"; generation: number; index: NoteIndex }
  | { t: "found"; generation: number; index: NoteIndex; hits: SearchHit[] }
  | { t: "switched"; generation: number; index: NoteIndex; positions: number[] };

export type Answer<T> = { index: NoteIndex; found: T };

export class Asked<T> {
  private generation = 0;
  private current: Answer<T> | null = null;

  ask(): number {
    this.generation += 1;
    return this.generation;
  }

  accept(generation: number, index: NoteIndex, found: T): boolean {
    const isCurrent = generation === this.generation;
    if (isCurrent) {
      this.current = { index, found };
    }
    return isCurrent;
  }

  answer(): Answer<T> | null {
    return this.current;
  }

  clear(): void {
    this.generation += 1;
    this.current = null;
  }
}

export class IndexWorker {
  private indexer = new Indexer();
  private published: NoteIndex = NoteIndex.empty();

  index(): NoteIndex {
    return this.published;
  }

  handle(request: IndexRequest): IndexEvent {
    if (request.t === "notes") {
      this.published = this.indexer.update(request.notes);
      return { t: "indexed", generation: request.generation, index: this.published };
    }
    if (request.t === "search") {
      return { t: "found", generation: request.generation, hits: searchNotes(this.published, request.query), index: this.published };
    }
    return { t: "switched", generation: request.generation, positions: quickSwitch(this.published, request.query), index: this.published };
  }
}

export function newest(batch: Iterable<IndexRequest>): IndexRequest[] {
  let notes: IndexRequest | null = null;
  let search: IndexRequest | null = null;
  let switched: IndexRequest | null = null;
  for (const r of batch) {
    if (r.t === "notes") {
      notes = r;
    } else if (r.t === "search") {
      search = r;
    } else {
      switched = r;
    }
  }
  return [notes, search, switched].filter((r): r is IndexRequest => r !== null);
}

export const INDEX_FAILED = "links and search are out of date: the index failed";
