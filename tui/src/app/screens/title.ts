import { charWidth, strWidth } from "../../core/text";
import { BOLD, style, type Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import { fit } from "../../view/widgets";
import type { App } from "../app";
import { store, type Command } from "../event";
import { isControlChar } from "../keys";
import { NOTE, TITLE } from "./ids";
import { top, pageScreen } from "../shell/pages";
import { insertIfEmpty } from "../vim/session";

export const PLACEHOLDER = "note title";
export const RENAME_FAILED = "could not rename this note. please retry.";

export type TitleKey = "left" | "right" | "home" | "end" | "backspace" | "delete" | "selectAll" | "type" | "undo" | "redo";

export type Draft = {
  id: string;
  text: string;
  caret: number;
  selected: boolean;
  undo: [string, number][];
  redo: [string, number][];
  lastEdit: TitleKey | null;
};

export class TitleState {
  draft: Draft | null = null;
}

function step(draft: Draft, kind: TitleKey): void {
  if (draft.lastEdit !== kind) {
    draft.undo.push([draft.text, draft.caret]);
  }
  draft.redo = [];
  draft.lastEdit = kind;
}

function chars(text: string): string[] {
  return [...text];
}

function begin(app: App, caret: number | null): Command[] {
  const open = app.note;
  if (open === null) {
    return [];
  }
  const text = open.title;
  const len = chars(text).length;
  app.title.draft = {
    id: open.id,
    caret: caret === null ? len : Math.min(caret, len),
    selected: caret === null && len > 0,
    text,
    undo: [],
    redo: [],
    lastEdit: null,
  };
  app.setFocus(TITLE);
  return [];
}

export function rename(app: App): Command[] {
  return begin(app, null);
}

export function click(app: App, column: number, area: Rect): Command[] {
  const open = app.note;
  if (open === null) {
    return [];
  }
  let cells = Math.max(0, column - area.x);
  let caret = 0;
  for (const c of open.title) {
    const width = charWidth(c);
    if (cells < Math.max(1, Math.ceil(width / 2))) {
      break;
    }
    cells = Math.max(0, cells - width);
    caret += 1;
  }
  return begin(app, caret);
}

export function commit(app: App): Command[] {
  app.setFocus(NOTE);
  insertIfEmpty(app);
  return [];
}

export function cancel(app: App): Command[] {
  app.title.draft = null;
  app.setFocus(NOTE);
  return [];
}

export function settle(app: App): Command[] {
  if (app.focus === TITLE && app.note !== null) {
    return [];
  }
  const draft = app.title.draft;
  if (draft === null) {
    return [];
  }
  app.title.draft = null;
  if (app.focus === TITLE) {
    app.focus = pageScreen(top(app));
  }
  const current = app.notes.find((n) => n.id === draft.id);
  if (current === undefined || draft.text === current.title) {
    return [];
  }
  const commands = app.note !== null && app.note.id === draft.id ? app.flushDraft() : [];
  commands.push(store({ t: "rename", id: draft.id, title: draft.text }));
  return commands;
}

export function key(app: App, k: TitleKey): Command[] {
  const draft = app.title.draft;
  if (draft === null) {
    return [];
  }
  const len = chars(draft.text).length;
  if (k === "undo" || k === "redo") {
    const from = k === "undo" ? draft.undo : draft.redo;
    const to = k === "undo" ? draft.redo : draft.undo;
    const popped = from.pop();
    if (popped !== undefined) {
      to.push([draft.text, draft.caret]);
      draft.text = popped[0];
      draft.caret = popped[1];
      draft.selected = false;
    }
    draft.lastEdit = null;
    return [];
  }
  const edits = (k === "backspace" || k === "delete") && (draft.selected || (k === "backspace" && draft.caret > 0) || (k === "delete" && draft.caret < len));
  if (edits) {
    step(draft, draft.selected ? "selectAll" : k);
  } else {
    draft.lastEdit = null;
  }
  const wasSelected = draft.selected;
  draft.selected = false;
  const cs = chars(draft.text);
  if (k === "left") {
    draft.caret = wasSelected ? 0 : Math.max(0, draft.caret - 1);
  } else if (k === "right") {
    draft.caret = wasSelected ? len : Math.min(draft.caret + 1, len);
  } else if (k === "home") {
    draft.caret = 0;
  } else if (k === "end") {
    draft.caret = len;
  } else if (k === "selectAll") {
    draft.selected = len > 0;
    draft.caret = len;
  } else if ((k === "backspace" || k === "delete") && wasSelected) {
    draft.text = "";
    draft.caret = 0;
  } else if (k === "backspace") {
    if (draft.caret > 0) {
      draft.caret -= 1;
      cs.splice(draft.caret, 1);
      draft.text = cs.join("");
    }
  } else if (k === "delete") {
    if (draft.caret < len) {
      cs.splice(draft.caret, 1);
      draft.text = cs.join("");
    }
  }
  return [];
}

export function text(app: App, input: string): Command[] {
  const draft = app.title.draft;
  if (draft === null) {
    return [];
  }
  const typed = chars(input).filter((c) => !isControlChar(c)).join("");
  const count = chars(typed).length;
  if (count === 0) {
    return [];
  }
  if (draft.selected || count > 1) {
    draft.lastEdit = null;
  }
  step(draft, "type");
  if (count > 1) {
    draft.lastEdit = null;
  }
  if (draft.selected) {
    draft.selected = false;
    draft.text = "";
    draft.caret = 0;
  }
  const cs = chars(draft.text);
  cs.splice(draft.caret, 0, typed);
  draft.text = cs.join("");
  draft.caret += count;
  return [];
}

export function render(app: App, frame: Frame, area: Rect): void {
  const open = app.note;
  if (open === null || area.height === 0 || area.width === 0) {
    return;
  }
  const theme = app.theme;
  const base = style({ fg: theme.text, bg: theme.bg, add: BOLD });
  const width = area.width;
  const buffer = frame.buffer;
  buffer.setStyle({ ...area, height: 1 }, base);
  const draft = app.title.draft;
  if (draft === null || draft.id !== open.id || app.focus !== TITLE) {
    const shown = open.title === "" ? "untitled" : open.title;
    buffer.setStringn(area.x, area.y, fit(shown, width), width, base);
    return;
  }
  if (draft.text === "") {
    buffer.setStringn(area.x, area.y, PLACEHOLDER, width, { ...base, fg: theme.muted });
    frame.setCursor(area.x, area.y);
    return;
  }
  const cs = chars(draft.text);
  let skip = 0;
  let caretCells = strWidth(cs.slice(0, draft.caret).join(""));
  while (caretCells >= width && skip < cs.length) {
    caretCells -= charWidth(cs[skip] ?? "");
    skip += 1;
  }
  const s = draft.selected ? { ...base, bg: theme.selection } : base;
  buffer.setStringn(area.x, area.y, cs.slice(skip).join(""), width, s);
  frame.setCursor(area.x + caretCells, area.y);
}
