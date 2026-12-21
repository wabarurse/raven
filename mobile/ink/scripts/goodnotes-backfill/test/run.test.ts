import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdir, mkdtemp, readdir, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { silentReporter } from "../src/events.ts";
import type { FolderLine, NotebookReport, Reporter, RunSummary } from "../src/events.ts";
import { FOLDER_EDITED_AT, folderId } from "../src/paths.ts";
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

type Recording = { reporter: Reporter; finished: NotebookReport[]; summaries: RunSummary[]; notices: string[]; started: string[]; folders: FolderLine[][] };

const recorder = (): Recording => {
  const finished: NotebookReport[] = [];
  const summaries: RunSummary[] = [];
  const notices: string[] = [];
  const started: string[] = [];
  const folders: FolderLine[][] = [];
  const reporter: Reporter = {
    ...silentReporter,
    foldersPlanned: (lines) => { folders.push([...lines]); },
    notebookStarted: (_index, title) => { started.push(title); },
    notebookFinished: (report) => { finished.push(report); },
    notice: (text) => { notices.push(text); },
    runFinished: (summary) => { summaries.push(summary); },
  };
  return { reporter, finished, summaries, notices, started, folders };
};

const mustRun = async (options: RunOptions, recording = recorder()): Promise<{ result: RunResult; recording: Recording }> => {
  const result = await run(options, recording.reporter);
  if (!result.ok) throw new Error(result.error);
  return { result: result.data, recording };
};

const writes = (): string[] => server.log.filter((line) => !line.startsWith("GET"));

const idOf = (title: string): string => {
  const row = [...server.rows.values()].find((entry) => entry.title === title);
  if (row === undefined) throw new Error(`no notebook ${title}`);
  return row.id;
};

const folderNamed = (name: string): string => {
  const row = [...server.folders.values()].find((entry) => entry.name === name);
  if (row === undefined) throw new Error(`no folder ${name}`);
  return row.id;
};

beforeEach(async () => {
  server = startFakeServer();
  sandbox = await mkdtemp(join(tmpdir(), "gb-run-"));
  library = join(sandbox, "export");
  await writeSource(".goodnotesmeta", JSON.stringify({ items: [{ path: "x" }, { path: "x/empty/Deeper" }] }));
  await writeSource("x/a/b/Set 1.goodnotes", "doc-1\nink one");
  await writeSource("x/a/Set 2.goodnotes", "doc-2\nink two");
  await writeSource("x/Top.goodnotes", "doc-3\nink three");
});

afterEach(async () => {
  server.stop();
  await rm(sandbox, { recursive: true, force: true });
});

describe("a dry run", () => {
  test("converts everything, shows the folder tree and the notebooks in it, and writes nothing", async () => {
    const { result, recording } = await mustRun(optionsFor());
    expect(result.exitCode).toBe(0);
    expect(recording.folders[0]?.map((line) => [line.path.join(" / "), line.state, line.notebooks, line.fromMeta])).toEqual([
      ["x", "new", 1, false],
      ["x / a", "new", 1, false],
      ["x / empty", "new", 0, true],
      ["x / a / b", "new", 1, false],
      ["x / empty / Deeper", "new", 0, true],
    ]);
    expect(recording.finished.map((report) => [report.folder.join(" / "), report.title, report.outcome, report.written, report.existence])).toEqual([
      ["x / a / b", "Set 1", "import", false, "new"],
      ["x / a", "Set 2", "import", false, "new"],
      ["x", "Top", "import", false, "new"],
    ]);
    expect(server.log).toEqual(["GET /api/inknotes/sync/pull"]);
    expect(server.folders.size + server.rows.size).toBe(0);
    expect(result.summary).toMatchObject({ imported: 3, folders: { created: 5, existing: 0, skipped: 0, verified: null } });
    expect(await readdir(join(sandbox, "work"))).toEqual([]);
  });

  test("a notebook that is already there is skipped, a folder that is already there is shown as there", async () => {
    await mustRun(optionsFor({ apply: true }));
    server.log.length = 0;
    const { result, recording } = await mustRun(optionsFor());
    expect(recording.finished.map((report) => [report.outcome, report.existence])).toEqual([["skip", "same"], ["skip", "same"], ["skip", "same"]]);
    expect(recording.folders[0]?.map((line) => line.state)).toEqual(["exists", "exists", "exists", "exists", "exists"]);
    expect(result.summary.folders).toMatchObject({ created: 0, existing: 5 });
    expect(server.log).toEqual(["GET /api/inknotes/sync/pull"]);
  });
});

