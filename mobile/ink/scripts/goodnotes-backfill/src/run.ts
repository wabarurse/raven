import { copyFile, mkdir, readdir, rm } from "node:fs/promises";
import { join } from "node:path";
import { convertFile } from "./convert.ts";
import type { Converted } from "./convert.ts";
import { discover } from "./discover.ts";
import type { Source } from "./discover.ts";
import type { Mode, NotebookReport, Outcome, Reporter, RunSummary } from "./events.ts";
import { classify, decide, sameContent } from "./plan.ts";
import type { Decision, Existence } from "./plan.ts";
import { fail, messageOf, ok } from "./result.ts";
import type { Result } from "./result.ts";
import { createServer } from "./server.ts";
import type { BlobRef, InkServer, RemoteNotebook, Snapshot } from "./server.ts";

export type RunOptions = {
  input: string;
  server: string;
  apply: boolean;
  update: boolean;
  overwriteDeviceEdits: boolean;
  strict: boolean;
  converter: string;
  workRoot: string;
  keepWork: boolean;
  logPath: string;
  leftOutDirectory: string;
  fetch?: typeof fetch;
  retryDelayMs?: number;
};

export type RunResult = { exitCode: number; summary: RunSummary };

type Upload = { blob: BlobRef; path: string; bytes: number };

const MAX_BLOB_BYTES = 64 * 1024 * 1024;
const MAX_TITLE_LENGTH = 500;

const uploadsOf = (local: Converted, remote: RemoteNotebook | undefined): Upload[] => {
  const knownPages = new Set(remote?.pages.map((page) => `${page.id.toLowerCase()}/${page.hash}`) ?? []);
  const knownAssets = new Set(remote?.assets ?? []);
  const uploads: Upload[] = [];
  if (remote?.manifestHash !== local.manifest.hash) {
    uploads.push({ blob: { kind: "manifest", hash: local.manifest.hash }, path: local.manifest.path, bytes: local.manifest.bytes });
  }
  for (const page of local.pages) {
    if (!knownPages.has(`${page.id}/${page.hash}`)) uploads.push({ blob: { kind: "page", id: page.id, hash: page.hash }, path: page.path, bytes: page.bytes });
  }
  for (const asset of local.assets) {
    if (!knownAssets.has(asset.hash)) uploads.push({ blob: { kind: "asset", hash: asset.hash }, path: asset.path, bytes: asset.bytes });
  }
  return uploads;
};

const blank = (index: number, source: Source): NotebookReport => ({
  index,
  title: source.title,
  source: source.relative,
  outcome: "fail",
  written: false,
  existence: null,
  pages: 0,
  stats: null,
  bytes: source.bytes,
  note: "",
  error: null,
  seconds: 0,
});

const failed = (base: NotebookReport, error: string): NotebookReport => ({ ...base, outcome: "fail", written: false, error });

const keepLeftOut = async (workDirectory: string, destination: string, index: number): Promise<void> => {
  const names = (await readdir(workDirectory)).filter((name) => name.endsWith(".unknown-records.json"));
  if (names.length === 0) return;
  await mkdir(destination, { recursive: true });
  for (const name of names) await copyFile(join(workDirectory, name), join(destination, `${String(index).padStart(3, "0")} ${name}`));
};

const sizeText = (bytes: number): string => `${(bytes / (1024 * 1024)).toFixed(1)} MB`;

