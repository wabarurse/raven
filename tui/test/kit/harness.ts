import { SORTS } from "../../src/app/screens/listState";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { App } from "../../src/app/app";
import type { Command, StoreRequest, SyncEvent, SyncRequest } from "../../src/app/event";
import { Engine } from "../../src/net/sync";
import { RefineHandle, RefineService } from "../../src/runtime/refineWorker";
import type { RefineEvent, RefineRequest } from "../../src/app/refine/state";
import { apiBase } from "../../src/net/openai";
import { start as startRefineFlow } from "../../src/app/refine/flow";
import { handle as syncHandle } from "../../src/runtime/syncWorker";
import type { RemoteRequest } from "../../src/app/remote/types";
import type { ExportEvent, ExportRequest } from "../../src/app/export";
import { exportNote } from "../../src/runtime/exportWorker";
import { ApiClient } from "../../src/net/api";
import { HttpClient } from "../../src/net/guard";
import { Secret } from "../../src/store/settings";
import { handle as remoteHandle } from "../../src/runtime/remoteWorker";
import { IndexWorker, type IndexRequest } from "../../src/app/indexWorker";
import { start as startRefine } from "../../src/app/refine/flow";
import { defaultConfig } from "../../src/app/refine/state";
import { modesFromSetting } from "../../src/app/screens/open";
import { restore } from "../../src/app/shell/pages";
import { BlobDir, Store } from "../../src/store/repo";
import type { FilesRequest } from "../../src/app/attach/files";
import { GraphWorker, type GraphRequest } from "../../src/app/graph/model";
import { FilesService } from "../../src/runtime/files/service";
import type { ClipboardPictures } from "../../src/runtime/files/clipboardImage";
import type { Raster } from "../../src/core/image/raster";
import { defaultDir, type Printer } from "../../src/runtime/printer";
import { existsSync } from "node:fs";
import { defaultSettings, SettingsFile } from "../../src/store/settings";
import { configure as configureGraph } from "../../src/app/graph/flow";
import { defaultEnv, effective, reload, type SettingsEnv } from "../../src/app/settings";
import { start as startAttach } from "../../src/app/attach/flow";
import { AUTO, MODE_KEY, modeNamed } from "../../src/app/attach/probe";
import { State, STATE_KEYS } from "../../src/store/state";
import { handle as storeHandle } from "../../src/runtime/storeWorker";
import { Frame } from "../../src/view/frame";
import { Theme } from "../../src/view/theme";

export const WALL_BASE = 1_763_000_000_000;

function must<T>(r: { ok: true; data: T } | { ok: false; error: unknown }): T {
  if (!r.ok) {
    throw new Error(`expected ok: ${JSON.stringify(r.error)}`);
  }
  return r.data;
}

export class Harness {
  app: App;
  store: Store;
  dir: string;
  now = 0;
  storeNow = WALL_BASE;
  sent: StoreRequest[] = [];
  index = new IndexWorker();
  indexHeld: IndexRequest[] | null = null;
  savesHeld: StoreRequest[] | null = null;
  settings: [string, unknown][] = [];
  opened: string[] = [];
  copied: string[] = [];
  clipboard: string | null = null;
  quit = false;
  frames = 0;
  suspended = 0;
  edits = 0;
  editor: ((path: string) => void) | null = null;
  other: Command[] = [];
  frame: Frame;
  blobs: BlobDir;
  printer: Printer;
  pictureClipboard: { image: Raster | null; set: Raster[] } = { image: null, set: [] };
  files: FilesService;
  filesSent: FilesRequest[] = [];
  filesPending: FilesRequest[] = [];
  syncSent: SyncRequest[] = [];
  refiner: RefineHandle | null = null;
  refineSent: RefineRequest[] = [];
  refineEvents: RefineEvent[] = [];
  syncPending: SyncRequest[] = [];
  engine: Engine | null = null;
  settingsEnv: SettingsEnv = defaultEnv();
  envOpenaiKey: Secret | null = null;
  exportsPending: ExportRequest[] = [];
  exports: ExportEvent[] = [];
  remoteApi: ApiClient | null = null;
  remoteSent: RemoteRequest[] = [];
  remotePending: RemoteRequest[] = [];
  settingsFile: SettingsFile | null = null;
  graph = new GraphWorker();
  graphSent: GraphRequest[] = [];

