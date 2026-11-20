import { createHighlighterCoreSync, type GrammarState, type HighlighterCore, type LanguageRegistration } from "shiki/core";
import { createJavaScriptRegexEngine } from "shiki/engine/javascript";
import bash from "@shikijs/langs/bash";
import c from "@shikijs/langs/c";
import cpp from "@shikijs/langs/cpp";
import csharp from "@shikijs/langs/csharp";
import css from "@shikijs/langs/css";
import diff from "@shikijs/langs/diff";
import docker from "@shikijs/langs/docker";
import go from "@shikijs/langs/go";
import html from "@shikijs/langs/html";
import java from "@shikijs/langs/java";
import javascript from "@shikijs/langs/javascript";
import json from "@shikijs/langs/json";
import jsx from "@shikijs/langs/jsx";
import kotlin from "@shikijs/langs/kotlin";
import lua from "@shikijs/langs/lua";
import make from "@shikijs/langs/make";
import markdown from "@shikijs/langs/markdown";
import php from "@shikijs/langs/php";
import python from "@shikijs/langs/python";
import ruby from "@shikijs/langs/ruby";
import rust from "@shikijs/langs/rust";
import scss from "@shikijs/langs/scss";
import sql from "@shikijs/langs/sql";
import svelte from "@shikijs/langs/svelte";
import swift from "@shikijs/langs/swift";
import toml from "@shikijs/langs/toml";
import tsx from "@shikijs/langs/tsx";
import typescript from "@shikijs/langs/typescript";
import xml from "@shikijs/langs/xml";
import yaml from "@shikijs/langs/yaml";
import zig from "@shikijs/langs/zig";
import type { CodeState, Tokens } from "./highlight";
import type { Rgb } from "./inline";
import { ONE_HALF_DARK } from "./oneHalfDark";

const LANGS: LanguageRegistration[][] = [bash, c, cpp, csharp, css, diff, docker, go, html, java, javascript, json, jsx, kotlin, lua, make, markdown, php, python, ruby, rust, scss, sql, svelte, swift, toml, tsx, typescript, xml, yaml, zig];

const NAMES: Record<string, string> = {
  ts: "typescript",
  typescript: "typescript",
  tsx: "tsx",
  js: "javascript",
  javascript: "javascript",
  jsx: "jsx",
  mjs: "javascript",
  cjs: "javascript",
  py: "python",
  python: "python",
  go: "go",
  sh: "bash",
  bash: "bash",
  json: "json",
  toml: "toml",
  sql: "sql",
  rust: "rust",
  rs: "rust",
  swift: "swift",
  svelte: "svelte",
  yaml: "yaml",
  yml: "yaml",
  html: "html",
  css: "css",
  scss: "scss",
  c: "c",
  h: "c",
  cpp: "cpp",
  java: "java",
  kotlin: "kotlin",
  kt: "kotlin",
  ruby: "ruby",
  rb: "ruby",
  php: "php",
  lua: "lua",
  md: "markdown",
  markdown: "markdown",
  diff: "diff",
  dockerfile: "docker",
  make: "make",
  makefile: "make",
  xml: "xml",
  zig: "zig",
  cs: "csharp",
  csharp: "csharp",
};

const SUBLIME_ALIGNMENT = [{ scope: ["entity.name.function.macro.rust"], settings: { foreground: ONE_HALF_DARK.fg } }];

let core: HighlighterCore | null = null;

function highlighter(): HighlighterCore {
  if (core === null) {
    core = createHighlighterCoreSync({
      themes: [{ name: ONE_HALF_DARK.name, type: "dark", fg: ONE_HALF_DARK.fg, bg: ONE_HALF_DARK.bg, settings: [...ONE_HALF_DARK.settings, ...SUBLIME_ALIGNMENT] }],
      langs: LANGS,
      engine: createJavaScriptRegexEngine({ forgiving: true }),
    });
  }
  return core;
}

const states = new Map<string, GrammarState>();
let nextState = 0;

function remember(state: GrammarState | undefined): string {
  if (state === undefined) {
    return "";
  }
  nextState += 1;
  const id = String(nextState);
  states.set(id, state);
  if (states.size > 50_000) {
    const oldest = states.keys().next().value;
    if (oldest !== undefined) {
      states.delete(oldest);
    }
  }
  return id;
}

function hex(color: string | undefined): Rgb {
  const m = /^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})/i.exec(color ?? ONE_HALF_DARK.fg) ?? /^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})/i.exec(ONE_HALF_DARK.fg);
  if (m === null) {
    return [0xdc, 0xdf, 0xe4];
  }
  return [parseInt(m[1] ?? "dc", 16), parseInt(m[2] ?? "df", 16), parseInt(m[3] ?? "e4", 16)];
}

export function grammarOf(lang: string): string | null {
  return NAMES[lang] ?? null;
}

export function shikiLine(state: CodeState, text: string): Tokens {
  const lang = grammarOf(state.lang);
  if (lang === null) {
    return [];
  }
  const h = highlighter();
  const options = { lang, theme: ONE_HALF_DARK.name, grammarState: states.get(state.stack) };
  const lines = h.codeToTokensBase(text, options);
  state.stack = remember(h.getLastGrammarState(text, options));
  const tokens: Array<readonly [number, Rgb]> = [];
  for (const token of lines[0] ?? []) {
    const count = [...token.content].length;
    if (count === 0) {
      continue;
    }
    const color = hex(token.color);
    const last = tokens[tokens.length - 1];
    if (last !== undefined && last[1][0] === color[0] && last[1][1] === color[1] && last[1][2] === color[2]) {
      tokens[tokens.length - 1] = [last[0] + count, last[1]];
    } else {
      tokens.push([count, color]);
    }
  }
  return tokens;
}
