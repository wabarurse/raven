import type { Buffer, Edit } from "./buffer";
import { Doc, comparePos, isBlank, isWordChar, pos, samePos, type Pos } from "./doc";
import type { ExCommand } from "./ex";
import { ch, isChar, keyEq, normalize, fromRegisterChar, toRegisterChar, type Key } from "./key";
import { bckWord, bckendWord, endWord, findChar, findUnmatched, findpar, findsent, fwdWord, matchPair, type MotionKind } from "./motion";
import {
  isJump,
  parseNormal,
  parseVisual,
  type Action,
  type AppKey,
  type Cmd,
  type Motion,
  type Scroll,
  type TextObject,
  type VisualMode,
} from "./parse";
import { MemoryClipboard, Registers, register, CHARWISE, type Clipboard, type Register } from "./registers";
import { compile, find, type Pattern } from "./search";
import { currentBlock, currentPar, currentQuote, currentSent, currentWord, mdCode, mdEmphasis, mdLink, tagBlock, type Selected, type VisualIn } from "./textobj";
import { cursorAfter } from "./undo";
import {
  beginInsert,
  beginInsertAt,
  beginReplace,
  cmdlineKey,
  insertKey,
  openCmdline,
  restartInsertHere,
  runEx,
} from "./insert";
import {
  joinCmd,
  operator,
  put,
  replaceChars,
  shorthand,
  tilde,
  increment,
  visualIncrement,
  visualInsert,
  visualOperator,
  visualPut,
  visualReplace,
  visualShorthand,
} from "./ops";

export const MAXCOL = Number.MAX_SAFE_INTEGER;

export type Options = {
  shiftwidth: number;
  tabstop: number;
  expandtab: boolean;
  autoindent: boolean;
  ignorecase: boolean;
  smartcase: boolean;
  wrapscan: boolean;
  startofline: boolean;
  joinspaces: boolean;
  scrolloff: number;
};

export function defaultOptions(): Options {
  return {
    shiftwidth: 4,
    tabstop: 8,
    expandtab: true,
    autoindent: true,
    ignorecase: true,
    smartcase: true,
    wrapscan: true,
    startofline: true,
    joinspaces: false,
    scrolloff: 0,
  };
}

export type ModeView =
  | { t: "normal" }
  | { t: "operatorPending" }
  | { t: "insert" }
  | { t: "replace" }
  | { t: "visual" }
  | { t: "visualLine" }
  | { t: "visualBlock" }
  | { t: "cmdLine"; kind: string };

export type Effect =
  | { t: "bell" }
  | { t: "message"; text: string }
  | { t: "ex"; cmd: ExCommand }
  | { t: "app"; key: AppKey }
  | { t: "highlight"; on: boolean };

export type State = { t: "normal" } | { t: "insert" } | { t: "replace" } | { t: "visual"; mode: VisualMode } | { t: "cmdLine" };

export type DotVisual = { mode: VisualMode; lines: number; cols: number; toEnd: boolean };

export type Dot = { reg: string | null; count: number | null; keys: Key[]; visual: DotVisual | null };

export type LastVisual = { anchor: Pos; cursor: Pos; mode: VisualMode; curswant: number };

export type CmdLine = {
  kind: string;
  text: string;
  prefix: Cmd | null;
  ctrlR: boolean;
  historyAt: number | null;
  at: number;
};

export type BlockInsert = { from: number; to: number; col: number; append: boolean; left: number };

export type InsertState = {
  start: Pos;
  repeat: number;
  openLine: boolean;
  keys: Key[];
  aiLine: number | null;
  replaced: Array<string | null>;
  block: BlockInsert | null;
  ctrlR: boolean;
  oneShot: boolean;
};

export type NoteState = {
  marks: Map<string, Pos>;
  jumps: Pos[];
  jumpIdx: number;
  lastVisual: LastVisual | null;
};

export function emptyNoteState(): NoteState {
  return { marks: new Map(), jumps: [], jumpIdx: 0, lastVisual: null };
}

export type Curswant = { t: "col" } | { t: "keep" } | { t: "end" } | { t: "set"; col: number };

export type MotionResult = { pos: Pos; kind: MotionKind; curswant: Curswant; noAdjust: boolean };

function cp(p: Pos): Pos {
  return { line: p.line, col: p.col };
}

function isInsertLike(s: State): boolean {
  return s.t === "insert" || s.t === "replace";
}

export class Vim {
  options: Options = defaultOptions();
  cursor: Pos = pos(0, 0);
  curswant = 0;
  state: State = { t: "normal" };
  pending: Key[] = [];
  regs: Registers;
  marks = new Map<string, Pos>();
  jumps: Pos[] = [];
  jumpIdx = 0;
  searchForward = true;
  lastFind: [string, boolean, boolean] | null = null;
  dot: Dot | null = null;
  dotBuilding: Dot | null = null;
  recording: [string, Key[]] | null = null;
  lastMacro: string | null = null;
  anchor: Pos = pos(0, 0);
  lastVisual: LastVisual | null = null;
  insert: InsertState | null = null;
  cmdline: CmdLine | null = null;
  history = new Map<string, string[]>();
  stepOpen = false;
  effects: Effect[] = [];
  top = 0;
  height = 24;
  lastSub: [string, string, boolean] | null = null;
  replaying = 0;
  failed = false;
  redoVisual: DotVisual | null = null;
  inDot = false;
  bellAfter = false;
  patternCache: [string, Pattern] | null = null;

  constructor(clipboard: Clipboard = new MemoryClipboard()) {
    this.regs = new Registers(clipboard);
  }

  cursorOffset(buf: Buffer): number {
    return new Doc(buf.rope()).offset(this.cursor);
  }

  getCursor(): Pos {
    return cp(this.cursor);
  }

  setCursorOffset(buf: Buffer, offset: number): void {
    const doc = new Doc(buf.rope());
    this.cursor = doc.pos(offset);
    this.clampCursor(doc);
    this.curswant = this.cursor.col;
  }

  mode(): ModeView {
    const s = this.state;
    if (s.t === "normal") {
      return this.pending.length > 0 && this.operatorPending() ? { t: "operatorPending" } : { t: "normal" };
    }
    if (s.t === "insert") {
      return { t: "insert" };
    }
    if (s.t === "replace") {
      return { t: "replace" };
    }
    if (s.t === "visual") {
      return s.mode === "char" ? { t: "visual" } : s.mode === "line" ? { t: "visualLine" } : { t: "visualBlock" };
    }
    return { t: "cmdLine", kind: this.cmdline === null ? ":" : this.cmdline.kind };
  }

