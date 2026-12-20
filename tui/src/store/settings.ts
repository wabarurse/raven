import { readFileSync } from "node:fs";
import { err, errorText, ok, type Result } from "../result";
import { ioError, ioMessage, storeErrorText, type StoreError } from "./errors";
import { createOwnerOnly, tighten, writeOwnerOnly } from "./fsx";
import { parseToml, tomlGet, tomlString, type TomlEntry, type TomlTable } from "./toml";

export class Secret {
  readonly #value: string;

  constructor(value = "") {
    this.#value = value.trim();
  }

  masked(): string {
    return "•".repeat(Array.from(this.#value).length);
  }

  expose(): string {
    return this.#value;
  }

  isEmpty(): boolean {
    return this.#value === "";
  }

  equals(other: Secret): boolean {
    return this.#value === other.#value;
  }

  toString(): string {
    return this.#value === "" ? "Secret(empty)" : "Secret(…)";
  }

  toJSON(): string {
    return this.toString();
  }
}

export const TEMPLATE = `# raven-tui settings. Edit with \`:settings\` or \`raven-tui settings\`; changes apply on save.
server_url = ""            # empty = your server on the tailnet (http://localhost:8080 under IS_DEV)
openai_api_key = ""        # refine (Shift+R)

[refine]
model = "gpt-6-luna"
effort = "low"             # none | low | medium | high

[display]
images = "auto"            # auto | kitty | iterm2 | sixel | blocks | off
enter_on_attachment = "auto"   # auto | viewer | quicklook   (D7)
inline_max_rows = 24
line_numbers = "off"       # off | absolute | relative
icons = "nerd"             # nerd (Nerd Font symbols) | ascii (no symbol font needed)

[graph]                    # what the view-only graph shows (desktop's defaults)
tags = false
attachments = false
orphans = false
labels = 1                 # 0 none, 1 hubs, 2 all
scope = "all"              # all, or notes (notes only)
depth = 1                  # a local graph (:graph in a note) reaches this many links away (1-5)
`;

export const FILE_NAME = "settings.toml";
export const EFFORTS = ["none", "low", "medium", "high"];
export const GRAPH_SCOPES = ["all", "notes"];
export const IMAGES = ["auto", "kitty", "iterm2", "sixel", "blocks", "off"];
export const ENTER_ON_ATTACHMENT = ["auto", "viewer", "quicklook"];
export const LINE_NUMBERS = ["off", "absolute", "relative"];
export const ICONS = ["nerd", "ascii"];

export type Settings = {
  serverUrl: string;
  apiToken: Secret;
  openaiApiKey: Secret;
  refine: { model: string; effort: string };
  display: { images: string; enterOnAttachment: string; inlineMaxRows: number; lineNumbers: string; icons: string };
  graph: { tags: boolean; attachments: boolean; orphans: boolean; labels: number; scope: string; depth: number };
};

export function defaultSettings(): Settings {
  return {
    serverUrl: "",
    apiToken: new Secret(),
    openaiApiKey: new Secret(),
    refine: { model: "gpt-6-luna", effort: "low" },
    display: { images: "auto", enterOnAttachment: "auto", inlineMaxRows: 24, lineNumbers: "off", icons: "nerd" },
    graph: { tags: false, attachments: false, orphans: false, labels: 1, scope: "all", depth: 1 },
  };
}

export function settingsEqual(a: Settings, b: Settings): boolean {
  return (
    a.serverUrl === b.serverUrl &&
    a.apiToken.equals(b.apiToken) &&
    a.openaiApiKey.equals(b.openaiApiKey) &&
    JSON.stringify([a.refine, a.display, a.graph]) === JSON.stringify([b.refine, b.display, b.graph])
  );
}

export type Problem = { line: number | null; message: string };

export function problemText(p: Problem): string {
  return p.line === null ? `${FILE_NAME}: ${p.message}` : `${FILE_NAME}:${String(p.line)}: ${p.message}`;
}

export type Parsed = { settings: Settings; unknown: Array<[number, string]> };

class Reader {
  unknown: Array<[number, string]> = [];

  problem(entry: TomlEntry | null, message: string): Problem {
    return { line: entry === null ? null : entry.line, message };
  }

  string(table: TomlTable, name: string, key: string, into: string): Result<string, Problem> {
    const e = tomlGet(table, key);
    if (e === null) {
      return ok(into);
    }
    if (e.value === null) {
      return err(this.problem(e, `${name}: expected a value, not a table`));
    }
    if (e.value.t !== "string") {
      return err(this.problem(e, `${name}: expected a string`));
    }
    return ok(e.value.value.trim());
  }

  choice(table: TomlTable, name: string, key: string, allowed: string[], into: string): Result<string, Problem> {
    const found = this.string(table, name, key, into);
    if (!found.ok) {
      return found;
    }
    if (!allowed.includes(found.data)) {
      return err(this.problem(tomlGet(table, key), `${name}: expected one of ${allowed.join(" | ")}`));
    }
    return found;
  }

  bool(table: TomlTable, name: string, key: string, into: boolean): Result<boolean, Problem> {
    const e = tomlGet(table, key);
    if (e === null) {
      return ok(into);
    }
    if (e.value === null) {
      return err(this.problem(e, `${name}: expected a value, not a table`));
    }
    if (e.value.t !== "bool") {
      return err(this.problem(e, `${name}: expected true or false`));
    }
    return ok(e.value.value);
  }

  integer(table: TomlTable, name: string, key: string, range: [number, number], into: number): Result<number, Problem> {
    const e = tomlGet(table, key);
    if (e === null) {
      return ok(into);
    }
    if (e.value === null) {
      return err(this.problem(e, `${name}: expected a value, not a table`));
    }
    if (e.value.t !== "integer" || e.value.value < range[0] || e.value.value > range[1]) {
      return err(this.problem(e, `${name}: expected a whole number from ${String(range[0])} to ${String(range[1])}`));
    }
    return ok(e.value.value);
  }

  table(root: TomlTable, key: string): Result<TomlTable | null, Problem> {
    const e = tomlGet(root, key);
    if (e === null) {
      return ok(null);
    }
    if (e.table === null) {
      return err(this.problem(e, `${key}: expected a [${key}] table`));
    }
    return ok(e.table);
  }

  noteUnknown(table: TomlTable, prefix: string, known: string[]): void {
    for (const e of table.entries) {
      if (!known.includes(e.key)) {
        this.unknown.push([e.keyLine, `${prefix}${e.key}`]);
      }
    }
  }
}

export function parseSettings(text: string): Result<Parsed, Problem> {
  const doc = parseToml(text);
  if (!doc.ok) {
    return err({ line: doc.error.line, message: doc.error.message.trim() });
  }
  const root = doc.data;
  const r = new Reader();
  const s = defaultSettings();
  const step = <T>(res: Result<T, Problem>, set: (v: T) => void): Problem | null => {
    if (!res.ok) {
      return res.error;
    }
    set(res.data);
    return null;
  };
  const problems: Array<() => Problem | null> = [
    () => step(r.string(root, "server_url", "server_url", s.serverUrl), (v) => (s.serverUrl = v)),
    () => {
      if (s.serverUrl === "") {
        return null;
      }
      const origin = serverOrigin(s.serverUrl);
      if (!origin.ok) {
        return r.problem(tomlGet(root, "server_url"), `server_url: ${origin.error}`);
      }
      s.serverUrl = origin.data;
      return null;
    },
    () => step(r.string(root, "api_token", "api_token", ""), (v) => (s.apiToken = new Secret(v))),
    () => step(r.string(root, "openai_api_key", "openai_api_key", ""), (v) => (s.openaiApiKey = new Secret(v))),
  ];
  for (const p of problems) {
    const problem = p();
    if (problem !== null) {
      return err(problem);
    }
  }
  r.noteUnknown(root, "", ["server_url", "api_token", "openai_api_key", "refine", "display", "graph"]);
  const refine = r.table(root, "refine");
  if (!refine.ok) {
    return refine;
  }
  if (refine.data !== null) {
    const t = refine.data;
    const a = step(r.string(t, "refine.model", "model", s.refine.model), (v) => (s.refine.model = v)) ?? step(r.choice(t, "refine.effort", "effort", EFFORTS, s.refine.effort), (v) => (s.refine.effort = v));
    if (a !== null) {
      return err(a);
    }
    r.noteUnknown(t, "refine.", ["model", "effort"]);
  }
  const display = r.table(root, "display");
  if (!display.ok) {
    return display;
  }
  if (display.data !== null) {
    const t = display.data;
    const d = s.display;
    const a =
      step(r.choice(t, "display.images", "images", IMAGES, d.images), (v) => (d.images = v)) ??
      step(r.choice(t, "display.enter_on_attachment", "enter_on_attachment", ENTER_ON_ATTACHMENT, d.enterOnAttachment), (v) => (d.enterOnAttachment = v)) ??
      step(r.integer(t, "display.inline_max_rows", "inline_max_rows", [1, 200], d.inlineMaxRows), (v) => (d.inlineMaxRows = v)) ??
      step(r.choice(t, "display.line_numbers", "line_numbers", LINE_NUMBERS, d.lineNumbers), (v) => (d.lineNumbers = v)) ??
      step(r.choice(t, "display.icons", "icons", ICONS, d.icons), (v) => (d.icons = v));
    if (a !== null) {
      return err(a);
    }
    r.noteUnknown(t, "display.", ["images", "enter_on_attachment", "inline_max_rows", "line_numbers", "icons"]);
  }
  const graph = r.table(root, "graph");
  if (!graph.ok) {
    return graph;
  }
  if (graph.data !== null) {
    const t = graph.data;
    const g = s.graph;
    const a =
      step(r.bool(t, "graph.tags", "tags", g.tags), (v) => (g.tags = v)) ??
      step(r.bool(t, "graph.attachments", "attachments", g.attachments), (v) => (g.attachments = v)) ??
      step(r.bool(t, "graph.orphans", "orphans", g.orphans), (v) => (g.orphans = v)) ??
      step(r.integer(t, "graph.labels", "labels", [0, 2], g.labels), (v) => (g.labels = v)) ??
      step(r.choice(t, "graph.scope", "scope", GRAPH_SCOPES, g.scope), (v) => (g.scope = v)) ??
      step(r.integer(t, "graph.depth", "depth", [1, 5], g.depth), (v) => (g.depth = v));
    if (a !== null) {
      return err(a);
    }
    r.noteUnknown(t, "graph.", ["tags", "attachments", "orphans", "labels", "scope", "depth"]);
  }
  return ok({ settings: s, unknown: r.unknown });
}

export function serverOrigin(input: string): Result<string, string> {
  let url: URL;
  try {
    url = new URL(input.trim());
  } catch {
    return err("enter a full address, e.g. https://api.example.com");
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") {
    return err("use an http:// or https:// address.");
  }
  if (url.hostname === "") {
    return err("enter a full address, e.g. https://api.example.com");
  }
  return ok(url.origin);
}

type Kind = "text" | "bool" | "integer";

export const KEYS = [
  "server_url",
  "api_token",
  "openai_api_key",
  "refine.model",
  "refine.effort",
  "display.images",
  "display.enter_on_attachment",
  "display.inline_max_rows",
  "display.line_numbers",
  "display.icons",
  "graph.tags",
  "graph.attachments",
  "graph.orphans",
  "graph.labels",
  "graph.scope",
  "graph.depth",
];

function kindOf(key: string): Kind | null {
  if (!KEYS.includes(key)) {
    return null;
  }
  if (key === "graph.tags" || key === "graph.attachments" || key === "graph.orphans") {
    return "bool";
  }
  if (key === "display.inline_max_rows" || key === "graph.labels" || key === "graph.depth") {
    return "integer";
  }
  return "text";
}

export function canonicalKey(key: string): string {
  return key === "icons" ? "display.icons" : key;
}

export function isSecret(key: string): boolean {
  return key === "api_token" || key === "openai_api_key";
}

function valueEnd(line: string, start: number): number {
  let i = start;
  const c = line[i];
  if (c === '"' || c === "'") {
    i++;
    while (i < line.length && line[i] !== c) {
      if (c === '"' && line[i] === "\\") {
        i++;
      }
      i++;
    }
    return Math.min(i + 1, line.length);
  }
  const hash = line.indexOf("#", i);
  let end = hash < 0 ? line.length : hash;
  while (end > i && (line[end - 1] === " " || line[end - 1] === "\t")) {
    end--;
  }
  return end;
}

export function setInText(text: string, keyIn: string, valueIn: string): Result<string, string> {
  const key = canonicalKey(keyIn);
  const kind = kindOf(key);
  if (kind === null) {
    return err(`unknown setting ${JSON.stringify(key)} (one of: ${KEYS.join(", ")})`);
  }
  const value = valueIn.trim();
  let repr: string;
  if (kind === "text") {
    repr = tomlString(value);
  } else if (kind === "bool") {
    if (value !== "true" && value !== "false") {
      return err(`${key}: expected true or false`);
    }
    repr = value;
  } else {
    if (!/^[+-]?[0-9]+$/.test(value)) {
      return err(`${key}: expected a whole number`);
    }
    repr = String(Number(value));
  }
  const doc = parseToml(text);
  if (!doc.ok) {
    return err(`${FILE_NAME} does not parse, so it was not changed: ${doc.error.message.trim()}`);
  }
  const dot = key.indexOf(".");
  const tableName = dot < 0 ? null : key.slice(0, dot);
  const name = dot < 0 ? key : key.slice(dot + 1);
  const lines = text.split("\n");
  let section: string | null = null;
  let found = -1;
  let tableEnd = -1;
  let tableSeen = false;
  lines.forEach((line, i) => {
    const header = /^\s*\[([^\]]+)\]/.exec(line);
    if (header !== null) {
      section = (header[1] ?? "").trim();
      if (section === tableName) {
        tableSeen = true;
        tableEnd = i;
      }
      return;
    }
    if (section === tableName) {
      const m = /^(\s*)([A-Za-z0-9_-]+)(\s*=\s*)/.exec(line);
      if (m !== null) {
        if (m[2] === name && found < 0) {
          found = i;
        }
        tableEnd = i;
      }
    }
  });
  if (tableName !== null && tomlGet(doc.data, tableName) !== null && tomlGet(doc.data, tableName)?.table === null) {
    return err(`${tableName} is not a table in ${FILE_NAME}`);
  }
  if (found >= 0) {
    const line = lines[found] ?? "";
    const m = /^(\s*[A-Za-z0-9_-]+\s*=\s*)/.exec(line);
    const prefix = m?.[1] ?? "";
    const end = valueEnd(line, prefix.length);
    lines[found] = prefix + repr + line.slice(end);
  } else if (tableName === null) {
    const firstHeader = lines.findIndex((l) => /^\s*\[/.test(l));
    const topEnd = firstHeader < 0 ? lines.length : firstHeader;
    let lastKey = -1;
    lines.slice(0, topEnd).forEach((l, i) => {
      if (/^\s*[A-Za-z0-9_-]+\s*=/.test(l)) {
        lastKey = i;
      }
    });
    const insertAt = lastKey >= 0 ? lastKey + 1 : firstHeader < 0 ? lines.length - (text.endsWith("\n") ? 1 : 0) : firstHeader;
    lines.splice(insertAt, 0, `${name} = ${repr}`);
  } else if (tableSeen) {
    lines.splice(tableEnd + 1, 0, `${name} = ${repr}`);
  } else {
    if (text.endsWith("\n")) {
      lines.pop();
    }
    lines.push(`[${tableName}]`, `${name} = ${repr}`, "");
  }
  const written = lines.join("\n");
  const check = parseSettings(written);
  if (!check.ok) {
    return err(problemText(check.error));
  }
  return ok(written);
}

const UNTOUCHED_V2_GRAPH = `[graph]                    # what the view-only graph shows (v1 G10–G13 defaults)
tags = true
attachments = false
orphans = true
labels = 1                 # 0 none, 1 hubs, 2 all
`;

function upgradeUntouchedGraph(path: string): void {
  let text: string;
  try {
    text = readFileSync(path, "utf8");
  } catch {
    return;
  }
  if (text.includes(UNTOUCHED_V2_GRAPH)) {
    const graph = TEMPLATE.slice(TEMPLATE.indexOf("[graph]"));
    writeOwnerOnly(path, text.replace(UNTOUCHED_V2_GRAPH, graph));
  }
}

export function createIfMissing(path: string): Result<boolean, StoreError> {
  const made = createOwnerOnly(path, TEMPLATE);
  if (made.ok && !made.data) {
    upgradeUntouchedGraph(path);
  }
  return made;
}

export function setSetting(path: string, key: string, value: string): Result<null, string> {
  const c = createIfMissing(path);
  if (!c.ok) {
    return err(storeErrorText(c.error));
  }
  let text: string;
  try {
    text = readFileSync(path, "utf8");
  } catch (e) {
    return err(`${path}: ${ioMessage(e)}`);
  }
  const written = setInText(text, key, value);
  if (!written.ok) {
    return written;
  }
  const w = writeOwnerOnly(path, written.data);
  return w.ok ? ok(null) : err(storeErrorText(w.error));
}

export type Loaded = { changed: boolean; notices: string[]; problem: Problem | null };

export class SettingsFile {
  readonly path: string;
  current: Settings;
  private warned = new Set<string>();

  constructor(path: string, settings: Settings) {
    this.path = path;
    this.current = settings;
  }

  static open(path: string): Result<[SettingsFile, Loaded], StoreError> {
    const c = createIfMissing(path);
    if (!c.ok) {
      return c;
    }
    const file = new SettingsFile(path, defaultSettings());
    const loaded = file.reload();
    return loaded.ok ? ok([file, loaded.data]) : loaded;
  }

  static inMemory(settings: Settings): SettingsFile {
    return new SettingsFile("", settings);
  }

  reload(): Result<Loaded, StoreError> {
    const loaded: Loaded = { changed: false, notices: [], problem: null };
    if (this.path === "") {
      return ok(loaded);
    }
    let text: string;
    try {
      text = readFileSync(this.path, "utf8");
    } catch (e) {
      if (e instanceof Error && "code" in e && e.code === "ENOENT") {
        loaded.notices.push(`${FILE_NAME} is gone; the last settings stay in force`);
        return ok(loaded);
      }
      return err(ioError(this.path, e));
    }
    const t = tighten(this.path, false);
    if (!t.ok) {
      return t;
    }
    if (t.data) {
      loaded.notices.push(`${FILE_NAME} was readable by others; it is owner-only (0600) again`);
    }
    const parsed = parseSettings(text);
    if (parsed.ok) {
      for (const [line, key] of parsed.data.unknown) {
        if (!this.warned.has(key)) {
          this.warned.add(key);
          loaded.notices.push(`${FILE_NAME}:${String(line)}: unknown setting ${key} (ignored)`);
        }
      }
      loaded.changed = !settingsEqual(parsed.data.settings, this.current);
      this.current = parsed.data.settings;
    } else {
      loaded.notices.push(problemText(parsed.error));
      loaded.problem = parsed.error;
    }
    return ok(loaded);
  }
}

export function settingsErrorText(e: unknown): string {
  return errorText(e);
}