const writeNotebook = async (
  server: InkServer,
  local: Converted,
  decision: Extract<Decision, { action: "import" | "update" }>,
  remote: RemoteNotebook | undefined,
  reporter: Reporter,
): Promise<Result<true>> => {
  const uploads = uploadsOf(local, remote);
  const oversize = uploads.find((upload) => upload.bytes > MAX_BLOB_BYTES);
  if (oversize !== undefined) return fail(`a file of ${sizeText(oversize.bytes)} is over the server's 64 MB limit for one file; nothing was uploaded`);
  const totalBytes = uploads.reduce((sum, upload) => sum + upload.bytes, 0);
  let doneBytes = 0;
  reporter.stageProgress("upload", 0, totalBytes, `0/${String(uploads.length)} files`);
  for (const [position, upload] of uploads.entries()) {
    const data = new Uint8Array(await Bun.file(upload.path).arrayBuffer());
    const put = await server.putBlob(local.notebookId, upload.blob, data);
    if (!put.ok) return fail(`upload failed after ${String(position)} of ${String(uploads.length)} files: ${put.error}. Nothing was pushed; a rerun is safe`);
    doneBytes += upload.bytes;
    reporter.stageProgress("upload", doneBytes, totalBytes, `${String(position + 1)}/${String(uploads.length)} files`);
  }
  const pushed = await server.push({
    id: local.notebookId,
    title: local.title,
    pageCount: local.pageCount,
    coverTone: local.coverTone,
    manifestHash: local.manifest.hash,
    pages: local.pages.map((page) => ({ id: page.id, hash: page.hash })),
    assets: local.assets.map((asset) => asset.hash),
    createdAt: local.createdAt,
    editedAt: local.editedAt,
    baseRevision: decision.baseRevision,
  });
  if (!pushed.ok) return fail(`the files are up but the notebook was not recorded: ${pushed.error}. A rerun is safe`);
  const alreadyThere = pushed.data.server !== null && sameContent(pushed.data.server, local);
  if (pushed.data.status !== "applied" && !alreadyThere) return fail(`the server did not accept the notebook (${pushed.data.status}): it holds a newer edit`);
  reporter.stageDone("upload", `${String(uploads.length)} files, ${sizeText(totalBytes)}`);
  return ok(true);
};

const totalsOf = (reports: readonly NotebookReport[], mode: Mode, seconds: number, verified: number | null): RunSummary => {
  const written = reports.filter((report) => report.outcome === "import" || report.outcome === "update");
  const count = (outcome: Outcome): number => reports.filter((report) => report.outcome === outcome).length;
  const sum = (pick: (report: NotebookReport) => number): number => written.reduce((total, report) => total + pick(report), 0);
  return {
    mode,
    imported: count("import"),
    updated: count("update"),
    skipped: count("skip"),
    failed: count("fail"),
    pages: sum((report) => report.pages),
    strokes: sum((report) => report.stats?.strokes ?? 0),
    pictures: sum((report) => report.stats?.pictures ?? 0),
    pdfFiles: sum((report) => report.stats?.pdfFiles ?? 0),
    leftOut: reports.reduce((total, report) => total + (report.stats?.leftOut ?? 0), 0),
    bytes: sum((report) => report.bytes),
    seconds,
    verified,
    failures: reports.filter((report) => report.outcome === "fail"),
  };
};

const noteOf = (existence: Existence, decision: Decision, apply: boolean): string => {
  if (decision.action === "skip") return decision.reason;
  if (decision.action === "update") return apply ? "replaced on the server" : "would replace it on the server";
  return existence === "new" ? (apply ? "added to the server" : "would add to the server") : apply ? "added" : "would add";
};

type RunContext = { options: RunOptions; server: InkServer; snapshot: Snapshot; seen: Set<string>; reporter: Reporter };

type SourceOutcome = { report: NotebookReport; written: Converted | null };

const planAndWrite = async (context: RunContext, base: NotebookReport, local: Converted): Promise<SourceOutcome> => {
  const { options, snapshot, seen } = context;
  const existence = classify(local, snapshot, seen);
  seen.add(local.notebookId);
  const decision = decide(existence, local, snapshot, options);
  const report: NotebookReport = {
    ...base,
    outcome: decision.action,
    existence,
    pages: local.pageCount,
    stats: local.stats,
    bytes: local.bytes,
    note: noteOf(existence, decision, options.apply),
  };
  if (!options.apply || decision.action === "skip") return { report, written: null };
  const done = await writeNotebook(context.server, local, decision, snapshot.notebooks.get(local.notebookId), context.reporter);
  return done.ok ? { report: { ...report, written: true }, written: local } : { report: failed(report, done.error), written: null };
};

