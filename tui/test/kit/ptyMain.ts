import { afterEach, expect } from "bun:test";
import { Store } from "../../src/store/repo";
import { closeAll, Session } from "./pty";
import { TempData } from "./tempData";

export const keys = {
  NEW: "A",
  OPT_SPACE_META: "\x1b ",
  OPT_SPACE_NBSP: "\u{a0}",
  BACK: "Q",
  CTRL_A: "\x01",
  ENTER: "\r",
  ESC: "\x1b",
  F1: "\x1bOP",
  F2: "\x1bOQ",
  F5: "\x1b[15~",
  F6: "\x1b[17~",
  F12: "\x1b[24~",
  CTRL_END: "\x1b[1;5F",
  click: (column: number, row: number): string => `\x1b[<0;${column + 1};${row + 1}M\x1b[<0;${column + 1};${row + 1}m`,
  paste: (text: string): string => `\x1b[200~${text}\x1b[201~`,
};

export async function ex(s: Session, line: string): Promise<void> {
  for (let i = 0; i < 2; i++) {
    s.send(keys.ESC);
    await Bun.sleep(60);
  }
  s.send(`:${line}\r`);
}

export function quit(s: Session): Promise<void> {
  return ex(s, "qa");
}

export async function back(s: Session): Promise<void> {
  s.send(keys.ESC);
  await Bun.sleep(60);
  s.send(keys.BACK);
}

export function start(data: TempData, cols: number, rows: number, env: Record<string, string> = {}): Session {
  return Session.spawn(data.path, cols, rows, env);
}

export async function startAndWrite(data: TempData, text: string, env: Record<string, string> = {}): Promise<Session> {
  const s = start(data, 100, 30, env);
  await s.waitForText("no notes yet");
  s.send(keys.NEW);
  await s.waitForText("new note (1)");
  s.send(text);
  await s.waitForText(text);
  return s;
}

export async function relaunchAndRead(data: TempData, want: string): Promise<string> {
  const s = start(data, 100, 30);
  await s.waitForText("new note (1)");
  s.send(keys.ENTER);
  const screen = await s.waitForText(want);
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  return screen;
}

export function tempDirs(): () => TempData {
  const made: TempData[] = [];
  afterEach(() => {
    closeAll();
    for (const t of made.splice(0)) {
      t.remove();
    }
  });
  return () => {
    const t = new TempData();
    made.push(t);
    return t;
  };
}

export function seedNotes(data: TempData, notes: [string, string][]): void {
  const opened = Store.open(data.dbPath());
  if (!opened.ok) {
    throw new Error("the store opens");
  }
  for (const [title, content] of notes) {
    const made = opened.data.createNote({ title, content });
    if (!made.ok) {
      throw new Error("a note");
    }
  }
  opened.data.close();
}

export function cellOfScreen(screen: string, needle: string): [number, number] {
  const lines = screen.split("\n");
  for (let y = 0; y < lines.length; y++) {
    const line = lines[y] ?? "";
    const at = line.indexOf(needle);
    if (at !== -1) {
      return [[...line.slice(0, at)].length, y];
    }
  }
  throw new Error(`${needle} is not on screen:\n${screen}`);
}

export function notesIn(data: TempData): { id: string; title: string; content: string }[] {
  const opened = Store.open(data.dbPath());
  if (!opened.ok) {
    throw new Error("the database opens");
  }
  const notes = opened.data.listNotes();
  opened.data.close();
  return notes;
}

export type Answers = { sizing: boolean; kitty: boolean; cell: [number, number]; size: [number, number]; version?: string };

export function answering(a: Answers): (chunk: string) => string {
  const query = /\x1b\[>0q|\x1b\[6n|\x1b\[c|\x1b_Gi=31337[^\x1b]*\x1b\\|\x1b\[14t/gu;
  return (chunk) => {
    let out = "";
    for (const m of chunk.matchAll(query)) {
      const q = m[0];
      const before = chunk.slice(Math.max(0, m.index - 24), m.index);
      if (q === "\x1b[>0q") {
        out += a.version === undefined ? "" : `\x1bP>|${a.version}\x1b\\`;
      } else if (q === "\x1b[6n") {
        const width = before.includes("]66;w=1; \x1b\\") || before.includes("]66;w=1; \x07");
        const scaled = before.includes("]66;s=2; \x1b\\") || before.includes("]66;s=2; \x07");
        out += width ? `\x1b[2;${a.sizing ? 2 : 1}R` : scaled ? `\x1b[2;${a.sizing ? 3 : 1}R` : "\x1b[1;1R";
      } else if (q === "\x1b[c") {
        out += "\x1b[?62;c";
      } else if (q === "\x1b[14t") {
        out += `\x1b[4;${a.size[1] * a.cell[1]};${a.size[0] * a.cell[0]}t`;
      } else if (a.kitty) {
        out += "\x1b_Gi=31337;OK\x1b\\";
      }
    }
    return out;
  };
}
