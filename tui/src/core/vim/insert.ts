import type { Buffer, Edit } from "./buffer";
import { Doc, isBlank, isWordChar, pos, type Pos } from "./doc";
import type { CmdLine, Vim } from "./engine";
import { exIs, parseEx, parseSubstitute, type Address, type Range } from "./ex";
import { ch, ctrl, isChar, isCtrl, parseKeys, type Key } from "./key";
import { deleteRegion, firstNonBlankFix, indentWidth, joinLines, operator, shiftLines, yankRegion, type Region } from "./ops";
import type { Cmd, InsertCmd, Motion } from "./parse";
import { compile, expandReplacement, matchAll } from "./search";
import { cursorAfter } from "./undo";
import { Rope, charLen } from "../rope";

function cp(p: Pos): Pos {
  return { line: p.line, col: p.col };
}

function edit(at: number, remove: number, insert: string): Edit {
  return { at, remove, insert };
}

function leadingBlanks(cs: string[]): number {
  let n = 0;
  while (n < cs.length && isBlank(cs[n] ?? "")) {
    n++;
  }
  return n;
}

export function beginInsert(v: Vim, buf: Buffer, kind: InsertCmd, count: number): void {
  const doc = new Doc(buf.rope());
  const cur = cp(v.cursor);
  const len = doc.len(cur.line);
  switch (kind) {
    case "before":
      beginInsertAt(v, cur, count, false);
      return;
    case "after":
      beginInsertAt(v, pos(cur.line, len === 0 ? 0 : Math.min(cur.col + 1, len)), count, false);
      return;
    case "lineStart":
      beginInsertAt(v, pos(cur.line, doc.firstNonBlank(cur.line)), count, false);
      return;
    case "lineStartCol0":
      beginInsertAt(v, pos(cur.line, 0), count, false);
      return;
    case "lineEnd":
      beginInsertAt(v, pos(cur.line, len), count, false);
      return;
    case "lastInsert": {
      const p = v.marks.get("^") ?? cur;
      const line = Math.min(p.line, doc.lastLine());
      beginInsertAt(v, pos(line, Math.min(p.col, doc.len(line))), count, false);
      return;
    }
    case "openBelow":
    case "openAbove":
      beginInsertAt(v, cur, count, true);
      openLine(v, buf, kind === "openAbove");
      return;
  }
}

export function beginInsertAt(v: Vim, at: Pos, repeat: number, openLineFlag: boolean): void {
  v.cursor = cp(at);
  v.state = { t: "insert" };
  v.insert = {
    start: cp(at),
    repeat: Math.max(1, repeat),
    openLine: openLineFlag,
    keys: [],
    aiLine: null,
    replaced: [],
    block: null,
    ctrlR: false,
    oneShot: false,
  };
}

export function beginReplace(v: Vim, count: number): void {
  beginInsertAt(v, cp(v.cursor), count, false);
  v.state = { t: "replace" };
}

function openLine(v: Vim, buf: Buffer, above: boolean): void {
  const doc = new Doc(buf.rope());
  const line = v.cursor.line;
  const cs = doc.lineChars(line);
  const indent = v.options.autoindent ? cs.slice(0, leadingBlanks(cs)).join("") : "";
  const n = charLen(indent);
  if (above) {
    v.apply(buf, [edit(doc.lineStart(line), 0, `${indent}\n`)]);
    v.cursor = pos(line, n);
  } else {
    v.apply(buf, [edit(doc.lineStart(line) + doc.len(line), 0, `\n${indent}`)]);
    v.cursor = pos(line + 1, n);
  }
  if (v.insert !== null) {
    v.insert.aiLine = n > 0 ? v.cursor.line : null;
    v.insert.start = cp(v.cursor);
  }
}

function insertText(v: Vim, buf: Buffer, text: string): void {
  const at = new Doc(buf.rope()).offset(v.cursor);
  v.apply(buf, [edit(at, 0, text)]);
  v.cursor = new Doc(buf.rope()).pos(at + charLen(text));
}

function dropAi(v: Vim, buf: Buffer): void {
  if (v.insert === null || v.insert.aiLine === null) {
    return;
  }
  const line = v.insert.aiLine;
  v.insert.aiLine = null;
  const doc = new Doc(buf.rope());
  if (line > doc.lastLine() || !doc.isWhite(line) || doc.len(line) === 0) {
    return;
  }
  v.apply(buf, [edit(doc.lineStart(line), doc.len(line), "")]);
  if (v.cursor.line === line) {
    v.cursor = pos(line, 0);
  }
}

function record(v: Vim, k: Key): void {
  v.dotPush(k);
  if (v.insert !== null) {
    v.insert.keys.push(k);
  }
}

