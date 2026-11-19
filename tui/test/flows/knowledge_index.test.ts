import { expect, test } from "bun:test";
import { AUTOSAVE_MS } from "../../src/app/app";
import { newest, type IndexRequest } from "../../src/app/indexWorker";
import { advance, answerIndex, event, holdIndex, newNote, open, paste, settle } from "../kit/drive";
import { Harness } from "../kit/harness";

const idOf = (h: Harness, title: string): string => {
  const note = h.app.notes.find((n) => n.title === title);
  if (note === undefined) {
    throw new Error(`${title} is not a note`);
  }
  return note.id;
};

const deliver = (h: Harness, request: IndexRequest | undefined): void => {
  if (request === undefined) {
    throw new Error("no request");
  }
  event(h, { t: "index", event: h.index.handle(request) });
};

const takeHeld = (h: Harness): IndexRequest[] => {
  const held = h.indexHeld ?? [];
  h.indexHeld = [];
  return held;
};

const searchTitles = (h: Harness): string[] => {
  const answer = h.app.search.answer();
  return answer === null ? [] : answer.found.map((hit) => answer.index.note(hit.position).title);
};

test("the index follows the notes as they are saved", () => {
  const h = Harness.withNotes(120, 40, [["Alpha", "see [[Beta]]"], ["Beta", "# Top\ntext"], ["Gamma", ""]]);
  const alpha = idOf(h, "Alpha");
  const beta = idOf(h, "Beta");
  expect(h.app.index.len()).toBe(3);
  expect(h.app.index.notes).toBe(h.app.notes);
  expect([h.app.index.backlinks(alpha), h.app.index.backlinks(beta)]).toEqual([0, 1]);
  open(h, "Gamma");
  paste(h, "back to [[alpha]] and [[Beta#top]]");
  expect(h.app.index.backlinks(alpha)).toBe(0);
  advance(h, AUTOSAVE_MS);
  expect([h.app.index.backlinks(alpha), h.app.index.backlinks(beta)]).toEqual([1, 2]);
  expect(h.app.index.notes).toBe(h.app.notes);
  newNote(h);
  expect(h.app.index.len()).toBe(4);
});

test("an answer from the index asks for no frame", () => {
  const h = Harness.withNotes(120, 40, [["Alpha", "see [[Beta]]"], ["Beta", ""]]);
  settle(h);
  expect(h.frames).toBe(1);
  h.carryOut(h.app.askSearch("beta"));
  h.carryOut(h.app.askQuickSwitch("al"));
  expect(h.app.search.answer() !== null && h.app.quickSwitch.answer() !== null).toBe(true);
  settle(h);
  expect(h.frames).toBe(1);
  expect(h.app.nextDeadline()).toBeNull();
});

test("search and quick switch answer through the app", () => {
  const h = Harness.withNotes(120, 40, [["Alpha", "a needle in the text"], ["Needle", "nothing"], ["Gamma", "no match"]]);
  h.carryOut(h.app.askSearch("needle"));
  const answer = h.app.search.answer();
  const found = answer === null ? [] : answer.found.map((hit) => [answer.index.note(hit.position).title, hit.score, hit.excerpt]);
  expect(found).toEqual([["Needle", 100, "nothing"], ["Alpha", 10, "a needle in the text"]]);
  h.carryOut(h.app.askQuickSwitch("gm"));
  const switched = h.app.quickSwitch.answer();
  expect(switched === null ? [] : switched.found.map((at) => switched.index.note(at).title)).toEqual(["Gamma"]);
});

test("an answer to an earlier query is dropped", () => {
  const h = Harness.withNotes(120, 40, [["Alpha", ""], ["Alps", ""], ["Beta", ""]]);
  holdIndex(h);
  for (const query of ["a", "al", "alph"]) {
    h.carryOut(h.app.askSearch(query));
  }
  const waiting = takeHeld(h);
  expect(waiting.length).toBe(3);
  const [first, second, third] = waiting;
  deliver(h, first);
  expect(h.app.search.answer()).toBeNull();
  deliver(h, second);
  expect(h.app.search.answer()).toBeNull();
  deliver(h, third);
  expect(searchTitles(h)).toEqual(["Alpha"]);
  deliver(h, first);
  expect(searchTitles(h)).toEqual(["Alpha"]);
  expect(newest(waiting)).toEqual(third === undefined ? [] : [third]);
});

test("an index of an older list is dropped", () => {
  const h = Harness.withNotes(120, 40, [["Alpha", ""], ["Beta", ""]]);
  const alpha = idOf(h, "Alpha");
  const atLaunch = h.app.index;
  open(h, "Beta");
  holdIndex(h);
  paste(h, "[[Alpha]]");
  advance(h, AUTOSAVE_MS);
  paste(h, " and [[alpha]] again");
  advance(h, AUTOSAVE_MS);
  const waiting = takeHeld(h);
  expect(waiting.length).toBe(2);
  const [first, second] = waiting;
  deliver(h, first);
  expect(h.app.index).toBe(atLaunch);
  deliver(h, second);
  expect(h.app.index.backlinks(alpha)).toBe(2);
  expect(h.app.index.notes).toBe(h.app.notes);
  deliver(h, first);
  expect(h.app.index.backlinks(alpha)).toBe(2);
});

test("the waiting requests are answered newest only when the thread comes round", () => {
  const h = Harness.withNotes(120, 40, [["Alpha", ""], ["Beta", ""]]);
  const alpha = idOf(h, "Alpha");
  open(h, "Beta");
  holdIndex(h);
  paste(h, "[[Alpha]]");
  advance(h, AUTOSAVE_MS);
  for (const query of ["b", "be"]) {
    h.carryOut(h.app.askSearch(query));
  }
  expect(h.app.index.backlinks(alpha)).toBe(0);
  answerIndex(h);
  expect(h.app.index.backlinks(alpha)).toBe(1);
  const answer = h.app.search.answer();
  expect(answer?.index).toBe(h.app.index);
  expect(answer?.found.length).toBe(1);
});
