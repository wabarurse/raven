import { selEmpty, selFrom, selTo } from "../../core/editor/core";
import { chars } from "../../core/rope";
import { isRefineBusy, type RefineRange } from "../../core/refineManager";
import { REFINE_MIN_SELECTION, startsBlock } from "../../../../shared/notesEngine/src/refine";
import type { App } from "../app";
import type { Command } from "../event";
import type { Context } from "../keymap/types";
import { readOnly, REFUSED } from "../notelock";
import { NOTE } from "../screens/ids";
import { setMode } from "../screens/note";
import { viewerOpen } from "../shell/pages";
import * as toast from "../shell/toast";
import { HIGHLIGHT_MORE, sameConfig, SHIMMER_STEP_MS, WRITE_FIRST, type RefineConfig, type RefineSetup } from "./state";

function cancelCmd(run: number): Command {
  return { t: "refine", request: { t: "cancel", run } };
}

export function start(app: App, setup: RefineSetup): void {
  app.refine.keyFromEnv = setup.fromEnv;
  app.refine.manager.setName(setup.config.model);
  app.refine.manager.checkModel({ ok: true, data: !setup.config.key.isEmpty() });
  app.refine.config = setup.config;
}

export function configure(app: App, config: RefineConfig): Command[] {
  if (sameConfig(config, app.refine.config)) {
    return [];
  }
  const commands: Command[] = [];
  app.refine.manager.setName(config.model);
  if (config.key.isEmpty()) {
    commands.push(...app.refine.manager.remove().map(cancelCmd));
  } else {
    app.refine.manager.checkModel({ ok: true, data: true });
  }
  app.refine.config = { ...config };
  commands.push({ t: "refine", request: { t: "configure", config } });
  return commands;
}

function shown(app: App, id: string): boolean {
  return app.note !== null && app.note.id === id;
}

export function dismiss(app: App, id: string): Command[] {
  app.refine.usageOf.delete(id);
  const run = app.refine.manager.dismiss(id);
  return run === null ? [] : [cancelCmd(run)];
}

function utf16Count(text: string): number {
  return text.length;
}

export function refineNote(app: App): Command[] {
  if (app.note === null) {
    return [];
  }
  const id = app.note.id;
  if (readOnly(app)) {
    toast.error(app, REFUSED);
    return [];
  }
  const commands: Command[] = [];
  const job = app.refine.manager.job(id);
  if (job !== null) {
    const again = job.state.phase === "applied";
    commands.push(...dismiss(app, id));
    if (!again) {
      return commands;
    }
  }
  commands.push(...app.flushDraft());
  const open = app.note;
  if (open === null) {
    return commands;
  }
  const editor = open.editor;
  const s = editor.selection();
  const range = selEmpty(s) ? null : editor.wholeLines(selFrom(s), selTo(s));
  const source = range === null ? editor.text() : editor.textOf(range[0], range[1]);
  const title = open.title;
  const reading = editor.mode() === "reading";
  if (source.trim() === "") {
    toast.error(app, WRITE_FIRST);
    return commands;
  }
  if (range !== null && utf16Count(source.trim()) < REFINE_MIN_SELECTION) {
    toast.error(app, HIGHLIGHT_MORE);
    return commands;
  }
  if (reading) {
    commands.push(...setMode(app, "live"));
  }
  app.refine.manager.refine(id, source, title, range === null ? null : { from: range[0], to: range[1] });
  return commands;
}

function apply(app: App, id: string): void {
  const job = app.refine.manager.job(id);
  if (job === null || job.state.phase !== "review") {
    return;
  }
  const output = job.state.output;
  const range = job.range ?? null;
  const now = app.now;
  const open = app.note;
  if (open === null || open.id !== id) {
    return;
  }
  const editor = open.editor;
  const len = editor.lenChars();
  const from = range === null ? 0 : range.from;
  const to = range === null ? len : range.to;
  if (to > len || from > to) {
    return;
  }
  const before = editor.textOf(from, to);
  const lead = from > 0 && editor.textOf(from - 1, from) !== "\n" && startsBlock(output);
  const tail = to < len && editor.textOf(to, to + 1) !== "\n";
  const insert = range === null ? output : `${lead ? "\n" : ""}${output.trimEnd()}${tail ? "\n" : ""}`;
  editor.replaceRange(from, to, insert, now);
  open.dirtyAt = now;
  const applied: RefineRange = { from, to: from + chars(insert).length };
  app.refine.manager.applied(id, before, applied);
}

export function revert(app: App, id: string): Command[] {
  const job = app.refine.manager.job(id);
  if (job === null || job.state.phase !== "applied") {
    return [];
  }
  const { before, range } = job.state;
  const whole = job.range === undefined;
  const open = app.note;
  if (open === null || open.id !== id) {
    return [];
  }
  const len = open.editor.lenChars();
  const from = whole ? 0 : range.from;
  const to = whole ? len : range.to;
  if (open.editor.replaceRange(from, to, before, app.now)) {
    open.dirtyAt = app.now;
  }
  return dismiss(app, id);
}

export function afterUndo(app: App): Command[] {
  const open = app.note;
  if (open === null) {
    return [];
  }
  const job = app.refine.manager.job(open.id);
  if (job === null || job.state.phase !== "applied") {
    return [];
  }
  const { before, range } = job.state;
  const end = range.from + chars(before).length;
  const back = end <= open.editor.lenChars() && open.editor.textOf(range.from, end) === before;
  return back ? dismiss(app, open.id) : [];
}

export function dismissOpen(app: App): Command[] {
  return app.note === null ? [] : dismiss(app, app.note.id);
}

export function revertOpen(app: App): Command[] {
  return app.note === null ? [] : revert(app, app.note.id);
}

export function keyContext(app: App): Context[] {
  const open = app.note;
  return open !== null && app.focus === NOTE && app.refine.manager.job(open.id) !== null ? ["refine"] : [];
}

export function litLines(app: App): [number, number] | null {
  const open = app.note;
  if (open === null) {
    return null;
  }
  const job = app.refine.manager.job(open.id);
  if (job === null || !isRefineBusy(job)) {
    return null;
  }
  return job.range === undefined ? [0, Number.MAX_SAFE_INTEGER] : [open.editor.lineOf(job.range.from), open.editor.lineOf(job.range.to)];
}

export function shimmering(app: App): boolean {
  if (viewerOpen(app)) {
    return false;
  }
  return app.note !== null && isRefineBusy(app.refine.manager.job(app.note.id));
}

export function nextDeadline(app: App): number | null {
  return shimmering(app) ? (Math.floor(app.now / SHIMMER_STEP_MS) + 1) * SHIMMER_STEP_MS : null;
}

export { apply, shown };