export function insertKey(v: Vim, buf: Buffer, key: Key): void {
  const replace = v.state.t === "replace";
  if (v.insert !== null && v.insert.ctrlR) {
    v.insert.ctrlR = false;
    if (key.t === "char") {
      const r = v.regs.get(key.c === '"' ? null : key.c);
      if (r !== null) {
        for (const c of r.text) {
          const k: Key = c === "\n" ? { t: "enter" } : ch(c);
          v.dotPush(k);
          if (v.insert !== null) {
            v.insert.keys.push(k);
          }
        }
        insertText(v, buf, r.text);
      }
    }
    return;
  }
  if (key.t === "esc" || isCtrl(key, "c")) {
    record(v, { t: "esc" });
    endInsert(v, buf);
    return;
  }
  if (key.t === "char") {
    const c = key.c;
    record(v, key);
    if (!isBlank(c) && v.insert !== null) {
      v.insert.aiLine = null;
    }
    const doc = new Doc(buf.rope());
    const at = doc.offset(v.cursor);
    if (replace && v.cursor.col < doc.len(v.cursor.line)) {
      const old = doc.ch(v.cursor);
      v.apply(buf, [edit(at, 1, c)]);
      if (v.insert !== null) {
        v.insert.replaced.push(old);
      }
    } else {
      v.apply(buf, [edit(at, 0, c)]);
      if (replace && v.insert !== null) {
        v.insert.replaced.push(null);
      }
    }
    v.cursor = pos(v.cursor.line, v.cursor.col + 1);
    return;
  }
  switch (key.t) {
    case "tab": {
      record(v, key);
      let text = "\t";
      if (v.options.expandtab) {
        const ts = Math.max(1, v.options.tabstop);
        const doc = new Doc(buf.rope());
        const w = indentWidth(doc.lineChars(v.cursor.line).slice(0, v.cursor.col), ts);
        text = " ".repeat(ts - (w % ts));
      }
      insertText(v, buf, text);
      return;
    }
    case "enter":
      record(v, key);
      newline(v, buf);
      return;
    case "backspace":
      record(v, key);
      backspace(v, buf, replace);
      return;
    case "delete": {
      record(v, key);
      const at = new Doc(buf.rope()).offset(v.cursor);
      if (at < buf.rope().lenChars()) {
        v.apply(buf, [edit(at, 1, "")]);
      }
      return;
    }
    case "wordLeft":
    case "wordRight": {
      const doc = new Doc(buf.rope());
      const rope = buf.rope();
      const at = doc.offset(v.cursor);
      const to = key.t === "wordLeft" ? wordLeft(rope, at) : wordRight(rope, at);
      dropAi(v, buf);
      v.cursor = new Doc(buf.rope()).pos(Math.min(to, buf.rope().lenChars()));
      v.stepOpen = false;
      restartInsertHere(v);
      return;
    }
    case "left":
    case "right":
    case "up":
    case "down":
    case "home":
    case "end": {
      const doc = new Doc(buf.rope());
      const p = cp(v.cursor);
      if (key.t === "left") {
        p.col = Math.max(0, p.col - 1);
      } else if (key.t === "right") {
        p.col = Math.min(p.col + 1, doc.len(p.line));
      } else if (key.t === "up" && p.line > 0) {
        p.line -= 1;
        p.col = Math.min(p.col, doc.len(p.line));
      } else if (key.t === "down" && p.line < doc.lastLine()) {
        p.line += 1;
        p.col = Math.min(p.col, doc.len(p.line));
      } else if (key.t === "home") {
        p.col = 0;
      } else if (key.t === "end") {
        p.col = doc.len(p.line);
      }
      dropAi(v, buf);
      v.cursor = p;
      v.stepOpen = false;
      restartInsertHere(v);
      return;
    }
    default:
      break;
  }
  if (key.t !== "ctrl") {
    return;
  }
  switch (key.c) {
    case "w":
      record(v, key);
      deleteWordBefore(v, buf);
      return;
    case "u":
      record(v, key);
      deleteLineBefore(v, buf);
      return;
    case "r":
      if (v.insert !== null) {
        v.insert.ctrlR = true;
      }
      return;
    case "t":
    case "d": {
      record(v, key);
      const line = v.cursor.line;
      const beforeLen = new Doc(buf.rope()).len(line);
      const col = v.cursor.col;
      const saved = cp(v.cursor);
      shiftLinesKeep(v, buf, line, key.c === "t");
      const afterLen = new Doc(buf.rope()).len(line);
      const newCol = Math.max(0, col + afterLen - beforeLen);
      v.cursor = pos(saved.line, Math.min(newCol, afterLen));
      return;
    }
    case "o":
      if (v.insert !== null) {
        v.insert.oneShot = true;
      }
      v.state = { t: "normal" };
      return;
    case "z": {
      const before = cp(v.cursor);
      const step = buf.undo();
      if (step !== null) {
        const p = cursorAfter(buf.rope(), step, true, before, false);
        v.cursor = pos(p.line, Math.min(p.col, new Doc(buf.rope()).len(p.line)));
      }
      v.stepOpen = false;
      restartInsertHere(v);
      return;
    }
    case "y": {
      const before = cp(v.cursor);
      const step = buf.redo();
      if (step !== null) {
        v.cursor = cursorAfter(buf.rope(), step, false, before, false);
      }
      v.stepOpen = false;
      restartInsertHere(v);
      return;
    }
    default:
      return;
  }
}

