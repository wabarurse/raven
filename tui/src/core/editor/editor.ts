import { graphemes } from "../graphemes";
import { charLen } from "../rope";
import { INDENT_UNIT, caret, selEmpty, selFrom, selTo } from "./core";
import type { EditKind, Selection } from "./history";
import { normalizeNewlines } from "./history";
import { checkboxRange } from "./inline";
import { isListLine } from "./scan";
import { EditorText, setEditorFactory } from "./text";
import type { Follow } from "./links";
import { actionEdits, outcome, type Action, type Motion, type Outcome, type PastedLink } from "./types";

function closerFor(open: string): string | null {
  switch (open) {
    case "(":
      return ")";
    case "[":
      return "]";
    case "{":
      return "}";
    case "'":
      return "'";
    case '"':
      return '"';
    default:
      return null;
  }
}

const CLOSE_BEFORE = ")]}:;>";

type Category = "word" | "space" | "other";

function categorize(c: string): Category {
  if (/^\s$/u.test(c)) {
    return "space";
  }
  if (/^[\p{L}\p{N}_]$/u.test(c)) {
    return "word";
  }
  return "other";
}

function isWs(c: string | null | undefined): boolean {
  return c !== null && c !== undefined && /^\s$/u.test(c);
}

export class Editor extends EditorText {
  constructor(text: string) {
    super(text);
  }

