import { writeFileSync, writeSync } from "node:fs";
import { createCliRenderer, type CliRenderer } from "@opentui/core";
import { statSync } from "node:fs";
import { join } from "node:path";
import { App } from "../app/app";
import type { Event } from "../app/event";
import { init as initLocks } from "../app/notelock";
import { start as startRefine } from "../app/refine/flow";
import { restoreFolds, restoreSort } from "../app/screens/list";
import { modesFromSetting } from "../app/screens/open";
import { effective, notice, readFailed, setIcons, type SettingsEnv } from "../app/settings";
import { restore } from "../app/shell/pages";
import { systemClock } from "../app/shell/state";
import { setKickPath } from "../app/syncState";
import { setLineNumbers } from "../app/vim/session";
import { forDev, HttpClient, type Policy } from "../net/guard";
import { apiBase } from "../net/openai";
import { createOwnerOnly } from "../store/fsx";
import { APP_NAME, type DataDir } from "../store/paths";
import { Store } from "../store/repo";
import { defaultSettings, SettingsFile } from "../store/settings";
import { State, STATE_KEYS } from "../store/state";
import type { Theme } from "../view/theme";
import { z } from "zod";

const DataVersion = z.object({ data_version: z.number() });
import { makeCarry } from "./carry";
import { Loop } from "./loop";
import { RefineHandle, RefineService } from "./refineWorker";
import { RemoteService, SyncService } from "./services";
import { redirectStderr, restoreStderr } from "./stderrLog";
import { attachInput, OpenTuiScreen, POP_TITLE, PUSH_TITLE } from "./terminal";
import { askTerminal, startGraphics } from "./graphics";
import { defaultDir, printerFromEnv } from "./printer";
import { FilesService, closeQuickLookNow } from "./files/service";
import { FilesRunner } from "./files/runner";
import { GraphRunner } from "./graphRunner";
import { configure as configureGraph } from "../app/graph/flow";
import { systemPictures } from "./files/clipboardImage";
import { RENDERER_ENV } from "./files/worker";
import { BlobDir } from "../store/repo";

function envVar(name: string): string | null {
  const v = process.env[name];
  return v === undefined || v === "" ? null : v;
}

export const FORCED_PANIC = "forced panic (RAVEN_TUI_FORCE_PANIC=1 and F12)";
export const PANIC_EXIT = 101;
export const STDERR_PROBE_ENV = "RAVEN_TUI_STDERR_PROBE";

export type RunConfig = {
  data: DataDir;
  theme: Theme;
  env: SettingsEnv;
  policy: Policy;
  testOpenaiUrl: string | null;
  notice: string | null;
  started: number;
  statsFile: string | null;
  forcePanic: boolean;
};

