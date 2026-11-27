import { expect, test } from "bun:test";
import { advance, click, ex, newNote, open, stored, text, typeText, vim } from "../kit/drive";
import { Harness } from "../kit/harness";
import { caret, cellOf, cursorCell, editorRows, textArea } from "../kit/look";

function paragraph(): string {
  return Array.from({ length: 45 }, (_, n) => `wab224w${String(n)}`).join(" ");
}

function check(source: boolean): void {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  const p = paragraph();
  const body = `Intro line\n\n${p}\n\nLast line.`;
  typeText(h, body);
  vim(h, "<Esc>");
  if (source) {
    ex(h, "set raw");
  }
  advance(h, 1000);
  expect(stored(h, "new note (1)")).toBe(body);
  const area = textArea(h);
  const [firstX, firstY] = cellOf(h, "wab224w0 ");
  expect(firstX).toBe(area.x);
  const rows = editorRows(h).filter((r) => r.startsWith("wab224w"));
  expect(rows.length).toBeGreaterThanOrEqual(3);
  const start = body.indexOf(p);
  const margin = 3;
  const introY = cellOf(h, "Intro line")[1];
  let rowStart = start;
  rows.forEach((row, index) => {
    const y = firstY + index;
    const rowEnd = rowStart + [...row].length;
    if (index > 0) {
      click(h, area.x + 4, introY);
      click(h, area.x + area.width + margin, y);
      expect(caret(h)).toBe(index + 1 < rows.length ? rowEnd - 1 : start + p.length - 1);
      expect(cursorCell(h)[1]).toBe(y);
      click(h, area.x + 4, introY);
      click(h, area.x - margin, y);
      expect(caret(h)).toBe(rowStart);
      expect(cursorCell(h)).toEqual([area.x, y]);
    }
    rowStart = rowEnd;
  });
  const endOfSecond = start + [...(rows[0] ?? "")].length + [...(rows[1] ?? "")].length;
  click(h, area.x + area.width + margin, firstY + 1);
  vim(h, "iX<Esc>");
  const want = `${body.slice(0, endOfSecond - 1)}X${body.slice(endOfSecond - 1)}`;
  expect(text(h)).toBe(want);
  advance(h, 1000);
  expect(stored(h, "new note (1)")).toBe(want);
}

test("clicking beside a soft-wrapped row puts the cursor on that row", () => check(false));
test("the same in source mode", () => check(true));

test("up and down move by visual row through rendered lines and keep the column", () => {
  const body = `# Heading\n\n**bold start** ${paragraph()}\n\n- item with \`code\` and a tail\nlast`;
  const h = Harness.withNotes(102, 40, [["wrap", body]]);
  open(h, "wrap");
  const area = textArea(h);
  vim(h, "G03l");
  const cells = [cursorCell(h)];
  for (;;) {
    const before = caret(h);
    vim(h, "gk");
    if (caret(h) === before || caret(h) === 0) {
      break;
    }
    cells.push(cursorCell(h));
  }
  for (let i = 1; i < cells.length; i++) {
    const step = (cells[i - 1]?.[1] ?? 0) - (cells[i]?.[1] ?? 0);
    expect(step === 1 || step === 2).toBe(true);
  }
  expect(cells.filter(([x]) => x === area.x + 3).length).toBeGreaterThanOrEqual(cells.length - 4);
  expect(cells.length).toBeGreaterThanOrEqual(8);
});