  private operatorPending(): boolean {
    let i = 0;
    for (;;) {
      const k = this.pending[i];
      if (k === undefined || k.t !== "char" || !(/^[0-9]$/.test(k.c) || k.c === '"')) {
        break;
      }
      i += k.c === '"' ? 2 : 1;
    }
    const a = this.pending[i];
    const b = this.pending[i + 1];
    if (a !== undefined && a.t === "char" && "dcy><".includes(a.c)) {
      return true;
    }
    return a !== undefined && isChar(a, "g") && b !== undefined && b.t === "char" && "uU~".includes(b.c);
  }

  inNormal(): boolean {
    return this.state.t === "normal";
  }

  pendingKeys(): Key[] {
    return this.pending;
  }

  clearPending(): void {
    this.pending = [];
  }

  getCmdline(): [string, string] | null {
    return this.cmdline === null ? null : [this.cmdline.kind, this.cmdline.text];
  }

  cmdlineCursor(): number | null {
    return this.cmdline === null ? null : Math.min(this.cmdline.at, Array.from(this.cmdline.text).length);
  }

  visual(): [Pos, Pos, ModeView] | null {
    return this.state.t === "visual" ? [cp(this.anchor), cp(this.cursor), this.mode()] : null;
  }

  getRecording(): string | null {
    return this.recording === null ? null : this.recording[0];
  }

  register(name: string): Register | null {
    return this.regs.peek(name);
  }

  setRegister(name: string, reg: Register): void {
    this.regs.set(name, reg);
  }

  setViewport(top: number, height: number): void {
    this.top = top;
    this.height = Math.max(1, height);
  }

  getTop(): number {
    return this.top;
  }

  mark(name: string): Pos | null {
    const p = this.marks.get(name);
    return p === undefined ? null : cp(p);
  }

  hostGroup(): "new" | "join" {
    if (isInsertLike(this.state)) {
      const group = this.stepOpen ? "join" : "new";
      this.stepOpen = true;
      return group;
    }
    this.stepOpen = false;
    return "new";
  }

  hostTyped(keys: Key[]): void {
    if (!isInsertLike(this.state)) {
      return;
    }
    for (const key of keys) {
      if (this.recording !== null) {
        this.recording[1].push(key);
      }
      this.dotPush(key);
      if (this.insert !== null) {
        this.insert.keys.push(key);
        if (key.t === "char" && !isBlank(key.c)) {
          this.insert.aiLine = null;
        }
      }
    }
  }

  syncCursor(buf: Buffer, offset: number): void {
    const doc = new Doc(buf.rope());
    this.cursor = doc.pos(offset);
    if (!isInsertLike(this.state)) {
      this.clampCursor(doc);
    }
    this.curswant = this.cursor.col;
    if (this.insert !== null && isInsertLike(this.state) && this.insert.start.line !== this.cursor.line) {
      this.insert.start = cp(this.cursor);
    }
  }

  cursorMoved(buf: Buffer, offset: number): void {
    this.syncCursor(buf, offset);
    this.stepOpen = false;
    if (isInsertLike(this.state)) {
      restartInsertHere(this);
    }
  }

  scrollLines(buf: Buffer, down: boolean, count: number): void {
    this.scroll(buf, down ? { t: "lineDown" } : { t: "lineUp" }, Math.max(1, count));
  }

  keepCursorIn(buf: Buffer, top: number, bottom: number): void {
    const doc = new Doc(buf.rope());
    const line = Math.min(Math.min(Math.max(this.cursor.line, top), Math.max(bottom, top)), doc.lastLine());
    if (line !== this.cursor.line) {
      const insert = isInsertLike(this.state);
      this.cursor = pos(line, coladvance(doc, line, this.curswant, insert));
    }
  }

  setVisual(buf: Buffer, anchor: number, cursor: number, mode: ModeView): void {
    if (isInsertLike(this.state)) {
      this.feed(buf, { t: "esc" });
    }
    if (this.state.t === "cmdLine") {
      this.feed(buf, { t: "esc" });
    }
    this.pending = [];
    const doc = new Doc(buf.rope());
    const visual: VisualMode = mode.t === "visualLine" ? "line" : mode.t === "visualBlock" ? "block" : "char";
    this.anchor = doc.pos(anchor);
    this.cursor = doc.pos(cursor);
    this.clampCursor(doc);
    const len = doc.len(this.anchor.line);
    this.anchor.col = Math.min(this.anchor.col, Math.max(0, len - 1));
    this.curswant = this.cursor.col;
    this.state = { t: "visual", mode: visual };
  }

  setCmdlineText(text: string): void {
    if (this.cmdline !== null) {
      this.cmdline.text = text;
      this.cmdline.at = Array.from(text).length;
    }
  }

  takeNoteState(buf: Buffer): NoteState {
    if (!this.inNormal()) {
      this.feed(buf, { t: "esc" });
      if (!this.inNormal()) {
        this.feed(buf, { t: "esc" });
      }
    }
    this.pending = [];
    this.insert = null;
    this.stepOpen = false;
    const out: NoteState = { marks: this.marks, jumps: this.jumps, jumpIdx: this.jumpIdx, lastVisual: this.lastVisual };
    this.marks = new Map();
    this.jumps = [];
    this.jumpIdx = 0;
    this.lastVisual = null;
    return out;
  }

  setNoteState(buf: Buffer, state: NoteState, offset: number): void {
    this.marks = state.marks;
    this.jumps = state.jumps;
    this.jumpIdx = Math.min(state.jumpIdx, this.jumps.length);
    this.lastVisual = state.lastVisual;
    this.state = { t: "normal" };
    this.pending = [];
    this.insert = null;
    this.cmdline = null;
    this.stepOpen = false;
    const doc = new Doc(buf.rope());
    const last = doc.lastLine();
    for (const p of this.marks.values()) {
      p.line = Math.min(p.line, last);
    }
    for (const p of this.jumps) {
      p.line = Math.min(p.line, last);
    }
    this.syncCursor(buf, offset);
  }

  startInsert(buf: Buffer, offset: number): void {
    if (this.state.t !== "normal") {
      this.feed(buf, { t: "esc" });
    }
    const doc = new Doc(buf.rope());
    const at = doc.pos(offset);
    this.stepOpen = false;
    this.dotBuilding = { reg: null, count: null, keys: [ch("i")], visual: null };
    beginInsertAt(this, at, 1, false);
  }

  feed(buf: Buffer, keyIn: Key): Effect[] {
    const key = normalize(keyIn);
    if (this.recording !== null) {
      this.recording[1].push(key);
    }
    this.dispatch(buf, key);
    const out = this.effects;
    this.effects = [];
    return out;
  }