  static withNotes(width: number, height: number, notes: [string, string][] = []): Harness {
    const dir = mkdtempSync(join(tmpdir(), "raven-tui-"));
    const h = new Harness(dir, width, height);
    for (const [title, content] of notes) {
      must(h.store.createNote({ title, content }));
    }
    h.launch();
    return h;
  }

  private constructor(dir: string, width: number, height: number) {
    this.dir = dir;
    this.store = must(Store.open(join(dir, "raven.db")));
    this.store.setClock(() => {
      const at = this.storeNow;
      this.storeNow += 1000;
      return at;
    });
    this.app = new App(Theme.truecolor(), [width, height]);
    this.frame = new Frame({ x: 0, y: 0, width, height });
    this.blobs = new BlobDir(join(dir, "blobs"));
    this.printer = { desktopBin: "none", opener: { t: "none" }, home: dir, pathVar: null, cwd: dir };
    const clip = this.pictureClipboard;
    const pictures: ClipboardPictures = {
      get: () => clip.image,
      set: (image) => {
        clip.set.push(image);
        return { ok: true, data: null };
      },
    };
    this.files = new FilesService(this.store, this.blobs, this.printer, pictures, null);
  }

  private launch(): void {
    const saved = State.load(join(this.dir, "state.json"));
    if (saved.ok) {
      restore(this.app, saved.data.get(STATE_KEYS.NOTES_POSITIONS));
      this.app.modes = modesFromSetting(saved.data.get(STATE_KEYS.NOTES_MODES));
      this.app.list.sort = SORTS.find((s) => s === saved.data.get(STATE_KEYS.NOTES_SORT)) ?? "updated";
      this.app.list.hnoteSort = SORTS.find((s) => s === saved.data.get(STATE_KEYS.HNOTES_SORT)) ?? "updated";
    }
    this.app.shell.clock.wallBase = WALL_BASE;
    const toml = join(this.dir, "settings.toml");
    if (existsSync(toml)) {
      const file = SettingsFile.open(toml);
      if (file.ok) {
        configureGraph(this.app, file.data[0].current.graph);
      }
    }
    const savedMode = saved.ok ? saved.data.get(MODE_KEY) : null;
    const mode = typeof savedMode === "string" ? (modeNamed(savedMode) ?? AUTO) : AUTO;
    this.app.export.dir = defaultDir(this.printer);
    startAttach(this.app, { mode, probe: null, terminal: "test", cache: null, saveDir: defaultDir(this.printer), textSizing: null });
    startRefine(this.app, { config: defaultConfig(), fromEnv: false });
    this.carryOut(this.app.init());
  }

  relaunch(): Harness {
    this.store.close();
    const h = new Harness(this.dir, this.app.size[0], this.app.size[1]);
    h.storeNow = this.storeNow;
    h.launch();
    return h;
  }

  savedSettings(): State {
    const r = State.load(join(this.dir, "state.json"));
    return r.ok ? r.data : new State(join(this.dir, "state.json"), {});
  }

  carryOut(commands: Command[]): void {
    const queue = [...commands];
    for (let command = queue.shift(); command !== undefined; command = queue.shift()) {
      queue.push(...this.carryOne(command));
    }
  }

