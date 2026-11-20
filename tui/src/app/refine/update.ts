import type { RefineState } from "../../core/refineManager";
import type { App } from "../app";
import type { Command } from "../event";
import { viewerOpen } from "../shell/pages";
import * as toast from "../shell/toast";
import { apply, dismiss, shimmering, shown } from "./flow";
import { SHIMMER_STEP_MS, type RefineEvent } from "./state";

export function phaseName(state: RefineState): string {
  return state.phase;
}

export function onEvent(app: App, event: RefineEvent): Command[] {
  const state = app.refine;
  if (event.t === "progress") {
    state.manager.loadProgress(event.run, event.progress, event.text);
  } else if (event.t === "loaded") {
    if (!event.result.ok) {
      state.runs.delete(event.run);
    }
    state.manager.loaded(event.run, event.result);
  } else {
    const note = state.runs.get(event.run);
    state.runs.delete(event.run);
    if (note !== undefined && event.result.ok && state.manager.job(note) !== null) {
      state.usageOf.set(note, event.usage);
    }
    state.manager.finished(event.run, event.result);
  }
  return [];
}

function track(app: App): void {
  const onScreen = !viewerOpen(app) && app.note !== null ? app.note.id : null;
  const said: [boolean, string][] = [];
  const state = app.refine;
  for (const job of state.manager.jobs) {
    const phase = phaseName(job.state);
    const before = state.phases.get(job.noteId);
    state.phases.set(job.noteId, phase);
    if (before === phase || !(phase === "review" || phase === "error")) {
      continue;
    }
    if (onScreen === job.noteId) {
      continue;
    }
    const title = job.title === "" ? "untitled" : job.title;
    said.push(phase === "review" ? [true, `refined “${title}” — it’s in the note`] : [false, `refine of “${title}” failed`]);
  }
  for (const id of [...state.phases.keys()]) {
    if (state.manager.job(id) === null) {
      state.phases.delete(id);
    }
  }
  for (const [ok, text] of said) {
    if (ok) {
      toast.success(app, text);
    } else {
      toast.error(app, text);
    }
  }
}

export function afterUpdate(app: App, commands: Command[]): void {
  const revision = app.refine.manager.revision;
  if (app.refine.manager.jobs.length === 0 && app.refine.seenRevision === revision) {
    return;
  }
  const extra: Command[] = [];
  track(app);
  const jobs = app.refine.manager.jobs.map((job): [string, string] => [job.noteId, phaseName(job.state)]);
  for (const [id, phase] of jobs) {
    if (phase === "review") {
      apply(app, id);
    } else if (phase === "applied" && !shown(app, id)) {
      extra.push(...dismiss(app, id));
    }
  }
  track(app);
  for (let work = app.refine.manager.startNext(); work !== null; work = app.refine.manager.startNext()) {
    if (work.noteId !== null) {
      app.refine.runs.set(work.run, work.noteId);
    }
    extra.push({ t: "refine", request: { t: "run", work } });
  }
  if (app.refine.manager.revision !== app.refine.seenRevision) {
    app.refine.seenRevision = app.refine.manager.revision;
    app.syncViewport();
    app.requestDraw();
  }
  if (shimmering(app)) {
    const step = Math.floor(app.now / SHIMMER_STEP_MS);
    if (step !== app.refine.shimmerStep) {
      app.refine.shimmerStep = step;
      app.requestDraw();
    }
  }
  if (extra.length > 0) {
    const quitAt = commands.findIndex((c) => c.t === "quit");
    commands.splice(quitAt === -1 ? commands.length : quitAt, 0, ...extra);
  }
}
