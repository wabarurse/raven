import { mkdirSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { z } from "zod";
import { ApiClient } from "../../src/net/api";
import { HttpClient } from "../../src/net/guard";
import { StatusStore } from "../../src/net/status";
import { countPending, Engine } from "../../src/net/sync";
import { Secret } from "../../src/store/settings";
import { BlobDir, Store } from "../../src/store/repo";

const Step = z.discriminatedUnion("op", [
  z.object({ op: z.literal("sync") }),
  z.object({ op: z.literal("create"), title: z.string(), content: z.string() }),
  z.object({ op: z.literal("update"), id: z.string(), title: z.string().optional(), content: z.string().optional() }),
  z.object({ op: z.literal("delete"), id: z.string() }),
  z.object({ op: z.literal("restore"), id: z.string() }),
  z.object({ op: z.literal("attach"), name: z.string(), mime: z.string(), base64: z.string() }),
]);

function fail(message: string): never {
  process.stderr.write(`${message}\n`);
  process.exit(1);
}

const url = (process.env.SYNC_TEST_API_URL ?? "").replace(/\/+$/u, "");
if (url === "" || !["127.0.0.1", "localhost", "[::1]"].includes(new URL(url).hostname)) {
  fail(`not a local API: ${url}`);
}
const [dir, stepsJson] = process.argv.slice(2);
if (dir === undefined || stepsJson === undefined) {
  fail("usage: secondClient <state-dir> <steps json>");
}
const steps = z.array(Step).safeParse(JSON.parse(stepsJson));
if (!steps.success) {
  fail(`bad steps: ${stepsJson}`);
}
mkdirSync(join(dir, "blobs"), { recursive: true });
const opened = Store.open(join(dir, "second-client.db"));
if (!opened.ok) {
  fail("the database does not open");
}
const store = opened.data;
const blobs = new BlobDir(join(dir, "blobs"));
const engine = new Engine(new ApiClient(new HttpClient("loopbackOnly"), url, new Secret(process.env.SYNC_TEST_API_TOKEN ?? "")), blobs);

function cached(id: string): string | null {
  const files = join(dir ?? "", "blobs", "files", id);
  try {
    const name = readdirSync(files).find((n) => n.startsWith("original."));
    return name === undefined ? null : readFileSync(join(files, name)).toString("base64");
  } catch {
    return null;
  }
}

const created: string[] = [];
for (const step of steps.data) {
  if (step.op === "sync") {
    const r = await engine.syncNow(store, new StatusStore());
    if (!r.ok) {
      fail(`sync failed: ${JSON.stringify(r.error)}`);
    }
  } else if (step.op === "create") {
    const r = store.createNote({ title: step.title, content: step.content });
    if (!r.ok) {
      fail("create failed");
    }
    created.push(r.data.id);
  } else if (step.op === "update") {
    const r = store.updateNote(step.id, { title: step.title, content: step.content });
    if (!r.ok || r.data === null) {
      fail(`no note ${step.id}`);
    }
  } else if (step.op === "delete") {
    store.deleteNote(step.id);
  } else if (step.op === "restore") {
    store.restoreNote(step.id);
  } else {
    const r = store.createFileFromBytes(blobs, step.name, step.mime, new Uint8Array(Buffer.from(step.base64, "base64")));
    if (!r.ok) {
      fail("attach failed");
    }
    created.push(r.data);
  }
}
const brief = (n: { id: string; title: string; content: string }): { id: string; title: string; content: string } => ({ id: n.id, title: n.title, content: n.content });
const pending = countPending(store);
process.stdout.write(
  `${JSON.stringify({
    created,
    notes: store.listNotes().map(brief),
    trash: store.listTrashedNotes().map(brief),
    files: store.listFiles().map((f) => ({ id: f.id, name: f.name, base64: cached(f.id) })),
    pending: pending.ok ? pending.data : -1,
  })}\n`,
);
store.close();