  private carryOne(command: Command): Command[] {
    const out: Command[] = [];
    switch (command.t) {
      case "store":
        this.sent.push(command.request);
        if (command.request.t === "save" && this.savesHeld !== null) {
          this.savesHeld.push(command.request);
          return [];
        }
        for (const event of storeHandle(this.store, command.request)) {
          out.push(...this.app.update({ t: "store", event }, this.now));
        }
        return out;
      case "index":
        if (this.indexHeld !== null) {
          this.indexHeld.push(command.request);
          return [];
        }
        return this.app.update({ t: "index", event: this.index.handle(command.request) }, this.now);
      case "openUrl":
        this.opened.push(command.url);
        return [];
      case "copy":
        this.copied.push(command.text);
        return [];
      case "readClipboard":
        return this.app.update({ t: "clipboard", text: this.clipboard }, this.now);
      case "refreshClipboard":
        return this.clipboard === null ? [] : this.app.update({ t: "clipboard", text: this.clipboard }, this.now);
      case "saveSetting": {
        const s = this.savedSettings();
        s.set(command.key, command.value);
        must(s.save());
        this.settings.push([command.key, command.value]);
        return [];
      }
      case "removeSetting": {
        const s = this.savedSettings();
        s.remove(command.key);
        must(s.save());
        return [];
      }
      case "editSettings": {
        this.edits += 1;
        if (this.editor !== null) {
          this.editor(join(this.dir, "settings.toml"));
        }
        if (this.settingsFile === null) {
          const file = SettingsFile.open(join(this.dir, "settings.toml"));
          this.settingsFile = file.ok ? file.data[0] : null;
        }
        return this.settingsFile === null ? [] : reload(this.app, this.settingsFile, this.settingsEnv);
      }
      case "files": {
        this.filesSent.push(command.request);
        const now = this.filesPending.length === 0 ? this.files.answerNow(command.request) : null;
        if (now === null) {
          this.filesPending.push(command.request);
          return [];
        }
        for (const event of now) {
          out.push(...this.app.update({ t: "files", event }, this.now));
        }
        return out;
      }
      case "graph": {
        this.graphSent.push(command.request);
        for (const event of this.graph.handle(command.request)) {
          out.push(...this.app.update({ t: "graph", event }, this.now));
        }
        const frame = this.graph.settle();
        if (frame !== null) {
          out.push(...this.app.update({ t: "graph", event: frame }, this.now));
        }
        return out;
      }
      case "export":
        this.exportsPending.push(command.request);
        return [];
      case "refine":
        this.refineSent.push(command.request);
        if (this.refiner !== null) {
          this.refiner.handle(command.request);
        }
        return [];
      case "remote":
        this.remoteSent.push(command.request);
        this.remotePending.push(command.request);
        return [];
      case "sync":
        this.syncSent.push(command.request);
        this.syncPending.push(command.request);
        this.other.push(command);
        return [];
      case "quit":
        this.quit = true;
        return [];
      case "suspend":
        this.suspended += 1;
        return [];
      default:
        this.other.push(command);
        return [];
    }
  }
}

export type Env = { testApiUrl?: string; apiUrl?: string; apiToken?: string; isDev?: boolean };

export function connect(h: Harness, env: Env): void {
  const file = SettingsFile.open(join(h.dir, "settings.toml"));
  const settingsEnv: SettingsEnv = {
    testApiUrl: env.testApiUrl ?? null,
    envApiUrl: env.apiUrl ?? null,
    envToken: env.apiToken === undefined || env.apiToken === "" ? null : new Secret(env.apiToken),
    dev: env.isDev ?? false,
    envOpenaiKey: h.envOpenaiKey,
  };
  const eff = effective(settingsEnv, file.ok ? file.data[0].current : defaultSettings());
  h.settingsFile = file.ok ? file.data[0] : null;
  h.settingsEnv = settingsEnv;
  h.remoteApi = new ApiClient(new HttpClient("loopbackOnly"), eff.server, eff.token);
  h.engine = new Engine(new ApiClient(new HttpClient("loopbackOnly"), eff.server, eff.token), h.blobs);
  h.carryOut(h.app.startSync({ server: eff.server, defaultServer: eff.defaultServer, pinned: env.testApiUrl !== undefined, dev: env.isDev ?? false, token: eff.token, tokenFromEnv: eff.tokenFromEnv, wallBase: WALL_BASE }));
}