  applyAction(action: Action, nowMs: number): Outcome {
    const revision = this.rev;
    let clipboard: string | null = null;
    let pasted: PastedLink | null = null;
    let keepView = false;
    const reading = this.editorMode === "reading";
    if (reading && actionEdits(action)) {
      return outcome();
    }
    const mayCloseFence = !(action.t === "undo" || action.t === "redo" || action.t === "click");
    if (this.tableAction(action, nowMs)) {
      this.ensureCaretVisible();
      this.refreshFind();
      return { ...outcome(), changed: this.rev !== revision };
    }
    const forward = action.t === "move" && ["right", "down", "wordRight", "pageDown", "lineEnd"].includes(action.motion);
    const moves = action.t === "move" && !action.extend;
    let dragFrom: number | null = null;
    if (action.t === "drag" && this.editingCell() !== null) {
      dragFrom = this.sel.anchor;
    }
    let clicked: number | null = null;
    switch (action.t) {
      case "insert":
        this.insertChar(action.c, nowMs);
        break;
      case "paste":
        this.pendingClosers = [];
        pasted = this.pasteAppLink(action.text, nowMs);
        if (pasted === null && action.text !== "") {
          this.replaceSelection(normalizeNewlines(action.text), "other", nowMs);
        }
        break;
      case "newline":
      case "softBreak":
        this.pendingClosers = [];
        if (!this.newlineContinueMarkup(nowMs)) {
          this.newlineAndIndent(nowMs);
        }
        break;
      case "format":
        this.format(action.format, nowMs);
        break;
      case "toggleTask":
        this.toggleTask(nowMs);
        break;
      case "exitCodeBlock":
        this.exitCodeBlock(nowMs);
        break;
      case "backspace":
        this.backspace(nowMs);
        break;
      case "delete":
        this.pendingClosers = [];
        if (selEmpty(this.sel)) {
          this.deleteRange(this.sel.head, this.step(this.sel.head, true), "deleteForward", nowMs);
        } else {
          this.replaceSelection("", "other", nowMs);
        }
        break;
      case "backspaceWord":
        this.pendingClosers = [];
        if (selEmpty(this.sel)) {
          this.deleteRange(this.wordStep(this.sel.head, false), this.sel.head, "other", nowMs);
        } else {
          this.replaceSelection("", "other", nowMs);
        }
        break;
      case "deleteWord":
        this.pendingClosers = [];
        if (selEmpty(this.sel)) {
          this.deleteRange(this.sel.head, this.wordStep(this.sel.head, true), "other", nowMs);
        } else {
          this.replaceSelection("", "other", nowMs);
        }
        break;
      case "indent":
        this.indent(nowMs);
        break;
      case "outdent":
        this.outdent(nowMs);
        break;
      case "move":
        if (!action.extend && reading) {
          const page = Math.max(2, this.height) - 1;
          switch (action.motion) {
            case "up":
              this.scrollBy(-1);
              break;
            case "down":
              this.scrollBy(1);
              break;
            case "pageUp":
              this.scrollBy(-page);
              break;
            case "pageDown":
              this.scrollBy(page);
              break;
            case "docStart":
              this.scrollBy(-2147483647);
              break;
            case "docEnd":
              this.scrollBy(2147483647);
              break;
            default:
              break;
          }
          keepView = true;
        } else {
          this.moveCaret(action.motion, action.extend);
        }
        break;
      case "selectAll":
        this.sel = { anchor: 0, head: this.doc.lenChars() };
        this.stickEnd = false;
        this.afterMotion(false);
        keepView = true;
        break;
      case "undo":
        this.editorUndo();
        this.afterMotion(false);
        this.stickEnd = false;
        break;
      case "redo":
        this.editorRedo();
        this.afterMotion(false);
        this.stickEnd = false;
        break;
      case "copy":
        clipboard = this.clipboardText();
        keepView = true;
        break;
      case "cut":
        this.pendingClosers = [];
        clipboard = this.clipboardText();
        if (selEmpty(this.sel)) {
          const line = this.doc.charToLine(this.sel.head);
          const start = this.lineStart(line);
          const end = Math.min(start + this.lineLen(line) + 1, this.doc.lenChars());
          this.deleteRange(start, end, "other", nowMs);
        } else {
          this.replaceSelection("", "other", nowMs);
        }
        break;
      case "click": {
        const hit = this.hitAtCell(action.x, action.y);
        if (hit.checkbox !== null && !action.extend) {
          const [checked, from, to] = hit.checkbox;
          this.flipCheckbox(checked, from, to, nowMs);
          this.refreshFind();
          return { ...outcome(), changed: true };
        }
        if (hit.embed !== null && !action.extend) {
          const note = hit.embed.note;
          const follow: Follow | null = note === null ? null : { t: "note", id: note, offset: null };
          return { ...outcome(), follow };
        }
        if (hit.link !== null && !action.extend && action.count === 1) {
          return { ...outcome(), follow: this.follow(hit.link) };
        }
        const at = hit.offset;
        keepView = reading;
        if (action.count === 1 && action.extend) {
          this.sel = { anchor: this.sel.anchor, head: at };
        } else if (action.count === 1) {
          this.sel = caret(at);
        } else if (action.count === 2) {
          this.sel = this.wordAround(at);
        } else {
          const line = this.doc.charToLine(at);
          const start = this.lineStart(line);
          this.sel = { anchor: start, head: Math.min(start + this.lineLen(line) + 1, this.doc.lenChars()) };
        }
        this.stickEnd = hit.sticks && action.count === 1;
        this.afterMotion(false);
        clicked = action.count > 1 ? at : null;
        break;
      }
      case "drag": {
        if (action.y < 0) {
          this.scrollBy(-1);
        } else if (action.y >= this.height) {
          this.scrollBy(1);
        }
        const hit = this.hitAtCell(action.x, Math.min(Math.max(action.y, 0), this.height - 1));
        this.sel = { anchor: this.sel.anchor, head: hit.offset };
        this.stickEnd = hit.sticks;
        this.afterMotion(false);
        keepView = true;
        break;
      }
      case "scroll":
        this.scrollBy(action.rows);
        keepView = true;
        break;
    }
    if (this.rev !== revision && mayCloseFence) {
      this.autoCloseFence(nowMs);
    }
    if (moves && !reading) {
      this.snapIntoCell(forward);
    }
    const anchor = clicked ?? dragFrom;
    if (anchor !== null) {
      this.keepInCell(anchor);
    }
    if (!keepView) {
      this.ensureCaretVisible();
    }
    this.refreshFind();
    return { changed: this.rev !== revision, clipboard, follow: null, pasted };
  }

