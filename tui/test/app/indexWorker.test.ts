import { expect, test } from "bun:test";
import { NoteIndex, type Note } from "../../src/core/knowledge";
import { Asked, IndexWorker, newest, type IndexRequest } from "../../src/app/indexWorker";

function list(notes: [string, string, string][]): Note[] {
  return notes.map(([id, title, content]) => ({ id, title, content, isBookmarked: false, isPublic: false, createdAt: "", updatedAt: "" }));
}

test("a list is indexed and a change relinks", () => {
  const w = new IndexWorker();
  const first = w.handle({ t: "notes", generation: 1, notes: list([["a", "Alpha", "see [[Beta]]"], ["b", "Beta", "# Top\ntext"], ["c", "Gamma", ""]]) });
  expect(first.t).toBe("indexed");
  const index = first.index;
  expect([first.generation, index.len()]).toEqual([1, 3]);
  expect(index.backlinks("b")).toBe(1);
  const second = w.handle({ t: "notes", generation: 2, notes: list([["a", "Alpha", "see [[Beta]]"], ["b", "Beta", "# Top\ntext"], ["c", "Gamma", "now [[beta#top]]"]]) });
  expect(second.index.backlinks("b")).toBe(2);
  expect(index.backlinks("b")).toBe(1);
});

test("a rename reaches the notes that link to it", () => {
  const w = new IndexWorker();
  w.handle({ t: "notes", generation: 1, notes: list([["a", "Alpha", "[[Beta]] and [[Delta]]"], ["b", "Beta", ""]]) });
  expect(w.index().backlinks("b")).toBe(1);
  const ev = w.handle({ t: "notes", generation: 2, notes: list([["a", "Alpha", "[[Beta]] and [[Delta]]"], ["b", "Delta", ""]]) });
  expect(ev.index.backlinks("b")).toBe(1);
  expect(ev.index.references().map((r) => (r.targetId === undefined ? null : ev.index.get(r.targetId)?.title))).toEqual([null, "Delta"]);
});

test("queries run over the latest index and carry their generation", () => {
  const w = new IndexWorker();
  w.handle({ t: "notes", generation: 1, notes: list([["a", "Alpha", "a needle here"], ["b", "Needle", "nothing"], ["c", "Gamma", ""]]) });
  const found = w.handle({ t: "search", generation: 7, query: "needle" });
  if (found.t !== "found") {
    throw new Error("a search is answered with hits");
  }
  expect(found.generation).toBe(7);
  expect(found.hits.map((h) => [found.index.note(h.position).id, h.score, h.offset])).toEqual([["b", 100, 0], ["a", 10, 2]]);
  expect(found.hits[1]?.excerpt).toBe("a needle here");
  const sw = w.handle({ t: "quickSwitch", generation: 3, query: "gm" });
  if (sw.t !== "switched") {
    throw new Error("a quick switch is answered with positions");
  }
  expect(sw.positions.map((at) => sw.index.note(at).id)).toEqual(["c"]);
});

test("only the newest of each kind is worth answering", () => {
  const notes = (generation: number): IndexRequest => ({ t: "notes", generation, notes: [] });
  const search = (generation: number, query: string): IndexRequest => ({ t: "search", generation, query });
  const sw = (generation: number): IndexRequest => ({ t: "quickSwitch", generation, query: "" });
  expect(newest([search(1, "a"), notes(1), search(2, "ab"), sw(1), notes(2), search(3, "abc")])).toEqual([notes(2), search(3, "abc"), sw(1)]);
  expect(newest([])).toEqual([]);
});

test("an answer is kept only if it is to the last question", () => {
  const index = NoteIndex.empty();
  const asked = new Asked<number[]>();
  expect(asked.answer()).toBeNull();
  const first = asked.ask();
  const second = asked.ask();
  expect(asked.accept(first, index, [1])).toBe(false);
  expect(asked.answer()).toBeNull();
  expect(asked.accept(second, index, [2])).toBe(true);
  asked.ask();
  expect(asked.answer()?.found).toEqual([2]);
  asked.clear();
  expect(asked.answer()).toBeNull();
});
