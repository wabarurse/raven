import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import type { Command } from "../../src/app/event";
import { ago, defaultSetup, FOLLOW_MS, SyncState, TRANSIENT_MS } from "../../src/app/syncState";

const MINUTE = 60_000;
const RUN: Command = { t: "sync", request: { t: "run" } };

test("ago rounds as the desktop pill does", () => {
  const rows: [number, string][] = [
    [0, "just now"], [59_499, "just now"], [59_500, "1m ago"], [89_000, "1m ago"], [90_000, "2m ago"],
    [59 * MINUTE, "59m ago"], [60 * MINUTE, "1h ago"], [23 * 60 * MINUTE, "23h ago"], [24 * 60 * MINUTE, "1d ago"], [72 * 60 * MINUTE, "3d ago"],
  ];
  for (const [elapsed, text] of rows) {
    expect(ago(1_000_000, 1_000_000 + elapsed)).toBe(text);
  }
  expect(ago(2_000, 1_000)).toBe("just now");
});

test("the labels are the desktop pills", () => {
  const source = readFileSync(join(import.meta.dir, "..", "..", "..", "shared", "ui", "src", "components", "SyncStatus.svelte"), "utf8");
  const sync = new SyncState();
  expect(sync.label(0)).toBe("waiting to sync");
  sync.setStatus("error", "token", 0);
  expect(sync.label(0)).toBe("api token rejected · check settings");
  sync.setStatus("error", "other", 0);
  expect(sync.label(0)).toBe("saved locally · retry sync");
  sync.setStatus("idle", null, 0);
  expect(sync.label(0)).toBe("synced");
  sync.status.markSynced(sync.wall(0));
  expect(sync.label(0)).toBe("synced · just now");
  expect(sync.label(5 * MINUTE)).toBe("synced · 5m ago");
  for (const label of ["waiting to sync", "api token rejected · check settings", "saved locally · retry sync", "syncing…", "'synced'"]) {
    expect(source.includes(label)).toBe(true);
  }
  expect(source.includes(`const TRANSIENT_MS = ${TRANSIENT_MS}`)).toBe(true);
});

test("a transient state shows only after it has lasted and a settled one at once", () => {
  const sync = new SyncState();
  sync.setStatus("idle", null, 0);
  sync.setStatus("pending", null, 1000);
  sync.setStatus("pushing", null, 1200);
  expect(sync.label(1200)).toBe("synced");
  expect(sync.nextDeadline()).toBe(1700);
  sync.setStatus("idle", null, 1400);
  expect(sync.nextDeadline()).toBeNull();
  sync.setStatus("pulling", null, 2000);
  expect(sync.tick(2499)).toEqual([false, []]);
  expect(sync.tick(2500)).toEqual([true, []]);
  expect(sync.busy()).toBe(true);
  expect(sync.label(2500)).toBe("syncing…");
  sync.status.setProgress({ done: 24, total: 126 });
  expect(sync.label(2500)).toBe("syncing… 24/126");
  sync.setStatus("error", null, 2600);
  expect(sync.busy()).toBe(false);
});

test("a follower reads the leaders status again soon", () => {
  const sync = new SyncState();
  expect(sync.start(defaultSetup(), 100)).toEqual([RUN]);
  sync.scheduler.finished();
  sync.follower = true;
  sync.followAt = 100 + FOLLOW_MS;
  expect(sync.nextDeadline()).toBe(100 + FOLLOW_MS);
  expect(sync.tick(100 + FOLLOW_MS)).toEqual([true, [RUN]]);
  expect(sync.followAt).toBeNull();
});

test("nothing is scheduled or sent until sync is started", () => {
  const sync = new SyncState();
  expect(sync.syncNow()).toEqual([]);
  sync.localWrite(10);
  expect(sync.nextDeadline()).toBeNull();
  expect(sync.start(defaultSetup(), 100)).toEqual([RUN]);
  expect(sync.nextDeadline()).toBe(30_100);
  expect(sync.syncNow()).toEqual([]);
  sync.scheduler.finished();
  sync.localWrite(200);
  expect(sync.nextDeadline()).toBe(1700);
  expect(sync.tick(1699)).toEqual([false, []]);
  expect(sync.tick(1700)).toEqual([true, [RUN]]);
});