  private newlineAndIndent(now: number): void {
    const from = selFrom(this.sel);
    const to = selTo(this.sel);
    const line = this.doc.charToLine(from);
    const start = this.lineStart(line);
    const cs = Array.from(this.lineText(line));
    const col = from - start;
    let n = 0;
    while (cs[n] === " " || cs[n] === "\t") {
      n++;
    }
    const indent = cs.slice(0, n).join("");
    let deleteFrom = from;
    if (col > 0 && col < 100 && cs.slice(0, col).every((c) => isWs(c))) {
      deleteFrom = start;
    }
    let deleteTo = to;
    if (this.doc.charToLine(to) === line) {
      const end = start + cs.length;
      while (deleteTo < end && isWs(cs[deleteTo - start])) {
        deleteTo++;
      }
    }
    const insert = `\n${indent}`;
    this.edit([[deleteFrom, deleteTo - deleteFrom, insert]], caret(deleteFrom + charLen(insert)), "other", now);
  }

  private insertChar(c: string, now: number): void {
    const sel = { ...this.sel };
    const closer = closerFor(c);
    if (!selEmpty(sel)) {
      this.pendingClosers = [];
      if (closer !== null) {
        this.edit([[selTo(sel), 0, closer], [selFrom(sel), 0, c]], { anchor: sel.anchor + 1, head: sel.head + 1 }, "other", now);
      } else {
        this.replaceSelection(c, "type", now);
      }
      return;
    }
    const next = this.charAt(sel.head);
    if (this.pendingClosers[this.pendingClosers.length - 1] === c && next === c) {
      this.pendingClosers.pop();
      this.sel = caret(sel.head + 1);
      this.stickEnd = false;
      this.goalCol = null;
      return;
    }
    if (closer !== null) {
      const prev = sel.head > 0 ? this.charAt(sel.head - 1) : null;
      const room = next === null || isWs(next) || CLOSE_BEFORE.includes(next);
      const quoteInWord = closer === c && prev !== null && categorize(prev) === "word";
      if (room && !quoteInWord) {
        this.edit([[sel.head, 0, c + closer]], caret(sel.head + 1), "type", now);
        this.pendingClosers.push(closer);
        return;
      }
    }
    this.replaceSelection(c, "type", now);
  }

  private backspace(now: number): void {
    if (!selEmpty(this.sel)) {
      this.pendingClosers = [];
      this.replaceSelection("", "other", now);
      return;
    }
    const head = this.sel.head;
    if (head === 0) {
      return;
    }
    if (this.deleteMarkupBackward(now)) {
      return;
    }
    const prev = this.charAt(head - 1);
    const close = prev === null ? null : closerFor(prev);
    if (close !== null && this.charAt(head) === close) {
      if (this.pendingClosers[this.pendingClosers.length - 1] === close) {
        this.pendingClosers.pop();
      }
      this.edit([[head - 1, 2, ""]], caret(head - 1), "backspace", now);
      return;
    }
    const line = this.doc.charToLine(head);
    const col = head - this.lineStart(line);
    const leading = Array.from(this.lineText(line)).slice(0, col);
    const from = col > 0 && leading.every((ch) => ch === " ") ? head - (((col - 1) % INDENT_UNIT.length) + 1) : this.step(head, false);
    this.deleteRange(from, head, "backspace", now);
  }

  deleteRange(from: number, to: number, kind: EditKind, now: number): void {
    if (from < to) {
      this.edit([[from, to - from, ""]], caret(from), kind, now);
    }
  }