describe("--apply", () => {
  test("creates the folders parents first, then uploads each notebook's files and pushes it into its folder", async () => {
    const { result } = await mustRun(optionsFor({ apply: true }));
    expect(result.exitCode).toBe(0);
    expect(result.summary).toMatchObject({ imported: 3, failed: 0, verified: 3, folders: { created: 5, verified: 5 } });
    expect(server.pushes[0]).toEqual({ folders: ["x", "a", "empty", "b", "Deeper"], notebooks: [] });
    const x = folderNamed("x");
    const a = folderNamed("a");
    expect(server.folders.get(a)?.parentId).toBe(x);
    expect(server.folders.get(folderNamed("b"))?.parentId).toBe(a);
    expect(server.folders.get(folderNamed("Deeper"))?.parentId).toBe(folderNamed("empty"));
    expect(server.folders.get(x)?.id).toBe(folderId(["x"]));
    expect([...server.rows.values()].map((row) => [row.title, row.folderId]).sort()).toEqual([
      ["Set 1", folderNamed("b")],
      ["Set 2", a],
      ["Top", x],
    ]);
    const firstNotebookPush = server.log.findIndex((line, position) => line.startsWith("POST") && position > 1);
    expect(server.log.slice(0, firstNotebookPush).some((line) => line.startsWith("PUT"))).toBe(true);
    expect(server.log.filter((line) => line.startsWith("PUT")).length).toBe(9);
  });

  test("a rerun changes nothing: no folder, no file, no notebook is sent", async () => {
    await mustRun(optionsFor({ apply: true }));
    const before = JSON.stringify([[...server.rows.values()], [...server.folders.values()]]);
    server.log.length = 0;
    const { result } = await mustRun(optionsFor({ apply: true }));
    expect(result.summary).toMatchObject({ imported: 0, skipped: 3, failed: 0, folders: { created: 0, existing: 5 } });
    expect(writes()).toEqual([]);
    expect(JSON.stringify([[...server.rows.values()], [...server.folders.values()]])).toBe(before);
  });

  test("folders and notebooks always carry the same editedAt, taken from the source, never the clock", async () => {
    await mustRun(optionsFor({ apply: true }));
    expect([...server.folders.values()].map((folder) => folder.editedAt)).toEqual(new Array<string>(5).fill(FOLDER_EDITED_AT));
    expect([...server.rows.values()].map((row) => row.editedAt)).toEqual(new Array<string>(3).fill("2023-11-14T22:15:02Z"));
    server.rows.clear();
    server.blobs.clear();
    await mustRun(optionsFor({ apply: true }));
    expect([...server.folders.values()].map((folder) => folder.editedAt)).toEqual(new Array<string>(5).fill(FOLDER_EDITED_AT));
    expect([...server.rows.values()].map((row) => row.editedAt)).toEqual(new Array<string>(3).fill("2023-11-14T22:15:02Z"));
  });

  test("what the owner changed since is kept: a renamed folder is not recreated or renamed back, a moved notebook is left where it is", async () => {
    await mustRun(optionsFor({ apply: true }));
    const a = folderNamed("a");
    server.ownerRenamesFolder(a, "Problem Sets");
    const top = idOf("Top");
    server.ownerMovesNotebook(top, a);
    server.log.length = 0;
    server.pushes.length = 0;
    const { result, recording } = await mustRun(optionsFor({ apply: true }));
    expect(result.exitCode).toBe(0);
    expect(result.summary.folders).toMatchObject({ created: 0, existing: 5 });
    expect(server.pushes).toEqual([]);
    expect(server.folders.get(folderId(["x", "a"]))?.name).toBe("Problem Sets");
    expect(server.rows.get(top)?.folderId).toBe(folderNamed("Problem Sets"));
    expect(recording.finished.find((report) => report.title === "Top")?.note).toContain("folder");
  });

  test("a folder the owner made by hand with the same name is reused, and what we add goes inside it", async () => {
    const mine = server.ownerCreatesFolder("X", null);
    const { result } = await mustRun(optionsFor({ apply: true }));
    expect(result.summary.folders).toMatchObject({ created: 4, existing: 1 });
    expect([...server.folders.values()].filter((folder) => folder.name.toLowerCase() === "x").length).toBe(1);
    expect(server.folders.get(folderId(["x", "a"]))?.parentId).toBe(mine);
    expect(idOf("Top")).toBeDefined();
    expect(server.rows.get(idOf("Top"))?.folderId).toBe(mine);
  });

  test("a notebook an earlier run put there with a path title and no folder: skipped as different, then --update moves it and renames it without re-sending its files", async () => {
    await mustRun(optionsFor({ apply: true }));
    const id = idOf("Set 2");
    const row = server.rows.get(id);
    if (row === undefined) throw new Error("missing");
    server.rows.set(id, { ...row, title: "x / a / Set 2", folderId: null });
    server.log.length = 0;
    const plain = await mustRun(optionsFor({ apply: true }));
    expect(plain.result.summary).toMatchObject({ imported: 0, updated: 0, skipped: 3, failed: 0 });
    expect(plain.recording.finished.find((report) => report.existence === "differs")?.note).toContain("title, folder");
    expect(writes()).toEqual([]);
    const updated = await mustRun(optionsFor({ apply: true, update: true }));
    expect(updated.result.summary).toMatchObject({ imported: 0, updated: 1, skipped: 2, failed: 0 });
    expect(server.rows.get(id)).toMatchObject({ title: "Set 2", folderId: folderId(["x", "a"]) });
    expect(server.log.filter((line) => line.startsWith("PUT")).length).toBe(0);
  });

  test("a run that stops half way is finished by the next one", async () => {
    const probe = await mustRun(optionsFor({ apply: true }));
    const id = idOf("Set 2");
    expect(probe.result.summary.imported).toBe(3);
    server.rows.delete(id);
    server.blobs.clear();
    server.failPushFor.add(id);
    server.pushes.length = 0;
    const broken = await mustRun(optionsFor({ apply: true }));
    expect(broken.result.exitCode).toBe(1);
    expect(broken.result.summary).toMatchObject({ imported: 0, skipped: 2, failed: 1, folders: { created: 0 } });
    expect(server.rows.size).toBe(2);
    server.failPushFor.clear();
    const finished = await mustRun(optionsFor({ apply: true }));
    expect(finished.result).toMatchObject({ exitCode: 0 });
    expect(finished.result.summary).toMatchObject({ imported: 1, skipped: 2, failed: 0 });
    expect(server.rows.size).toBe(3);
    expect(server.pushes.filter((push) => push.folders.length > 0)).toEqual([]);
  });

  test("one failing notebook never stops the others, and the exit code says so", async () => {
    await writeSource("x/a/Broken.goodnotes", "FAIL cannot read the zip");
    const { result, recording } = await mustRun(optionsFor({ apply: true }));
    expect(result.exitCode).toBe(1);
    expect(result.summary).toMatchObject({ imported: 3, failed: 1 });
    expect(recording.finished.find((report) => report.outcome === "fail")).toMatchObject({ title: "Broken", folder: ["x", "a"], error: "convert failed: FAIL cannot read the zip" });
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

  test("the same Goodnotes notebook twice in one run is written once", async () => {
    await writeSource("x/copy/Set 1 copy.goodnotes", "doc-1\nink one");
    const { result, recording } = await mustRun(optionsFor({ apply: true }));
    expect(result.summary).toMatchObject({ imported: 3, skipped: 1, failed: 0 });
    expect(recording.finished.find((report) => report.existence === "duplicate")?.title).toBe("Set 1 copy");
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

  test("a folder name the server would refuse stops the run before anything is sent", async () => {
    await writeSource(`x/${"n".repeat(201)}/Late.goodnotes`, "doc-8\nlate");
    const result = await run(optionsFor({ apply: true }), silentReporter);
    expect(result.ok).toBe(false);
    expect(writes()).toEqual([]);
  });
});

describe("records the converter left out", () => {
  test("are counted, never fail the notebook, and their bytes are kept beside the log", async () => {
    await writeSource("x/Odd.goodnotes", "doc-9\nLEFTOUT");
    const { result } = await mustRun(optionsFor({ apply: true }));
    expect(result.exitCode).toBe(0);
    expect(result.summary.leftOut).toBe(2);
    expect((await readdir(join(sandbox, "left-out"))).length).toBe(1);
  });
});