export function connectRefine(h: Harness, url: string | null, envKey: string | null = null): void {
  const key = envKey === null || envKey === "" ? null : new Secret(envKey);
  const file = SettingsFile.open(join(h.dir, "settings.toml"));
  const settings = file.ok ? file.data[0].current : defaultSettings();
  const eff = effective({ ...defaultEnv(), envOpenaiKey: key }, settings);
  h.envOpenaiKey = key;
  h.settingsEnv = { ...h.settingsEnv, envOpenaiKey: key };
  if (h.settingsFile === null && file.ok) {
    h.settingsFile = file.data[0];
  }
  h.refiner = new RefineHandle(new RefineService(new HttpClient("loopbackOnly"), apiBase(url), eff.refine), (e) => h.refineEvents.push(e));
  startRefineFlow(h.app, { config: eff.refine, fromEnv: eff.refineKeyFromEnv });
}

export function takeRefineEvents(h: Harness): void {
  for (let e = h.refineEvents.shift(); e !== undefined; e = h.refineEvents.shift()) {
    h.carryOut(h.app.update({ t: "refine", event: e }, h.now));
  }
}

export async function refineUntil(h: Harness, what: string, done: (h: Harness) => boolean): Promise<void> {
  const deadline = performance.now() + 20_000;
  for (;;) {
    takeRefineEvents(h);
    if (done(h)) {
      return;
    }
    if (performance.now() > deadline) {
      throw new Error(`timed out waiting for ${what}`);
    }
    await Bun.sleep(20);
  }
}

export function blocked(h: Harness): string[] {
  return h.engine === null ? [] : [...h.engine.api.http.blocked(), ...(h.remoteApi === null ? [] : h.remoteApi.http.blocked())];
}

export async function net(h: Harness): Promise<void> {
  for (let request = h.syncPending.shift(); request !== undefined; request = h.syncPending.shift()) {
    if (h.engine === null) {
      continue;
    }
    const events: SyncEvent[] = [];
    await syncHandle(h.engine, h.store, request, (e) => events.push(e));
    for (const event of events) {
      h.carryOut(h.app.update({ t: "sync", event }, h.now));
    }
  }
  for (let request = h.exportsPending.shift(); request !== undefined; request = h.exportsPending.shift()) {
    const event = await exportNote(h.printer, request);
    h.exports.push(event);
    h.carryOut(h.app.update({ t: "export", event }, h.now));
  }
  for (let round = 0; round < 64; round++) {
    const request = h.remotePending.shift();
    if (request === undefined) {
      await answerFiles(h);
      if (h.remotePending.length === 0) {
        return;
      }
      continue;
    }
    if (h.remoteApi === null) {
      continue;
    }
    const event = await remoteHandle(h.remoteApi, h.blobs, request);
    if (event !== null) {
      h.carryOut(h.app.update({ t: "remote", event }, h.now));
    }
  }
}

export async function runFiles(h: Harness): Promise<void> {
  for (let request = h.filesPending.shift(); request !== undefined; request = h.filesPending.shift()) {
    for (const event of await h.files.answer(request)) {
      h.carryOut(h.app.update({ t: "files", event }, h.now));
    }
  }
}

export async function answerFiles(h: Harness): Promise<void> {
  for (let round = 0; round < 64; round++) {
    const [width, height] = h.app.size;
    h.frame = new Frame({ x: 0, y: 0, width, height });
    h.app.view(h.frame);
    for (const request of h.app.attach.takeWanted()) {
      h.filesSent.push(request);
      h.filesPending.push(request);
    }
    const request = h.filesPending.shift();
    if (request === undefined) {
      return;
    }
    for (const event of await h.files.answer(request)) {
      h.carryOut(h.app.update({ t: "files", event }, h.now));
    }
  }
}

export { must };