const processSource = async (context: RunContext, index: number, source: Source, workDirectory: string): Promise<SourceOutcome> => {
  const { options, reporter } = context;
  const base = blank(index, source);
  try {
    reporter.stageProgress("convert", 0, 1, "converting");
    const converted = await convertFile({
      converter: options.converter,
      file: source.file,
      title: source.title,
      workDirectory,
      strict: options.strict,
      onOutput: (text) => { reporter.converterOutput(source.title, text); },
    });
    if (!converted.ok) return { report: failed(base, converted.error), written: null };
    const local = converted.data;
    reporter.stageDone("convert", `${String(local.pageCount)} pages, ${String(local.stats.strokes)} strokes`);
    if (local.stats.leftOut > 0) await keepLeftOut(workDirectory, options.leftOutDirectory, index);
    return await planAndWrite(context, base, local);
  } catch (error) {
    return { report: failed(base, `unexpected: ${messageOf(error)}`), written: null };
  }
};

const verifyWritten = async (
  server: InkServer,
  written: readonly { local: Converted; position: number }[],
  reports: NotebookReport[],
  reporter: Reporter,
): Promise<number | null> => {
  const after = await server.pull();
  if (!after.ok) {
    reporter.notice(`could not read the server back to verify: ${after.error}`);
    return null;
  }
  let verified = 0;
  for (const { local, position } of written) {
    const remote = after.data.notebooks.get(local.notebookId);
    if (remote !== undefined && sameContent(remote, local)) {
      verified += 1;
      continue;
    }
    const original = reports[position];
    if (original !== undefined) reports[position] = failed(original, "pushed, but reading the server back does not show it as pushed");
    reporter.notice(`verify failed: ${local.title} is not on the server as pushed`);
  }
  return verified;
};

export const run = async (options: RunOptions, reporter: Reporter): Promise<Result<RunResult>> => {
  const started = Date.now();
  const mode: Mode = options.apply ? "apply" : "dry-run";
  const discovery = await discover(options.input);
  if (!discovery.ok) return discovery;
  const { sources } = discovery.data;
  if (sources.length === 0) return fail(`no .goodnotes files under ${discovery.data.input}`);
  const tooLong = sources.find((source) => source.title.length > MAX_TITLE_LENGTH);
  if (tooLong !== undefined) return fail(`the title of ${tooLong.relative} is longer than the server's ${String(MAX_TITLE_LENGTH)} characters`);

  const server = createServer(options.server, {
    ...(options.fetch !== undefined ? { fetch: options.fetch } : {}),
    ...(options.retryDelayMs !== undefined ? { retryDelayMs: options.retryDelayMs } : {}),
  });
  const snapshot = await server.pull();
  if (!snapshot.ok) {
    const hint = snapshot.error.includes("answered 404") ? " (is this the private tailnet address? the public domain has no API)" : "";
    return fail(`${server.url}: ${snapshot.error}${hint}`);
  }

  reporter.runStarted({
    mode,
    server: server.url,
    input: discovery.data.input,
    total: sources.length,
    totalBytes: sources.reduce((sum, source) => sum + source.bytes, 0),
    logPath: options.logPath,
    update: options.update,
    folders: discovery.data.metaFolders.length,
  });

  const reports: NotebookReport[] = [];
  const written: { local: Converted; position: number }[] = [];
  const seen = new Set<string>();

  for (const [position, source] of sources.entries()) {
    const begun = Date.now();
    const workDirectory = join(options.workRoot, String(position + 1).padStart(3, "0"));
    reporter.notebookStarted(position + 1, source.title);
    const outcome = await processSource({ options, server, snapshot: snapshot.data, seen, reporter }, position + 1, source, workDirectory);
    if (!options.keepWork) await rm(workDirectory, { recursive: true, force: true });
    if (outcome.written !== null) written.push({ local: outcome.written, position });
    const report = { ...outcome.report, seconds: (Date.now() - begun) / 1000 };
    reports.push(report);
    reporter.notebookFinished(report);
  }

  const verified = options.apply && written.length > 0 ? await verifyWritten(server, written, reports, reporter) : null;

  const summary = totalsOf(reports, mode, (Date.now() - started) / 1000, verified);
  reporter.runFinished(summary);
  return ok({ exitCode: summary.failed > 0 ? 1 : 0, summary });
};