  feedKeys(buf: Buffer, keys: Key[]): Effect[] {
    const out: Effect[] = [];
    for (const k of keys) {
      out.push(...this.feed(buf, k));
    }
    return out;
  }

  dispatch(buf: Buffer, key: Key): void {
    const s = this.state;
    if (s.t === "insert" || s.t === "replace") {
      insertKey(this, buf, key);
      return;
    }
    if (s.t === "cmdLine") {
      cmdlineKey(this, buf, key);
      return;
    }
    if (this.pending.length === 0 && this.replaying === 0) {
      this.stepOpen = false;
    }
    if (this.pending.length === 0) {
      this.failed = false;
      if (isChar(key, "q") && this.recording !== null) {
        this.record(null);
        return;
      }
    }
    this.pending.push(key);
    const parsed = s.t === "visual" ? parseVisual(this.pending) : parseNormal(this.pending);
    if (parsed.t === "more") {
      return;
    }
    if (parsed.t === "invalid") {
      const wasEsc = key.t === "esc";
      this.pending = [];
      if (!wasEsc) {
        this.fail();
      }
      return;
    }
    if (parsed.t === "done") {
      this.pending = [];
      this.run(buf, parsed.cmd);
      this.afterCommand(buf);
      return;
    }
    this.pending = [];
    openCmdline(this, parsed.kind, parsed.prefix, false);
  }

  replay(buf: Buffer, keys: Key[], abort: boolean): boolean {
    this.replaying += 1;
    let ok = true;
    for (const k of keys) {
      this.failed = false;
      this.dispatch(buf, k);
      if (this.failed && abort) {
        ok = false;
        break;
      }
    }
    if (this.pending.length > 0) {
      this.pending = [];
    }
    this.replaying -= 1;
    return ok;
  }

  fail(): void {
    this.failed = true;
    this.effects.push({ t: "bell" });
  }

  message(text: string): void {
    this.effects.push({ t: "message", text });
  }

  private afterCommand(buf: Buffer): void {
    if (this.state.t === "normal" && this.insert !== null && this.insert.oneShot) {
      this.insert.oneShot = false;
      this.state = { t: "insert" };
      return;
    }
    const doc = new Doc(buf.rope());
    if (this.state.t === "normal") {
      this.clampCursor(doc);
    }
  }

  clampCursor(doc: Doc): void {
    const line = Math.min(this.cursor.line, doc.lastLine());
    this.cursor = pos(line, Math.min(this.cursor.col, doc.maxCol(line)));
  }

  apply(buf: Buffer, edits: Edit[]): void {
    if (edits.length === 0) {
      return;
    }
    const doc = new Doc(buf.rope());
    const cursor = Math.min(doc.offset(this.cursor), buf.rope().lenChars());
    const shifts: Array<[number, number, number]> = [];
    const rope = buf.rope().clone();
    for (const e of edits) {
      const d = new Doc(rope);
      const at = d.pos(e.at);
      const end = Math.min(e.at + e.remove, rope.lenChars());
      const removed = rope.slice(e.at, end);
      const gone = countNewlines(removed);
      const added = countNewlines(e.insert);
      const whole = at.col === 0 && removed.endsWith("\n") && (e.insert === "" || e.insert.endsWith("\n"));
      shifts.push([at.line - (whole ? 1 : 0), gone, added]);
      rope.splice(e.at, end - e.at, e.insert);
    }
    const group = this.stepOpen ? "join" : "new";
    buf.apply({ edits, group, cursor });
    this.stepOpen = true;
    for (const [line, gone, added] of shifts) {
      this.adjustMarks(line, gone, added);
    }
    const last = new Doc(buf.rope()).lastLine();
    for (const p of this.marks.values()) {
      p.line = Math.min(p.line, last);
    }
  }

  applyEmpty(buf: Buffer): void {
    const doc = new Doc(buf.rope());
    const cursor = doc.offset(this.cursor);
    const group = this.stepOpen ? "join" : "new";
    buf.apply({ edits: [{ at: cursor, remove: 0, insert: "" }], group, cursor });
    this.stepOpen = true;
  }

  private adjustMarks(line: number, gone: number, added: number): void {
    if (gone === added) {
      return;
    }
    const moved = (l: number): number | null => {
      if (l > line + gone) {
        return l + added - gone;
      }
      if (l > line && gone > added && l > line + added) {
        return null;
      }
      return l;
    };
    const drop: string[] = [];
    for (const [name, p] of this.marks) {
      const m = moved(p.line);
      if (m !== null) {
        p.line = m;
      } else if (/^[a-z]$/.test(name)) {
        drop.push(name);
      } else {
        p.line = Math.max(0, line);
      }
    }
    for (const name of drop) {
      this.marks.delete(name);
    }
    for (const p of this.jumps) {
      p.line = moved(p.line) ?? Math.max(0, line);
    }
  }

  setPcmark(): void {
    const here = cp(this.cursor);
    this.marks.set("'", here);
    this.jumps = this.jumps.filter((p) => p.line !== here.line);
    this.jumps.push(cp(here));
    if (this.jumps.length > 100) {
      this.jumps.shift();
    }
    this.jumpIdx = this.jumps.length;
  }

  private jump(doc: Doc, count: number): boolean {
    if (this.jumps.length === 0) {
      return false;
    }
    if (this.jumpIdx === this.jumps.length && count < 0) {
      this.setPcmark();
      this.jumpIdx = this.jumps.length - 1;
    }
    const target = this.jumpIdx + count;
    if (target < 0 || target >= this.jumps.length) {
      return false;
    }
    let p = this.jumps[target] ?? pos(0, 0);
    if (p.line === this.cursor.line) {
      const next = target + Math.sign(count);
      if (next >= 0 && next < this.jumps.length) {
        this.jumpIdx = next;
        p = this.jumps[this.jumpIdx] ?? p;
      } else {
        this.jumpIdx = target;
      }
    } else {
      this.jumpIdx = target;
    }
    this.marks.set("'", cp(this.cursor));
    this.cursor = pos(Math.min(p.line, doc.lastLine()), p.col);
    this.clampCursor(doc);
    this.curswant = this.cursor.col;
    return true;
  }

  getMark(doc: Doc, name: string): Pos | null {
    let p: Pos | null | undefined;
    if (name === "`") {
      p = this.marks.get("'");
    } else if (name === "<" || name === ">") {
      const v = this.lastVisual;
      if (v === null) {
        return null;
      }
      let [a, b] = comparePos(v.anchor, v.cursor) <= 0 ? [v.anchor, v.cursor] : [v.cursor, v.anchor];
      if (v.mode === "line") {
        a = pos(a.line, 0);
        b = pos(b.line, Math.max(1, doc.len(b.line)) - 1);
      }
      p = name === "<" ? a : b;
    } else if (/^[A-Z]$/.test(name)) {
      p = this.marks.get(name.toLowerCase()) ?? this.marks.get(name);
    } else {
      p = this.marks.get(name);
    }
    if (p === undefined || p === null) {
      return null;
    }
    return pos(Math.min(p.line, doc.lastLine()), p.col);
  }