export function restartInsertHere(v: Vim): void {
  if (v.insert !== null) {
    v.insert.start = cp(v.cursor);
    v.insert.keys = [];
    v.insert.repeat = 1;
    v.insert.openLine = false;
  }
  v.dotBuilding = { reg: null, count: null, keys: [ch("i")], visual: null };
}

function shiftLinesKeep(v: Vim, buf: Buffer, line: number, right: boolean): void {
  const saved = cp(v.cursor);
  shiftLines(v, buf, line, line, right, 1);
  v.cursor = saved;
}

function newline(v: Vim, buf: Buffer): void {
  const doc = new Doc(buf.rope());
  const cur = cp(v.cursor);
  const cs = doc.lineChars(cur.line);
  if (v.insert !== null && v.insert.aiLine === cur.line && cs.every((c) => isBlank(c))) {
    const indent = cs.join("");
    v.apply(buf, [edit(doc.lineStart(cur.line), cs.length, `\n${indent}`)]);
    v.cursor = pos(cur.line + 1, cs.length);
    if (v.insert !== null) {
      v.insert.aiLine = cur.line + 1;
    }
    return;
  }
  const indent = v.options.autoindent ? cs.slice(0, leadingBlanks(cs)).join("") : "";
  const after = cs.slice(Math.min(cur.col, cs.length));
  const skip = v.options.autoindent ? leadingBlanks(after) : 0;
  const at = doc.offset(cur);
  const n = charLen(indent);
  v.apply(buf, [edit(at, skip, `\n${indent}`)]);
  v.cursor = pos(cur.line + 1, n);
  if (v.insert !== null) {
    v.insert.aiLine = n > 0 ? cur.line + 1 : null;
  }
}

function backspace(v: Vim, buf: Buffer, replace: boolean): void {
  const doc = new Doc(buf.rope());
  const cur = cp(v.cursor);
  if (replace) {
    const restored = v.insert === null ? undefined : v.insert.replaced.pop();
    if (restored !== undefined && restored !== null && cur.col > 0) {
      v.apply(buf, [edit(doc.offset(cur) - 1, 1, restored)]);
      v.cursor = pos(cur.line, cur.col - 1);
    } else if (restored === null && cur.col > 0) {
      v.apply(buf, [edit(doc.offset(cur) - 1, 1, "")]);
      v.cursor = pos(cur.line, cur.col - 1);
    } else if (cur.col > 0) {
      v.cursor = pos(cur.line, cur.col - 1);
    } else if (cur.line > 0) {
      v.cursor = pos(cur.line - 1, doc.len(cur.line - 1));
    }
    return;
  }
  const at = doc.offset(cur);
  if (at === 0) {
    return;
  }
  if (cur.col === 0) {
    const prev = doc.len(cur.line - 1);
    v.apply(buf, [edit(at - 1, 1, "")]);
    v.cursor = pos(cur.line - 1, prev);
  } else {
    v.apply(buf, [edit(at - 1, 1, "")]);
    v.cursor = pos(cur.line, cur.col - 1);
  }
  const ins = v.insert;
  if (ins !== null && (v.cursor.line < ins.start.line || (v.cursor.line === ins.start.line && v.cursor.col < ins.start.col))) {
    ins.start = cp(v.cursor);
  }
}

function deleteWordBefore(v: Vim, buf: Buffer): void {
  const doc = new Doc(buf.rope());
  const cur = cp(v.cursor);
  if (cur.col === 0) {
    backspace(v, buf, false);
    return;
  }
  const cs = doc.lineChars(cur.line);
  let col = cur.col;
  while (col > 0 && isBlank(cs[col - 1] ?? "")) {
    col -= 1;
  }
  if (col > 0) {
    const word = isWordChar(cs[col - 1] ?? "");
    while (col > 0 && !isBlank(cs[col - 1] ?? "") && isWordChar(cs[col - 1] ?? "") === word) {
      col -= 1;
    }
  }
  const start = v.insert === null ? pos(0, 0) : v.insert.start;
  if (start.line === cur.line && start.col < cur.col && start.col > col) {
    col = start.col;
  }
  v.apply(buf, [edit(doc.lineStart(cur.line) + col, cur.col - col, "")]);
  v.cursor = pos(cur.line, col);
  if (v.insert !== null && v.insert.start.line === cur.line && v.insert.start.col > col) {
    v.insert.start = pos(v.insert.start.line, col);
  }
}

