import type { Event, MouseKind } from "../../src/app/event";
import { parseKeys } from "../../src/core/vim/key";
import { newest } from "../../src/app/indexWorker";
import { charCode, code, isUpper, keyEvent, type KeyCode, type Modifiers, type NamedCode } from "../../src/app/keys";
import { isTop } from "../../src/app/shell/pages";
import { LIST } from "../../src/app/screens/ids";
import { noteAt } from "../../src/app/screens/list";
import { active, mode } from "../../src/app/vim/session";
import { handle as storeHandle } from "../../src/runtime/storeWorker";
import { Frame } from "../../src/view/frame";
import { screenStyles, screenText } from "../../src/view/screen";
import type { Harness } from "./harness";

export function event(h: Harness, e: Event): void {
  h.carryOut(h.app.update(e, h.now));
}

function asCode(k: string): KeyCode {
  return k.length === 1 || [...k].length === 1 ? charCode(k) : code(nameOf(k));
}

function nameOf(k: string): NamedCode {
  const names: NamedCode[] = ["enter", "tab", "backTab", "esc", "backspace", "delete", "insert", "left", "right", "up", "down", "home", "end", "pageUp", "pageDown", "null"];
  const found = names.find((n) => n === k);
  if (found === undefined) {
    throw new Error(`no key ${k}`);
  }
  return found;
}

export function chord(h: Harness, k: string, mods: Partial<Modifiers> = {}): void {
  event(h, { t: "key", key: keyEvent(asCode(k), mods) });
}

export function key(h: Harness, k: string): void {
  chord(h, k);
}

export function ctrl(h: Harness, c: string): void {
  chord(h, c, { ctrl: true });
}

export function alt(h: Harness, c: string): void {
  chord(h, c, { alt: true });
}

export function typeText(h: Harness, text: string): void {
  for (const c of text) {
    if (c === "\n") {
      key(h, "enter");
    } else if (isUpper(c)) {
      chord(h, c, { shift: true });
    } else {
      key(h, c);
    }
  }
}

export function paste(h: Harness, text: string): void {
  event(h, { t: "paste", text });
}

export function mouse(h: Harness, kind: MouseKind, column: number, row: number, shift = false): void {
  event(h, { t: "mouse", mouse: { kind, column, row, shift, alt: false, ctrl: false } });
}

export function click(h: Harness, column: number, row: number): void {
  mouse(h, { t: "down", button: "left" }, column, row);
  mouse(h, { t: "up", button: "left" }, column, row);
}

export function drag(h: Harness, from: [number, number], to: [number, number]): void {
  mouse(h, { t: "down", button: "left" }, from[0], from[1]);
  mouse(h, { t: "drag", button: "left" }, to[0], to[1]);
  mouse(h, { t: "up", button: "left" }, to[0], to[1]);
}

export function resize(h: Harness, width: number, height: number): void {
  h.frame = new Frame({ x: 0, y: 0, width, height });
  event(h, { t: "resize", width, height });
}

export function advance(h: Harness, ms: number): void {
  const end = h.now + ms;
  for (let d = h.app.nextDeadline(); d !== null && d <= end; d = h.app.nextDeadline()) {
    h.now = Math.max(d, h.now);
    event(h, { t: "tick" });
  }
  h.now = end;
}

export function draw(h: Harness): Frame {
  const [width, height] = h.app.size;
  h.frame = new Frame({ x: 0, y: 0, width, height });
  h.app.view(h.frame);
  return h.frame;
}

export function settle(h: Harness): void {
  if (h.app.needsDraw()) {
    draw(h);
    h.frames += 1;
  }
}

export function screen(h: Harness): string {
  return screenText(draw(h).buffer);
}

export function flat(h: Harness): string {
  return screen(h).split(/\s+/u).filter((w) => w !== "").join(" ");
}

