import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { delimiter, join } from "node:path";
import type { Event } from "../app/event";

export type ClipboardMode = "system" | "osc52";

export type Variable = (name: string) => string | null;

export function detectMode(variable: Variable): ClipboardMode {
  const set = variable("RAVEN_TUI_CLIPBOARD");
  if (set === "osc52") {
    return "osc52";
  }
  if (set === "system") {
    return "system";
  }
  return variable("SSH_CONNECTION") !== null || variable("SSH_TTY") !== null ? "osc52" : "system";
}

export function osc52(text: string): string {
  return `\x1b]52;c;${Buffer.from(text, "utf8").toString("base64")}\x07`;
}

export const OSC52_PASTE_HINT = "nothing copied here yet: paste with your terminal's own paste key";
export const COPY_FAILED = "couldn't copy";

export class Osc52 {
  private last: string | null = null;

  copy(text: string): string {
    this.last = text;
    return osc52(text);
  }

  read(): Event {
    return this.last === null ? { t: "notice", text: OSC52_PASTE_HINT } : { t: "clipboard", text: this.last };
  }
}

export function terminalTakesOsc52(variable: Variable): boolean {
  const term = variable("TERM") ?? "";
  const program = variable("TERM_PROGRAM") ?? "";
  return (
    variable("KITTY_WINDOW_ID") !== null ||
    variable("GHOSTTY_RESOURCES_DIR") !== null ||
    variable("WEZTERM_EXECUTABLE") !== null ||
    ["xterm-ghostty", "xterm-kitty"].includes(term) ||
    ["ghostty", "WezTerm", "iTerm.app", "kitty"].includes(program)
  );
}

function find(name: string): string | null {
  for (const dir of (process.env.PATH ?? "").split(delimiter)) {
    const at = join(dir, name);
    if (dir !== "" && existsSync(at)) {
      return at;
    }
  }
  return null;
}

export type Backend = { copy: [string, string[]]; paste: [string, string[]] } | null;

export function detectBackend(): Backend {
  if (process.platform === "darwin") {
    return { copy: [find("pbcopy") ?? "/usr/bin/pbcopy", []], paste: [find("pbpaste") ?? "/usr/bin/pbpaste", []] };
  }
  if (find("wl-copy") !== null && find("wl-paste") !== null) {
    return { copy: ["wl-copy", []], paste: ["wl-paste", ["--no-newline"]] };
  }
  if (find("xclip") !== null) {
    return { copy: ["xclip", ["-selection", "clipboard"]], paste: ["xclip", ["-selection", "clipboard", "-o"]] };
  }
  return null;
}

function run(program: [string, string[]], input: string | null): Promise<string | null> {
  return new Promise((resolve) => {
    const child = spawn(program[0], program[1], { stdio: [input === null ? "ignore" : "pipe", "pipe", "ignore"] });
    const chunks: Buffer[] = [];
    if (child.stdout !== null) {
      child.stdout.on("data", (chunk: Buffer) => chunks.push(chunk));
    }
    child.on("error", () => resolve(null));
    child.on("close", (status) => resolve(status === 0 ? Buffer.concat(chunks).toString("utf8") : null));
    if (input !== null && child.stdin !== null) {
      child.stdin.end(input);
    }
  });
}

export async function copyText(backend: Backend, text: string, osc52Backup: boolean): Promise<Event | null> {
  const done = backend === null ? null : await run(backend.copy, text);
  return done === null && !osc52Backup ? { t: "copyFailed" } : null;
}

export async function readText(backend: Backend, quiet: boolean): Promise<Event | null> {
  const text = backend === null ? null : await run(backend.paste, null);
  if (text === null) {
    return quiet ? null : { t: "notice", text: "the clipboard could not be read" };
  }
  return { t: "clipboard", text: text === "" ? null : text };
}
