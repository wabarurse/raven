import type { Action } from "../../core/editor/types";
import type { Chord } from "./chord";

export type Context =
  | "global"
  | "list"
  | "editor"
  | "popup"
  | "commandRow"
  | "refine"
  | "prompt"
  | "graph"
  | "title"
  | "completion"
  | "dialog"
  | "viewer"
  | "hnote";

export const CONTEXTS: readonly Context[] = [
  "global",
  "list",
  "editor",
  "popup",
  "commandRow",
  "refine",
  "prompt",
  "graph",
  "title",
  "completion",
  "dialog",
  "viewer",
  "hnote",
];

export type KeyMode = "any" | "normal" | "insert" | "visual";

export function modeLabel(mode: KeyMode): string {
  if (mode === "insert") {
    return "INSERT";
  }
  if (mode === "visual") {
    return "VISUAL";
  }
  return "NORMAL";
}

export type Target = { t: "command"; id: string } | { t: "edit"; action: Action };

export type Legacy = { t: "auto" } | { t: "chord"; chord: Chord } | { t: "unreachable" };

export type Binding = {
  context: Context;
  mode: KeyMode;
  after: Chord | null;
  chord: Chord;
  legacy: Legacy;
  target: Target;
  desktop: string;
};

export type BindingOptions = { after?: Chord; legacy?: Legacy; desktop?: string; mode?: KeyMode };

export function command(id: string): Target {
  return { t: "command", id };
}

export function edit(action: Action): Target {
  return { t: "edit", action };
}

export function bind(context: Context, chord: Chord, target: Target, options: BindingOptions = {}): Binding {
  return {
    context,
    mode: options.mode ?? "any",
    after: options.after ?? null,
    chord,
    legacy: options.legacy ?? { t: "auto" },
    target,
    desktop: options.desktop ?? "",
  };
}

export function normal(context: Context, chord: Chord, target: Target, options: BindingOptions = {}): Binding {
  return bind(context, chord, target, { mode: "normal", ...options });
}

export function targetEq(a: Target, b: Target): boolean {
  if (a.t === "command") {
    return b.t === "command" && a.id === b.id;
  }
  return b.t === "edit" && JSON.stringify(a.action) === JSON.stringify(b.action);
}
