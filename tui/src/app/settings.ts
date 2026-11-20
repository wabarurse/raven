import { currentIconSet, iconSetNamed, setIconSet, type IconSet } from "../core/icons";
import { MODEL_ID } from "../net/openai";
import { resolveApiUrl } from "../net/server";
import { storeErrorText, type StoreError } from "../store/errors";
import type { Secret, Settings, SettingsFile } from "../store/settings";
import type { App } from "./app";
import type { Command } from "./event";
import { configure as refineConfigure } from "./refine/flow";
import type { RefineConfig } from "./refine/state";
import { setLineNumbers } from "./vim/session";

export type SettingsEnv = { testApiUrl: string | null; envApiUrl: string | null; envToken: Secret | null; dev: boolean; envOpenaiKey: Secret | null };

export function defaultEnv(): SettingsEnv {
  return { testApiUrl: null, envApiUrl: null, envToken: null, dev: false, envOpenaiKey: null };
}

export type Effective = {
  server: string;
  defaultServer: string;
  token: Secret;
  tokenFromEnv: boolean;
  images: string | null;
  refine: RefineConfig;
  refineKeyFromEnv: boolean;
  lineNumbers: string;
  icons: IconSet;
};

export function imagesMode(name: string): string | null {
  if (name === "auto") {
    return null;
  }
  return name === "blocks" ? "halfblocks" : name;
}

export function effective(env: SettingsEnv, settings: Settings): Effective {
  const resolve = (saved: string | null): string => resolveApiUrl(env.testApiUrl, saved, env.envApiUrl, env.dev);
  const envToken = env.envToken !== null && !env.envToken.isEmpty() ? env.envToken : null;
  const envKey = env.envOpenaiKey !== null && !env.envOpenaiKey.isEmpty() ? env.envOpenaiKey : null;
  const model = settings.refine.model.trim();
  return {
    server: resolve(settings.serverUrl),
    defaultServer: resolve(null),
    token: envToken ?? settings.apiToken,
    tokenFromEnv: envToken !== null,
    images: imagesMode(settings.display.images),
    refine: { key: envKey ?? settings.openaiApiKey, model: model === "" ? MODEL_ID : model, effort: settings.refine.effort },
    refineKeyFromEnv: envKey !== null,
    lineNumbers: settings.display.lineNumbers,
    icons: iconSetNamed(settings.display.icons) ?? "nerd",
  };
}

export function notice(notices: string[]): string | null {
  return notices.length === 0 ? null : notices.join(" · ");
}

export function readFailed(error: StoreError): string {
  return `settings.toml was not read: ${storeErrorText(error)}`;
}

export function reload(app: App, file: SettingsFile, env: SettingsEnv): Command[] {
  const loaded = file.reload();
  if (!loaded.ok) {
    app.notice = readFailed(loaded.error);
    return [];
  }
  app.notice = notice(loaded.data.notices);
  const eff = effective(env, file.current);
  const commands: Command[] = [];
  if (eff.server !== app.sync.server && !app.sync.pinned) {
    app.sync.defaultServer = eff.defaultServer;
    commands.push(...app.sync.setServer(eff.server));
  }
  if (!eff.token.equals(app.sync.token) && !app.sync.tokenFromEnv) {
    app.sync.token = eff.token;
    commands.push({ t: "remote", request: { t: "setToken", token: eff.token } });
    commands.push({ t: "sync", request: { t: "setToken", token: eff.token } });
    commands.push(...app.sync.syncAgain());
  }
  app.attachHooks.applySettings(app, file.current, eff.images, commands);
  commands.push(...refineConfigure(app, eff.refine));
  setLineNumbers(app, eff.lineNumbers);
  setIcons(app, eff.icons);
  app.requestDraw();
  return commands;
}

export function setIcons(app: App, set: IconSet): void {
  if (currentIconSet() === set) {
    return;
  }
  setIconSet(set);
  if (app.note !== null) {
    app.note.editor.embedsChanged();
  }
}

export function editorCommand(variable: (name: string) => string | null): string[] {
  const chosen = variable("VISUAL") ?? variable("EDITOR");
  const words = (chosen !== null && chosen.trim() !== "" ? chosen : "vi").split(/\s+/u).filter((w) => w !== "");
  return words.length === 0 ? ["vi"] : words;
}

