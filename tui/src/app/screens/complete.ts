import { caret, selEq } from "../../core/editor/core";
import type { Completion, Completions } from "../../core/editor/links";
import type { Note } from "../../core/knowledge";
import { bottom, rect, right, type Rect } from "../../view/buffer";
import type { App } from "../app";
import { store, type Command } from "../event";
import { NOTE } from "./ids";

export const ROWS = 8;
export const CREATE_FAILED = "could not create this note. please retry.";

export class CompletionPopup {
  from: number;
  query: string;
  options: Completion[];
  selected = 0;
  top = 0;
  area: Rect = rect(0, 0, 0, 0);

  constructor(found: Completions) {
    this.from = found.from;
    this.query = found.query;
    this.options = found.options;
  }

  select(at: number): void {
    this.selected = Math.min(at, Math.max(0, this.options.length - 1));
    if (this.selected < this.top) {
      this.top = this.selected;
    } else if (this.selected >= this.top + ROWS) {
      this.top = this.selected + 1 - ROWS;
    }
  }

  labels(): string[] {
    return this.options.map((o) => o.label);
  }
}

function sameCompletion(a: Completion, b: Completion): boolean {
  return JSON.stringify(a) === JSON.stringify(b);
}

export function afterEdit(app: App, typed: boolean): void {
  const open = app.note;
  if (open === null || (!typed && open.completion === null)) {
    return;
  }
  const raw = open.editor.completions();
  const found = raw !== null && raw.options.length > 0 ? raw : null;
  const old = open.completion;
  open.completion = null;
  if (found !== null && old !== null && old.from === found.from) {
    const was = old.options[old.selected];
    const kept = was !== undefined && old.query === found.query ? found.options.findIndex((o) => sameCompletion(o, was)) : -1;
    const popup = new CompletionPopup(found);
    popup.select(kept === -1 ? 0 : kept);
    open.completion = popup;
  } else if (found !== null && typed) {
    open.completion = new CompletionPopup(found);
  }
}

export function settle(app: App): void {
  if (app.focus !== NOTE && app.note !== null) {
    app.note.completion = null;
  }
}

export function isOpen(app: App): boolean {
  return app.focus === NOTE && app.note !== null && app.note.completion !== null;
}

export function step(app: App, by: number): Command[] {
  const popup = app.note === null ? null : app.note.completion;
  if (popup !== null) {
    const last = Math.max(0, popup.options.length - 1);
    let next: number;
    if (by === 1 && popup.selected === last) {
      next = 0;
    } else if (by === -1 && popup.selected === 0) {
      next = last;
    } else {
      next = Math.min(Math.max(0, popup.selected + by), last);
    }
    popup.select(next);
  }
  return [];
}

export function page(app: App, down: boolean): Command[] {
  return step(app, down ? ROWS : -ROWS);
}

export function close(app: App): Command[] {
  if (app.note !== null) {
    app.note.completion = null;
  }
  return [];
}

export function accept(app: App): Command[] {
  const now = app.now;
  const open = app.note;
  if (open === null || open.completion === null) {
    return [];
  }
  const popup = open.completion;
  open.completion = null;
  const option = popup.options[popup.selected];
  if (option === undefined) {
    return [];
  }
  if (option.choice.t === "link") {
    open.editor.complete(popup.from, option.choice.target, now);
    open.dirtyAt = now;
    return [];
  }
  return [
    store({ t: "createForLink", title: option.choice.title, source: open.id, revision: open.editor.revision(), from: popup.from, head: open.editor.selection().head }),
  ];
}

export function created(app: App, note: Note, source: string, revision: number, from: number, head: number): void {
  const open = app.note;
  if (open !== null && open.id === source && open.editor.revision() === revision && selEq(open.editor.selection(), caret(head))) {
    open.editor.complete(from, note.title, app.now);
    open.dirtyAt = app.now;
  }
}

function contains(a: Rect, x: number, y: number): boolean {
  return x >= a.x && x < right(a) && y >= a.y && y < bottom(a);
}

export function click(app: App, column: number, row: number): Command[] | null {
  const popup = app.note === null ? null : app.note.completion;
  if (popup === null) {
    return null;
  }
  if (!contains(popup.area, column, row)) {
    close(app);
    return null;
  }
  const at = popup.top + (row - popup.area.y);
  if (at >= popup.options.length) {
    return [];
  }
  popup.select(at);
  return accept(app);
}

export function wheel(app: App, column: number, row: number, down: boolean): Command[] | null {
  const popup = app.note === null ? null : app.note.completion;
  if (popup === null || !contains(popup.area, column, row)) {
    return null;
  }
  return step(app, down ? 1 : -1);
}