  private run(buf: Buffer, cmd: Cmd): void {
    const visual = this.state.t === "visual";
    const a: Action = cmd.action;
    switch (a.t) {
      case "move": {
        if (visual) {
          this.visualMotion(buf, a.m, cmd.count);
        } else {
          const doc = new Doc(buf.rope());
          const r = this.evalMotion(doc, a.m, cmd.count, false);
          if (r !== null) {
            this.moveTo(doc, r, a.m);
          } else {
            this.fail();
          }
          if (this.bellAfter) {
            this.bellAfter = false;
            this.fail();
          }
        }
        return;
      }
      case "operate": {
        if (visual) {
          if (a.target.t === "object") {
            this.visualObject(buf, a.target.object, a.target.include, cmd.count ?? 1);
          } else {
            this.startDot(cmd);
            visualOperator(this, buf, a.op, cmd.reg, cmd.count);
          }
        } else {
          this.startDot(cmd);
          operator(this, buf, a.op, a.force, a.target, cmd.reg, cmd.count);
        }
        return;
      }
      case "visual":
        this.visualKey(buf, a.mode, cmd.count);
        return;
      case "swapEnds": {
        if (a.block && this.state.t === "visual" && this.state.mode === "block") {
          const an = this.anchor;
          const c = this.cursor;
          this.anchor = pos(an.line, c.col);
          this.cursor = pos(c.line, an.col);
        } else {
          const t = this.anchor;
          this.anchor = this.cursor;
          this.cursor = t;
        }
        this.curswant = this.cursor.col;
        return;
      }
      case "reselect":
        this.reselect(buf);
        return;
      case "cancel":
        if (visual) {
          this.leaveVisual(buf);
        }
        return;
      case "undo":
        if (visual) {
          this.leaveVisual(buf);
        }
        this.undo(buf, cmd.count ?? 1, true);
        return;
      case "redo":
        this.undo(buf, cmd.count ?? 1, false);
        return;
      case "dot":
        this.repeatDot(buf, cmd.count);
        return;
      case "record":
        this.record(a.reg);
        return;
      case "play":
        this.play(buf, a.reg, cmd.count ?? 1);
        return;
      case "setMark": {
        const p = cp(this.cursor);
        if (a.name === "'" || a.name === "`") {
          this.setPcmark();
        } else if (a.name !== "<" && a.name !== ">") {
          this.marks.set(a.name.toLowerCase(), p);
        }
        return;
      }
      case "jumpOlder":
      case "jumpNewer": {
        const doc = new Doc(buf.rope());
        const n = cmd.count ?? 1;
        if (!this.jump(doc, a.t === "jumpOlder" ? -n : n)) {
          this.fail();
        }
        return;
      }
      case "scroll":
        this.scroll(buf, a.s, cmd.count);
        return;
      case "cmdLine": {
        if (visual) {
          this.leaveVisual(buf);
          openCmdline(this, a.c, null, true);
        } else {
          let c: string | null = null;
          if (cmd.count !== null) {
            c = cmd.count > 1 ? `.,.+${String(cmd.count - 1)}` : ".";
          }
          openCmdline(this, a.c, null, false);
          if (c !== null && this.cmdline !== null) {
            this.cmdline.at = Array.from(c).length;
            this.cmdline.text = c;
          }
        }
        return;
      }
      case "app": {
        if (visual && a.key.t !== "refine") {
          this.leaveVisual(buf);
        }
        this.effects.push({ t: "app", key: a.key });
        return;
      }
      case "repeatSubstitute": {
        this.startDot(cmd);
        const first = cmd.keys[0];
        const whole = first !== undefined && isChar(first, "g");
        runEx(this, buf, whole ? "%s//~/&" : "s");
        this.finishDot();
        return;
      }
      case "insert":
        if (visual) {
          visualInsert(this, buf, a.cmd);
        } else {
          this.startDot(cmd);
          beginInsert(this, buf, a.cmd, cmd.count ?? 1);
        }
        return;
      case "replaceMode":
        this.startDot(cmd);
        beginReplace(this, cmd.count ?? 1);
        return;
      case "deleteChar":
      case "deleteCharBack":
      case "deleteToEnd":
      case "changeToEnd":
      case "yankLine":
      case "substChar":
      case "substLine":
        if (visual) {
          this.startDot(cmd);
          visualShorthand(this, buf, a, cmd.reg, cmd.count);
        } else {
          if (a.t !== "yankLine") {
            this.startDot(cmd);
          }
          shorthand(this, buf, a, cmd.reg, cmd.count);
        }
        return;
      case "put":
        this.startDot(cmd);
        if (visual) {
          visualPut(this, buf, cmd.reg, cmd.count ?? 1, a.before);
        } else {
          put(this, buf, cmd.reg, cmd.count ?? 1, a.before, a.cursorAfter, a.indent);
        }
        this.finishDot();
        return;
      case "join":
        this.startDot(cmd);
        joinCmd(this, buf, cmd.count, a.spaces);
        this.finishDot();
        return;
      case "toggleCase":
        this.startDot(cmd);
        tilde(this, buf, cmd.count ?? 1);
        this.finishDot();
        return;
      case "replace":
        this.startDot(cmd);
        if (visual) {
          visualReplace(this, buf, a.c);
        } else {
          replaceChars(this, buf, a.c, cmd.count ?? 1);
        }
        this.finishDot();
        return;
      case "increment": {
        this.startDot(cmd);
        const n = cmd.count ?? 1;
        if (visual) {
          visualIncrement(this, buf, a.up ? n : -n);
        } else {
          increment(this, buf, a.up ? n : -n);
        }
        this.finishDot();
        return;
      }
    }
  }

  startDot(cmd: Cmd): void {
    if (this.replaying > 0 && this.dotReplaying()) {
      return;
    }
    let visual: DotVisual | null = null;
    const s = this.state;
    if (s.t === "visual") {
      const [a, b] = comparePos(this.anchor, this.cursor) <= 0 ? [this.anchor, this.cursor] : [this.cursor, this.anchor];
      const lines = b.line - a.line + 1;
      let cols: number;
      if (s.mode === "block") {
        cols = Math.max(a.col, b.col) - Math.min(a.col, b.col) + 1;
      } else if (lines === 1) {
        cols = b.col - a.col + 1;
      } else {
        cols = b.col;
      }
      visual = { mode: s.mode, lines, cols, toEnd: this.curswant === MAXCOL };
    }
    this.dotBuilding = { reg: cmd.reg, count: cmd.count, keys: [...cmd.keys], visual };
  }

