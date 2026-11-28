import { expect, test } from "bun:test";
import { encodePng } from "../../src/core/image/png";
import { raster } from "../../src/core/image/raster";
import { NOTE } from "../../src/app/screens/ids";
import { SCROLLOFF } from "../../src/app/vim/state";
import { advance, chord, click, drag, ex, key, mouse, open, screen, text, typeText, vim } from "../kit/drive";
import { coloured } from "../kit/files";
import { answerFiles, Harness } from "../kit/harness";
import { cursorLine, modeName, selected, textArea } from "../kit/look";

const saves = (h: Harness): string[] => h.sent.flatMap((r) => (r.t === "save" ? [r.content] : []));
const origin = (h: Harness): [number, number] => {
  const a = textArea(h);
  return [a.x, a.y];
};
const visible = (h: Harness): [number, number] => {
  const open = h.app.note;
  if (open === null) {
    throw new Error("a note is open");
  }
  return open.editor.visibleLines();
};

test("a click places the cursor and takes the focus", () => {
  const h = Harness.withNotes(120, 40, [["a", "hello world\nsecond line"]]);
  open(h, "a");
  ex(h, "rename");
  expect(h.app.focus).not.toBe(NOTE);
  const [x, y] = origin(h);
  click(h, x + 6, y);
  expect(h.app.focus).toBe(NOTE);
  expect(modeName(h)).toBe("NORMAL");
  vim(h, "ibig <Esc>");
  expect(text(h)).toBe("hello big world\nsecond line");
  click(h, x + 60, y + 1);
  vim(h, "a!<Esc>");
  expect(text(h)).toBe("hello big world\nsecond line!");
  vim(h, "A");
  click(h, x, y);
  expect(modeName(h)).toBe("INSERT");
  typeText(h, ">");
  expect(text(h)).toBe(">hello big world\nsecond line!");
});

test("a drag selects and a drag that leaves the pane still belongs to it", () => {
  const h = Harness.withNotes(120, 40, [["a", "hello world\nsecond line"]]);
  open(h, "a");
  const [x, y] = origin(h);
  drag(h, [x + 6, y], [x + 11, y]);
  expect(modeName(h)).toBe("VISUAL");
  expect(selected(h)).toBe("world");
  vim(h, "d");
  expect(text(h)).toBe("hello \nsecond line");
  vim(h, "u");
  drag(h, [x + 5, y], [2, y]);
  expect(selected(h)).toBe("hello ");
  expect(h.app.focus).toBe(NOTE);
});

test("a double click takes the word and a triple click the line", () => {
  const h = Harness.withNotes(120, 40, [["a", "hello world\nsecond line"]]);
  open(h, "a");
  const [x, y] = origin(h);
  click(h, x + 8, y);
  h.now += 100;
  click(h, x + 8, y);
  expect(selected(h)).toBe("world");
  expect(modeName(h)).toBe("VISUAL");
  h.now += 100;
  click(h, x + 8, y);
  expect(selected(h)?.trimEnd()).toBe("hello world");
  expect(modeName(h)).toBe("V-LINE");
  h.now += 5000;
  click(h, x + 8, y);
  expect(selected(h)).toBeNull();
});

test("the wheel scrolls a long note", () => {
  const body = Array.from({ length: 200 }, (_, i) => `line ${i + 1}\n`).join("");
  const h = Harness.withNotes(80, 24, [["long", body]]);
  open(h, "long");
  expect(screen(h)).toContain("line 1\n");
  const [x, y] = origin(h);
  for (let i = 0; i < 5; i++) {
    mouse(h, { t: "scrollDown" }, x + 2, y + 2);
  }
  const s = screen(h);
  expect(!s.includes("line 1\n") && s.includes("line 20")).toBe(true);
  for (let i = 0; i < 50; i++) {
    mouse(h, { t: "scrollUp" }, x + 2, y + 2);
  }
  expect(screen(h)).toContain("line 1\n");
  vim(h, "G");
  for (let i = 0; i < 3; i++) {
    mouse(h, { t: "scrollUp" }, x + 2, y + 2);
  }
  const [top, bottom] = visible(h);
  const line = cursorLine(h);
  expect(line >= top && line <= bottom).toBe(true);
  expect(line).toBe(bottom - SCROLLOFF);
  advance(h, 5000);
  expect(saves(h)).toEqual([]);
});

