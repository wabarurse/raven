import { bytesText, plural, thousands } from "./format.ts";
import type { NotebookReport, Outcome } from "./events.ts";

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
