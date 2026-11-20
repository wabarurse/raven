import { expect, test } from "bun:test";
import { encodePng } from "../../src/core/image/png";
import { raster } from "../../src/core/image/raster";
import { NOTE } from "../../src/app/screens/ids";
import { chord, newNote, paste, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { coloured, shown } from "../kit/files";

const ORANGE: [number, number, number] = [250, 120, 20];

function dataUri(): string {
  return `data:image/png;base64,${Buffer.from(encodePng(raster(160, 80, [250, 120, 20, 255]))).toString("base64")}`;
}

test("a picture keeps its rows beside an embed and a table and folds with its section", async () => {
  const h = Harness.withNotes(120, 60, [["Plan", "plan text\n\n![inner](pic.png)"]]);
  newNote(h);
  typeText(h, "# Top");
  paste(h, `\n\n![photo|320](${dataUri()})\n\n![[Plan]]\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n# Next\n\nafter`);
  h.app.setFocus(NOTE);
  chord(h, "end", { ctrl: true });
  const rows = (await coloured(h, ORANGE)).length;
  expect(rows).toBeGreaterThan(0);
  const s = await shown(h);
  expect(s).toContain("\u{f1c5} photo");
  expect(s.includes("\u2502 Plan") && s.includes("\u2502 plan text")).toBe(true);
  expect(s).toContain("\u2502 \u{f1c5} inner");
  expect(s).toContain("\u250c\u2500\u2500\u2500\u2500\u2500\u252c\u2500\u2500\u2500\u2500\u2500\u2510");
  vim(h, "<Esc>ggzc");
  const s2 = await shown(h);
  expect((await coloured(h, ORANGE)).length).toBe(0);
  expect(!s2.includes("\u2502 Plan") && !s2.includes("\u250c\u2500\u2500\u2500\u2500\u2500\u252c")).toBe(true);
  expect(s2.includes("# Top \u2026") && s2.includes("Next")).toBe(true);
  vim(h, "zo");
  chord(h, "end", { ctrl: true });
  expect((await coloured(h, ORANGE)).length).toBe(rows);
  const s3 = await shown(h);
  expect(s3.includes("\u2502 Plan") && s3.includes("\u250c\u2500\u2500\u2500\u2500\u2500\u252c")).toBe(true);
});
