import { expect, test } from "bun:test";
import { cpSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { z } from "zod";
import { Editor } from "../../src/core/editor/editor";
import { UndoHistory } from "../../src/core/editor/history";
import { heldElsewhere, noteLockPath, tryLock } from "../../src/store/locks";
import { DataDir } from "../../src/store/paths";
import { BlobDir, fileOriginalRel, REVISION_CURSOR, SCHEMA_VERSION, Store, SYNC_SERVER } from "../../src/store/repo";
import { parseSettings, setInText, TEMPLATE } from "../../src/store/settings";
import { State } from "../../src/store/state";
import { loadUndo, saveUndo } from "../../src/store/undo";
import { must } from "../net/device";

const fixtures = join(import.meta.dir, "../fixtures");
const Ids = z.object({ groceries: z.string(), trip: z.string(), untitled: z.string(), trashed: z.string(), image: z.string(), pdf: z.string(), tripBeforeEdit: z.string() });
const ids = Ids.parse(JSON.parse(readFileSync(join(fixtures, "rust-data-dir.ids.json"), "utf8")));

function copy(): { base: string; data: DataDir; done: () => void } {
  const root = mkdtempSync(join(tmpdir(), "raven-rust-fixture-"));
  const base = join(root, ".raven");
  cpSync(join(fixtures, "rust-data-dir"), base, { recursive: true });
  return { base, data: new DataDir(base, false), done: () => rmSync(root, { recursive: true, force: true }) };
}

test("a data dir the Rust app wrote opens with every note, file, setting, state value, undo file and lock", () => {
  const c = copy();
  const store = must(Store.open(c.data.dbPath()));
  expect(z.object({ user_version: z.number() }).parse(store.db.query("PRAGMA user_version").get()).user_version).toBe(SCHEMA_VERSION);
  const notes = store.listNotes();
  expect(notes.map((n) => n.id)).toContain(ids.trip);
  expect(notes[0]?.title).toBe("Groceries");
  expect(notes[0]?.isBookmarked).toBe(true);
  expect(store.getNote(ids.groceries)?.content).toContain("中文 and 𝄞 and café");
  expect(store.getNote(ids.trip)?.isPublic).toBe(true);
  expect(store.getNote(ids.trip)?.content.startsWith("xTuesday: # Plan")).toBe(true);
  expect(store.getNote(ids.untitled)?.title).toBe("new note (1)");
  expect(store.getNote(ids.trashed)).toBeNull();
  expect(store.listTrashedNotes().map((n) => n.title)).toEqual(["old draft"]);
  expect(store.syncState(REVISION_CURSOR)).toBe("17");
  expect(store.syncState(SYNC_SERVER)).toBe("http://127.0.0.1:47011");
  const blobs = new BlobDir(c.data.blobsDir());
  const files = store.listFiles();
  expect(files.map((f) => f.name).sort()).toEqual(["dot.png", "scanned receipt"]);
  for (const f of files) {
    expect(blobs.has(fileOriginalRel(f))).toBe(true);
    expect(f.cached).toBe(true);
  }
  expect(store.getFile(ids.pdf)?.ext).toBe("pdf");
  const parsed = must(parseSettings(readFileSync(c.data.settingsPath(), "utf8"))).settings;
  expect(parsed.serverUrl).toBe("http://127.0.0.1:47011");
  expect(parsed.apiToken.expose()).toBe("tok-rust-fixture-0123");
  expect(parsed.openaiApiKey.expose()).toBe("sk-rust-fixture-0123");
  expect(parsed.display.icons).toBe("ascii");
  expect(parsed.display.images).toBe("blocks");
  expect(parsed.graph.orphans).toBe(false);
  const state = must(State.load(c.data.statePath()));
  expect(state.getStr("twozero.notes.sort")).toBe("title");
  expect(state.get("twozero.tui.listFolds")).toEqual(["yesterday", "month:2025-11"]);
  expect(state.get("twozero.notes.positions")).toEqual({ [ids.trip]: { anchor: 12, head: 12, scrollTop: 0 } });
  const bytes = loadUndo(c.data.undoDir(), ids.trip);
  expect(bytes).not.toBeNull();
  const text = store.getNote(ids.trip)?.content ?? "";
  const history = UndoHistory.fromFile(bytes ?? new Uint8Array(), text);
  expect(history).not.toBeNull();
  const editor = new Editor(text);
  if (history !== null) {
    expect(editor.adoptHistory(history)).toBe(true);
  }
  editor.undo();
  expect(editor.text()).toBe(`Tuesday: ${ids.tripBeforeEdit}`);
  editor.undo();
  expect(editor.text()).toBe(ids.tripBeforeEdit);
  const lockPath = noteLockPath(c.data.locksDir(), ids.groceries);
  expect(heldElsewhere(lockPath)).toBe(false);
  const lock = must(tryLock(lockPath));
  expect(lock).not.toBeNull();
  lock?.release();
  store.close();
  c.done();
});

test("the files the TypeScript app writes are byte for byte the Rust app's", () => {
  const c = copy();
  let text = TEMPLATE;
  for (const [k, v] of [
    ["server_url", "http://127.0.0.1:47011"],
    ["api_token", "tok-rust-fixture-0123"],
    ["openai_api_key", "sk-rust-fixture-0123"],
    ["icons", "ascii"],
    ["display.images", "blocks"],
    ["graph.orphans", "false"],
  ]) {
    text = must(setInText(text, k ?? "", v ?? ""));
  }
  const rust = readFileSync(c.data.settingsPath(), "utf8");
  const graphTail = TEMPLATE.slice(TEMPLATE.indexOf("\nscope = ") + 1);
  const legacyToken = 'api_token = "tok-rust-fixture-0123"             # the server\'s RAVEN_API_TOKEN, sent as Authorization: Bearer\n';
  const current = rust
    .replace(legacyToken, "")
    .replace("# empty = the production server", "# empty = your server on the tailnet")
    .replace('openai_api_key = "sk-rust-fixture-0123"        # refine (Shift+R)\n', 'openai_api_key = "sk-rust-fixture-0123"        # refine (Shift+R)\napi_token = "tok-rust-fixture-0123"\n');
  expect(text).toBe(`${current.replace("(v1 G10–G13 defaults)", "(desktop's defaults)").replace("\ntags = true\n", "\ntags = false\n")}${graphTail}`);
  const state = State.inMemory().movedTo(join(c.base, "state-ts.json"));
  state.set("twozero.notes.sort", "title");
  state.set("twozero.notes.modes", { [ids.trip]: "source" });
  state.set("twozero.notes.positions", { [ids.trip]: { anchor: 12, head: 12, scrollTop: 0 } });
  state.set("twozero.tui.listFolds", ["yesterday", "month:2025-11"]);
  state.set("twozero.tui.graphics", { ghostty: { graphics: "kitty" } });
  state.set("twozero.saved-graphs", [{ id: "g1", name: "lisbon", settings: { tags: true, attachments: false, orphans: false } }]);
  must(state.save());
  expect(readFileSync(join(c.base, "state-ts.json"), "utf8")).toBe(readFileSync(c.data.statePath(), "utf8"));
  const editor = new Editor(ids.tripBeforeEdit);
  editor.replaceRange(0, 0, "Tuesday: ", 1_763_400_001_000);
  editor.replaceRange(0, 0, "x", 1_763_400_009_000);
  const ours = editor.historyFile();
  const theirs = loadUndo(c.data.undoDir(), ids.trip);
  expect(ours === null ? null : new TextDecoder().decode(ours)).toBe(theirs === null ? null : new TextDecoder().decode(theirs));
  c.done();
});

test("the TypeScript app writes into the Rust data dir and reads its own writes back", () => {
  const c = copy();
  const store = must(Store.open(c.data.dbPath()));
  must(store.updateNote(ids.groceries, { content: "- [x] oat milk\n" }));
  const made = must(store.createNote({ title: "from bun" }));
  must(saveUndo(c.data.undoDir(), made.id, new TextEncoder().encode("{}")));
  store.close();
  const again = must(Store.open(c.data.dbPath()));
  expect(again.getNote(ids.groceries)?.content).toBe("- [x] oat milk\n");
  expect(again.getNote(made.id)?.title).toBe("from bun");
  expect(z.object({ integrity_check: z.string() }).parse(again.db.query("PRAGMA integrity_check").get()).integrity_check).toBe("ok");
  expect(again.syncState(REVISION_CURSOR)).toBe("17");
  again.close();
  c.done();
});
