import { expect, test } from "bun:test";
import { App } from "../../src/app/app";
import type { Command } from "../../src/app/event";
import { keyEvent } from "../../src/app/keys";
import { Theme } from "../../src/view/theme";
import { click, event, key, mouse, newNote, open, resize, screen, settle, typeText } from "../kit/drive";
import { Harness } from "../kit/harness";

const shape = (c: Command): string => (c.t === "store" ? c.request.t : c.t === "saveSetting" ? `saveSetting:${c.key}` : c.t);

test("nothing is drawn while nothing changes", () => {
  const h = Harness.withNotes(120, 40, [["a", "body"]]);
  settle(h);
  expect(h.frames).toBe(1);
  event(h, { t: "tick" });
  mouse(h, { t: "moved" }, 30, 10);
  event(h, { t: "key", key: { ...keyEvent({ t: "char", c: "x" }), kind: "release" } });
  event(h, { t: "key", key: keyEvent({ t: "f", n: 9 }) });
  settle(h);
  expect(h.frames).toBe(1);
  expect(h.app.nextDeadline()).toBeNull();
  key(h, "enter");
  settle(h);
  expect(h.frames).toBe(2);
  settle(h);
  expect(h.frames).toBe(2);
});

test("an unhandled event does not swallow a frame that is owed", () => {
  const h = Harness.withNotes(120, 40, [["a", "body"]]);
  settle(h);
  key(h, "enter");
  event(h, { t: "tick" });
  expect(h.app.needsDraw()).toBe(true);
});

test("the terminal can be any size", () => {
  const h = Harness.withNotes(120, 40, [["a", "some text that wraps at small widths"]]);
  open(h, "a");
  const sizes: [number, number][] = [[1, 1], [2, 3], [5, 2], [20, 1], [47, 10], [48, 10], [300, 100], [0, 0]];
  for (const [w, ht] of sizes) {
    resize(h, w, ht);
    if (w > 0 && ht > 0) {
      screen(h);
    }
    typeText(h, "x");
    click(h, 0, 0);
  }
  resize(h, 120, 40);
  expect(screen(h)).toContain("live preview");
});

test("a signal saves and then leaves", () => {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, "unsaved");
  const commands = h.app.update({ t: "terminate" }, 5);
  expect(commands.map(shape)).toEqual(["save", "saveUndo", "saveSetting:twozero.notes.positions", "quit"]);
  const first = commands[0];
  expect(first !== undefined && first.t === "store" && first.request.t === "save" ? first.request.content : "").toBe("unsaved");
});

test("update does no io", () => {
  const app = new App(Theme.truecolor(), [80, 24]);
  expect(app.init()).toEqual([{ t: "store", request: { t: "load" } }]);
  const commands = app.update({ t: "key", key: keyEvent({ t: "char", c: "A" }, { shift: true }) }, 1);
  expect(commands).toEqual([{ t: "store", request: { t: "create" } }]);
  expect(app.note).toBeNull();
});
