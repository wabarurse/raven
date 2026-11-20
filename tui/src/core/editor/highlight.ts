import type { Rgb } from "./inline";
import { shikiLine } from "./shiki";

export type Tokens = Array<readonly [number, Rgb]>;

export type CodeState = { lang: string; stack: string };

const ALIASES: Record<string, string> = { shell: "sh", zsh: "sh", console: "sh", golang: "go", "c++": "cpp", node: "js", rustlang: "rs" };

const KNOWN = new Set([
  "ts", "typescript", "tsx", "js", "javascript", "jsx", "mjs", "cjs", "py", "python", "go", "sh", "bash", "json", "toml",
  "sql", "rust", "rs", "swift", "svelte", "yaml", "yml", "html", "css", "scss", "c", "cpp", "h", "java", "kotlin", "kt",
  "ruby", "rb", "php", "lua", "md", "markdown", "diff", "dockerfile", "make", "makefile", "xml", "zig", "cs", "csharp",
]);

export function language(info: string): string | null {
  const rest = info.replace(/^[`~]+/, "");
  const word = rest.split(/\s+/u).find((w) => w !== "");
  return word ?? null;
}

export function start(lang: string): CodeState | null {
  const lower = lang.toLowerCase();
  const name = ALIASES[lower] ?? lower;
  return KNOWN.has(name) ? { lang: name, stack: "" } : null;
}

export function line(state: CodeState, text: string): Tokens {
  return highlighter(state, text);
}

export type Highlighter = (state: CodeState, text: string) => Tokens;

let highlighter: Highlighter = shikiLine;

export function setHighlighter(h: Highlighter): void {
  highlighter = h;
}
