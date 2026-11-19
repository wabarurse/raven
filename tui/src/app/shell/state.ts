import type { UndoHistory } from "../../core/editor/history";
import type { Note } from "../../core/knowledge";
import { systemZone, UTC, type Zone } from "../../core/time";
import type { Chord } from "../keymap/chord";
import type { ScreenId } from "../screens/ids";
import type { Open } from "../screens/open";
import { RowState } from "./rowState";

export type Page = { t: "list" } | { t: "editor" } | { t: "graph" } | { t: "hnote"; id: string } | { t: "viewer" };

export function samePage(a: Page, b: Page): boolean {
  if (a.t === "hnote") {
    return b.t === "hnote" && a.id === b.id;
  }
  return a.t === b.t;
}

export function pageName(p: Page): string {
  if (p.t === "list") {
    return "notes";
  }
  return p.t;
}

export type ToastKind = "success" | "error" | "info";

export type Toast = { kind: ToastKind; text: string; until: number };

export type Clock = { wallBase: number; zone: Zone };

export function systemClock(wallBase: number): Clock {
  return { wallBase, zone: systemZone };
}

export function wall(clock: Clock, now: number): number {
  return clock.wallBase + now;
}

export type Position = { anchor: number; head: number; scrollTop: number };

export type PopupHelp = { t: "help"; scroll: number; page: ScreenId };
export type PopupPeek = { t: "peek"; title: string; lines: string[]; scroll: number };

export type Popup = PopupHelp | PopupPeek | { t: "share"; menu: { id: string; selected: number } };

export type Pending = { count: number | null; key: Chord | null };

export function noPending(): Pending {
  return { count: null, key: null };
}

export function pendingShown(p: Pending): string {
  let out = p.count === null ? "" : String(p.count);
  if (p.key !== null && p.key.code.t === "char") {
    out += p.key.code.c;
  }
  return out;
}

export type Confirm = { t: "deleteForever"; id: string; title: string } | { t: "discard"; steps: number };

export function confirmQuestion(c: Confirm): string {
  return c.t === "deleteForever" ? `delete “${c.title}” forever? y/n` : `undo ${c.steps} changes and go back? y/n`;
}

export class ShellState {
  stack: Page[] = [{ t: "list" }];
  trash: Note[] = [];
  popup: Popup | null = null;
  returnFocus: ScreenId | null = null;
  toasts: Toast[] = [];
  positions = new Map<string, Position>();
  positionsDirty = false;
  histories = new Map<string, UndoHistory>();
  clock: Clock = { wallBase: 0, zone: UTC };
  loadError: string | null = null;
  row = new RowState();
  pending: Pending = noPending();
  confirm: Confirm | null = null;
  leaving: Open[] = [];
  quietCopies = 0;
}
