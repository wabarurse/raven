import { TABLE_MENU } from "../../core/editor/table";
import type { App } from "../app";
import type { Command } from "../event";
import { isControlChar } from "../keys";
import { completeLine, completeName, runLine } from "../commands/ex";
import { setFilter as graphFilter } from "../graph/filter";
import { COMMAND_ROW, GRAPH, LIST, type ScreenId } from "../screens/ids";
import { commitFilter, setFilter as listFilter } from "../screens/list";
import { noPending } from "./state";
import { pageScreen, top } from "./pages";
import type { RowInput, RowKind } from "./rowState";

const HISTORY = 50;

export function open(app: App, kind: RowKind): Command[] {
  const back = app.focus === COMMAND_ROW ? LIST : app.focus;
  app.shell.row.input = { kind, text: "", back };
  app.shell.row.browsing = null;
  app.shell.pending = noPending();
  app.focus = COMMAND_ROW;
  if (kind === "search") {
    return search(app, back, "");
  }
  return [];
}

function search(app: App, page: ScreenId, text: string): Command[] {
  return page === GRAPH ? graphFilter(app, text) : listFilter(app, text);
}

export function openWith(app: App, kind: RowKind, text: string): Command[] {
  const commands = open(app, kind);
  const input = app.shell.row.input;
  if (input !== null) {
    input.text = text;
  }
  return commands;
}

function close(app: App): RowInput | null {
  const input = app.shell.row.input;
  if (input === null) {
    return null;
  }
  app.shell.row.input = null;
  app.setFocus(input.back);
  if (app.focus === COMMAND_ROW) {
    app.focus = pageScreen(top(app));
  }
  return input;
}

function changed(app: App): Command[] {
  const input = app.shell.row.input;
  if (input !== null && input.kind === "search") {
    return search(app, input.back, input.text);
  }
  return [];
}

export function typeText(app: App, text: string): Command[] {
  const input = app.shell.row.input;
  if (input === null) {
    return [];
  }
  input.text += [...text].filter((c) => !isControlChar(c)).join("");
  return changed(app);
}

export function erase(app: App): Command[] {
  const input = app.shell.row.input;
  if (input === null) {
    return [];
  }
  const cs = [...input.text];
  if (cs.length === 0) {
    return cancel(app);
  }
  cs.pop();
  input.text = cs.join("");
  return changed(app);
}

function isWordChar(c: string): boolean {
  return /^[\p{L}\p{N}_]$/u.test(c);
}

export function eraseWord(app: App): Command[] {
  const input = app.shell.row.input;
  if (input === null) {
    return [];
  }
  const t = [...input.text];
  while (t.length > 0 && t[t.length - 1] === " ") {
    t.pop();
  }
  const last = t[t.length - 1];
  const word = last !== undefined && isWordChar(last);
  for (let c = t[t.length - 1]; c !== undefined && c !== " " && isWordChar(c) === word; c = t[t.length - 1]) {
    t.pop();
  }
  input.text = t.join("");
  return changed(app);
}

export function clear(app: App): Command[] {
  const input = app.shell.row.input;
  if (input === null) {
    return [];
  }
  input.text = "";
  return changed(app);
}

export function cancel(app: App): Command[] {
  const input = close(app);
  if (input !== null && input.kind === "search") {
    return search(app, input.back, "");
  }
  return [];
}

export function accept(app: App): Command[] {
  const input = close(app);
  if (input === null) {
    return [];
  }
  if (input.kind === "search") {
    if (input.back !== GRAPH) {
      commitFilter(app);
    }
    return [];
  }
  const line = input.text.trim();
  if (line === "") {
    return [];
  }
  const history = app.shell.row.history.filter((old) => old !== line);
  history.push(line);
  if (history.length > HISTORY) {
    history.shift();
  }
  app.shell.row.history = history;
  return runLine(app, line);
}

export function browse(app: App, older: boolean): Command[] {
  const row = app.shell.row;
  const input = row.input;
  if (input === null || input.kind !== "command" || row.history.length === 0) {
    return [];
  }
  const last = row.history.length - 1;
  const at = row.browsing;
  if (at === null) {
    row.browsing = older ? last : null;
  } else if (older) {
    row.browsing = Math.max(0, at - 1);
  } else {
    row.browsing = at >= last ? null : at + 1;
  }
  input.text = row.browsing === null ? "" : (row.history[row.browsing] ?? "");
  return [];
}

export function complete(app: App): Command[] {
  const input = app.shell.row.input;
  if (input === null || input.kind !== "command") {
    return [];
  }
  if (input.text.startsWith("table ")) {
    const typed = input.text.slice("table ".length);
    const found = TABLE_MENU.find((label) => label.startsWith(typed) && label !== typed);
    if (found !== undefined) {
      input.text = `table ${found}`;
    }
    return [];
  }
  if (input.text.includes(" ")) {
    const line = completeLine(app, input.text);
    if (line !== null) {
      input.text = line;
    }
    return [];
  }
  const name = completeName(input.text);
  if (name !== null) {
    input.text = name;
  }
  return [];
}