function deleteLineBefore(v: Vim, buf: Buffer): void {
  const doc = new Doc(buf.rope());
  const cur = cp(v.cursor);
  if (cur.col === 0) {
    backspace(v, buf, false);
    return;
  }
  const start = v.insert === null ? pos(0, 0) : v.insert.start;
  const indent = doc.firstNonBlank(cur.line);
  let col: number;
  if (start.line === cur.line && start.col < cur.col) {
    col = start.col;
  } else if (cur.col > indent) {
    col = indent;
  } else {
    col = 0;
  }
  v.apply(buf, [edit(doc.lineStart(cur.line) + col, cur.col - col, "")]);
  v.cursor = pos(cur.line, col);
  if (v.insert !== null && v.insert.start.line === cur.line && v.insert.start.col > col) {
    v.insert.start = pos(v.insert.start.line, col);
  }
}

function endInsert(v: Vim, buf: Buffer): void {
  if (v.insert === null) {
    v.state = { t: "normal" };
    return;
  }
  const ins = { ...v.insert, start: cp(v.insert.start), keys: [...v.insert.keys] };
  const typed = ins.keys.filter((k) => k.t !== "esc");
  if (ins.repeat > 1 && typed.length > 0) {
    const replace = v.state.t === "replace";
    for (let i = 1; i < ins.repeat; i++) {
      if (ins.openLine) {
        dropAi(v, buf);
        openLine(v, buf, false);
      }
      for (const k of typed) {
        const saved = v.dotBuilding;
        v.dotBuilding = null;
        if (v.insert !== null) {
          v.insert.repeat = 1;
        }
        if (replace) {
          v.state = { t: "replace" };
        }
        insertKeyRaw(v, buf, k);
        v.dotBuilding = saved;
      }
    }
  }
  const blk = ins.block;
  if (blk !== null) {
    const text = typed.map((k) => (k.t === "char" ? k.c : "")).join("");
    if (text !== "" && !typed.some((k) => k.t === "enter" || k.t === "backspace") && blk.to >= blk.from) {
      const doc = new Doc(buf.rope());
      const edits: Edit[] = [];
      for (let l = blk.to; l >= blk.from; l--) {
        const len = doc.len(l);
        const c = blk.col === Number.MAX_SAFE_INTEGER ? len : blk.col;
        if (!blk.append && len < c) {
          continue;
        }
        const pad = c > len ? " ".repeat(c - len) : "";
        edits.push(edit(doc.lineStart(l) + Math.min(c, len), 0, `${pad}${text}`));
      }
      const saved = cp(v.cursor);
      v.apply(buf, edits);
      v.cursor = saved;
    }
  }
  dropAi(v, buf);
  v.regs.inserted = typed.map((k) => (k.t === "char" ? k.c : k.t === "enter" ? "\n" : "")).join("");
  v.marks.set("^", cp(v.cursor));
  v.marks.set(".", cp(ins.start));
  v.state = { t: "normal" };
  v.insert = null;
  if (v.cursor.col > 0) {
    v.cursor = pos(v.cursor.line, v.cursor.col - 1);
  }
  if (blk !== null) {
    v.cursor = pos(Math.max(0, blk.from - 1), blk.left);
  }
  v.clampCursor(new Doc(buf.rope()));
  v.curswant = v.cursor.col;
  v.finishDot();
}

function insertKeyRaw(v: Vim, buf: Buffer, key: Key): void {
  const savedKeys = v.insert === null ? null : [...v.insert.keys];
  insertKey(v, buf, key);
  if (v.insert !== null && savedKeys !== null) {
    v.insert.keys = savedKeys;
  }
}

export function openCmdline(v: Vim, kind: string, prefix: Cmd | null, fromVisual: boolean): void {
  v.state = { t: "cmdLine" };
  v.cmdline = {
    kind,
    text: fromVisual ? "'<,'>" : "",
    prefix,
    ctrlR: false,
    historyAt: null,
    at: fromVisual ? 5 : 0,
  };
}

