import { expect, test } from "bun:test";
import { chord, draw, ex, key, open, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { isIndexed } from "../../src/view/buffer";
import { indexed } from "../../src/view/buffer";
import { Theme } from "../../src/view/theme";
import { snapshotAtBothSizes } from "./snap";

const MARKUP: [string, string][] = [
  [
    "markup",
    '# First heading\n## Second heading\n### Third\n\nPlain text with **bold**, *italic*, ~~struck~~, `inline code`, ==highlight==, %%a comment%% and a [web link](https://example.com), plus [[Wiki Link|an alias]] and 日本語 to wrap the line.\n\n- bullet one\n    - nested bullet that is long enough to wrap around the right edge of a narrow pane, to show its hanging indent\n        - third level\n1. numbered\n- [ ] open task\n- [x] done task\n\n> a quote that says something worth quoting\n\n---\n\n```rust\nfn main() {\n    println!("hi"); // comment\n}\n```\n\nlast line\n',
  ],
];

test("every markup in live preview with the caret on the paragraph", () =>
  snapshotAtBothSizes("preview_live", MARKUP, (h) => {
    open(h, "markup");
    for (let i = 0; i < 4; i++) {
      key(h, "down");
    }
  }));
test("every markup in source mode", () => snapshotAtBothSizes("preview_source", MARKUP, (h) => (open(h, "markup"), ex(h, "set raw"))));
test("the caret inside a code block shows its fences", () =>
  snapshotAtBothSizes("preview_code_block", MARKUP, (h) => {
    open(h, "markup");
    chord(h, "end", { ctrl: true });
    for (let i = 0; i < 4; i++) {
      key(h, "up");
    }
  }));
test("a selection across rendered lines shows their source", () => snapshotAtBothSizes("preview_selection", MARKUP, (h) => (open(h, "markup"), vim(h, "7j"), vim(h, "v5j"))));

test("a 256 colour terminal gets no rgb in the note with code and highlights", () => {
  const h = Harness.withNotes(120, 40, [["colours", "# heading\n\nsome ==highlighted== and `code`, a [[link]] and #tag\n\n```rust\nfn main() { let x = 1; }\n```\n\n> [!info] a callout\n"]]);
  h.app.theme = Theme.detect("");
  expect(h.app.theme.isTruecolor()).toBe(false);
  open(h, "colours");
  const cells = draw(h).buffer.content;
  const rgb = cells.filter((c) => [c.fg, c.bg, c.underline].some((col) => col >= 0));
  expect(rgb.length).toBe(0);
  expect(cells.some((c) => c.fg === indexed(253))).toBe(true);
  expect(cells.every((c) => c.bg !== indexed(234))).toBe(true);
  expect(isIndexed(indexed(1))).toBe(true);
});

test("the search line of the editor", () =>
  snapshotAtBothSizes("preview_search", MARKUP, (h) => {
    open(h, "markup");
    vim(h, "/bullet<CR>/item");
  }));
