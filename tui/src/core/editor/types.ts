import type { LinearIssueRef } from "../app-links";
import type { Follow } from "./links";

export type Motion =
  | "left"
  | "right"
  | "up"
  | "down"
  | "wordLeft"
  | "wordRight"
  | "lineStart"
  | "lineEnd"
  | "docStart"
  | "docEnd"
  | "pageUp"
  | "pageDown";

export type Format =
  | "bold"
  | "italic"
  | "strike"
  | "highlight"
  | "code"
  | "link"
  | "wiki"
  | "comment"
  | "heading"
  | "quote"
  | "bullet"
  | "ordered"
  | "callout"
  | "fence";

export const ALL_FORMATS: readonly Format[] = ["bold", "italic", "strike", "highlight", "code", "link", "wiki", "comment", "heading", "quote", "bullet", "ordered", "callout", "fence"];

export type Action =
  | { t: "insert"; c: string }
  | { t: "paste"; text: string }
  | { t: "newline" }
  | { t: "softBreak" }
  | { t: "backspace" }
  | { t: "delete" }
  | { t: "backspaceWord" }
  | { t: "deleteWord" }
  | { t: "indent" }
  | { t: "outdent" }
  | { t: "format"; format: Format }
  | { t: "toggleTask" }
  | { t: "exitCodeBlock" }
  | { t: "move"; motion: Motion; extend: boolean }
  | { t: "selectAll" }
  | { t: "undo" }
  | { t: "redo" }
  | { t: "copy" }
  | { t: "cut" }
  | { t: "click"; x: number; y: number; count: number; extend: boolean }
  | { t: "drag"; x: number; y: number }
  | { t: "scroll"; rows: number };

export function actionEdits(a: Action): boolean {
  return !(a.t === "move" || a.t === "selectAll" || a.t === "copy" || a.t === "click" || a.t === "drag" || a.t === "scroll");
}

export type PastedLink = { link: string; linear: LinearIssueRef | null };

export type Outcome = { changed: boolean; clipboard: string | null; follow: Follow | null; pasted: PastedLink | null };

export function outcome(): Outcome {
  return { changed: false, clipboard: null, follow: null, pasted: null };
}
