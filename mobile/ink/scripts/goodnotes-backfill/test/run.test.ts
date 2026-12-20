import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdir, mkdtemp, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { silentReporter } from "../src/events.ts";
import type { NotebookReport, Reporter, RunSummary } from "../src/events.ts";
import { run } from "../src/run.ts";
import type { RunOptions, RunResult } from "../src/run.ts";
import { startFakeServer } from "./fakeServer.ts";
import type { FakeServer } from "./fakeServer.ts";

const converter = join(import.meta.dir, "fixtures", "fake-converter.ts");

let server: FakeServer;
let sandbox = "";
let library = "";

const writeSource = async (relative: string, text: string): Promise<void> => {
  const path = join(library, relative);
  await mkdir(join(path, ".."), { recursive: true });
  await writeFile(path, text);
};

const optionsFor = (patch: Partial<RunOptions> = {}): RunOptions => ({
  input: library,
  server: server.url,
  apply: false,
  update: false,
  overwriteDeviceEdits: false,
  strict: false,
  converter,
  workRoot: join(sandbox, "work"),
  keepWork: false,
  logPath: join(sandbox, "run.log"),
  leftOutDirectory: join(sandbox, "left-out"),
  retryDelayMs: 0,
  ...patch,
});

type Recording = { reporter: Reporter; finished: NotebookReport[]; summaries: RunSummary[]; notices: string[]; started: string[] };

const recorder = (): Recording => {
  const finished: NotebookReport[] = [];
  const summaries: RunSummary[] = [];
  const notices: string[] = [];
  const started: string[] = [];
  const reporter: Reporter = {
    ...silentReporter,
    notebookStarted: (_index, title) => { started.push(title); },
    notebookFinished: (report) => { finished.push(report); },
    notice: (text) => { notices.push(text); },
    runFinished: (summary) => { summaries.push(summary); },
  };
  return { reporter, finished, summaries, notices, started };
};

const mustRun = async (options: RunOptions, recording = recorder()): Promise<{ result: RunResult; recording: Recording }> => {
  const result = await run(options, recording.reporter);
  if (!result.ok) throw new Error(result.error);
  return { result: result.data, recording };
};

beforeEach(async () => {
  server = startFakeServer();
  sandbox = await mkdtemp(join(tmpdir(), "gb-run-"));
  library = join(sandbox, "export");
  await writeSource(".goodnotesmeta", JSON.stringify({ items: [{ path: "x" }] }));
  await writeSource("x/a/b/Set 1.goodnotes", "doc-1\nink one");
  await writeSource("x/a/Set 2.goodnotes", "doc-2\nink two");
  await writeSource("x/Top.goodnotes", "doc-3\nink three");
});

afterEach(async () => {
  server.stop();
  await rm(sandbox, { recursive: true, force: true });
});

describe("a dry run", () => {
  test("converts everything, reads the server and writes nothing", async () => {
    const { result, recording } = await mustRun(optionsFor());
    expect(result.exitCode).toBe(0);
    expect(recording.finished.map((report) => [report.title, report.outcome, report.written, report.existence])).toEqual([
      ["x / a / b / Set 1", "import", false, "new"],
      ["x / a / Set 2", "import", false, "new"],
      ["x / Top", "import", false, "new"],
    ]);
    expect(server.log).toEqual(["GET /api/inknotes/sync/pull"]);
    expect(server.rows.size).toBe(0);
    expect(result.summary.imported).toBe(3);
    expect(result.summary.strokes).toBe(30);
    expect(await readdir(join(sandbox, "work"))).toEqual([]);
  });

  test("reports a notebook that is already there as skipped, with the server untouched", async () => {
    await mustRun(optionsFor({ apply: true }));
    server.log.length = 0;
    const { result, recording } = await mustRun(optionsFor());
    expect(recording.finished.map((report) => report.outcome)).toEqual(["skip", "skip", "skip"]);
    expect(recording.finished.map((report) => report.existence)).toEqual(["same", "same", "same"]);
    expect(result.summary.skipped).toBe(3);
    expect(server.log).toEqual(["GET /api/inknotes/sync/pull"]);
  });
});