test("the wheel past a picture is three ctrl e", async () => {
  const png = encodePng(raster(160, 80, [250, 120, 20, 255]), 9);
  const src = `data:image/png;base64,${Buffer.from(png).toString("base64")}`;
  const body = [
    ...Array.from({ length: 12 }, (_, i) => `above ${i + 1}\n`),
    `![photo](${src})\n`,
    ...Array.from({ length: 60 }, (_, i) => `below ${i + 1}\n`),
  ].join("");
  const byWheel = Harness.withNotes(80, 24, [["pics", body]]);
  const byKeys = Harness.withNotes(80, 24, [["pics", body]]);
  open(byWheel, "pics");
  open(byKeys, "pics");
  const [x, y] = origin(byWheel);
  let seenPicture = false;
  for (let step = 0; step < 24; step++) {
    const down = step < 12;
    const before = visible(byWheel);
    mouse(byWheel, { t: down ? "scrollDown" : "scrollUp" }, x + 2, y + 2);
    vim(byKeys, down ? "3<C-e>" : "3<C-y>");
    await answerFiles(byKeys);
    await answerFiles(byWheel);
    expect(visible(byWheel)).toEqual(visible(byKeys));
    expect(cursorLine(byWheel)).toBe(cursorLine(byKeys));
    expect(screen(byWheel)).toBe(screen(byKeys));
    expect(visible(byWheel)).not.toEqual(before);
    seenPicture = seenPicture || (await coloured(byWheel, [250, 120, 20])).length > 0;
  }
  expect(seenPicture).toBe(true);
  expect(screen(byWheel)).toContain("above 1\n");
});

test("the mouse keeps insert mode: click, double and triple click, drag, shift click and wheel", () => {
  const h = Harness.withNotes(120, 40, [["a", "hello world\nsecond line\nthird"]]);
  open(h, "a");
  const [x, y] = origin(h);
  vim(h, "A");
  expect(modeName(h)).toBe("INSERT");
  click(h, x + 2, y + 1);
  expect(modeName(h)).toBe("INSERT");
  typeText(h, "+");
  expect(text(h)).toBe("hello world\nse+cond line\nthird");
  advance(h, 1000);
  click(h, x + 60, y);
  expect(modeName(h)).toBe("INSERT");
  typeText(h, "!");
  expect(text(h)).toBe("hello world!\nse+cond line\nthird");
  advance(h, 1000);
  click(h, x + 8, y);
  h.now += 100;
  click(h, x + 8, y);
  expect(modeName(h)).toBe("INSERT");
  expect(selected(h)).toBe("world");
  typeText(h, "there");
  expect(text(h)).toBe("hello there!\nse+cond line\nthird");
  advance(h, 1000);
  click(h, x + 1, y + 2);
  h.now += 100;
  click(h, x + 1, y + 2);
  h.now += 100;
  click(h, x + 1, y + 2);
  expect(modeName(h)).toBe("INSERT");
  expect(selected(h)).toBe("third");
  advance(h, 1000);
  drag(h, [x, y], [x + 5, y]);
  expect(modeName(h)).toBe("INSERT");
  expect(selected(h)).toBe("hello");
  typeText(h, "hi");
  expect(text(h)).toBe("hi there!\nse+cond line\nthird");
  advance(h, 1000);
  click(h, x, y + 1);
  mouse(h, { t: "down", button: "left" }, x + 6, y + 1, true);
  mouse(h, { t: "up", button: "left" }, x + 6, y + 1, true);
  expect(modeName(h)).toBe("INSERT");
  expect(selected(h)).toBe("se+con");
  mouse(h, { t: "scrollDown" }, x + 2, y + 2);
  mouse(h, { t: "scrollUp" }, x + 2, y + 2);
  expect(modeName(h)).toBe("INSERT");
  typeText(h, "x");
  expect(modeName(h)).toBe("INSERT");
  key(h, "esc");
  expect(modeName(h)).toBe("NORMAL");
});

test("a drag in insert mode copies and cuts with cmd-c and cmd-x and stays in insert", () => {
  const h = Harness.withNotes(120, 40, [["a", "hello world"]]);
  open(h, "a");
  const [x, y] = origin(h);
  vim(h, "i");
  drag(h, [x + 6, y], [x + 11, y]);
  expect(modeName(h)).toBe("INSERT");
  chord(h, "c", { super: true });
  expect(h.copied).toEqual(["world"]);
  expect(modeName(h)).toBe("INSERT");
  chord(h, "x", { super: true });
  expect(h.copied).toEqual(["world", "world"]);
  expect(text(h)).toBe("hello ");
  expect(modeName(h)).toBe("INSERT");
  typeText(h, "there");
  expect(text(h)).toBe("hello there");
});

test("a drag from normal mode still starts visual mode and a click ends it", () => {
  const h = Harness.withNotes(120, 40, [["a", "hello world"]]);
  open(h, "a");
  const [x, y] = origin(h);
  drag(h, [x, y], [x + 5, y]);
  expect(modeName(h)).toBe("VISUAL");
  expect(selected(h)).toBe("hello");
  advance(h, 1000);
  click(h, x + 8, y);
  expect(modeName(h)).toBe("NORMAL");
  expect(selected(h)).toBeNull();
});
