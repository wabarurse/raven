import { z } from "zod";
import { graphicsNamed, type Graphics } from "./graphics";

export const CACHE_KEY = "twozero.tui.graphics";
export const MODE_KEY = "twozero.tui.images";
export const MODE_ENV = "RAVEN_TUI_IMAGES";
export const TEXT_SIZING_ENV = "RAVEN_TUI_TEXT_SIZING";
export const PASSTHROUGH_ENV = "RAVEN_TUI_TMUX_PASSTHROUGH";
export const DEFAULT_CELL: [number, number] = [8, 16];

export type Probe = { graphics: Graphics; cell: [number, number]; textSizing: boolean };

export function defaultProbe(): Probe {
  return { graphics: "halfblocks", cell: DEFAULT_CELL, textSizing: false };
}

export type ImagesMode = { t: "auto" } | { t: "force"; graphics: Graphics };

export const AUTO: ImagesMode = { t: "auto" };

export function modeNamed(name: string): ImagesMode | null {
  if (name === "auto") {
    return AUTO;
  }
  const g = graphicsNamed(name);
  return g === null ? null : { t: "force", graphics: g };
}

export function modeName(m: ImagesMode): string {
  return m.t === "auto" ? "auto" : m.graphics;
}

const CYCLE: Record<string, string> = { auto: "off", off: "halfblocks", halfblocks: "kitty", kitty: "iterm2", iterm2: "sixel", sixel: "auto" };

export function nextMode(m: ImagesMode): ImagesMode {
  return modeNamed(CYCLE[modeName(m)] ?? "auto") ?? AUTO;
}

export type Env = { id: string; tmux: boolean; kitty: boolean; iterm2: boolean; noKitty: boolean; passthrough: boolean };

type Var = (name: string) => string | null;

export function readEnv(v: Var): Env {
  const term = v("TERM") ?? "";
  const program = v("TERM_PROGRAM") ?? "";
  const lc = v("LC_TERMINAL") ?? "";
  const tmux = v("TMUX") !== null || term.startsWith("tmux") || term.startsWith("screen");
  const wezterm = v("WEZTERM_EXECUTABLE") !== null || program === "WezTerm";
  const iterm2 = wezterm || lc.includes("iTerm") || v("ITERM_SESSION_ID") !== null || ["iTerm.app", "mintty", "vscode", "Tabby", "Hyper", "rio"].includes(program);
  const name = program === "" ? lc : program;
  const id = [name, term, tmux ? "tmux" : ""].filter((p) => p !== "").join("/");
  const kitty = v("KITTY_WINDOW_ID") !== null || v("GHOSTTY_RESOURCES_DIR") !== null || term.includes("kitty") || term.includes("ghostty") || ["ghostty", "kitty"].includes(program);
  return {
    id: id === "" ? "unknown" : id,
    tmux,
    kitty,
    iterm2,
    noKitty: wezterm || v("KONSOLE_VERSION") !== null,
    passthrough: tmux && v(PASSTHROUGH_ENV) === "1",
  };
}

export function detectEnv(v: Var, tmuxAllows: () => boolean): Env {
  const told = v(PASSTHROUGH_ENV) !== null;
  const env = readEnv(v);
  if (env.tmux && !told) {
    env.passthrough = tmuxAllows();
  }
  return env;
}

export function tmuxAllowsPassthrough(): boolean {
  try {
    const out = Bun.spawnSync(["tmux", "display", "-p", "#{allow-passthrough}"], { stdin: "ignore", stderr: "ignore" });
    const text = out.stdout.toString().trim();
    return out.exitCode === 0 && (text === "on" || text === "all");
  } catch {
    return false;
  }
}

export function asks(env: Env): boolean {
  return !env.tmux;
}

export function throughTmux(env: Env, cell: [number, number]): Probe | null {
  if (!env.tmux || !env.passthrough) {
    return null;
  }
  if (env.kitty && !env.noKitty) {
    return { graphics: "kitty", cell, textSizing: false };
  }
  return env.iterm2 ? { graphics: "iterm2", cell, textSizing: false } : null;
}

export type Answers = { kitty: boolean; sixel: boolean; cell: [number, number] | null; textSizing: boolean };

export function decide(a: Answers, env: Env): Probe {
  let graphics: Graphics = "halfblocks";
  if (a.kitty && !env.noKitty) {
    graphics = "kitty";
  } else if (env.iterm2) {
    graphics = "iterm2";
  } else if (a.sixel && !env.noKitty) {
    graphics = "sixel";
  }
  return { graphics, cell: a.cell ?? DEFAULT_CELL, textSizing: a.textSizing };
}

const Entry = z.object({ protocol: z.string(), cell: z.array(z.unknown()).optional(), textSizing: z.boolean() });
const Side = z.number().int().min(1).max(65535);

export function cached(cache: unknown, id: string): Probe | null {
  const map = z.record(z.string(), z.unknown()).safeParse(cache);
  if (!map.success) {
    return null;
  }
  const entry = Entry.safeParse(map.data[id]);
  if (!entry.success) {
    return null;
  }
  const graphics = graphicsNamed(entry.data.protocol);
  if (graphics === null) {
    return null;
  }
  const cellRaw = entry.data.cell ?? [];
  const w = Side.safeParse(cellRaw[0]);
  const h = Side.safeParse(cellRaw[1]);
  const cell: [number, number] = w.success && h.success ? [w.data, h.data] : DEFAULT_CELL;
  return { graphics, cell, textSizing: entry.data.textSizing };
}

export function withCached(cache: unknown, id: string, probe: Probe): Record<string, unknown> {
  const map = z.record(z.string(), z.unknown()).safeParse(cache);
  const entries: Record<string, unknown> = map.success ? { ...map.data } : {};
  entries[id] = { cell: [probe.cell[0], probe.cell[1]], protocol: probe.graphics, textSizing: probe.textSizing };
  return entries;
}

export type Capabilities = { kittyGraphics: boolean; sixel: boolean; scaledText: boolean; explicitWidth: boolean };

export function answersFrom(caps: Capabilities, pixels: [number, number] | null, cells: [number, number]): Answers {
  const cell: [number, number] | null = pixels !== null && cells[0] > 0 && cells[1] > 0 && pixels[0] >= cells[0] && pixels[1] >= cells[1] ? [Math.floor(pixels[0] / cells[0]), Math.floor(pixels[1] / cells[1])] : null;
  return { kitty: caps.kittyGraphics, sixel: caps.sixel, cell, textSizing: caps.scaledText && caps.explicitWidth };
}
