import { expect, test } from "bun:test";
import { NOTE } from "../../src/app/screens/ids";
import { click, ex, key, open, screen, settle, stored, typeText } from "../kit/drive";
import { Harness } from "../kit/harness";
import { cellOf, editorRows } from "../kit/look";

const REFERENCE = "# Formatting\n\n| Feature | Value |\n| --- | --- |\n| Mobile | Test |\n\n[[TZ Target#Destination|Heading alias]]\n\n![[TZ Target#Destination]]\n\nBody-only needle.";
const TARGET = "# Destination\n\nTarget content.\n\nReferenceable paragraph. ^target-block";

test("live preview shows the embedded section and raw its text", () => {
  const h = Harness.withNotes(120, 40, [["TZ Reference", REFERENCE], ["TZ Target", TARGET]]);
  open(h, "TZ Reference");
  let s = screen(h);
  expect(s).toContain("\u2502 TZ Target");
  expect(s).toContain("\u2502 Target content.");
  expect(s).not.toContain("![[TZ Target#Destination]]");
  expect(s).toContain("\u2502 Mobile");
  ex(h, "set raw");
  s = screen(h);
  expect(s).toContain("source");
  expect(s).toContain("![[TZ Target#Destination]]");
  expect(s).not.toContain("Target content.");
});

test("the title opens the note and a rename shows in the embed", () => {
  const h = Harness.withNotes(120, 40, [["TZ Reference", REFERENCE], ["TZ Target", TARGET]]);
  open(h, "TZ Reference");
  const [x, y] = cellOf(h, "\u2502 TZ Target");
  click(h, x + 3, y);
  expect(h.app.note?.title).toBe("TZ Target");
  ex(h, "rename");
  for (let i = 0; i < "TZ Target".length; i++) {
    key(h, "backspace");
  }
  typeText(h, "TZ Renamed");
  key(h, "enter");
  settle(h);
  expect(stored(h, "TZ Reference") ?? "").toContain("![[TZ Renamed#Destination]]");
  open(h, "TZ Reference");
  const s = screen(h);
  expect(s).toContain("\u2502 TZ Renamed");
  expect(s).toContain("\u2502 Target content.");
});

test("the caret line keeps its source with the block under it", () => {
  const h = Harness.withNotes(100, 40, [["Home", "intro\n![[Plan]]\nafter"], ["Plan", "plan text"]]);
  open(h, "Home");
  h.app.setFocus(NOTE);
  expect(editorRows(h)[1]).toBe("\u2502Plan");
  key(h, "down");
  const s = screen(h);
  expect(s).toContain("![[Plan]]");
  expect(s).toContain("\u2502 Plan");
  expect(s).toContain("\u2502 plan text");
});
