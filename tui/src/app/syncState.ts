import { Scheduler } from "../net/scheduler";
import { StatusStore, UNREACHABLE_TEXT, type ErrorKind, type Status } from "../net/status";
import { writeOwnerOnly } from "../store/fsx";
import type { Command } from "./event";
import { Secret } from "../store/settings";

export const TRANSIENT_MS = 500;
export const FOLLOW_MS = 2_000;

export type Setup = {
  server: string;
  defaultServer: string;
  pinned: boolean;
  dev: boolean;
  token: Secret;
  tokenFromEnv: boolean;
  wallBase: number;
};

export function defaultSetup(): Setup {
  return { server: "", defaultServer: "", pinned: false, dev: false, token: new Secret(), tokenFromEnv: false, wallBase: 0 };
}

const RUN: Command = { t: "sync", request: { t: "run" } };

let kick: string | null = null;

export function setKickPath(path: string): void {
  if (kick === null) {
    kick = path;
  }
}

export function kickPath(): string | null {
  return kick;
}

export function ago(syncedAt: number, now: number): string {
  const seconds = Math.floor((Math.max(0, now - syncedAt) + 500) / 1000);
  if (seconds < 60) {
    return "just now";
  }
  const minutes = Math.floor((seconds + 30) / 60);
  if (minutes < 60) {
    return `${minutes}m ago`;
  }
  const hours = Math.floor((minutes + 30) / 60);
  return hours < 24 ? `${hours}h ago` : `${Math.floor((hours + 12) / 24)}d ago`;
}

export class SyncState {
  enabled = false;
  status = new StatusStore();
  scheduler = new Scheduler();
  shownStatus: Status = this.status.status;
  transientAt: number | null = null;
  server = "";
  defaultServer = "";
  pinned = false;
  dev = false;
  token = new Secret();
  tokenFromEnv = false;
  again = false;
  wallBase = 0;
  follower = false;
  followAt: number | null = null;

  start(setup: Setup, now: number): Command[] {
    this.server = setup.server;
    this.defaultServer = setup.defaultServer;
    this.pinned = setup.pinned;
    this.dev = setup.dev;
    this.token = setup.token;
    this.tokenFromEnv = setup.tokenFromEnv;
    this.wallBase = setup.wallBase;
    this.enabled = true;
    return this.scheduler.start(now) ? [RUN] : [];
  }

  wall(now: number): number {
    return this.wallBase + now;
  }

  busy(): boolean {
    return this.shownStatus === "pulling" || this.shownStatus === "pushing";
  }

  shown(): Status {
    return this.shownStatus;
  }

  label(now: number): string {
    if (this.busy()) {
      const p = this.status.progress;
      return p !== null && p.total > 0 ? `syncing… ${p.done}/${p.total}` : "syncing…";
    }
    if (this.shownStatus === "error") {
      if (this.status.errorKind === "unreachable") {
        return UNREACHABLE_TEXT;
      }
      return this.status.errorKind === "token" ? "api token rejected · check settings" : "saved locally · retry sync";
    }
    if (this.shownStatus === "pending") {
      return "waiting to sync";
    }
    const at = this.status.lastSyncedAt;
    return at === null ? "synced" : `synced · ${ago(at, this.wall(now))}`;
  }

  pill(now: number): string {
    const label = this.label(now);
    return this.follower ? `${label} (other raven-tui)` : label;
  }

  setStatus(status: Status, kind: ErrorKind | null, now: number): void {
    if (!this.status.set(status, kind)) {
      return;
    }
    if (status === "idle" || status === "error") {
      this.shownStatus = status;
      this.transientAt = null;
    } else {
      this.transientAt = now + TRANSIENT_MS;
    }
  }

  syncNow(): Command[] {
    return this.enabled && this.scheduler.syncNow() ? [RUN] : [];
  }

  syncAgain(): Command[] {
    const commands = this.syncNow();
    this.again = this.enabled && commands.length === 0;
    return commands;
  }

  finished(): Command[] {
    this.scheduler.finished();
    if (this.again) {
      this.again = false;
      return this.syncNow();
    }
    return [];
  }

  localWrite(now: number): void {
    const path = kickPath();
    if (this.follower && path !== null) {
      writeOwnerOnly(path, `${now}\n`);
    }
    if (this.enabled && this.scheduler.kickPush(now)) {
      this.setStatus("pending", null, now);
    }
  }

  nextDeadline(): number | null {
    const timers = this.enabled ? this.scheduler.nextDeadline() : null;
    const all = [timers, this.transientAt, this.followAt].filter((n): n is number => n !== null);
    return all.length > 0 ? Math.min(...all) : null;
  }

  tick(now: number): [boolean, Command[]] {
    let changed = false;
    if (this.transientAt !== null && this.transientAt <= now) {
      this.transientAt = null;
      changed = this.shownStatus !== this.status.status;
      this.shownStatus = this.status.status;
    }
    if (this.followAt !== null && this.followAt <= now) {
      this.followAt = null;
      const commands = this.syncNow();
      if (commands.length > 0) {
        return [true, commands];
      }
    }
    const next = this.scheduler.nextDeadline();
    const due = this.enabled && next !== null && next <= now;
    if (due && this.scheduler.tick(now)) {
      return [true, [RUN]];
    }
    return [changed || due, []];
  }

  setServer(server: string): Command[] {
    this.server = server;
    return [{ t: "sync", request: { t: "setServer", server } }, ...this.syncAgain()];
  }
}
