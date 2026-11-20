import type { CliRenderer } from "@opentui/core";
import type { App } from "../app/app";
import type { Event } from "../app/event";
import { applyDisplay, setPassthrough } from "../app/attach/actions";
import { start as startAttach } from "../app/attach/flow";
import { answersFrom, asks, AUTO, CACHE_KEY, cached, decide, DEFAULT_CELL, defaultProbe, detectEnv, MODE_ENV, MODE_KEY, modeNamed, TEXT_SIZING_ENV, throughTmux, tmuxAllowsPassthrough, type Env, type ImagesMode, type Probe } from "../app/attach/probe";
import type { Settings } from "../store/settings";
import type { State } from "../store/state";

type Var = (name: string) => string | null;

function windowCell(renderer: CliRenderer): [number, number] | null {
  const r = renderer.resolution;
  const cols = renderer.width;
  const rows = renderer.height;
  if (r === null || cols <= 0 || rows <= 0 || r.width < cols || r.height < rows) {
    return null;
  }
  return [Math.floor(r.width / cols), Math.floor(r.height / rows)];
}

export type Graphics = { env: Env; ask: boolean };

export function startGraphics(app: App, renderer: CliRenderer, v: Var, images: string | null, state: State, settings: Settings, saveDir: string): Graphics {
  const env = detectEnv(v, tmuxAllowsPassthrough);
  const fromEnv = v(MODE_ENV);
  const saved = state.get(MODE_KEY);
  const mode: ImagesMode = (fromEnv === null ? null : modeNamed(fromEnv)) ?? (images === null ? null : modeNamed(images)) ?? (typeof saved === "string" ? modeNamed(saved) : null) ?? AUTO;
  const cache = state.get(CACHE_KEY) ?? null;
  const cell = windowCell(renderer);
  const known = throughTmux(env, cell ?? DEFAULT_CELL) ?? cached(cache, env.id);
  const ask = mode.t === "auto" && known === null && asks(env);
  const sizing = v(TEXT_SIZING_ENV);
  const textSizing = sizing === "on" || sizing === "1" ? true : sizing === "off" || sizing === "0" ? false : null;
  const probe: Probe | null = known ?? (cell === null ? null : { ...defaultProbe(), cell });
  startAttach(app, { mode, probe, terminal: env.id, cache, saveDir, textSizing });
  setPassthrough(app, env.passthrough);
  applyDisplay(app, settings.display);
  return { env, ask };
}

const SETTLE_MS = 150;

export function askTerminal(renderer: CliRenderer, graphics: Graphics, send: (e: Event) => void): void {
  if (!graphics.ask) {
    return;
  }
  let done = false;
  const answer = (): void => {
    const caps = renderer.capabilities;
    if (done || caps === null) {
      return;
    }
    done = true;
    const answers = answersFrom({ kittyGraphics: caps.kitty_graphics, sixel: caps.sixel, scaledText: caps.scaled_text, explicitWidth: caps.explicit_width }, renderer.resolution === null ? null : [renderer.resolution.width, renderer.resolution.height], [renderer.width, renderer.height]);
    const probe = decide(answers, graphics.env);
    const cell = answers.cell ?? windowCell(renderer);
    send({ t: "files", event: { t: "probed", probe: cell === null ? probe : { ...probe, cell } } });
  };
  let quiet: ReturnType<typeof setTimeout> | null = null;
  renderer.on("capabilities", () => {
    if (quiet !== null) {
      clearTimeout(quiet);
    }
    quiet = setTimeout(answer, SETTLE_MS);
  });
  setTimeout(answer, 400 + SETTLE_MS);
}