  dotPush(key: Key): void {
    if (this.dotBuilding !== null) {
      this.dotBuilding.keys.push(key);
    }
  }

  finishDot(): void {
    if (this.dotBuilding !== null) {
      this.dot = this.dotBuilding;
      this.dotBuilding = null;
    }
  }

  cancelDot(): void {
    this.dotBuilding = null;
  }

  private dotReplaying(): boolean {
    return this.redoVisual !== null || this.inDot;
  }

  private repeatDot(buf: Buffer, count: number | null): void {
    if (this.dot === null) {
      return;
    }
    const dot: Dot = { ...this.dot, keys: [...this.dot.keys] };
    if (count !== null) {
      dot.count = count;
    }
    const first = dot.keys[0];
    if (dot.reg !== null && /^[1-8]$/.test(dot.reg) && first !== undefined && (isChar(first, "p") || isChar(first, "P"))) {
      dot.reg = Registers.nextNumbered(dot.reg);
    }
    const keys: Key[] = [];
    if (dot.reg !== null) {
      keys.push(ch('"'), ch(dot.reg));
    }
    if (dot.count !== null && dot.visual === null) {
      for (const c of String(dot.count)) {
        keys.push(ch(c));
      }
    }
    keys.push(...dot.keys);
    this.inDot = true;
    if (dot.visual !== null) {
      this.redoVisual = dot.visual;
      this.startVisualRedo(buf, dot.visual);
    }
    this.replay(buf, keys, true);
    if (this.insert !== null) {
      this.replay(buf, [{ t: "esc" }], false);
    }
    this.redoVisual = null;
    this.inDot = false;
    this.dot = dot;
  }

  private record(reg: string | null): void {
    if (this.recording !== null) {
      const [name, keys] = this.recording;
      this.recording = null;
      keys.pop();
      const text = keys.map(toRegisterChar).join("");
      this.regs.set(name, register(text, CHARWISE));
      return;
    }
    if (reg !== null) {
      this.recording = [reg, []];
    }
  }

  private play(buf: Buffer, reg: string, count: number): void {
    let name = reg;
    if (reg === "@") {
      if (this.lastMacro === null) {
        this.fail();
        return;
      }
      name = this.lastMacro;
    }
    if (name === ":") {
      const line = this.regs.command;
      if (line === null) {
        this.fail();
        return;
      }
      this.lastMacro = ":";
      for (let i = 0; i < count; i++) {
        runEx(this, buf, line);
      }
      return;
    }
    const r = this.regs.get(name === '"' ? null : name);
    if (r === null) {
      this.fail();
      return;
    }
    this.lastMacro = name;
    const keys: Key[] = Array.from(r.text).map(fromRegisterChar);
    const last = keys[keys.length - 1];
    if (r.kind.t === "line" && (last === undefined || last.t !== "enter")) {
      keys.push({ t: "enter" });
    }
    const all: Key[] = [];
    for (let i = 0; i < count; i++) {
      all.push(...keys);
    }
    if (!this.replay(buf, all, true)) {
      this.failed = true;
    }
  }

  private undo(buf: Buffer, count: number, undo: boolean): void {
    let done = 0;
    for (let i = 0; i < count; i++) {
      const before = cp(this.cursor);
      const step = undo ? buf.undo() : buf.redo();
      if (step === null) {
        break;
      }
      done += 1;
      this.setPcmark();
      this.cursor = cursorAfter(buf.rope(), step, undo, before, this.options.startofline);
      this.marks.set("'", before);
    }
    this.stepOpen = false;
    const doc = new Doc(buf.rope());
    this.clampCursor(doc);
    this.curswant = this.cursor.col;
    if (done === 0) {
      this.message(undo ? "Already at oldest change" : "Already at newest change");
      this.fail();
    }
  }

  evalMotion(doc: Doc, m: Motion, count: number | null, op: boolean): MotionResult | null {
    return this.evalMotionIn(doc, m, count, op, false);
  }

