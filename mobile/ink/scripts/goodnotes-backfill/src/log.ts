import { appendFileSync, mkdirSync } from "node:fs";
import { dirname } from "node:path";
import { contentText, displayName, folderTreeText, verbOf } from "./describe.ts";
import type { Mode, Reporter } from "./events.ts";

export const createLogReporter = (path: string, now: () => Date = () => new Date()): Reporter => {
  mkdirSync(dirname(path), { recursive: true });
  const line = (text: string): void => {
    appendFileSync(path, `${now().toISOString()} ${text}\n`);
  };
  let mode: Mode = "dry-run";
  return {
    runStarted: (info) => {
      mode = info.mode;
      line(`run ${info.mode} server=${info.server} from=${info.input} notebooks=${String(info.total)} bytes=${String(info.totalBytes)} update=${String(info.update)}`);
    },
    foldersPlanned: (lines) => {
      for (const row of folderTreeText(lines, mode)) line(row);
    },
    notebookStarted: (index, title) => {
      line(`[${String(index)}] start ${title}`);
    },
    stageProgress: () => undefined,
    stageDone: (stage, detail) => {
      line(`  ${stage} done: ${detail}`);
    },
    notebookFinished: (report) => {
      const verb = verbOf(report.outcome, report.written);
      line(`[${String(report.index)}] ${verb} ${displayName(report)} | ${contentText(report)} | ${report.note} | ${report.source}`);
      if (report.error !== null) line(`[${String(report.index)}] ERROR ${report.error}`);
    },
    notice: (text) => {
      line(`NOTICE ${text}`);
    },
    converterOutput: (title, text) => {
      line(`converter output for ${title}:`);
      for (const row of text.split("\n")) appendFileSync(path, `    ${row}\n`);
    },
    runFinished: (summary) => {
      line(
        `folders created=${String(summary.folders.created)} existing=${String(summary.folders.existing)} skipped=${String(summary.folders.skipped)} verified=${String(summary.folders.verified)}`,
      );
      line(
        `done ${summary.mode} imported=${String(summary.imported)} replaced=${String(summary.updated)} skipped=${String(summary.skipped)} failed=${String(summary.failed)} verified=${String(summary.verified)} seconds=${summary.seconds.toFixed(1)}`,
      );
      for (const failure of summary.failures) line(`FAILED ${displayName(failure)}: ${failure.error ?? ""}`);
    },
    runAborted: (message) => {
      line(`ABORTED ${message}`);
    },
  };
};