export function cmdlineKey(v: Vim, buf: Buffer, key: Key): void {
  const line = v.cmdline;
  v.cmdline = null;
  if (line === null) {
    v.state = { t: "normal" };
    return;
  }
  if (line.ctrlR) {
    line.ctrlR = false;
    if (isCtrl(key, "w")) {
      const doc = new Doc(buf.rope());
      const cs = doc.lineChars(v.cursor.line);
      let a = Math.min(v.cursor.col, cs.length);
      let b = a;
      while (a > 0 && isWordChar(cs[a - 1] ?? "")) {
        a -= 1;
      }
      while (b < cs.length && isWordChar(cs[b] ?? "")) {
        b += 1;
      }
      insertAt(line, cs.slice(a, b).join(""));
    } else if (key.t === "char") {
      const r = v.regs.get(key.c === '"' ? null : key.c);
      if (r !== null) {
        insertAt(line, r.text.replace(/\n+$/, ""));
      }
    }
    v.cmdline = line;
    return;
  }
  if (key.t === "esc" || isCtrl(key, "c")) {
    v.state = { t: "normal" };
    v.cancelDot();
    return;
  }
  if (key.t === "enter") {
    v.state = { t: "normal" };
    const text = line.text;
    if (text !== "") {
      const h = (v.history.get(line.kind) ?? []).filter((t) => t !== text);
      h.push(text);
      v.history.set(line.kind, h);
    }
    finishCmdline(v, buf, line.kind, text, line.prefix);
    if (v.state.t === "normal") {
      v.clampCursor(new Doc(buf.rope()));
    }
    return;
  }
  if (key.t === "backspace") {
    if (line.text === "") {
      v.state = { t: "normal" };
      v.cancelDot();
      return;
    }
    const t = Array.from(line.text);
    const at = Math.min(line.at, t.length);
    if (at > 0) {
      t.splice(at - 1, 1);
      line.at = at - 1;
    }
    line.text = t.join("");
    v.cmdline = line;
    return;
  }
  if (isCtrl(key, "u")) {
    const t = Array.from(line.text);
    const at = Math.min(line.at, t.length);
    line.text = t.slice(at).join("");
    line.at = 0;
    v.cmdline = line;
    return;
  }
  if (isCtrl(key, "w")) {
    const t = Array.from(line.text);
    const end = Math.min(line.at, t.length);
    let i = end;
    while (i > 0 && t[i - 1] === " ") {
      i -= 1;
    }
    const word = i > 0 && isWordChar(t[i - 1] ?? "");
    while (i > 0 && t[i - 1] !== " " && isWordChar(t[i - 1] ?? "") === word) {
      i -= 1;
    }
    line.text = [...t.slice(0, i), ...t.slice(end)].join("");
    line.at = i;
    v.cmdline = line;
    return;
  }
  if (key.t === "left" || key.t === "right" || key.t === "home" || key.t === "end" || key.t === "wordLeft" || key.t === "wordRight") {
    const t = Array.from(line.text);
    const at = Math.min(line.at, t.length);
    if (key.t === "left") {
      line.at = Math.max(0, at - 1);
    } else if (key.t === "right") {
      line.at = Math.min(at + 1, t.length);
    } else if (key.t === "home") {
      line.at = 0;
    } else if (key.t === "end") {
      line.at = t.length;
    } else if (key.t === "wordLeft") {
      line.at = wordLeftIn(t, at);
    } else {
      line.at = wordRightIn(t, at);
    }
    v.cmdline = line;
    return;
  }
  if (isCtrl(key, "r")) {
    line.ctrlR = true;
    v.cmdline = line;
    return;
  }
  if (key.t === "up" || key.t === "down") {
    const h = v.history.get(line.kind) ?? [];
    if (h.length > 0) {
      let at: number | null;
      if (line.historyAt === null && key.t === "up") {
        at = h.length - 1;
      } else if (line.historyAt !== null && key.t === "up") {
        at = Math.max(0, line.historyAt - 1);
      } else if (line.historyAt !== null && line.historyAt + 1 < h.length) {
        at = line.historyAt + 1;
      } else {
        at = null;
      }
      line.historyAt = at;
      line.text = at === null ? "" : (h[at] ?? "");
      line.at = Array.from(line.text).length;
    }
    v.cmdline = line;
    return;
  }
  if (key.t === "char") {
    insertAt(line, key.c);
    v.cmdline = line;
    return;
  }
  if (key.t === "tab") {
    insertAt(line, "\t");
  }
  v.cmdline = line;
}

function finishCmdline(v: Vim, buf: Buffer, kind: string, text: string, prefix: Cmd | null): void {
  if (kind === ":") {
    v.regs.command = text;
    runEx(v, buf, text);
    return;
  }
  let pattern = text;
  const i = unescapedDelim(pattern, kind);
  if (i !== null) {
    pattern = pattern.slice(0, i);
  }
  const forward = kind === "/";
  if (prefix === null) {
    return;
  }
  const keys = [...prefix.keys, ...Array.from(text).map(ch), { t: "enter" } satisfies Key];
  const m: Motion = { t: "search", pattern, forward };
  const a = prefix.action;
  let action = a;
  if (a.t === "move") {
    action = { t: "move", m };
  } else if (a.t === "operate") {
    action = { ...a, target: { t: "motion", m } };
  }
  runFromCmdline(v, buf, { ...prefix, keys, action });
}

function runFromCmdline(v: Vim, buf: Buffer, cmd: Cmd): void {
  const a = cmd.action;
  if (a.t === "move") {
    const doc = new Doc(buf.rope());
    const visual = v.state.t === "visual";
    const r = v.evalMotionIn(doc, a.m, cmd.count, false, visual);
    if (r !== null) {
      v.setPcmark();
      v.cursor = cp(r.pos);
      v.clampCursor(doc);
      v.curswant = v.cursor.col;
    } else {
      v.fail();
    }
  } else if (a.t === "operate") {
    v.startDot(cmd);
    operator(v, buf, a.op, a.force, a.target, cmd.reg, cmd.count);
  }
}

function countArg(args: string): [string | null, number | null] {
  let it = args.trim();
  let reg: string | null = null;
  const first = Array.from(it)[0];
  if (first !== undefined && !/^[0-9]$/.test(first)) {
    reg = first;
    it = it.slice(first.length).trim();
  }
  const n = /^[0-9]+$/.test(it) ? Number(it) : null;
  return [reg, n];
}

