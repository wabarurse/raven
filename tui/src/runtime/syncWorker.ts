import { readFileSync } from "node:fs";
import { z } from "zod";
import type { SyncEvent, SyncRequest, SyncShared } from "../app/event";
import { isoFromMillis } from "../core/time";
import { encodeUriComponent, REQUEST_TIMEOUT_MS } from "../net/api";
import type { HttpClient } from "../net/guard";
import type { ErrorKind, Observer, Progress, Status } from "../net/status";
import type { Engine } from "../net/sync";
import { writeOwnerOnly } from "../store/fsx";
import type { Store } from "../store/repo";

class Forward implements Observer {
  constructor(private emit: (e: SyncEvent) => void) {}

  setStatus(status: Status, kind: ErrorKind | null): void {
    this.emit({ t: "status", status, kind });
  }

  setProgress(progress: Progress | null): void {
    this.emit({ t: "progress", progress });
  }

  markSynced(): void {
    this.emit({ t: "synced" });
  }

  remoteChanged(): void {
    this.emit({ t: "remoteChanged" });
  }
}

const UNREACHABLE = "could not reach that server.";

export async function testConnection(http: HttpClient, server: string, token: string): Promise<[string, boolean]> {
  const health = await http.request(`${server}/health`, { method: "GET", headers: {}, timeoutMs: REQUEST_TIMEOUT_MS });
  if (!health.ok) {
    return [UNREACHABLE, true];
  }
  if (health.data.status < 200 || health.data.status >= 300) {
    return [`the server answered ${health.data.status}.`, true];
  }
  const since = encodeUriComponent(isoFromMillis(Date.now()));
  const typed = token !== "";
  const headers: Record<string, string> = typed ? { Authorization: `Bearer ${token}` } : {};
  const probe = await http.request(`${server}/api/sync/pull?since=${since}`, { method: "GET", headers, timeoutMs: REQUEST_TIMEOUT_MS });
  if (!probe.ok) {
    return [UNREACHABLE, true];
  }
  const status = probe.data.status;
  if (status >= 200 && status < 300) {
    return [typed ? "connected — the server accepted the api token." : "connected — the server answered without an api token.", false];
  }
  if (status === 401) {
    return [typed ? "the server rejected this api token." : "this server requires an api token.", true];
  }
  return [`the sync api answered ${status}.`, true];
}

export async function handle(engine: Engine, store: Store, request: SyncRequest, emit: (e: SyncEvent) => void): Promise<void> {
  if (request.t === "run") {
    await engine.syncNow(store, new Forward(emit));
    emit({ t: "finished" });
  } else if (request.t === "setServer") {
    engine.api.setBase(request.server);
  } else {
    engine.api.setToken(request.token);
  }
}

export function sharedToJson(s: SyncShared, pid: number): string {
  const status = s.status === "pending" ? "pending" : s.status === "error" ? "error" : "idle";
  const kind = s.kind === null ? "null" : `"${s.kind}"`;
  const synced = s.syncedAt === null ? "null" : String(s.syncedAt);
  return `{"status":"${status}","error":${kind},"syncedAt":${synced},"pid":${pid}}\n`;
}

const SharedWire = z.object({ status: z.string(), error: z.unknown().optional(), syncedAt: z.unknown().optional() });

export function sharedFromJson(text: string): SyncShared | null {
  let raw: unknown;
  try {
    raw = JSON.parse(text);
  } catch {
    return null;
  }
  const parsed = SharedWire.safeParse(raw);
  if (!parsed.success) {
    return null;
  }
  const v = parsed.data;
  const status: Status = v.status === "idle" ? "idle" : v.status === "error" ? "error" : "pending";
  const kind: ErrorKind | null = typeof v.error === "string" ? (v.error === "token" ? "token" : "other") : null;
  const synced = typeof v.syncedAt === "number" && Number.isInteger(v.syncedAt) && v.syncedAt >= 0 ? v.syncedAt : null;
  return { status, kind, syncedAt: synced };
}

export function readShared(path: string): SyncShared {
  try {
    return sharedFromJson(readFileSync(path, "utf8")) ?? { status: "pending", kind: null, syncedAt: null };
  } catch {
    return { status: "pending", kind: null, syncedAt: null };
  }
}

export function writeShared(path: string, s: SyncShared): void {
  writeOwnerOnly(path, sharedToJson(s, process.pid));
}