describe("--apply", () => {
  test("uploads every file first, then the notebook, and reads the server back", async () => {
    const { result } = await mustRun(optionsFor({ apply: true }));
    expect(result.exitCode).toBe(0);
    expect(result.summary).toMatchObject({ imported: 3, skipped: 0, failed: 0, verified: 3 });
    expect(server.rows.size).toBe(3);
    expect([...server.rows.values()].map((row) => row.title).sort()).toEqual(["x / Top", "x / a / Set 2", "x / a / b / Set 1"]);
    const firstPush = server.log.findIndex((line) => line.startsWith("POST"));
    const lastPut = server.log.map((line) => line.startsWith("PUT")).lastIndexOf(true);
    expect(firstPush).toBeGreaterThan(2);
    expect(server.log.filter((line) => line.startsWith("PUT")).length).toBe(9);
    expect(lastPut).toBeGreaterThan(firstPush - 1);
  });

  test("a rerun skips every notebook and writes nothing", async () => {
    await mustRun(optionsFor({ apply: true }));
    const rows = JSON.stringify([...server.rows.values()]);
    server.log.length = 0;
    const { result } = await mustRun(optionsFor({ apply: true }));
    expect(result.summary).toMatchObject({ imported: 0, skipped: 3, failed: 0 });
    expect(server.log.filter((line) => !line.startsWith("GET"))).toEqual([]);
    expect(JSON.stringify([...server.rows.values()])).toBe(rows);
  });

  test("--update replaces only what differs and sends only the files the server lacks", async () => {
    await mustRun(optionsFor({ apply: true }));
    await writeSource("x/Top.goodnotes", "doc-3\nink three, changed");
    server.log.length = 0;
    const skipped = await mustRun(optionsFor({ apply: true }));
    expect(skipped.result.summary).toMatchObject({ imported: 0, skipped: 3, failed: 0 });
    expect(skipped.recording.finished.find((report) => report.title === "x / Top")?.existence).toBe("differs");
    expect(server.log.filter((line) => !line.startsWith("GET"))).toEqual([]);

    const updated = await mustRun(optionsFor({ apply: true, update: true }));
    expect(updated.result.summary).toMatchObject({ imported: 0, updated: 1, skipped: 2, failed: 0 });
    const puts = server.log.filter((line) => line.startsWith("PUT"));
    expect(puts.length).toBe(2);
    expect(puts.some((line) => line.includes("/blobs/asset/"))).toBe(false);
  });

  test("one failing notebook never stops the others, and the exit code says so", async () => {
    await writeSource("x/a/Broken.goodnotes", "FAIL cannot read the zip");
    const { result, recording } = await mustRun(optionsFor({ apply: true }));
    expect(result.exitCode).toBe(1);
    expect(result.summary).toMatchObject({ imported: 3, failed: 1 });
    expect(recording.finished.find((report) => report.outcome === "fail")).toMatchObject({ title: "x / a / Broken", error: "convert failed: FAIL cannot read the zip" });
    expect(server.rows.size).toBe(3);
    expect(recording.finished.length).toBe(4);
  });

  test("a file the server refuses and a push that fails are failures of that notebook only", async () => {
    const probe = await mustRun(optionsFor({ apply: true }));
    expect(probe.result.summary.imported).toBe(3);
    const [first, second] = [...server.rows.keys()];
    server.rows.clear();
    server.blobs.clear();
    if (first === undefined || second === undefined) throw new Error("no rows");
    server.failBlobsFor.add(first);
    server.failPushFor.add(second);
    const { result, recording } = await mustRun(optionsFor({ apply: true }));
    expect(result.exitCode).toBe(1);
    expect(result.summary).toMatchObject({ imported: 1, failed: 2 });
    const errors = recording.finished.filter((report) => report.outcome === "fail").map((report) => report.error ?? "");
    expect(errors.some((error) => error.includes("blob refused") && error.includes("Nothing was pushed"))).toBe(true);
    expect(errors.some((error) => error.includes("notebook was not recorded"))).toBe(true);
  });

  test("a push whose answer is lost on the way back is retried and counts as written, not failed", async () => {
    const probe = await mustRun(optionsFor({ apply: true }));
    const [first] = [...server.rows.keys()];
    if (first === undefined) throw new Error("no rows");
    server.rows.clear();
    server.blobs.clear();
    server.loseNextPushAnswerFor.add(first);
    const { result } = await mustRun(optionsFor({ apply: true }));
    expect(probe.result.summary.imported).toBe(3);
    expect(result.exitCode).toBe(0);
    expect(result.summary).toMatchObject({ imported: 3, failed: 0, verified: 3 });
    expect(server.rows.size).toBe(3);
  });

  test("a notebook a device changed on the server during the run is not overwritten", async () => {
    await mustRun(optionsFor({ apply: true }));
    await writeSource("x/Top.goodnotes", "doc-3\nink three, changed");
    const recording = recorder();
    const deviceEdit = (): void => {
      for (const row of server.rows.values()) {
        if (row.title === "x / Top") server.rows.set(row.id, { ...row, title: "Top (on the iPad)", editedAt: "2030-01-01T00:00:00Z", revision: row.revision + 100 });
      }
    };
    const { result } = await mustRun(optionsFor({ apply: true, update: true }), {
      ...recording,
      reporter: { ...recording.reporter, notebookStarted: (index, title) => { if (title === "x / Top") deviceEdit(); recording.reporter.notebookStarted(index, title); } },
    });
    expect(result.exitCode).toBe(1);
    expect(recording.finished.find((report) => report.title === "x / Top")?.error).toContain("holds a newer edit");
    expect([...server.rows.values()].map((row) => row.title)).toContain("Top (on the iPad)");
  });

  test("the same Goodnotes notebook twice in one run is written once", async () => {
    await writeSource("x/copy/Set 1 copy.goodnotes", "doc-1\nink one");
    const { result, recording } = await mustRun(optionsFor({ apply: true }));
    expect(result.summary).toMatchObject({ imported: 3, skipped: 1, failed: 0 });
    expect(recording.finished.find((report) => report.existence === "duplicate")?.title).toBe("x / copy / Set 1 copy");
  });
});

describe("what stops a run before it starts", () => {
  test("an unreachable server is one clear error and nothing is converted", async () => {
    const recording = recorder();
    const result = await run(optionsFor({ server: "http://localhost:1" }), recording.reporter);
    expect(result.ok).toBe(false);
    if (!result.ok) expect(result.error).toContain("can't reach server — on tailscale?");
    expect(recording.started).toEqual([]);
  });

  test("a folder without notebooks says so", async () => {
    const empty = join(sandbox, "empty");
    await mkdir(empty);
    const result = await run(optionsFor({ input: empty }), silentReporter);
    expect(result.ok).toBe(false);
  });
});

describe("records the converter left out", () => {
  test("are counted, never fail the notebook, and their bytes are kept beside the log", async () => {
    await writeSource("x/Odd.goodnotes", "doc-9\nLEFTOUT");
    const { result } = await mustRun(optionsFor({ apply: true }));
    expect(result.exitCode).toBe(0);
    expect(result.summary.leftOut).toBe(2);
    expect(await readdir(join(sandbox, "left-out"))).toEqual(["003 x - Odd.unknown-records.json"]);
  });
});