export function runEx(v: Vim, buf: Buffer, text: string): void {
  const parsed = parseEx(text);
  if (!parsed.ok) {
    v.message(`E492: Not an editor command: ${text}`);
    v.fail();
    return;
  }
  const cmd = parsed.data;
  const doc = new Doc(buf.rope());
  const resolved = resolveRange(v, doc, cmd.range);
  if (!resolved.ok) {
    v.message(resolved.error);
    v.fail();
    return;
  }
  const range = resolved.data;
  const curLine = v.cursor.line;
  const [l1, l2] = range ?? [curLine, curLine];
  if (cmd.name === "") {
    if (range !== null) {
      v.setPcmark();
      const l = Math.min(range[1], doc.lastLine());
      v.cursor = pos(l, firstNonBlankFix(doc, l));
      v.curswant = v.cursor.col;
    }
    return;
  }
  if (exIs(cmd, "substitute", 1) || cmd.name === "&" || cmd.name === "&&" || cmd.name === "~") {
    const args = cmd.name === "&&" ? `&${cmd.args}` : cmd.args;
    substitute(v, buf, l1, l2, args, cmd.name === "~");
    return;
  }
  const span = (a: number, b: number, count: number | null): [number, number] =>
    count === null ? [a, b] : [b, Math.min(b + Math.max(1, count) - 1, doc.lastLine())];
  const lineRegion = (a: number, b: number): Region => ({ start: pos(a, 0), end: pos(b, 0), shape: { t: "line" }, visual: false });
  if (exIs(cmd, "delete", 1)) {
    const [reg, count] = countArg(cmd.args);
    const [a, b] = span(l1, l2, count);
    deleteRegion(v, buf, reg, lineRegion(a, b), false, false);
  } else if (exIs(cmd, "yank", 1)) {
    const [reg, count] = countArg(cmd.args);
    const [a, b] = span(l1, l2, count);
    const saved = cp(v.cursor);
    yankRegion(v, buf, reg, lineRegion(a, b));
    v.cursor = saved;
  } else if (exIs(cmd, "join", 1)) {
    const [, count] = countArg(cmd.args);
    let a: number;
    let b: number;
    if (count !== null) {
      a = l2;
      b = l2 + Math.max(1, count) - 1;
    } else if (range !== null && range[0] !== range[1]) {
      a = l1;
      b = l2;
    } else {
      a = l1;
      b = l1 + 1;
    }
    if (b > doc.lastLine() || a === b) {
      if (a === b) {
        return;
      }
      v.fail();
      return;
    }
    joinLines(v, buf, a, b - a + 1, !cmd.bang);
    v.cursor = pos(a, firstNonBlankFix(new Doc(buf.rope()), a));
    v.curswant = v.cursor.col;
  } else if (cmd.name.startsWith(">") || cmd.name.startsWith("<")) {
    const amount = cmd.name.length;
    const [, count] = countArg(cmd.args);
    const [a, b] = span(l1, l2, count);
    shiftLines(v, buf, a, b, cmd.name.startsWith(">"), amount);
    v.cursor = pos(b, firstNonBlankFix(new Doc(buf.rope()), b));
  } else if (exIs(cmd, "move", 1) || exIs(cmd, "copy", 2) || cmd.name === "t") {
    let target: number | null;
    if (cmd.args.trim() === "0") {
      target = null;
    } else {
      const sub = parseEx(cmd.args);
      const res = sub.ok ? resolveRange(v, doc, sub.data.range) : null;
      if (res !== null && res.ok && res.data !== null) {
        target = res.data[1];
      } else {
        v.message("E14: Invalid address");
        v.fail();
        return;
      }
    }
    moveCopy(v, buf, l1, l2, target, exIs(cmd, "move", 1));
  } else if (exIs(cmd, "nohlsearch", 3)) {
    v.effects.push({ t: "highlight", on: false });
  } else if (exIs(cmd, "undo", 1)) {
    v.replay(buf, [ch("u")], false);
  } else if (exIs(cmd, "redo", 3)) {
    v.replay(buf, [ctrl("r")], false);
  } else if (exIs(cmd, "normal", 4)) {
    const keys = parseKeys(cmd.args);
    const lines: number[] = [];
    if (range !== null) {
      for (let l = l1; l <= l2; l++) {
        lines.push(l);
      }
    } else {
      lines.push(v.cursor.line);
    }
    for (const l of lines) {
      if (range !== null) {
        v.cursor = pos(l, 0);
      }
      v.replay(buf, keys, true);
      if (v.insert !== null) {
        v.replay(buf, [{ t: "esc" }], false);
      }
      if (v.state.t === "visual" || v.state.t === "cmdLine") {
        v.state = { t: "normal" };
        v.cmdline = null;
      }
    }
  } else if (exIs(cmd, "refine", 3)) {
    v.effects.push({ t: "app", key: { t: "refine" } });
  } else {
    v.effects.push({ t: "ex", cmd });
  }
}