export function snapshot(h: Harness): string {
  const f = draw(h);
  const text = screenText(f.buffer);
  const cursor = f.cursor === null ? "cursor: hidden" : `cursor: column ${f.cursor[0]}, row ${f.cursor[1]}`;
  return `${text}--\n${cursor}\n--\n${screenStyles(f.buffer, h.app.theme.base())}`;
}

export function holdIndex(h: Harness): void {
  h.indexHeld = h.indexHeld ?? [];
}

export function answerIndex(h: Harness): void {
  const held = h.indexHeld ?? [];
  h.indexHeld = null;
  for (const r of newest(held)) {
    event(h, { t: "index", event: h.index.handle(r) });
  }
}

export function holdSaves(h: Harness): void {
  h.savesHeld = h.savesHeld ?? [];
}

export function answerSaves(h: Harness): void {
  const held = h.savesHeld ?? [];
  h.savesHeld = null;
  for (const r of held) {
    for (const e of storeHandle(h.store, r)) {
      event(h, { t: "store", event: e });
    }
  }
}

export function runCommand(h: Harness, id: string): void {
  h.carryOut(h.app.runCommand(id));
}

export function backToList(h: Harness): void {
  for (let i = 0; i < 8 && !isTop(h.app, "list"); i++) {
    runCommand(h, "page.back");
  }
  h.app.shell.popup = null;
  h.app.setFocus(LIST);
}

export function titles(h: Harness): string[] {
  const out: string[] = [];
  for (let row = 0; row < h.app.listLen(); row++) {
    const n = noteAt(h.app, row);
    if (n !== null) {
      out.push(n.title);
    }
  }
  return out;
}

export function open(h: Harness, title: string): void {
  backToList(h);
  const row = titles(h).indexOf(title);
  if (row === -1) {
    throw new Error(`${title} is not in the list: ${titles(h).join(", ")}`);
  }
  key(h, "home");
  for (let i = 0; i < row; i++) {
    key(h, "down");
  }
  key(h, "enter");
}

export function newNote(h: Harness): void {
  backToList(h);
  chord(h, "A", { shift: true });
}

export function ex(h: Harness, line: string): void {
  if (active(h.app)) {
    for (let i = 0; i < 3 && mode(h.app).t !== "normal"; i++) {
      key(h, "esc");
    }
    key(h, ":");
  } else {
    runCommand(h, "row.command");
  }
  for (const c of line) {
    key(h, c);
  }
  key(h, "enter");
}

export function text(h: Harness): string {
  if (h.app.note === null) {
    throw new Error("a note is open");
  }
  return h.app.note.editor.text();
}

export function stored(h: Harness, title: string): string | null {
  return h.store.listNotes().find((n) => n.title === title)?.content ?? null;
}

export function reload(h: Harness): void {
  h.carryOut([{ t: "store", request: { t: "load" } }]);
}

export function setTimes(h: Harness, title: string, created: string | null, updated: string | null): void {
  if (created !== null) {
    h.store.db.run("UPDATE notes SET created_at = ?1 WHERE title = ?2", [created, title]);
  }
  if (updated !== null) {
    h.store.db.run("UPDATE notes SET updated_at = ?1 WHERE title = ?2", [updated, title]);
  }
  reload(h);
}

export function vim(h: Harness, notation: string): void {
  for (const k of parseKeys(notation)) {
    switch (k.t) {
      case "char":
        chord(h, k.c, isUpper(k.c) ? { shift: true } : {});
        break;
      case "ctrl":
        chord(h, k.c, { ctrl: true });
        break;
      case "shiftTab":
        chord(h, "backTab", { shift: true });
        break;
      case "wordLeft":
        chord(h, "left", { alt: true });
        break;
      case "wordRight":
        chord(h, "right", { alt: true });
        break;
      default:
        chord(h, k.t);
    }
  }
}

export function pages(h: Harness): string[] {
  return h.app.shell.stack.map((p) => (p.t === "editor" ? (h.app.note === null ? "untitled" : h.app.note.title) : p.t === "list" ? "list" : p.t));
}