export async function run(config: RunConfig): Promise<string | null> {
  const data = config.data;
  const made = data.create();
  if (!made.ok) {
    return "could not create the data folder";
  }
  initLocks(data.locksDir());
  setKickPath(join(data.locksDir(), "sync-kick"));
  createOwnerOnly(data.dbPath(), "");
  data.secureDbFiles();
  const loadedState = State.load(data.statePath());
  const state = loadedState.ok ? loadedState.data : State.inMemory();
  const stateError = loadedState.ok ? null : "state.json was not read";
  const opened = SettingsFile.open(data.settingsPath());
  const settingsFile = opened.ok ? opened.data[0] : SettingsFile.inMemory(defaultSettings());
  const settingsNotices = opened.ok ? opened.data[1].notices : [readFailed(opened.error)];
  const eff = effective(config.env, settingsFile.current);
  const policy = forDev(config.policy, data.isDev);
  const store = Store.open(data.dbPath());
  if (!store.ok) {
    return `${data.dbPath()}: could not open the notes`;
  }
  const renderer: CliRenderer = await createCliRenderer({ exitOnCtrlC: false, useMouse: true, enableMouseMovement: true, screenMode: "alternate-screen", exitSignals: [], targetFps: 60, useKittyKeyboard: {}, kittyImageTransport: "zlib" });
  redirectStderr(data.stderrLogPath());
  process.stdout.write(PUSH_TITLE);
  const probe = process.env[STDERR_PROBE_ENV];
  if (probe !== undefined && probe !== "") {
    setTimeout(() => writeSync(2, `${probe}\n`), 400);
  }
  const screen = new OpenTuiScreen(renderer);
  const app = new App(config.theme, screen.size());
  app.notice = notice([config.notice, ...settingsNotices, stateError].filter((n): n is string => n !== null));
  startRefine(app, { config: eff.refine, fromEnv: eff.refineKeyFromEnv });
  setLineNumbers(app, eff.lineNumbers);
  setIcons(app, eff.icons);
  app.modes = modesFromSetting(state.get(STATE_KEYS.NOTES_MODES));
  restoreFolds(app, state.get(STATE_KEYS.LIST_FOLDS));
  restoreSort(app, state.get(STATE_KEYS.NOTES_SORT), state.get(STATE_KEYS.HNOTES_SORT));
  restore(app, state.get(STATE_KEYS.NOTES_POSITIONS));
  const printer = printerFromEnv(envVar);
  app.export.dir = defaultDir(printer);
  configureGraph(app, settingsFile.current.graph);
  const graphics = startGraphics(app, renderer, envVar, eff.images, state, settingsFile.current, app.export.dir);
  const wallBase = Date.now() - Math.floor(performance.now() - config.started);
  app.shell.clock = systemClock(wallBase);
  let finished: (fatal: string | null) => void = () => undefined;
  const done = new Promise<string | null>((resolve) => {
    finished = resolve;
  });
  const sendBox: { send: (e: Event) => void } = { send: () => undefined };
  const send = (e: Event): void => {
    if (config.forcePanic && e.t === "key" && e.key.code.t === "f" && e.key.code.n === 12 && e.key.kind !== "release") {
      throw new Error(FORCED_PANIC);
    }
    sendBox.send(e);
  };
  const crash = (e: unknown): void => {
    const message = e instanceof Error ? `${e.message}\n${e.stack ?? ""}` : String(e);
    process.once("exit", () => {
      restoreStderr();
      writeSync(1, POP_TITLE);
      writeSync(2, `${APP_NAME} panicked: ${message}\n`);
    });
    renderer.destroy();
    process.exit(PANIC_EXIT);
  };
  process.on("uncaughtException", crash);
  const sync = new SyncService({ dbPath: data.dbPath(), blobsDir: data.blobsDir(), policy, server: eff.server, token: eff.token, leader: [data.syncLockPath(), data.syncStatusPath()] }, send);
  const remote = new RemoteService(data.blobsDir(), policy, eff.server, eff.token, send);
  const refine = new RefineHandle(new RefineService(new HttpClient(policy), apiBase(config.testOpenaiUrl), eff.refine), (e) => send({ t: "refine", event: e }));
  const filesService = new FilesService(store.data, new BlobDir(data.blobsDir()), printer, systemPictures, envVar(RENDERER_ENV));
  const files = new FilesRunner(filesService, send);
  const graphRunner = new GraphRunner(send);
  const carry = makeCarry({ app, store: store.data, state, settingsFile, env: config.env, sync, remote, refine, renderer, send, loopBox: { loop: null }, files, graph: graphRunner, printer });
  const loop = new Loop(app, screen, carry.carry, () => undefined, config.started);
  carry.ctx.loopBox.loop = loop;
  sendBox.send = (e) => loop.send(e);
  attachInput(renderer, send, crash);
  const watch = watchStore(store.data, join(data.locksDir(), "sync-kick"), send);
  carry.onQuit = (): void => {
    clearInterval(watch);
    closeQuickLookNow();
    graphRunner.stop();
    loop.stop();
    const close = (): void => {
      if (config.statsFile !== null) {
        writeStats(config.statsFile, loop);
      }
      store.data.close();
      renderer.destroy();
      restoreStderr();
      process.stdout.write(POP_TITLE);
      finished(app.fatal);
    };
    sync.stop().then(close, close);
  };
  loop.run([...app.init(), ...app.startSync({ server: eff.server, defaultServer: eff.defaultServer, pinned: config.env.testApiUrl !== null, dev: data.isDev, token: eff.token, tokenFromEnv: eff.tokenFromEnv, wallBase })]);
  askTerminal(renderer, graphics, send);
  return done;
}

function writeStats(path: string, loop: Loop): void {
  const stats = { frames: loop.frames, firstFrameMs: loop.firstFrameMs, firstListedFrameMs: loop.firstListedFrameMs, drawTotalMs: loop.drawTotalMs, drawMaxMs: loop.drawMaxMs, reloadMs: loop.reloadMs };
  try {
    writeFileSync(path, JSON.stringify(stats));
  } catch {
    return;
  }
}

function watchStore(store: Store, kick: string, send: (e: Event) => void): ReturnType<typeof setInterval> {
  const version = (): number => {
    const row: unknown = store.db.query("PRAGMA data_version").get();
    const parsed = DataVersion.safeParse(row);
    return parsed.success ? parsed.data.data_version : 0;
  };
  const kicked = (): number => {
    try {
      return statSync(kick).mtimeMs;
    } catch {
      return 0;
    }
  };
  let seen = version();
  let kickSeen = kicked();
  return setInterval(() => {
    const now = version();
    if (now !== seen) {
      seen = now;
      send({ t: "store", event: { t: "notes", notes: store.listNotes() } });
      send({ t: "store", event: { t: "trashed", notes: store.listTrashedNotes() } });
    }
    const k = kicked();
    if (k !== kickSeen) {
      kickSeen = k;
      send({ t: "store", event: { t: "kicked" } });
    }
  }, 500);
}
