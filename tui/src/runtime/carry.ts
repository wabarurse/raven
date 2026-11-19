import type { CliRenderer } from "@opentui/core";
import { spawnSync } from "node:child_process";
import type { App } from "../app/app";
import type { Command, Event } from "../app/event";
import { IndexWorker, INDEX_FAILED } from "../app/indexWorker";
import { editorCommand, reload, type SettingsEnv } from "../app/settings";
import { LINK_OPEN_FAILED } from "../core/shareLinks";
import { storeErrorText } from "../store/errors";
import type { Store } from "../store/repo";
import type { SettingsFile } from "../store/settings";
import type { State } from "../store/state";
import { chooseOpener, fileOpenerFromEnv, LOG_ENV, OPENER_ENV, openUrl } from "./browser";
import { copyText, detectBackend, detectMode, Osc52, osc52, readText, terminalTakesOsc52 } from "./clipboard";
import type { Loop } from "./loop";
import type { FilesRunner } from "./files/runner";
import type { GraphRunner } from "./graphRunner";
import { exportNote } from "./exportWorker";
import type { Printer } from "./printer";
import type { RefineHandle } from "./refineWorker";
import type { RemoteService, SyncService } from "./services";
import { handle as storeHandle } from "./storeWorker";

export type CarryContext = {
  app: App;
  store: Store;
  state: State;
  settingsFile: SettingsFile;
  env: SettingsEnv;
  sync: SyncService;
  remote: RemoteService;
  refine: RefineHandle;
  renderer: CliRenderer;
  send: (e: Event) => void;
  loopBox: { loop: Loop | null };
  files: FilesRunner;
  graph: GraphRunner;
  printer: Printer;
};

function variable(name: string): string | null {
  const v = process.env[name];
  return v === undefined || v === "" ? null : v;
}

export function makeCarry(ctx: CarryContext): { carry: (c: Command) => boolean; ctx: CarryContext; onQuit: () => void } {
  const index = new IndexWorker();
  const mode = detectMode(variable);
  const backend = detectBackend();
  const osc = new Osc52();
  const osc52Backup = terminalTakesOsc52(variable);
  const confined = ctx.env.testApiUrl !== null;
  const opener = chooseOpener(variable(LOG_ENV), confined, fileOpenerFromEnv(variable(OPENER_ENV)));
  const out = { onQuit: (): void => undefined };
  let clipboardQueue: Promise<unknown> = Promise.resolve();
  const inTurn = (job: () => Promise<Event | null>): Promise<Event | null> => {
    const next = clipboardQueue.then(job, job);
    clipboardQueue = next;
    return next;
  };
  const later = (p: Promise<Event | null>): void => {
    p.then(
      (e) => {
        if (e !== null) {
          ctx.send(e);
        }
      },
      () => undefined,
    );
  };
  const carry = (command: Command): boolean => {
    switch (command.t) {
      case "store":
        for (const event of storeHandle(ctx.store, command.request)) {
          ctx.send({ t: "store", event });
        }
        return true;
      case "index":
        try {
          ctx.send({ t: "index", event: index.handle(command.request) });
        } catch {
          ctx.send({ t: "notice", text: INDEX_FAILED });
        }
        return true;
      case "openUrl":
        if (!openUrl(opener, command.url).ok) {
          ctx.send({ t: "notice", text: LINK_OPEN_FAILED });
        }
        return true;
      case "copy":
        if (mode === "system") {
          process.stdout.write(osc52(command.text));
          later(inTurn(() => copyText(backend, command.text, osc52Backup)));
        } else {
          process.stdout.write(osc.copy(command.text));
        }
        return true;
      case "readClipboard":
        if (mode === "system") {
          later(inTurn(() => readText(backend, false)));
        } else {
          ctx.send(osc.read());
        }
        return true;
      case "refreshClipboard":
        if (mode === "system") {
          later(inTurn(() => readText(backend, true)));
        }
        return true;
      case "saveSetting":
      case "removeSetting": {
        ctx.state.refresh();
        const changed = command.t === "saveSetting" ? ctx.state.set(command.key, command.value) : ctx.state.remove(command.key);
        if (changed) {
          const saved = ctx.state.save();
          if (!saved.ok) {
            ctx.app.notice = `state.json was not saved: ${storeErrorText(saved.error)}`;
          }
        }
        return true;
      }
      case "editSettings":
        editSettings(ctx);
        return true;
      case "suspend":
        ctx.renderer.suspend().then(
          () => {
            process.kill(process.pid, "SIGTSTP");
            ctx.renderer.resume().then(
              () => ctx.app.requestDraw(),
              () => undefined,
            );
          },
          () => undefined,
        );
        return true;
      case "sync":
        if (command.request.t === "setServer") {
          ctx.remote.request({ t: "setServer", server: command.request.server });
        }
        ctx.sync.request(command.request);
        return true;
      case "remote":
        ctx.remote.request(command.request);
        return true;
      case "refine":
        ctx.refine.handle(command.request);
        return true;
      case "files":
        ctx.files.request(command.request);
        return true;
      case "graph":
        ctx.graph.request(command.request);
        return true;
      case "export":
        later(exportNote(ctx.printer, command.request).then((event): Event => ({ t: "export", event })));
        return true;
      case "quit":
        out.onQuit();
        return false;
    }
  };
  return {
    carry,
    ctx,
    get onQuit() {
      return out.onQuit;
    },
    set onQuit(f: () => void) {
      out.onQuit = f;
    },
  };
}

function editSettings(ctx: CarryContext): void {
  const [program, ...args] = editorCommand(variable);
  const path = ctx.settingsFile.path;
  ctx.renderer.suspend().then(
    () => {
      const ran = spawnSync(program ?? "vi", [...args, path], { stdio: "inherit" });
      ctx.renderer.resume().then(
        () => {
          if (ran.error !== undefined) {
            ctx.app.notice = `${[program, ...args].join(" ")} did not start: ${ran.error.message}`;
          } else {
            const loop = ctx.loopBox.loop;
            if (loop !== null) {
              const began = performance.now();
              loop.pendingAfter.push(...reload(ctx.app, ctx.settingsFile, ctx.env));
              loop.reloadMs = performance.now() - began;
            }
          }
          ctx.app.requestDraw();
          ctx.send({ t: "tick" });
        },
        () => undefined,
      );
    },
    () => undefined,
  );
}