function moveCopy(v: Vim, buf: Buffer, l1: number, l2: number, target: number | null, mv: boolean): void {
  const doc = new Doc(buf.rope());
  if (mv && target !== null && target >= l1 && target < l2) {
    v.message("E134: Cannot move a range of lines into itself");
    v.fail();
    return;
  }
  let text = "";
  for (let l = l1; l <= l2; l++) {
    text += `${doc.line(l)}\n`;
  }
  const n = l2 - l1 + 1;
  const insertEdit = (d: Doc, t: number | null): Edit => {
    if (t === null) {
      return edit(0, 0, text);
    }
    if (t < d.lastLine()) {
      return edit(d.lineStart(t + 1), 0, text);
    }
    return edit(d.rope.lenChars(), 0, `\n${text.replace(/\n+$/, "")}`);
  };
  if (mv) {
    const t = target === null ? null : target > l2 ? target - n : target;
    deleteLinesSilent(v, buf, l1, l2);
    v.apply(buf, [insertEdit(new Doc(buf.rope()), t)]);
    const last = (t === null ? 0 : t + 1) + n - 1;
    const after = new Doc(buf.rope());
    const l = Math.min(last, after.lastLine());
    v.cursor = pos(l, firstNonBlankFix(after, l));
  } else {
    v.apply(buf, [insertEdit(doc, target)]);
    const last = (target === null ? 0 : target + 1) + n - 1;
    const after = new Doc(buf.rope());
    const l = Math.min(last, after.lastLine());
    v.cursor = pos(l, firstNonBlankFix(after, l));
  }
  v.curswant = v.cursor.col;
}

function deleteLinesSilent(v: Vim, buf: Buffer, l1: number, l2: number): void {
  const doc = new Doc(buf.rope());
  const total = buf.rope().lenChars();
  let from: number;
  let to: number;
  if (l2 < doc.lastLine()) {
    from = doc.lineStart(l1);
    to = doc.lineStart(l2 + 1);
  } else if (l1 > 0) {
    from = doc.lineStart(l1) - 1;
    to = total;
  } else {
    from = 0;
    to = total;
  }
  v.apply(buf, [edit(from, to - from, "")]);
}

type LineResult = { ok: true; data: number } | { ok: false; error: string };

function resolveRange(v: Vim, doc: Doc, range: Range): { ok: true; data: [number, number] | null } | { ok: false; error: string } {
  const last = doc.lastLine();
  const one = (a: Address, baseLine: number): LineResult => {
    let line: number;
    const b = a.base;
    if (b === null || b.t === "current") {
      line = baseLine;
    } else if (b.t === "last") {
      line = last;
    } else if (b.t === "number") {
      line = b.n === 0 ? -1 : b.n - 1;
    } else if (b.t === "mark") {
      const p = v.getMark(doc, b.m);
      if (p === null) {
        return { ok: false, error: "E20: Mark not set" };
      }
      line = p.line;
    } else {
      let pattern = b.pattern;
      if (pattern === "") {
        if (v.regs.search === null) {
          return { ok: false, error: "E35: No previous regular expression" };
        }
        pattern = v.regs.search;
      }
      v.regs.search = pattern;
      const from = b.forward ? pos(baseLine, doc.len(baseLine)) : pos(baseLine, 0);
      const p = v.searchFrom(doc, pattern, from, b.forward, 1, true);
      if (p === null) {
        return { ok: false, error: `E486: Pattern not found: ${pattern}` };
      }
      line = p.line;
    }
    line += a.offset;
    if (line < -1 || line > last) {
      return { ok: false, error: "E16: Invalid range" };
    }
    return { ok: true, data: Math.max(0, line) };
  };
  const cur = v.cursor.line;
  if (range.t === "none") {
    return { ok: true, data: null };
  }
  if (range.t === "whole") {
    return { ok: true, data: [0, last] };
  }
  if (range.t === "one") {
    const l = one(range.a, cur);
    return l.ok ? { ok: true, data: [l.data, l.data] } : l;
  }
  const x = one(range.a, cur);
  if (!x.ok) {
    return x;
  }
  const y = one(range.b, range.semi ? x.data : cur);
  if (!y.ok) {
    return y;
  }
  return { ok: true, data: x.data > y.data ? [y.data, x.data] : [x.data, y.data] };
}