  evalMotionIn(doc: Doc, m: Motion, count: number | null, op: boolean, visual: boolean): MotionResult | null {
    const n = Math.max(1, count ?? 1);
    const cur = cp(this.cursor);
    const last = doc.lastLine();
    const pastLine = visual;
    const r = (p: Pos, kind: MotionKind): MotionResult => ({ pos: p, kind, curswant: { t: "col" }, noAdjust: false });
    switch (m.t) {
      case "left": {
        if (cur.col === 0) {
          return op ? r(cur, "exclusive") : null;
        }
        return r(pos(cur.line, Math.max(0, cur.col - n)), "exclusive");
      }
      case "right": {
        const len = doc.len(cur.line);
        const max = op || pastLine ? len : Math.max(0, len - 1);
        if (cur.col >= max) {
          if (op && len > 0) {
            return r(pos(cur.line, len - 1), "inclusive");
          }
          return op ? r(cur, "exclusive") : null;
        }
        const target = Math.min(cur.col + n, max);
        if (op && cur.col + n > len) {
          return r(pos(cur.line, len - 1), "inclusive");
        }
        return r(pos(cur.line, target), "exclusive");
      }
      case "leftWrap": {
        const p = cp(cur);
        for (let i = 0; i < n; i++) {
          if (p.col > 0) {
            p.col -= 1;
          } else if (p.line > 0) {
            p.line -= 1;
            p.col = op || pastLine ? doc.len(p.line) : doc.maxCol(p.line);
          } else {
            if (i === 0 && !op) {
              return null;
            }
            break;
          }
        }
        return r(p, "exclusive");
      }
      case "rightWrap": {
        const p = cp(cur);
        for (let i = 0; i < n; i++) {
          const len = doc.len(p.line);
          const max = op || pastLine ? len : Math.max(0, len - 1);
          if (p.col < max) {
            p.col += 1;
          } else if (p.line < last) {
            p.line += 1;
            p.col = 0;
          } else {
            if (i === 0 && !op) {
              return null;
            }
            break;
          }
        }
        return r(p, "exclusive");
      }
      case "up":
      case "displayUp": {
        if (cur.line === 0) {
          return null;
        }
        return { pos: pos(Math.max(0, cur.line - n), 0), kind: "linewise", curswant: { t: "keep" }, noAdjust: false };
      }
      case "down":
      case "displayDown": {
        if (cur.line >= last) {
          return null;
        }
        return { pos: pos(Math.min(cur.line + n, last), 0), kind: "linewise", curswant: { t: "keep" }, noAdjust: false };
      }
      case "downFirst":
      case "lineFirst":
      case "upFirst": {
        let line: number;
        if (m.t === "downFirst") {
          if (cur.line + n > last) {
            return null;
          }
          line = cur.line + n;
        } else if (m.t === "upFirst") {
          if (n > cur.line) {
            return null;
          }
          line = cur.line - n;
        } else {
          if (cur.line + n - 1 > last) {
            return null;
          }
          line = cur.line + n - 1;
        }
        return r(pos(line, doc.firstNonBlank(line)), "linewise");
      }
      case "wordFwd": {
        const p = cp(cur);
        const ok = fwdWord(doc, p, n, m.big, op);
        if (!ok && !op) {
          if (samePos(p, cur)) {
            return null;
          }
          this.bellAfter = true;
        }
        let kind: MotionKind = "exclusive";
        if (comparePos(cur, p) < 0 && p.col > 0 && p.col >= doc.len(p.line) && !pastLine) {
          p.col -= 1;
          if (op) {
            kind = "inclusive";
          }
        }
        return { pos: p, kind, curswant: { t: "col" }, noAdjust: false };
      }
      case "wordBack": {
        const p = cp(cur);
        if (!bckWord(doc, p, n, m.big, false)) {
          if (op || samePos(p, cur)) {
            return null;
          }
          this.bellAfter = true;
        }
        return r(p, "exclusive");
      }
      case "wordEnd": {
        const p = cp(cur);
        if (!endWord(doc, p, n, m.big, false, false) && !op) {
          if (samePos(p, cur)) {
            return null;
          }
          this.bellAfter = true;
        }
        return r(p, "inclusive");
      }
      case "wordEndBack": {
        const p = cp(cur);
        if (!bckendWord(doc, p, n, m.big, false)) {
          if (op || samePos(p, cur)) {
            return null;
          }
          this.bellAfter = true;
        }
        return r(p, "inclusive");
      }
      case "lineStart":
        return r(pos(cur.line, 0), "exclusive");
      case "firstNonBlank":
        return r(pos(cur.line, doc.firstNonBlank(cur.line)), "exclusive");
      case "lineEnd": {
        const line = cur.line + n - 1;
        if (line > last) {
          return null;
        }
        const len = doc.len(line);
        const col = pastLine ? len : Math.max(0, len - 1);
        return { pos: pos(line, col), kind: "inclusive", curswant: { t: "end" }, noAdjust: false };
      }
      case "lastNonBlank": {
        const line = cur.line + n - 1;
        if (line > last) {
          return null;
        }
        const cs = doc.lineChars(line);
        let col = Math.max(0, cs.length - 1);
        while (col > 0 && isBlank(cs[col] ?? "")) {
          col -= 1;
        }
        return r(pos(line, col), "inclusive");
      }
      case "gotoLine": {
        let line: number;
        if (count !== null) {
          line = Math.min(Math.max(count, 1), last + 1) - 1;
        } else {
          line = m.first ? 0 : last;
        }
        const col = this.options.startofline ? doc.firstNonBlank(line) : Math.min(this.curswant, doc.maxCol(line));
        return {
          pos: pos(line, col),
          kind: "linewise",
          curswant: this.options.startofline ? { t: "col" } : { t: "keep" },
          noAdjust: false,
        };
      }
      case "column": {
        const col = Math.min(n - 1, doc.maxCol(cur.line));
        return { pos: pos(cur.line, col), kind: "exclusive", curswant: { t: "set", col: n - 1 }, noAdjust: false };
      }
      case "find": {
        this.lastFind = [m.c, m.forward, m.till];
        const p = findChar(doc, cur, m.c, m.forward, m.till, n, false);
        if (p === null) {
          return null;
        }
        return r(p, m.forward ? "inclusive" : "exclusive");
      }
      case "repeatFind": {
        if (this.lastFind === null) {
          return null;
        }
        const [c, fwd, till] = this.lastFind;
        const forward = m.same ? fwd : !fwd;
        const p = findChar(doc, cur, c, forward, till, n, true);
        if (p === null) {
          return null;
        }
        return r(p, forward ? "inclusive" : "exclusive");
      }
      case "matchPair": {
        if (count !== null) {
          if (count > 100) {
            return null;
          }
          const line = Math.max(1, Math.ceil((count * (last + 1)) / 100)) - 1;
          return r(pos(line, doc.firstNonBlank(line)), "linewise");
        }
        const p = matchPair(doc, cur);
        return p === null ? null : r(p, "inclusive");
      }
      case "paraFwd":
      case "paraBack": {
        const res = findpar(doc, cur, m.t === "paraFwd", n, "\0", false);
        if (res === null) {
          return null;
        }
        return r(res[0], res[1] ? "inclusive" : "exclusive");
      }
      case "sentFwd":
      case "sentBack": {
        const p = findsent(doc, cur, m.t === "sentFwd", n);
        return p === null ? null : r(p, "exclusive");
      }
      case "unmatched": {
        let find: string;
        let other: string;
        let forward: boolean;
        if (m.c === "(") {
          [find, other, forward] = ["(", ")", false];
        } else if (m.c === "{") {
          [find, other, forward] = ["{", "}", false];
        } else if (m.c === ")") {
          [find, other, forward] = [")", "(", true];
        } else {
          [find, other, forward] = ["}", "{", true];
        }
        let p: Pos = cur;
        for (let i = 0; i < n; i++) {
          const q = findUnmatched(doc, p, find, other, forward, false);
          if (q === null) {
            return null;
          }
          p = q;
        }
        return r(p, forward ? "inclusive" : "exclusive");
      }
      case "screenTop":
      case "screenMiddle":
      case "screenBottom": {
        const bottom = Math.max(0, Math.min(this.top + this.height, last + 1) - 1);
        let line: number;
        if (m.t === "screenTop") {
          line = Math.min(this.top + n - 1, bottom);
        } else if (m.t === "screenBottom") {
          line = Math.max(Math.max(0, bottom - (n - 1)), this.top);
        } else {
          line = this.top + Math.floor((bottom - this.top) / 2);
        }
        return r(pos(line, doc.firstNonBlank(line)), "linewise");
      }
      case "search": {
        let pattern = m.pattern;
        if (pattern === "") {
          if (this.regs.search === null) {
            return null;
          }
          pattern = this.regs.search;
        }
        this.regs.search = pattern;
        this.searchForward = m.forward;
        this.effects.push({ t: "highlight", on: true });
        const p = this.searchFrom(doc, pattern, cur, m.forward, n, true);
        return p === null ? null : r(p, "exclusive");
      }
      case "searchNext": {
        if (this.regs.search === null) {
          return null;
        }
        const pattern = this.regs.search;
        const forward = m.same ? this.searchForward : !this.searchForward;
        this.effects.push({ t: "highlight", on: true });
        const p = this.searchFrom(doc, pattern, cur, forward, n, true);
        return p === null ? null : r(p, "exclusive");
      }
      case "star": {
        const wu = wordUnder(doc, cur);
        if (wu === null) {
          return null;
        }
        const [word, start] = wu;
        const escaped = Array.from(word)
          .map((c) => ("\\/.*$^~[]".includes(c) ? `\\${c}` : c))
          .join("");
        const keyword = Array.from(word).every(isWordChar);
        const pattern = m.whole && keyword ? `\\<${escaped}\\>` : escaped;
        this.regs.search = pattern;
        this.searchForward = m.forward;
        this.effects.push({ t: "highlight", on: true });
        const from = m.forward ? cur : start;
        const p = this.searchFrom(doc, pattern, from, m.forward, n, false);
        return p === null ? null : r(p, "exclusive");
      }
      case "mark": {
        const p = this.getMark(doc, m.name);
        if (p === null) {
          return null;
        }
        if (m.exact) {
          return r(pos(p.line, Math.min(p.col, doc.len(p.line))), "exclusive");
        }
        return r(pos(p.line, doc.firstNonBlank(p.line)), "linewise");
      }
    }
  }

