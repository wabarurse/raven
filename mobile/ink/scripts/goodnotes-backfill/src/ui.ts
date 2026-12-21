import { bar, bytesText, durationText, fit, plural, thousands } from "./format.ts";
import { contentText, displayName, folderTreeText, glyphOf, leftOutText, verbOf } from "./describe.ts";
import type { NotebookReport, Reporter, RunInfo, RunSummary, Stage } from "./events.ts";

export type Screen = {
  write: (text: string) => void;
  columns: () => number;
  live: boolean;
  color: boolean;
};

type StageState = { done: number; total: number; detail: string; finished: boolean };

type Current = { index: number; title: string; convert: StageState | null; upload: StageState | null };

const RESET = "\u001B[0m";
const CODES = { red: "31", green: "32", yellow: "33", cyan: "36", dim: "2", bold: "1" } as const;
type Tone = keyof typeof CODES;

const MIN_REDRAW_MS = 70;

export const createScreenReporter = (screen: Screen, now: () => number = Date.now): Reporter => {
  let info: RunInfo | null = null;
  let current: Current | null = null;
  let finished = 0;
  let foldersStage: StageState | null = null;
  let regionLines = 0;
  let lastDraw = 0;
  let startedAt = now();
  const counts = { added: 0, replaced: 0, skipped: 0, failed: 0 };

  const paint = (tone: Tone, text: string): string => (screen.color ? `\u001B[${CODES[tone]}m${text}${RESET}` : text);

  const fractionOfCurrent = (): number => {
    if (current === null) return 0;
    const convertDone = current.convert?.finished === true;
    const upload = current.upload;
    if (info?.mode !== "apply") return convertDone ? 0.9 : 0;
    const uploadFraction = upload === null ? 0 : upload.finished ? 1 : upload.total > 0 ? upload.done / upload.total : 0;
    return (convertDone ? 0.2 : 0) + 0.8 * uploadFraction;
  };

  const stageLine = (label: string, stage: StageState | null, width: number): string => {
    const barWidth = Math.max(8, Math.min(24, width - 40));
    if (stage === null) return `${label.padEnd(8)} ${paint("dim", `${"░".repeat(barWidth)}  waiting`)}`;
    const fraction = stage.finished ? 1 : stage.total > 0 ? stage.done / stage.total : 0;
    return `${label.padEnd(8)} ${paint(stage.finished ? "green" : "cyan", bar(fraction, barWidth))}  ${fit(stage.detail, Math.max(0, width - barWidth - 12))}`;
  };

  const regionText = (): string[] => {
    if (info === null) return [];
    const width = Math.max(40, screen.columns() - 1);
    const total = info.total;
    const fraction = total > 0 ? (finished + fractionOfCurrent()) / total : 0;
    const barWidth = Math.max(10, Math.min(36, width - 60));
    const elapsed = durationText((now() - startedAt) / 1000);
    const tallies = `${paint("green", `+${String(counts.added + counts.replaced)}`)} ${paint("dim", `=${String(counts.skipped)}`)} ${paint(counts.failed > 0 ? "red" : "dim", `✗${String(counts.failed)}`)}`;
    const lines = [
      `${"overall".padEnd(8)} ${paint("cyan", bar(fraction, barWidth))}  ${String(finished)}/${String(total)} notebooks · ${String(Math.round(fraction * 100))}% · ${elapsed}  ${tallies}`,
    ];
    if (foldersStage !== null && info.mode === "apply") lines.push(stageLine("folders", foldersStage, width));
    if (current === null) return lines;
    lines.push(`${"now".padEnd(8)} ${fit(`[${String(current.index)}/${String(total)}] ${current.title}`, width - 9)}`);
    lines.push(stageLine("convert", current.convert, width));
    if (info.mode === "apply") lines.push(stageLine("upload", current.upload, width));
    else lines.push(`${"server".padEnd(8)} ${paint("dim", "read-only check, nothing is written")}`);
    return lines;
  };

  const clearRegion = (): void => {
    if (!screen.live || regionLines === 0) return;
    screen.write(`\u001B[${String(regionLines)}A\u001B[J`);
    regionLines = 0;
  };

  const drawRegion = (): void => {
    if (!screen.live) return;
    const lines = regionText();
    screen.write(lines.map((line) => `${line}\n`).join(""));
    regionLines = lines.length;
    lastDraw = now();
  };

  const print = (text: string): void => {
    clearRegion();
    screen.write(`${text}\n`);
    drawRegion();
  };

  const redrawSoon = (force: boolean): void => {
    if (!screen.live) return;
    if (!force && now() - lastDraw < MIN_REDRAW_MS) return;
    clearRegion();
    drawRegion();
  };

  const finishedBlock = (report: NotebookReport, width: number): string => {
    const tone: Tone = report.outcome === "fail" ? "red" : report.outcome === "skip" ? "dim" : "green";
    const verb = verbOf(report.outcome, report.written);
    const head = `${paint(tone, `${glyphOf(report.outcome)} ${verb.padEnd(13)}`)} ${fit(displayName(report), Math.max(20, width - 24))}`;
    const lines = [`${head}  ${paint("dim", durationText(report.seconds))}`];
    if (report.outcome === "fail") {
      lines.push(...(report.error ?? "failed").split("\n").map((line) => `    ${paint("red", line)}`));
    } else {
      lines.push(`    ${paint("dim", `${contentText(report)}  —  ${report.note}`)}`);
    }
    const warn = leftOutText(report);
    if (warn !== null) lines.push(`    ${paint("yellow", `! ${warn}`)}`);
    return lines.join("\n");
  };

  const summaryBlock = (summary: RunSummary): string => {
    const dry = summary.mode === "dry-run";
    const rule = "─".repeat(Math.min(72, Math.max(20, screen.columns() - 1)));
    const lines = [paint("dim", rule)];
    lines.push(paint("bold", `${dry ? "dry run" : "apply"} finished in ${durationText(summary.seconds)}${dry ? " — nothing was written" : ""}`));
    const row = (label: string, value: number, tone: Tone | null = null): string => {
      const text = `${label.padEnd(14)} ${String(value)}`;
      return `  ${tone === null ? text : paint(tone, text)}`;
    };
    lines.push(row(dry ? "would add" : "imported", summary.imported, "green"));
    if (summary.updated > 0) lines.push(row(dry ? "would replace" : "replaced", summary.updated, "green"));
    lines.push(row("skipped", summary.skipped));
    lines.push(row("failed", summary.failed, summary.failed > 0 ? "red" : null));
    lines.push(
      `  ${dry ? "to write" : "written"}: ${plural(summary.pages, "page")} · ${plural(summary.strokes, "stroke")} · ${plural(summary.pictures, "picture")} · ${plural(summary.pdfFiles, "PDF")} · ${bytesText(summary.bytes)}`,
    );
    const f = summary.folders;
    lines.push(`  folders: ${String(f.created)} ${dry ? "would be created" : "created"}, ${String(f.existing)} already there${f.skipped > 0 ? `, ${String(f.skipped)} deleted on the server (not recreated)` : ""}${f.verified !== null ? ` · ${String(f.verified)} read back` : ""}`);
    if (summary.leftOut > 0) lines.push(paint("yellow", `  ${thousands(summary.leftOut)} records left out of notebooks (kept beside the log)`));
    if (summary.verified !== null) lines.push(`  read back from the server: ${String(summary.verified)} of ${String(summary.imported + summary.updated)} as pushed`);
    if (summary.failures.length > 0) {
      lines.push("", paint("red", `${plural(summary.failures.length, "failure")}:`));
      for (const failure of summary.failures) {
        lines.push(`  ${paint("red", "✗")} ${displayName(failure)}`, ...(failure.error ?? "failed").split("\n").map((line) => `      ${line}`));
      }
    }
    if (info !== null) lines.push("", `log: ${info.logPath}`);
    return lines.join("\n");
  };

  return {
    runStarted: (started) => {
      info = started;
      startedAt = now();
      const dry = started.mode === "dry-run";
      screen.write(
        [
          paint("bold", `goodnotes backfill — ${dry ? "DRY RUN (nothing is written)" : "APPLY (writes to the server)"}`),
          `  server  ${started.server}`,
          `  from    ${started.input}`,
          `  found   ${plural(started.total, "notebook")}, ${bytesText(started.totalBytes)}${started.folders > 0 ? `, ${plural(started.folders, "folder")}${started.metaFolders > 0 ? ` (${String(started.metaFolders)} listed in .goodnotesmeta)` : ""}` : ""}`,
          `  log     ${started.logPath}`,
          started.update ? "  --update: notebooks already on the server are replaced" : "  notebooks already on the server are skipped",
          "",
        ].join("\n") + "\n",
      );
      drawRegion();
    },
    notebookStarted: (index, title) => {
      current = { index, title, convert: null, upload: null };
      redrawSoon(true);
    },
    stageProgress: (stage: Stage, done, total, detail) => {
      const state: StageState = { done, total, detail, finished: false };
      if (stage === "folders") foldersStage = state;
      else if (current === null) return;
      else if (stage === "convert") current.convert = state;
      else current.upload = state;
      redrawSoon(false);
    },
    stageDone: (stage: Stage, detail) => {
      const state: StageState = { done: 1, total: 1, detail, finished: true };
      if (stage === "folders") foldersStage = state;
      else if (current === null) return;
      else if (stage === "convert") current.convert = state;
      else current.upload = state;
      redrawSoon(true);
    },
    foldersPlanned: (lines) => {
      const rows = folderTreeText(lines, info?.mode ?? "dry-run");
      const [headline = "", ...tree] = rows;
      const painted = tree.map((row, index) => {
        const line = lines[index];
        return line === undefined ? row : paint(line.state === "new" ? "green" : "dim", row);
      });
      print([paint("bold", headline), ...painted, ""].join("\n"));
    },
    runAborted: (message) => {
      clearRegion();
      current = null;
      screen.write(`${paint("red", `stopped: ${message}`)}\n`);
    },
    notebookFinished: (report) => {
      finished += 1;
      if (report.outcome === "import") counts.added += 1;
      else if (report.outcome === "update") counts.replaced += 1;
      else if (report.outcome === "skip") counts.skipped += 1;
      else counts.failed += 1;
      current = null;
      print(finishedBlock(report, Math.max(60, screen.columns() - 1)));
    },
    notice: (text) => {
      print(paint("yellow", `! ${text}`));
    },
    converterOutput: () => undefined,
    runFinished: (summary) => {
      clearRegion();
      current = null;
      screen.write(`${summaryBlock(summary)}\n`);
    },
  };
};
