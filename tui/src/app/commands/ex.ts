import { candidates, hnoteOnTop, linked } from "../hnotes/linking";
import { readdirSync, statSync } from "node:fs";
import { join } from "node:path";
import { TABLE_MENU } from "../../core/editor/table";
import type { App } from "../app";
import type { Command } from "../event";
import { goTo } from "../screens/list";
import { isTop } from "../shell/pages";
import * as toast from "../shell/toast";
import { CORE_EX, EDITOR_EX, type ExSpec } from "./exSpecs";

export type { ExSpec };

export function allEx(): ExSpec[] {
  return [...CORE_EX, ...EDITOR_EX];
}

export function findEx(name: string): ExSpec | null {
  const all = allEx();
  return all.find((s) => s.name === name) ?? all.find((s) => name.length >= s.min && name.length <= s.name.length && s.name.startsWith(name)) ?? null;
}

export function completeName(typed: string): string | null {
  if (typed === "") {
    return null;
  }
  return allEx().find((s) => s.name.startsWith(typed) && s.name !== typed)?.name ?? null;
}

export type Parsed = { t: "line"; n: number } | { t: "named"; name: string; bang: boolean; args: string };

export function parse(lineIn: string): Parsed | null {
  const line = lineIn.trim().replace(/^:+/, "").trimStart();
  if (line === "") {
    return null;
  }
  if (/^[0-9]+$/.test(line)) {
    const n = Number(line);
    return Number.isSafeInteger(n) ? { t: "line", n } : null;
  }
  const m = /^[A-Za-z]*/.exec(line);
  const name = m === null ? "" : m[0];
  const rest = line.slice(name.length);
  if (name === "") {
    return { t: "named", name: rest.trim(), bang: false, args: "" };
  }
  const bang = rest.startsWith("!");
  return { t: "named", name, bang, args: (bang ? rest.slice(1) : rest).trim() };
}

export function runLine(app: App, line: string): Command[] {
  const p = parse(line);
  if (p === null) {
    return [];
  }
  if (p.t === "line") {
    if (isTop(app, "list")) {
      goTo(app, Math.max(0, p.n - 1));
    }
    return [];
  }
  const spec = findEx(p.name);
  if (spec === null) {
    toast.error(app, `not a command: ${p.name}`);
    return [];
  }
  return spec.run(app, p.args, p.bang);
}

export const SET_OPTIONS = ["raw", "noraw", "number", "nonumber", "nu", "nonu", "relativenumber", "norelativenumber", "rnu", "nornu", "wrap", "nowrap", "scrolloff=", "so="];

export function completeLine(app: App, typed: string): string | null {
  const space = typed.indexOf(" ");
  if (space === -1) {
    return completeName(typed);
  }
  const name = typed.slice(0, space);
  const spec = findEx(name);
  if (spec === null) {
    return null;
  }
  const rest = typed.slice(space + 1).trimStart();
  const pick = (options: string[]): string | null => {
    const lower = rest.toLowerCase();
    return options.find((o) => o.toLowerCase().startsWith(lower) && o !== rest) ?? null;
  };
  let done: string | null = null;
  if (spec.name === "edit") {
    done = pick(app.notes.map((n) => n.title));
  } else if (spec.name === "set") {
    done = pick(SET_OPTIONS);
  } else if (spec.name === "table") {
    done = pick([...TABLE_MENU]);
  } else if (spec.name === "link" && hnoteOnTop(app) !== null) {
    done = pick(candidates(app, hnoteOnTop(app) ?? "").map((e) => e.label));
  } else if (spec.name === "unlink" && hnoteOnTop(app) !== null) {
    done = pick(linked(app, hnoteOnTop(app) ?? "").map((e) => e.label));
  } else if (spec.name === "attach" || spec.name === "export") {
    done = completePath(rest);
  }
  return done === null ? null : `${name} ${done}`;
}

function byteCompare(a: string, b: string): number {
  return Buffer.compare(Buffer.from(a, "utf8"), Buffer.from(b, "utf8"));
}

export function completePath(typed: string): string | null {
  const home = process.env.HOME ?? "";
  const expanded = typed.startsWith("~/") ? `${home}/${typed.slice(2)}` : typed;
  const at = expanded.lastIndexOf("/");
  const dir = at === -1 ? "./" : expanded.slice(0, at + 1);
  const stem = at === -1 ? expanded : expanded.slice(at + 1);
  let entries: string[];
  try {
    entries = readdirSync(dir);
  } catch {
    return null;
  }
  const names = entries
    .filter((n) => n.startsWith(stem) && !n.startsWith("."))
    .map((n): [string, boolean] => {
      try {
        return [n, statSync(join(dir, n)).isDirectory()];
      } catch {
        return [n, false];
      }
    })
    .sort((a, b) => byteCompare(a[0], b[0]) || Number(a[1]) - Number(b[1]));
  const first = names[0];
  if (first === undefined) {
    return null;
  }
  const typedAt = typed.lastIndexOf("/");
  const typedDir = typedAt === -1 ? "" : typed.slice(0, typedAt + 1);
  return `${typedDir}${first[0]}${first[1] ? "/" : ""}`;
}
