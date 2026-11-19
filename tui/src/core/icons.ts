export type IconSet = "nerd" | "ascii";

export const ICON_SET_NAMES: readonly IconSet[] = ["nerd", "ascii"];

export function iconSetNamed(name: string): IconSet | null {
  return name === "nerd" || name === "ascii" ? name : null;
}

export type Icon =
  | "private"
  | "public"
  | "handwritten"
  | "picture"
  | "pdf"
  | "video"
  | "refine"
  | "folded"
  | "unfolded"
  | "note"
  | "info"
  | "tip"
  | "warning"
  | "danger"
  | "success"
  | "question"
  | "quote"
  | "example"
  | "bug"
  | "bookmark";

const TABLE: Record<Icon, readonly [string, string, string]> = {
  private: ["fa-lock", "\u{f023}", "-"],
  public: ["fa-globe", "\u{f0ac}", "@"],
  handwritten: ["fa-pencil", "\u{f040}", "~"],
  picture: ["fa-file_image_o", "\u{f1c5}", "#"],
  pdf: ["fa-file_pdf_o", "\u{f1c1}", "="],
  video: ["fa-file_video_o", "\u{f1c8}", ">"],
  refine: ["cod-sparkle", "\u{ec10}", "*"],
  folded: ["fa-caret_right", "\u{f0da}", ">"],
  unfolded: ["fa-caret_down", "\u{f0d7}", "v"],
  note: ["fa-pencil_square_o", "\u{f044}", "~"],
  info: ["fa-info_circle", "\u{f05a}", "i"],
  tip: ["fa-lightbulb_o", "\u{f0eb}", "*"],
  warning: ["fa-warning", "\u{f071}", "!"],
  danger: ["fa-ban", "\u{f05e}", "x"],
  success: ["fa-check", "\u{f00c}", "+"],
  question: ["fa-question_circle", "\u{f059}", "?"],
  quote: ["fa-quote_left", "\u{f10d}", "\""],
  example: ["fa-list_ul", "\u{f0ca}", "="],
  bug: ["fa-bug", "\u{f188}", "#"],
  bookmark: ["fa-bookmark", "\u{f02e}", "^"],
};

export const ALL_ICONS: readonly Icon[] = [
  "private", "public", "handwritten", "picture", "pdf", "video", "refine", "folded", "unfolded",
  "note", "info", "tip", "warning", "danger", "success", "question", "quote", "example", "bug", "bookmark",
];

export function nerd(icon: Icon): readonly [string, string] {
  const row = TABLE[icon];
  return [row[0], row[1]];
}

export function ascii(icon: Icon): string {
  return TABLE[icon][2];
}

export function glyphIn(icon: Icon, set: IconSet): string {
  return set === "nerd" ? TABLE[icon][1] : TABLE[icon][2];
}

let current: IconSet = "nerd";

export function currentIconSet(): IconSet {
  return current;
}

export function setIconSet(set: IconSet): void {
  current = set;
}

export function glyph(icon: Icon): string {
  return glyphIn(icon, current);
}

export function shareIcon(isPublic: boolean): string {
  return glyph(isPublic ? "public" : "private");
}
