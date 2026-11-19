import { test } from "bun:test";
import { ex, key, setTimes } from "../kit/drive";
import { must, type Harness } from "../kit/harness";
import { snapshotAtBothSizes } from "./snap";

const NOTES: [string, string, string][] = [
  ["new note (3)", "", "2025-10-03T09:00:00.000Z"],
  ["quotes", "", "2025-10-12T09:00:00.000Z"],
  ["garden plan", "", "2025-10-21T09:00:00.000Z"],
  ["books 2026", "#reading", "2025-10-30T09:00:00.000Z"],
  ["recipes", "", "2025-11-02T09:00:00.000Z"],
  ["physics: waves recap", "#school", "2025-11-08T09:00:00.000Z"],
  ["trip to lisbon", "#travel", "2025-11-09T09:00:00.000Z"],
  ["sam 1:1", "#work", "2025-11-10T09:00:00.000Z"],
  ["raven tui v2 ideas", "#raven", "2025-11-12T18:00:00.000Z"],
  ["reading list", "", "2025-11-12T09:00:00.000Z"],
  ["budget", "#money", "2025-11-13T01:40:00.000Z"],
  ["meeting notes 2026-11-14", "#work #q4", "2025-11-13T02:02:00.000Z"],
];

function sketch(h: Harness): void {
  for (const [title, content] of NOTES) {
    must(h.store.createNote({ title, content }));
  }
  for (const [title, , updated] of NOTES) {
    setTimes(h, title, null, updated);
  }
  key(h, "j");
}

function keys(h: Harness, text: string): void {
  for (const c of text) {
    key(h, c);
  }
}

test("notes", () => snapshotAtBothSizes("list_notes", [], sketch));
test("empty", () => snapshotAtBothSizes("list_empty", [], () => undefined));
test("a search", () =>
  snapshotAtBothSizes("list_search", [], (h) => {
    sketch(h);
    keys(h, "/work");
  }));
test("a search kept", () =>
  snapshotAtBothSizes("list_search_kept", [], (h) => {
    sketch(h);
    keys(h, "/re");
    key(h, "enter");
    key(h, "n");
  }));
test("the trash", () =>
  snapshotAtBothSizes("list_trash", [], (h) => {
    sketch(h);
    keys(h, "dddd");
    ex(h, "trash");
    keys(h, "dd");
  }));
test.todo("the keys of the page (lists the hnote pane commands, port pending)", () =>
  snapshotAtBothSizes("list_help", [], (h) => {
    sketch(h);
    key(h, "?");
  }));
test("the command row", () =>
  snapshotAtBothSizes("list_command", [], (h) => {
    sketch(h);
    key(h, "5");
    key(h, ":");
    keys(h, "settings ch");
  }));
test("a count being typed", () =>
  snapshotAtBothSizes("list_count", [], (h) => {
    sketch(h);
    keys(h, "12");
  }));
