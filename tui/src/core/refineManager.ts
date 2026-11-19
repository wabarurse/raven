import {
  refineReport,
  type ModelStatus,
  type RefineJob,
  type RefineRange,
  type RefineState,
} from "../../../shared/notesEngine/src/refine";

export type { ModelStatus, RefineJob, RefineRange, RefineState };

export function isRefineBusy(job: RefineJob | null): boolean {
  if (job === null) {
    return false;
  }
  const p = job.state.phase;
  return p === "queued" || p === "loading" || p === "refining";
}

export type RefineWork = { run: number; noteId: string | null; source: string; title: string; selection: boolean };

type Run = { id: number; noteId: string | null; installs: boolean; dead: boolean; loaded: boolean };

function liveNote(run: Run): string | null {
  return run.dead ? null : run.noteId;
}

export class RefineManager {
  private modelName: string;
  model: ModelStatus = { state: "checking" };
  jobs: RefineJob[] = [];
  private running: Run | null = null;
  private installing: Run | null = null;
  private runs = 0;
  revision = 0;
  history: [ModelStatus, RefineJob[]][] = [];
  record = false;

  constructor(name: string) {
    this.modelName = name;
  }

  name(): string {
    return this.modelName;
  }

  setName(name: string): void {
    if (this.modelName !== name) {
      this.modelName = name;
      this.changed();
    }
  }

  job(noteId: string): RefineJob | null {
    return this.jobs.find((j) => j.noteId === noteId) ?? null;
  }

  checkModel(installed: { ok: true; data: boolean } | { ok: false; error: string }): void {
    if (this.model.state === "installing" || this.model.state === "ready") {
      return;
    }
    if (installed.ok) {
      this.setModel(installed.data ? { state: "ready" } : { state: "missing" });
    } else {
      this.setModel({ state: "error", message: installed.error });
    }
  }

  install(): RefineWork | null {
    if (this.installing !== null || (this.running !== null && this.running.installs && !this.running.loaded)) {
      return null;
    }
    const id = this.nextRun();
    this.installing = { id, noteId: null, installs: true, dead: false, loaded: false };
    this.setModel({ state: "installing", progress: 0, text: this.settingUp() });
    return { run: id, noteId: null, source: "", title: "", selection: false };
  }

  remove(): number[] {
    const busy = this.jobs.filter((j) => isRefineBusy(j)).map((j) => j.noteId);
    const cancelled: number[] = [];
    for (const id of busy) {
      const run = this.dismiss(id);
      if (run !== null) {
        cancelled.push(run);
      }
    }
    this.setModel({ state: "missing" });
    return cancelled;
  }

  refine(noteId: string, source: string, title: string, range: RefineRange | null): boolean {
    if (this.job(noteId) !== null) {
      return false;
    }
    const job: RefineJob = range === null ? { noteId, title, source, state: { phase: "queued" } } : { noteId, title, source, range, state: { phase: "queued" } };
    this.setJob(job);
    return true;
  }

  applied(noteId: string, before: string, range: RefineRange): void {
    const job = this.job(noteId);
    if (job === null || job.state.phase !== "review") {
      return;
    }
    this.setState(noteId, { phase: "applied", before, range, report: job.state.report });
  }

  dismiss(noteId: string): number | null {
    let cancelled: number | null = null;
    const run = this.running;
    if (run !== null && !run.dead && run.noteId === noteId) {
      run.dead = true;
      cancelled = run.id;
    }
    this.jobs = this.jobs.filter((j) => j.noteId !== noteId);
    this.changed();
    return cancelled;
  }

  startNext(): RefineWork | null {
    if (this.running !== null) {
      return null;
    }
    const job = this.jobs.find((j) => j.state.phase === "queued");
    if (job === undefined) {
      return null;
    }
    const id = this.nextRun();
    const installs = this.model.state !== "ready";
    this.running = { id, noteId: job.noteId, installs, dead: false, loaded: false };
    if (installs) {
      const text = this.settingUp();
      this.setState(job.noteId, { phase: "loading", progress: 0, text });
      if (this.installing === null) {
        this.setModel({ state: "installing", progress: 0, text });
      }
      this.setState(job.noteId, { phase: "loading", progress: 0, text });
    } else {
      this.setState(job.noteId, { phase: "loading", progress: 0, text: `starting ${this.modelName}…` });
    }
    return { run: id, noteId: job.noteId, source: job.source, title: job.title, selection: job.range !== undefined };
  }

  loadProgress(run: number, progress: number, text: string): void {
    const r = this.run(run);
    if (r === null) {
      return;
    }
    if (r.installs && this.model.state === "installing") {
      this.setModel({ state: "installing", progress, text });
    }
    const noteId = liveNote(r);
    if (noteId !== null) {
      this.setState(noteId, { phase: "loading", progress, text });
    }
  }

  loaded(run: number, result: { ok: true } | { ok: false; error: string }): void {
    const r = this.run(run);
    if (r === null) {
      return;
    }
    const noteId = liveNote(r);
    const settingUp = r.installs && this.model.state === "installing";
    if (result.ok) {
      if (settingUp) {
        this.setModel({ state: "ready" });
      }
      if (this.running !== null && this.running.id === run) {
        this.running.loaded = true;
      }
      if (noteId !== null) {
        this.setState(noteId, { phase: "refining" });
      }
      if (this.installing !== null && this.installing.id === run) {
        this.installing = null;
      }
      return;
    }
    if (settingUp) {
      this.setModel({ state: "error", message: result.error });
    }
    if (noteId !== null) {
      this.setState(noteId, { phase: "error", message: result.error });
    }
    this.end(run);
  }

  finished(run: number, result: { ok: true; data: string } | { ok: false; error: string }): void {
    const r = this.run(run);
    if (r === null) {
      return;
    }
    const noteId = liveNote(r);
    const job = noteId === null ? null : this.job(noteId);
    if (noteId !== null && job !== null) {
      const state: RefineState = result.ok ? { phase: "review", output: result.data, report: refineReport(job.source, result.data) } : { phase: "error", message: result.error };
      this.setState(noteId, state);
    }
    this.end(run);
  }

  private settingUp(): string {
    return `setting up ${this.modelName}…`;
  }

  private nextRun(): number {
    this.runs += 1;
    return this.runs;
  }

  private run(id: number): Run | null {
    if (this.running !== null && this.running.id === id) {
      return this.running;
    }
    if (this.installing !== null && this.installing.id === id) {
      return this.installing;
    }
    return null;
  }

  private end(id: number): void {
    if (this.running !== null && this.running.id === id) {
      this.running = null;
    }
    if (this.installing !== null && this.installing.id === id) {
      this.installing = null;
    }
  }

  private setModel(model: ModelStatus): void {
    this.model = model;
    this.changed();
  }

  private setJob(job: RefineJob): void {
    const at = this.jobs.findIndex((j) => j.noteId === job.noteId);
    if (at === -1) {
      this.jobs.push(job);
    } else {
      this.jobs[at] = job;
    }
    this.changed();
  }

  private setState(noteId: string, state: RefineState): void {
    const job = this.jobs.find((j) => j.noteId === noteId);
    if (job !== undefined) {
      job.state = state;
      this.changed();
    }
  }

  private changed(): void {
    this.revision += 1;
    if (this.record) {
      this.history.push([structuredClone(this.model), structuredClone(this.jobs)]);
    }
  }
}