  private indent(now: number): void {
    this.pendingClosers = [];
    const sel = { ...this.sel };
    const first = this.doc.charToLine(selFrom(sel));
    const last = this.doc.charToLine(selTo(sel));
    if (first === last && !isListLine(this.lineText(first))) {
      this.replaceSelection(INDENT_UNIT, "other", now);
      return;
    }
    const unit = INDENT_UNIT.length;
    const after: Selection = { ...sel };
    const changes: Array<[number, number, string]> = [];
    for (let line = last; line >= first; line--) {
      const start = this.lineStart(line);
      changes.push([start, 0, INDENT_UNIT]);
      if (after.anchor >= start) {
        after.anchor += unit;
      }
      if (after.head >= start) {
        after.head += unit;
      }
    }
    this.edit(changes, after, "other", now);
  }

  private outdent(now: number): void {
    this.pendingClosers = [];
    const sel = { ...this.sel };
    const first = this.doc.charToLine(selFrom(sel));
    const last = this.doc.charToLine(selTo(sel));
    const after: Selection = { ...sel };
    const changes: Array<[number, number, string]> = [];
    for (let line = last; line >= first; line--) {
      const text = this.lineText(line);
      let remove: number;
      if (text.startsWith("\t")) {
        remove = 1;
      } else {
        remove = 0;
        while (remove < INDENT_UNIT.length && text[remove] === " ") {
          remove++;
        }
      }
      if (remove === 0) {
        continue;
      }
      const start = this.lineStart(line);
      changes.push([start, remove, ""]);
      const adjust = (p: number): number => (p >= start + remove ? p - remove : p > start ? start : p);
      after.anchor = adjust(after.anchor);
      after.head = adjust(after.head);
    }
    if (changes.length > 0) {
      this.edit(changes, after, "other", now);
    }
  }

  private clipboardText(): string {
    const text = this.selectedText();
    if (text !== null) {
      return text;
    }
    return `${this.lineText(this.doc.charToLine(this.sel.head))}\n`;
  }

  private skipBox(pos: number, forward: boolean): number {
    if (this.editorMode !== "live") {
      return pos;
    }
    const line = this.doc.charToLine(pos);
    const r = this.record(line);
    const mayHold = r.kind.t === "task" || (r.kind.t === "quote" && r.depth > 0);
    if (!mayHold) {
      return pos;
    }
    const start = this.lineStart(line);
    const box = checkboxRange(this.lineText(line));
    if (box !== null && pos > start + box[0] && pos < start + box[1]) {
      return start + (forward ? box[1] : box[0]);
    }
    return pos;
  }

  step(pos: number, forward: boolean): number {
    return this.skipBox(this.stepGrapheme(pos, forward), forward);
  }

  private stepGrapheme(pos: number, forward: boolean): number {
    const line = this.doc.charToLine(pos);
    const start = this.lineStart(line);
    const col = pos - start;
    const text = this.lineText(line);
    if (forward) {
      if (col >= this.lineLen(line)) {
        return Math.min(pos + 1, this.doc.lenChars());
      }
      let at = 0;
      for (const g of graphemes(text)) {
        at += charLen(g);
        if (at > col) {
          return start + at;
        }
      }
      return start + at;
    }
    if (col === 0) {
      return Math.max(0, pos - 1);
    }
    let at = 0;
    for (const g of graphemes(text)) {
      const next = at + charLen(g);
      if (next >= col) {
        return start + at;
      }
      at = next;
    }
    return start + at;
  }

  wordStep(pos: number, forward: boolean): number {
    const line = this.doc.charToLine(pos);
    const start = this.lineStart(line);
    const cs = Array.from(this.lineText(line));
    let col = pos - start;
    if ((forward && col >= cs.length) || (!forward && col === 0)) {
      return this.step(pos, forward);
    }
    let category: Category = "space";
    for (;;) {
      const next = forward ? cs[col] : col > 0 ? cs[col - 1] : undefined;
      if (next === undefined) {
        break;
      }
      const thisCat = categorize(next);
      if (category === "space") {
        category = thisCat;
      } else if (thisCat !== category) {
        break;
      }
      col += forward ? 1 : -1;
    }
    return this.skipBox(start + col, forward);
  }

