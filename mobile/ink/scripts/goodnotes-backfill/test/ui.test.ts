import { describe, expect, test } from "bun:test";
import type { NotebookReport, RunInfo, RunSummary } from "../src/events.ts";
import { createScreenReporter } from "../src/ui.ts";

const info: RunInfo = { mode: "apply", server: "http://x", input: "/in", total: 2, totalBytes: 2048, logPath: "/tmp/run.log", update: false, folders: 3, metaFolders: 2 };

const stats = { strokes: 1200, pictures: 2, pdfPages: 3, pdfFiles: 1, leftOut: 0 };

const report = (patch: Partial<NotebookReport>): NotebookReport => ({
  index: 1,
  title: "Problem Set 8",
  folder: ["math117", "Problems Sets"],
  source: "x",
  outcome: "import",
  written: true,
  existence: "new",
  pages: 12,
  stats,
  bytes: 4_400_000,
  note: "",
  error: null,
  seconds: 1.2,
  ...patch,
});

const summaryOf = (failures: NotebookReport[]): RunSummary => ({
  mode: "apply",
  folders: { created: 2, existing: 1, skipped: 0, verified: 2 },
  imported: 1,
  updated: 0,
  skipped: 0,
  failed: failures.length,
  pages: 12,
  strokes: 1200,
  pictures: 2,
  pdfFiles: 1,
  leftOut: 0,
  bytes: 4_400_000,
  seconds: 5,
  verified: 1,
  failures,
});

const capture = (live: boolean): { text: () => string; reporter: ReturnType<typeof createScreenReporter> } => {
  let out = "";
  const clock = { now: 0 };
  const reporter = createScreenReporter({ write: (text) => { out += text; }, columns: () => 100, live, color: false }, () => (clock.now += 100));
  return { text: () => out, reporter };
};

describe("the terminal view", () => {
  test("a failure shows the moment it happens and again in the final list", () => {
    const { reporter, text } = capture(false);
    const failure = report({ index: 2, title: "prep", folder: ["math117", "Midterm"], outcome: "fail", written: false, error: "convert failed: page 3 has no note", stats: null });
    reporter.runStarted(info);
    reporter.notebookFinished(report({}));
    reporter.notebookFinished(failure);
    const before = text();
    expect(before).toContain("✗ FAILED");
    expect(before).toContain("convert failed: page 3 has no note");
    reporter.runFinished(summaryOf([failure]));
    const after = text().slice(before.length);
    expect(after).toContain("1 failure:");
    expect(after).toContain("math117 / Midterm / prep");
    expect(after).toContain("convert failed: page 3 has no note");
    expect(after).toContain("log: /tmp/run.log");
  });

  test("each notebook line says what it holds", () => {
    const { reporter, text } = capture(false);
    reporter.runStarted(info);
    reporter.notebookFinished(report({}));
    expect(text()).toContain("+ imported");
    expect(text()).toContain("12 pages · 1,200 strokes · 2 pictures · 1 PDF · 4.2 MB");
  });

  test("a live screen redraws an overall bar and the notebook's convert and upload bars in place", () => {
    const { reporter, text } = capture(true);
    reporter.runStarted(info);
    reporter.notebookStarted(1, "math117 / x");
    reporter.stageDone("convert", "12 pages, 1,200 strokes");
    reporter.stageProgress("upload", 50, 100, "2/4 files");
    reporter.notebookFinished(report({}));
    const out = text();
    expect(out).toContain("overall");
    expect(out).toContain("convert");
    expect(out).toContain("upload");
    expect(out).toContain("[1/2] math117 / x");
    expect(out).toContain("\u001B[4A\u001B[J");
    expect(out).toContain("1/2 notebooks");
  });

  test("the folder tree is shown before the notebooks and the summary counts folders", () => {
    const { reporter, text } = capture(false);
    reporter.runStarted(info);
    reporter.foldersPlanned([
      { path: ["math117"], depth: 1, state: "new", notebooks: 2, fromMeta: false },
      { path: ["math117", "Midterm"], depth: 2, state: "new", notebooks: 0, fromMeta: true },
      { path: ["math117", "Old"], depth: 2, state: "exists", notebooks: 1, fromMeta: false },
    ]);
    reporter.runFinished(summaryOf([]));
    const out = text();
    expect(out).toContain("folders: 3 (2 to create, 1 already there)");
    expect(out).toContain("+ math117  —  created, 2 notebooks");
    expect(out).toContain("    + Midterm  —  created, 0 notebooks (empty folder from .goodnotesmeta)");
    expect(out).toContain("    = Old  —  already on the server, 1 notebook");
    expect(out).toContain("folders: 2 created, 1 already there · 2 read back");
  });

  test("a folder deleted on the server is not counted as already there", () => {
    const { reporter, text } = capture(false);
    reporter.runStarted(info);
    reporter.foldersPlanned([
      { path: ["math117"], depth: 1, state: "exists", notebooks: 2, fromMeta: false },
      { path: ["math117", "Gone"], depth: 2, state: "deleted", notebooks: 3, fromMeta: false },
    ]);
    expect(text()).toContain("folders: 2 (0 to create, 1 already there, 1 deleted on the server)");
  });

  test("a run that stops says why", () => {
    const { reporter, text } = capture(true);
    reporter.runStarted(info);
    reporter.runAborted("could not create the folders: server answered 400");
    expect(text()).toContain("stopped: could not create the folders: server answered 400");
  });
});
