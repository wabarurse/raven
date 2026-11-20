import type { Mode } from "../../core/editor/core";
import { shareIcon } from "../../core/icons";
import { strWidth } from "../../core/text";
import type { Theme } from "../../view/theme";
import type { App } from "../app";
import { modeLabel } from "../keymap/types";
import { READ_ONLY, readOnly } from "../notelock";
import { isTop, top } from "../shell/pages";
import { confirmQuestion, pendingShown, type ToastKind } from "../shell/state";
import { isOpen as completionOpen } from "./complete";
import * as vim from "../vim/session";

export const BACK = "‹ notes";
export const GAP = "  ";

export function viewModeLabel(mode: Mode): string {
  return mode === "live" ? "live preview" : mode === "source" ? "source mode" : "reading";
}

export function noteFields(app: App): string[] {
  const open = app.note;
  if (open === null) {
    return [];
  }
  return [`${app.index.backlinks(open.id)} backlinks`, viewModeLabel(open.editor.mode()), `${open.editor.wordCount()} words`];
}

export function statusLeft(app: App): string {
  const popup = app.shell.popup;
  if (popup !== null) {
    return popup.t === "help" ? "HELP" : popup.t === "share" ? "SHARE" : `PEEK${GAP}${popup.title}`;
  }
  const editor = vim.active(app);
  const pending = editor ? vim.showcmd(app) : pendingShown(app.shell.pending);
  const page = top(app);
  let out: string;
  if (editor) {
    out = vim.label(vim.mode(app));
  } else if ((page.t === "viewer" || page.t === "hnote") && app.mode() !== "visual") {
    out = "VIEW";
  } else {
    out = modeLabel(app.mode());
  }
  if (page.t === "list") {
    const count = app.list.rows.length;
    if (count > 0) {
      out += `${GAP}${app.list.selected + 1}/${count}`;
    }
    const bl = app.list.backlinks;
    if (bl !== null) {
      out += `${GAP}→ ${bl.title === "" ? "untitled" : bl.title}`;
    }
    const filter = app.list.filter.trim();
    if (filter !== "" && app.shell.row.input === null) {
      out += `${GAP}/${filter}`;
    }
  } else if (page.t === "editor") {
    const open = app.note;
    if (open !== null) {
      const rope = open.editor.rope();
      const head = Math.min(app.vim.engine.cursorOffset(open.editor), rope.lenChars());
      const line = rope.charToLine(head);
      out += `${GAP}ln ${line + 1}, col ${head - rope.lineToChar(line) + 1}`;
    }
  } else if (page.t === "graph") {
    out = app.attachHooks.graphStatusLeft(app);
  }
  if (pending !== "") {
    out += `${GAP}${pending}`;
  }
  return out;
}

export function hints(app: App): string[] {
  const input = app.shell.row.input;
  if (input !== null) {
    return input.kind === "command" ? ["⏎ run", "Tab complete", "↑ history", "Esc cancel"] : ["⏎ keep", "Esc clear"];
  }
  if (app.shell.confirm !== null) {
    return ["y yes", "any other key no"];
  }
  const popup = app.shell.popup;
  if (popup !== null) {
    if (popup.t === "help") {
      return ["↑↓ scroll", "Esc close"];
    }
    if (popup.t === "share") {
      return ["j/k move", "⏎ choose", "p public/private", "o open", "e export", "Esc close"];
    }
    return ["j/k scroll", "Esc close"];
  }
  const line = vim.cmdline(app);
  if (line !== null) {
    return line[0] === ":" ? ["Tab completes", "⏎ run", "Esc cancel"] : ["⏎ find", "Esc cancel"];
  }
  const page = top(app);
  if (page.t === "list") {
    if (app.list.mode === "notes") {
      return ["/ search", "⏎ open", "A new", "M graph", "Tab hnotes", "? help"];
    }
    return app.list.mode === "hnotes" ? ["/ search", "⏎ pages", "Tab notes", "? help"] : ["⏎ restore", "dd delete forever", "q back"];
  }
  if (page.t === "editor") {
    const m = vim.mode(app);
    if (m.t === "insert" && completionOpen(app)) {
      return ["[[ completion: ⏎ accept", "Ctrl-N/P"];
    }
    if (m.t === "insert" || m.t === "replace") {
      return [...noteFields(app), "Esc normal", "Ctrl-B bold", "Ctrl-K link"];
    }
    if (m.t === "visual" || m.t === "visualLine" || m.t === "visualBlock") {
      return ["d delete", "y copy", "R refine", "Ctrl-B bold", "Esc normal"];
    }
    return [...noteFields(app), "R refine", "gd follow", "⏎ open", "Q back", "? help"];
  }
  if (page.t === "graph") {
    return app.attachHooks.graphHints(app);
  }
  return page.t === "hnote" ? app.attachHooks.hnoteHints(app) : app.attachHooks.viewerHints(app);
}

export function fitted(items: string[], room: number): string {
  for (let shown = items.length; ; shown--) {
    const text = items.slice(0, shown).join(GAP);
    if (strWidth(text) <= room || shown === 0) {
      return text;
    }
  }
}

export function message(app: App): [string, ToastKind] | null {
  if (app.shell.confirm !== null) {
    return [confirmQuestion(app.shell.confirm), "info"];
  }
  const toast = app.shell.toasts[app.shell.toasts.length - 1];
  if (toast !== undefined) {
    return [toast.text, toast.kind];
  }
  if (isTop(app, "editor") && readOnly(app)) {
    return [READ_ONLY, "error"];
  }
  return app.notice === null ? null : [app.notice, "error"];
}

export function toastColour(theme: Theme, kind: ToastKind): number {
  return kind === "error" ? theme.danger : kind === "success" ? theme.accent : theme.muted;
}

export function headerTitle(app: App): string {
  const open = app.note;
  const raw = open === null ? "" : open.title;
  const title = raw === "" ? "untitled" : raw;
  if (isTop(app, "editor") && open !== null) {
    const isPublic = app.notes.some((n) => n.id === open.id && n.isPublic);
    return `${shareIcon(isPublic)} ${title}`;
  }
  return title;
}