  searchFrom(doc: Doc, pattern: string, from: Pos, forward: boolean, count: number, smart: boolean): Pos | null {
    const key = `${pattern}\u0000${String(smart)}\u0000${String(this.options.ignorecase)}\u0000${String(this.options.smartcase)}`;
    let pat: Pattern;
    if (this.patternCache !== null && this.patternCache[0] === key) {
      pat = this.patternCache[1];
    } else {
      const p = compile(pattern, this.options.ignorecase, this.options.smartcase, smart);
      if (p === null) {
        this.message(`E486: Pattern not found: ${pattern}`);
        return null;
      }
      this.patternCache = [key, p];
      pat = p;
    }
    const found = find(doc, pat, from, forward, this.options.wrapscan, count);
    if (found !== null) {
      return doc.pos(found[0]);
    }
    this.message(`E486: Pattern not found: ${pattern}`);
    return null;
  }

  private moveTo(doc: Doc, r: MotionResult, m: Motion): void {
    if (isJump(m)) {
      this.setPcmark();
    }
    const p = cp(r.pos);
    const cw = r.curswant;
    if (cw.t === "keep") {
      p.col = coladvance(doc, p.line, this.curswant, false);
    } else if (cw.t === "end") {
      this.curswant = MAXCOL;
    } else if (cw.t === "set") {
      this.curswant = cw.col;
    }
    if (r.kind === "linewise" && cw.t === "col" && (m.t === "up" || m.t === "down")) {
      p.col = coladvance(doc, p.line, this.curswant, false);
    }
    this.cursor = p;
    this.clampCursor(doc);
    if (cw.t === "col") {
      this.curswant = this.cursor.col;
    }
  }

  private visualKey(buf: Buffer, mode: VisualMode, count: number | null): void {
    const s = this.state;
    if (s.t === "visual" && s.mode === mode) {
      this.leaveVisual(buf);
    } else if (s.t === "visual") {
      this.state = { t: "visual", mode };
    } else {
      this.anchor = cp(this.cursor);
      this.state = { t: "visual", mode };
      if (count !== null && count > 1 && mode === "line") {
        const doc = new Doc(buf.rope());
        this.cursor = pos(Math.min(this.cursor.line + count - 1, doc.lastLine()), this.cursor.col);
      }
    }
  }

  leaveVisual(buf: Buffer): void {
    const s = this.state;
    if (s.t === "visual") {
      this.lastVisual = { anchor: cp(this.anchor), cursor: cp(this.cursor), mode: s.mode, curswant: this.curswant };
    }
    this.state = { t: "normal" };
    this.clampCursor(new Doc(buf.rope()));
  }

  private reselect(buf: Buffer): void {
    const v = this.lastVisual;
    if (v === null) {
      this.fail();
      return;
    }
    const s = this.state;
    if (s.t === "visual") {
      this.lastVisual = { anchor: cp(this.anchor), cursor: cp(this.cursor), mode: s.mode, curswant: this.curswant };
    }
    const doc = new Doc(buf.rope());
    const clamp = (p: Pos): Pos => {
      const line = Math.min(p.line, doc.lastLine());
      return pos(line, Math.min(p.col, Math.max(1, doc.len(line)) - 1));
    };
    this.anchor = clamp(v.anchor);
    this.cursor = clamp(v.cursor);
    this.curswant = v.curswant;
    this.state = { t: "visual", mode: v.mode };
  }

  private visualMotion(buf: Buffer, m: Motion, count: number | null): void {
    const doc = new Doc(buf.rope());
    const r = this.evalMotionIn(doc, m, count, false, true);
    if (r === null) {
      this.fail();
      return;
    }
    if (this.bellAfter) {
      this.bellAfter = false;
      this.fail();
    }
    if (isJump(m)) {
      this.setPcmark();
    }
    const p = cp(r.pos);
    const cw = r.curswant;
    if (cw.t === "keep") {
      p.col = coladvance(doc, p.line, this.curswant, true);
    } else if (cw.t === "end") {
      this.curswant = MAXCOL;
    } else if (cw.t === "set") {
      this.curswant = cw.col;
    }
    if (m.t === "up" || m.t === "down" || m.t === "displayUp" || m.t === "displayDown") {
      p.col = coladvance(doc, p.line, this.curswant, true);
    }
    p.col = Math.min(p.col, doc.len(p.line));
    if (
      p.col === doc.len(p.line) &&
      p.col > 0 &&
      cw.t !== "end" &&
      cw.t !== "keep" &&
      m.t !== "right" &&
      m.t !== "rightWrap" &&
      m.t !== "leftWrap"
    ) {
      p.col -= 1;
    }
    this.cursor = p;
    if (cw.t === "col") {
      this.curswant = this.cursor.col;
    }
  }

  private visualObject(buf: Buffer, object: TextObject, include: boolean, count: number): void {
    const doc = new Doc(buf.rope());
    const mode: VisualMode = this.state.t === "visual" ? this.state.mode : "char";
    const vin: VisualIn = { anchor: cp(this.anchor), linewise: mode === "line" };
    const sel = this.object(doc, object, include, count, vin);
    if (sel === null) {
      this.fail();
      return;
    }
    if (sel.start !== null) {
      this.anchor = cp(sel.start);
    }
    this.cursor = cp(sel.cursor);
    this.curswant = this.cursor.col;
    if (sel.linewise) {
      this.state = { t: "visual", mode: "line" };
    } else if (mode === "line" || object.t === "block") {
      this.state = { t: "visual", mode: "char" };
    }
  }

