import type { Event, SyncEvent, SyncRequest, SyncShared } from "../app/event";
import type { RemoteRequest } from "../app/remote/types";
import { ApiClient } from "../net/api";
import { HttpClient, type Policy } from "../net/guard";
import { Engine } from "../net/sync";
import { tryLock, type FileLock } from "../store/locks";
import { BlobDir, Store } from "../store/repo";
import type { Secret } from "../store/settings";
import { handle as remoteHandle } from "./remoteWorker";
import { handle as syncHandle, readShared, writeShared } from "./syncWorker";

export type SyncLaunch = { dbPath: string; blobsDir: string; policy: Policy; server: string; token: Secret; leader: [string, string] | null };

export class SyncService {
  private engine: Engine;
  private store: Store | null = null;
  private leader: FileLock | null = null;
  private queue: Promise<void> = Promise.resolve();
  private reported: SyncShared = { status: "pending", kind: null, syncedAt: null };
  private stopped = false;

  constructor(
    private launch: SyncLaunch,
    private send: (e: Event) => void,
  ) {
    this.engine = new Engine(new ApiClient(new HttpClient(launch.policy), launch.server, launch.token), new BlobDir(launch.blobsDir));
  }

  request(r: SyncRequest): void {
    this.queue = this.queue.then(() => this.handle(r));
  }

  private emit(e: SyncEvent): void {
    if (e.t === "status" && (e.status === "idle" || e.status === "error" || e.status === "pending")) {
      this.reported = { ...this.reported, status: e.status, kind: e.kind };
    } else if (e.t === "synced") {
      this.reported = { ...this.reported, syncedAt: Date.now() };
    } else if (e.t === "finished" && this.launch.leader !== null) {
      writeShared(this.launch.leader[1], this.reported);
    }
    if (!this.stopped) {
      this.send({ t: "sync", event: e });
    }
  }

  private async handle(r: SyncRequest): Promise<void> {
    if (this.stopped) {
      return;
    }
    if (this.store === null) {
      const opened = Store.open(this.launch.dbPath);
      this.store = opened.ok ? opened.data : null;
    }
    const leader = this.launch.leader;
    if (r.t === "run" && leader !== null) {
      if (this.leader === null) {
        const got = tryLock(leader[0]);
        this.leader = got.ok ? got.data : null;
      }
      if (this.leader === null) {
        this.send({ t: "sync", event: { t: "shared", shared: readShared(leader[1]) } });
        this.send({ t: "sync", event: { t: "finished" } });
        return;
      }
    }
    if (this.store === null) {
      if (r.t === "run") {
        this.emit({ t: "status", status: "error", kind: "other" });
        this.emit({ t: "finished" });
      }
      return;
    }
    await syncHandle(this.engine, this.store, r, (e) => this.emit(e));
  }

  async stop(): Promise<void> {
    this.stopped = true;
    await this.queue;
    this.store?.close();
    this.leader?.release();
  }
}

export class RemoteService {
  private api: ApiClient;
  private blobs: BlobDir;

  constructor(blobsDir: string, policy: Policy, server: string, token: Secret, private send: (e: Event) => void) {
    this.api = new ApiClient(new HttpClient(policy), server, token);
    this.blobs = new BlobDir(blobsDir);
  }

  request(r: RemoteRequest): void {
    remoteHandle(this.api, this.blobs, r).then(
      (event) => {
        if (event !== null) {
          this.send({ t: "remote", event });
        }
      },
      () => undefined,
    );
  }
}
