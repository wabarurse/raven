import { test } from "bun:test";
import { advance, newNote, typeText } from "../kit/drive";
import { FakeApi } from "../kit/fakeApi";
import { connect, net, type Env, type Harness } from "../kit/harness";
import { NOTES } from "./notes";
import { snapshotAtBothSizesAsync } from "./snap";

async function pill(name: string, env: () => Env, arrange: (h: Harness) => Promise<void> = async () => undefined, token: string | null = null): Promise<void> {
  const api = FakeApi.start();
  if (token !== null) {
    api.requireToken(token);
  }
  try {
    await snapshotAtBothSizesAsync(name, NOTES, async (h) => {
      const e = env();
      connect(h, e.apiUrl === undefined ? { testApiUrl: api.url() } : e);
      await net(h);
      await arrange(h);
    });
  } finally {
    api.stop();
  }
}

test("the pill after a sync", () => pill("sync_pill__pill_synced", () => ({})));

test("the pill with changes waiting", () =>
  pill("sync_pill__pill_waiting", () => ({}), async (h) => {
    newNote(h);
    typeText(h, "x");
    advance(h, 800 + 600);
    await Promise.resolve();
  }));

test("the pill when the server cannot be reached", () => pill("sync_pill__pill_offline", () => ({ apiUrl: "http://127.0.0.1:9" })));

test("the pill when the token is rejected", () => pill("sync_pill__pill_token_rejected", () => ({}), async () => undefined, "the-right-one"));
