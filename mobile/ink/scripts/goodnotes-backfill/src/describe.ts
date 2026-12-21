import { bytesText, plural, thousands } from "./format.ts";
import type { FolderLine, Mode, NotebookReport, Outcome } from "./events.ts";

export const verbOf = (outcome: Outcome, written: boolean): string => {
  switch (outcome) {
    case "import":
      return written ? "imported" : "would add";
    case "update":
      return written ? "replaced" : "would replace";
    case "skip":
      return "skipped";
    case "fail":
      return "FAILED";
  }
};

export const glyphOf = (outcome: Outcome): string => {
  switch (outcome) {
    case "import":
      return "+";
    case "update":
      return "~";
    case "skip":
      return "=";
    case "fail":
      return "✗";
  }
};

export const contentText = (report: NotebookReport): string => {
  const stats = report.stats;
  if (stats === null) return bytesText(report.bytes);
  return [
    plural(report.pages, "page"),
    plural(stats.strokes, "stroke"),
    plural(stats.pictures, "picture"),
    plural(stats.pdfFiles, "PDF"),
    bytesText(report.bytes),
  ].join(" · ");
};

export const leftOutText = (report: NotebookReport): string | null => {
  const count = report.stats?.leftOut ?? 0;
  return count > 0 ? `${thousands(count)} ${count === 1 ? "record" : "records"} left out of the notebook` : null;
};

export const displayName = (report: NotebookReport): string => [...report.folder, report.title].join(" / ");

const folderGlyph = (state: FolderLine["state"]): string => {
  switch (state) {
    case "new":
      return "+";
    case "exists":
    case "sibling":
      return "=";
    case "deleted":
      return "-";
  }
};

const folderNote = (line: FolderLine, mode: Mode): string => {
  const count = plural(line.notebooks, "notebook");
  switch (line.state) {
    case "new":
      return `${mode === "apply" ? "created" : "would create"}, ${count}${line.fromMeta && line.notebooks === 0 ? " (empty folder from .goodnotesmeta)" : ""}`;
    case "exists":
      return `already on the server, ${count}`;
    case "sibling":
      return `a folder with this name is already there and is reused, ${count}`;
    case "deleted":
      return `deleted on the server, not recreated: its notebooks go to the folder above, ${count}`;
  }
};

export const folderTreeText = (lines: readonly FolderLine[], mode: Mode): string[] => {
  const fresh = lines.filter((line) => line.state === "new").length;
  const gone = lines.filter((line) => line.state === "deleted").length;
  const goneText = gone > 0 ? `, ${String(gone)} deleted on the server` : "";
  const out = [`folders: ${String(lines.length)} (${String(fresh)} ${mode === "apply" ? "to create" : "new"}, ${String(lines.length - fresh - gone)} already there${goneText})`];
  for (const line of lines) {
    const indent = "  ".repeat(line.depth);
    out.push(`${indent}${folderGlyph(line.state)} ${line.path[line.path.length - 1] ?? ""}  —  ${folderNote(line, mode)}`);
  }
  return out;
};
