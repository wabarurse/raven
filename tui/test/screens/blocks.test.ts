import { test } from "bun:test";
import { NOTE } from "../../src/app/screens/ids";
import { chord, click, mouse, open } from "../kit/drive";
import type { Harness } from "../kit/harness";
import { cellOf, find, textArea } from "../kit/look";
import { snapshotAtBothSizes } from "./snap";

const BLOCKS: [string, string][] = [
  ["Plan", "plan text with a [[Trip|link back]]\n\n- one\n- two"],
  [
    "Trip",
    "# Trip\n\nsee [[Plan]], [[Nowhere]] and [the docs](https://example.com/docs)\n\n| item | count |\n| --- | ---: |\n| socks | 2 |\n| a longer item | 10 |\n\n![[Plan]]\n\n## Packing\n\n- bag\n    - straps\n- shoes\n\n## Later\n\nlater text\n",
  ],
];

function openTrip(h: Harness): void {
  open(h, "Trip");
  h.app.setFocus(NOTE);
  chord(h, "end", { ctrl: true });
}

test("links a table and a note embed", () => snapshotAtBothSizes("blocks_rendered", BLOCKS, openTrip));

test("a folded section and a cell being edited", () =>
  snapshotAtBothSizes("blocks_folded", BLOCKS, (h) => {
    open(h, "Trip");
    h.app.setFocus(NOTE);
    if (find(h, "Packing") === null) {
      const area = textArea(h);
      mouse(h, { t: "scrollDown" }, area.x + 2, area.y + 2);
    }
    const [, y] = cellOf(h, "Packing");
    click(h, textArea(h).x - 2, y);
    const [x, y2] = cellOf(h, "socks");
    click(h, x + 2, y2);
  }));

test("callouts footnotes and tags", () =>
  snapshotAtBothSizes(
    "blocks_callouts_footnotes_tags",
    [["Marks", "intro for #project and #raven/tui\n\n> [!info]\n> the body of a callout\n\n> [!warning]- mind the gap\n> folded on the desktop\n\na claim[^1] and more[^src].\n\n[^1]: the first source\n[^src]: the second\n\nend"]],
    (h) => {
      open(h, "Marks");
      h.app.setFocus(NOTE);
      chord(h, "end", { ctrl: true });
    },
  ));