  object(doc: Doc, object: TextObject, include: boolean, count: number, visual: VisualIn | null): Selected | null {
    const cur = cp(this.cursor);
    switch (object.t) {
      case "word":
        return currentWord(doc, cur, visual, count, include, object.big);
      case "sentence":
        return currentSent(doc, cur, visual, count, include);
      case "paragraph":
        return currentPar(doc, cur, visual, count, include);
      case "quote":
        return currentQuote(doc, cur, visual, count, include, object.c);
      case "block":
        if (visual === null) {
          this.marks.set("'", cp(this.cursor));
        }
        return currentBlock(doc, cur, visual, count, include, object.open, object.close);
      case "link":
        return mdLink(doc, cur, include);
      case "emphasis":
        return mdEmphasis(doc, cur, include);
      case "code":
        return mdCode(doc, cur, include);
      case "tag":
        return tagBlock(doc, cur, count, include);
    }
  }

  private startVisualRedo(buf: Buffer, v: DotVisual): void {
    const doc = new Doc(buf.rope());
    this.anchor = cp(this.cursor);
    const line = Math.min(this.cursor.line + v.lines - 1, doc.lastLine());
    let col: number;
    if (v.mode === "line") {
      col = this.cursor.col;
    } else if (v.mode === "block") {
      col = this.cursor.col + v.cols - 1;
    } else if (v.lines <= 1) {
      col = this.cursor.col + v.cols - 1;
    } else {
      col = v.cols;
    }
    col = v.toEnd ? Math.max(1, doc.len(line)) - 1 : Math.min(col, doc.len(line));
    this.cursor = pos(line, col);
    if (v.toEnd) {
      this.curswant = MAXCOL;
    }
    this.state = { t: "visual", mode: v.mode };
  }

  scroll(buf: Buffer, s: Scroll, count: number | null): void {
    const doc = new Doc(buf.rope());
    const last = doc.lastLine();
    const h = Math.max(1, this.height);
    const half = count ?? Math.max(1, Math.floor(h / 2));
    const line = this.cursor.line;
    const moveLine = (l: number): void => {
      const ln = Math.min(l, last);
      this.cursor = pos(ln, doc.firstNonBlank(ln));
      this.curswant = this.cursor.col;
    };
    switch (s.t) {
      case "halfDown":
        if (line === last) {
          this.fail();
          return;
        }
        this.top = Math.min(this.top + half, Math.max(Math.max(0, last - (h - 1)), this.top));
        moveLine(line + half);
        return;
      case "halfUp":
        if (line === 0) {
          this.fail();
          return;
        }
        this.top = Math.max(0, this.top - half);
        moveLine(Math.max(0, line - half));
        return;
      case "pageDown": {
        const n = (count ?? 1) * Math.max(1, Math.max(0, h - 2));
        this.top = Math.min(this.top + n, last);
        moveLine(Math.max(this.top, Math.min(line, last)));
        return;
      }
      case "pageUp": {
        const n = (count ?? 1) * Math.max(1, Math.max(0, h - 2));
        this.top = Math.max(0, this.top - n);
        const bottom = Math.min(this.top + h - 1, last);
        moveLine(Math.min(line, bottom));
        return;
      }
      case "lineDown":
        this.top = Math.min(this.top + (count ?? 1), last);
        if (this.cursor.line < this.top) {
          this.cursor = pos(this.top, coladvance(doc, this.top, this.curswant, false));
        }
        return;
      case "lineUp": {
        this.top = Math.max(0, this.top - (count ?? 1));
        const bottom = Math.min(this.top + h - 1, last);
        if (this.cursor.line > bottom) {
          this.cursor = pos(bottom, coladvance(doc, bottom, this.curswant, false));
        }
        return;
      }
      case "cursorTop":
      case "cursorMiddle":
      case "cursorBottom": {
        if (count !== null) {
          this.cursor = pos(Math.min(Math.max(count, 1), last + 1) - 1, this.cursor.col);
        }
        const l = this.cursor.line;
        if (s.t === "cursorTop") {
          this.top = l;
        } else if (s.t === "cursorMiddle") {
          this.top = Math.max(0, l - Math.floor(h / 2));
        } else {
          this.top = Math.max(0, l - (h - 1));
        }
        if (s.first) {
          this.cursor = pos(l, doc.firstNonBlank(l));
          this.curswant = this.cursor.col;
        }
        return;
      }
    }
  }
}

function countNewlines(s: string): number {
  let n = 0;
  for (let i = 0; i < s.length; i++) {
    if (s.charCodeAt(i) === 10) {
      n++;
    }
  }
  return n;
}

export function coladvance(doc: Doc, line: number, want: number, oneMore: boolean): number {
  const len = doc.len(line);
  if (want === MAXCOL) {
    return oneMore ? len : Math.max(0, len - 1);
  }
  return oneMore ? Math.min(want, len) : Math.min(want, Math.max(0, len - 1));
}

function wordUnder(doc: Doc, cur: Pos): [string, Pos] | null {
  const cs = doc.lineChars(cur.line);
  const isKw = (c: string | undefined): boolean => c !== undefined && isWordChar(c);
  let col = cur.col;
  let k = col;
  while (k < cs.length && !isKw(cs[k])) {
    k += 1;
  }
  if (k < cs.length) {
    if (k === col) {
      while (col > 0 && isKw(cs[col - 1])) {
        col -= 1;
      }
    } else {
      col = k;
    }
    let end = col;
    while (end < cs.length && isKw(cs[end])) {
      end += 1;
    }
    return [cs.slice(col, end).join(""), pos(cur.line, col)];
  }
  k = cur.col;
  while (k < cs.length && isBlank(cs[k] ?? "")) {
    k += 1;
  }
  if (k >= cs.length) {
    return null;
  }
  let start = k;
  while (start > 0 && !isBlank(cs[start - 1] ?? "") && !isKw(cs[start - 1])) {
    start -= 1;
  }
  let end = k;
  while (end < cs.length && !isBlank(cs[end] ?? "") && !isKw(cs[end])) {
    end += 1;
  }
  return [cs.slice(start, end).join(""), pos(cur.line, start)];
}

export function isRegOneMotion(m: Motion): boolean {
  return (
    m.t === "matchPair" ||
    m.t === "sentFwd" ||
    m.t === "sentBack" ||
    m.t === "paraFwd" ||
    m.t === "paraBack" ||
    m.t === "search" ||
    m.t === "searchNext" ||
    (m.t === "mark" && m.exact)
  );
}

export function sameKey(a: Key, b: Key): boolean {
  return keyEq(a, b);
}
