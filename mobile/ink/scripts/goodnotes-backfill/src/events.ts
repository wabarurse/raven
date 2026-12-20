import type { NotebookStats } from "./convert.ts";
import type { Existence } from "./plan.ts";

export type Mode = "dry-run" | "apply";

export type Outcome = "import" | "update" | "skip" | "fail";

export type NotebookReport = {
  index: number;
  title: string;
  source: string;
  outcome: Outcome;
  written: boolean;
  existence: Existence | null;
  pages: number;
  stats: NotebookStats | null;
  bytes: number;
  note: string;
  error: string | null;
  seconds: number;
};

export type Stage = "convert" | "upload";

export type RunInfo = {
  mode: Mode;
  server: string;
  input: string;
  total: number;
  totalBytes: number;
  logPath: string;
  update: boolean;
  folders: number;
};

export type RunSummary = {
  mode: Mode;
  imported: number;
  updated: number;
  skipped: number;
  failed: number;
  pages: number;
  strokes: number;
  pictures: number;
  pdfFiles: number;
  leftOut: number;
  bytes: number;
  seconds: number;
  verified: number | null;
  failures: NotebookReport[];
};

export type Reporter = {
  runStarted: (info: RunInfo) => void;
  notebookStarted: (index: number, title: string) => void;
  stageProgress: (stage: Stage, done: number, total: number, detail: string) => void;
  stageDone: (stage: Stage, detail: string) => void;
  notebookFinished: (report: NotebookReport) => void;
  notice: (text: string) => void;
  converterOutput: (title: string, text: string) => void;
  runFinished: (summary: RunSummary) => void;
};

export const silentReporter: Reporter = {
  runStarted: () => undefined,
  notebookStarted: () => undefined,
  stageProgress: () => undefined,
  stageDone: () => undefined,
  notebookFinished: () => undefined,
  notice: () => undefined,
  converterOutput: () => undefined,
  runFinished: () => undefined,
};

export const fanOut = (reporters: readonly Reporter[]): Reporter => {
  const each = (call: (reporter: Reporter) => void): void => {
    for (const reporter of reporters) call(reporter);
  };
  return {
    runStarted: (info) => { each((reporter) => { reporter.runStarted(info); }); },
    notebookStarted: (index, title) => { each((reporter) => { reporter.notebookStarted(index, title); }); },
    stageProgress: (stage, done, total, detail) => { each((reporter) => { reporter.stageProgress(stage, done, total, detail); }); },
    stageDone: (stage, detail) => { each((reporter) => { reporter.stageDone(stage, detail); }); },
    notebookFinished: (report) => { each((reporter) => { reporter.notebookFinished(report); }); },
    notice: (text) => { each((reporter) => { reporter.notice(text); }); },
    converterOutput: (title, text) => { each((reporter) => { reporter.converterOutput(title, text); }); },
    runFinished: (summary) => { each((reporter) => { reporter.runFinished(summary); }); },
  };
};