function substitute(v: Vim, buf: Buffer, l1In: number, l2In: number, args: string, lastPattern: boolean): void {
  const sub = parseSubstitute(args);
  let pattern: string;
  let replacement: string;
  let global: boolean;
  if (sub.pattern !== null) {
    pattern = sub.pattern === "" || lastPattern ? (v.regs.search ?? "") : sub.pattern;
    let rep = sub.replacement ?? "";
    if (rep === "~" || rep.includes("~")) {
      const prev = v.lastSub === null ? "" : v.lastSub[1];
      rep = replaceTilde(rep, prev);
    }
    replacement = rep;
    global = sub.global;
  } else if (v.lastSub !== null) {
    const [p, r, g] = v.lastSub;
    pattern = lastPattern ? (v.regs.search ?? p) : p;
    replacement = r;
    global = sub.keepFlags ? g !== sub.global : sub.global;
  } else {
    v.message("E35: No previous regular expression");
    v.fail();
    return;
  }
  if (pattern === "") {
    v.message("E35: No previous regular expression");
    v.fail();
    return;
  }
  v.lastSub = [pattern, replacement, global];
  v.regs.search = pattern;
  const doc = new Doc(buf.rope());
  let l1 = l1In;
  let l2 = l2In;
  if (sub.count !== null) {
    l1 = l2In;
    l2 = Math.min(l2In + Math.max(1, sub.count) - 1, doc.lastLine());
  }
  const ignore = sub.ignoreCase ?? v.options.ignorecase;
  const pat = compile(pattern, ignore, v.options.smartcase && sub.ignoreCase === null, true);
  if (pat === null) {
    v.message(`E486: Pattern not found: ${pattern}`);
    v.fail();
    return;
  }
  const edits: Edit[] = [];
  let lastChanged: number | null = null;
  let count = 0;
  for (let l = l2; l >= l1; l--) {
    const line = doc.line(l);
    let out = "";
    let last = 0;
    let changed = false;
    for (const m of matchAll(pat.regex, line)) {
      out += line.slice(last, m.index);
      out += expandReplacement(replacement, Array.from(m));
      last = m.index + m[0].length;
      changed = true;
      count += 1;
      if (!global) {
        break;
      }
    }
    if (!changed) {
      continue;
    }
    out += line.slice(last);
    if (lastChanged === null) {
      lastChanged = l;
    }
    if (!sub.countOnly) {
      edits.push(edit(doc.lineStart(l), doc.len(l), out));
    }
  }
  if (lastChanged === null) {
    if (!sub.noError) {
      v.message(`E486: Pattern not found: ${pattern}`);
      v.fail();
    }
    return;
  }
  if (sub.countOnly) {
    v.message(`${String(count)} match${count === 1 ? "" : "es"} on lines`);
    return;
  }
  let lastLine = lastChanged;
  for (const e of edits) {
    for (const c of e.insert) {
      if (c === "\n") {
        lastLine++;
      }
    }
  }
  v.cursor = pos(l1, 0);
  v.apply(buf, edits);
  const after = new Doc(buf.rope());
  const ll = Math.min(lastLine, after.lastLine());
  v.cursor = pos(ll, firstNonBlankFix(after, ll));
  v.curswant = v.cursor.col;
  v.effects.push({ t: "highlight", on: true });
}

function replaceTilde(rep: string, prev: string): string {
  let out = "";
  const cs = Array.from(rep);
  for (let i = 0; i < cs.length; i++) {
    const c = cs[i] ?? "";
    if (c === "\\") {
      out += c;
      const n = cs[i + 1];
      if (n !== undefined) {
        out += n;
        i++;
      }
    } else if (c === "~") {
      out += prev;
    } else {
      out += c;
    }
  }
  return out;
}

function unescapedDelim(text: string, delim: string): number | null {
  let escaped = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (escaped) {
      escaped = false;
      continue;
    }
    if (c === "\\") {
      escaped = true;
    } else if (c === delim) {
      return i;
    }
  }
  return null;
}

export function wordLeftIn(cs: string[], at: number): number {
  let i = Math.min(at, cs.length);
  while (i > 0 && !isWordChar(cs[i - 1] ?? "")) {
    i -= 1;
  }
  while (i > 0 && isWordChar(cs[i - 1] ?? "")) {
    i -= 1;
  }
  return i;
}

export function wordRightIn(cs: string[], at: number): number {
  let i = Math.min(at, cs.length);
  while (i < cs.length && !isWordChar(cs[i] ?? "")) {
    i += 1;
  }
  while (i < cs.length && isWordChar(cs[i] ?? "")) {
    i += 1;
  }
  return i;
}

function wordLeft(rope: Rope, at: number): number {
  const from = rope.lineToChar(Math.max(0, rope.charToLine(at) - 4));
  const cs = Array.from(rope.slice(from, at));
  return from + wordLeftIn(cs, cs.length);
}

function wordRight(rope: Rope, at: number): number {
  const line = Math.min(rope.charToLine(at) + 5, rope.lenLines());
  const to = line >= rope.lenLines() ? rope.lenChars() : rope.lineToChar(line);
  const cs = Array.from(rope.slice(at, to));
  return at + wordRightIn(cs, 0);
}

function insertAt(line: CmdLine, text: string): void {
  const t = Array.from(line.text);
  const at = Math.min(line.at, t.length);
  const typed = Array.from(text);
  t.splice(at, 0, ...typed);
  line.text = t.join("");
  line.at = at + typed.length;
}

export function isPlainChar(k: Key, c: string): boolean {
  return isChar(k, c);
}