  private wordAround(pos: number): Selection {
    const line = this.doc.charToLine(pos);
    const start = this.lineStart(line);
    const cs = Array.from(this.lineText(line));
    if (cs.length === 0) {
      return caret(pos);
    }
    const at = Math.min(pos - start, cs.length - 1);
    const category = categorize(cs[at] ?? "");
    let from = at;
    while (from > 0 && categorize(cs[from - 1] ?? "") === category) {
      from--;
    }
    let to = at;
    while (to + 1 < cs.length && categorize(cs[to + 1] ?? "") === category) {
      to++;
    }
    return { anchor: start + from, head: start + to + 1 };
  }

  private lineBoundaryBackward(head: number): number {
    const [at] = this.locate(head, this.stickEnd);
    const lineFrom = this.lineStart(at.line);
    const layout = this.layout(at.line);
    let target = lineFrom + (at.row === 0 ? 0 : layout.row(at.row).start);
    if (target === head) {
      target = lineFrom;
    }
    if (target === lineFrom) {
      let indent = 0;
      const cs = Array.from(this.lineText(at.line));
      while (indent < cs.length && isWs(cs[indent])) {
        indent++;
      }
      if (indent > 0 && head !== lineFrom + indent) {
        target = lineFrom + indent;
      }
    }
    return target;
  }

  private moveCaret(motion: Motion, extend: boolean): void {
    const sel = { ...this.sel };
    const vertical = motion === "up" || motion === "down" || motion === "pageUp" || motion === "pageDown";
    let sticks = false;
    let head: number;
    switch (motion) {
      case "left":
        head = !extend && !selEmpty(sel) ? selFrom(sel) : this.step(sel.head, false);
        break;
      case "right":
        head = !extend && !selEmpty(sel) ? selTo(sel) : this.step(sel.head, true);
        break;
      case "wordLeft":
        head = this.wordStep(sel.head, false);
        break;
      case "wordRight":
        head = this.wordStep(sel.head, true);
        break;
      case "docStart":
        head = 0;
        break;
      case "docEnd":
        head = this.doc.lenChars();
        break;
      case "lineStart":
        head = this.lineBoundaryBackward(sel.head);
        break;
      case "lineEnd": {
        const [at] = this.locate(sel.head, this.stickEnd);
        const [offset, atWrap] = this.offsetInRow(at, Number.MAX_SAFE_INTEGER);
        if (offset === sel.head && atWrap) {
          head = this.lineStart(at.line) + this.lineLen(at.line);
        } else {
          sticks = atWrap;
          head = offset;
        }
        break;
      }
      default: {
        const [at, col] = this.locate(sel.head, this.stickEnd);
        if (this.goalCol === null) {
          this.goalCol = col;
        }
        const goal = this.goalCol;
        const page = Math.max(2, this.height) - 1;
        const rows = motion === "up" ? -1 : motion === "down" ? 1 : motion === "pageUp" ? -page : page;
        const target = this.caretRowOffset(at, rows);
        if (target.line === at.line && target.row === at.row) {
          head = rows < 0 ? 0 : this.doc.lenChars();
        } else {
          if (motion === "pageUp" || motion === "pageDown") {
            this.scrollBy(rows);
          }
          const [offset, atWrap] = this.offsetInRow(target, goal);
          sticks = atWrap;
          head = offset;
        }
      }
    }
    if (!vertical) {
      head = this.skipFolds(head, head > sel.head);
    }
    this.sel = extend ? { anchor: sel.anchor, head } : caret(head);
    this.stickEnd = sticks;
    this.afterMotion(vertical);
  }
}

setEditorFactory((text) => new Editor(text));
