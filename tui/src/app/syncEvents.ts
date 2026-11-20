import type { App } from "./app";
import type { Command, SyncEvent } from "./event";
import { FOLLOW_MS } from "./syncState";

export function onSyncEvent(app: App, event: SyncEvent): Command[] {
  const now = app.now;
  const sync = app.sync;
  switch (event.t) {
    case "status":
      sync.follower = false;
      sync.followAt = null;
      sync.setStatus(event.status, event.kind, now);
      return [];
    case "progress":
      sync.status.setProgress(event.progress);
      return [];
    case "synced":
      sync.status.markSynced(sync.wall(now));
      return [];
    case "remoteChanged":
      return [{ t: "store", request: { t: "load" } }];
    case "finished":
      return sync.finished();
    case "shared":
      sync.follower = true;
      sync.followAt = now + FOLLOW_MS;
      sync.setStatus(event.shared.status, event.shared.kind, now);
      if (event.shared.syncedAt !== null) {
        sync.status.markSynced(event.shared.syncedAt);
      }
      return [];
  }
}
