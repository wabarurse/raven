import { expect, test } from "bun:test";
import { SCROLLOFF } from "../../src/app/vim/state";
import { chord, click, key, open, runCommand, screen, titles } from "../kit/drive";
import { Harness } from "../kit/harness";
import { caret, cellOf, count, editorRows, styleAt } from "../kit/look";

const HEADINGS: [string, string][] = [["Overview", "# Overview"], ["Plan", "## **Plan**"], ["Use Cmd K", "### Use `Cmd K`"]];

function targetBody(): string {
  return `${"Introductory paragraph.\n\n".repeat(60)}# Overview\n\nTop checkpoint.\n\n${"More detail.\n\n".repeat(30)}## **Plan**\n\nSecond checkpoint.\n\n${"Further detail.\n\n".repeat(30)}### Use \`Cmd K\`\n\nThird checkpoint.`;
}

function sourceBody(): string {
  const links = HEADINGS.map(([label]) => `[[Heading target#${label}]]`);
  return `${links.join("\n\n")}\n\n[[#Local checkpoint]]\n\n[[Missing heading|bad]]\n\n${"Local prose.\n\n".repeat(50)}## Local checkpoint\n\nHere.`;
}

test("heading links show their section and open the correct position", () => {
  const [source, target] = [sourceBody(), targetBody()];
  const h = Harness.withNotes(120, 40, [["Heading source", source], ["Heading target", target]]);
  open(h, "Heading source");
  const sourceId = h.app.note?.id ?? "";
  runCommand(h, "note.mode_reading");
  expect(screen(h)).toContain("reading");
  for (const [label, marker] of HEADINGS) {
    const shown = `Heading target \u203a ${label}`;
    expect(count(h, shown)).toBe(1);
    const [x, y] = cellOf(h, shown);
    click(h, x + 2, y);
    expect(h.app.note?.id).not.toBe(sourceId);
    expect(h.app.note?.title).toBe("Heading target");
    expect(caret(h)).toBe(target.indexOf(marker));
    const rows = editorRows(h);
    expect(rows[0]).not.toBe("Introductory paragraph.");
    const row = rows.indexOf(marker);
    expect(row === SCROLLOFF || (label === "Use Cmd K" && row >= SCROLLOFF)).toBe(true);
    open(h, "Heading source");
    runCommand(h, "note.mode_reading");
  }
  const [x, y] = cellOf(h, "Local checkpoint");
  click(h, x + 2, y);
  expect(h.app.note?.id).toBe(sourceId);
  expect(caret(h)).toBe(source.indexOf("## Local checkpoint"));
  expect(editorRows(h).some((r) => r.includes("Here."))).toBe(true);
});

test("a link to a missing note or section is dimmed and says why it leads nowhere", () => {
  const h = Harness.withNotes(120, 40, [["source", "intro\n[[target#Nope]]\n[[target#Plan]]\n[[Missing heading|bad]]\n"], ["target", "# Plan\n\ntext"]]);
  open(h, "source");
  const { muted, accent } = h.app.theme;
  const [x1, y1] = cellOf(h, "target \u203a Nope");
  expect(styleAt(h, x1, y1).fg).toBe(muted);
  const [x2, y2] = cellOf(h, "target \u203a Plan");
  expect(styleAt(h, x2, y2).fg).toBe(accent);
  const [bx, by] = cellOf(h, "bad");
  expect(styleAt(h, bx, by).fg).toBe(muted);
  click(h, x1 + 1, y1);
  expect(h.app.note?.title).toBe("source");
  expect(h.app.notice).toBe("section \u201cNope\u201d was not found in \u201ctarget\u201d.");
  expect(titles(h).length).toBe(2);
  for (const k of ["down", "down", "right", "right", "right"]) {
    key(h, k);
  }
  chord(h, "enter", { alt: true });
  expect(h.app.note?.title).toBe("target");
  expect(caret(h)).toBe(0);
});
