import { mkdtempSync, readdirSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { z } from "zod";
import { ApiClient } from "../../src/net/api";
import { HttpClient } from "../../src/net/guard";
import { StatusStore } from "../../src/net/status";
import { countPending, Engine } from "../../src/net/sync";
import { Secret } from "../../src/store/settings";
import { BlobDir, Store } from "../../src/store/repo";
import { TempData } from "./tempData";

const HOW = "this test needs the dev stack: run `npm run test:tui:sync`";

export function isOnThisMachine(url: string): boolean {
  return ["http://127.0.0.1:", "http://localhost:", "http://[::1]:"].some((p) => url.startsWith(p) && /^\d+$/u.test(url.slice(p.length)));
}

export const DEV_STACK_SET = (process.env.SYNC_TEST_API_TOKEN ?? "") !== "" && (process.env.RAVEN_TUI_SECOND_CLIENT ?? "") !== "";

const Brief = z.object({ id: z.string(), title: z.string(), content: z.string() });
const State = z.object({
  created: z.array(z.string()),
  notes: z.array(Brief),
  trash: z.array(Brief),
  files: z.array(z.object({ id: z.string(), name: z.string(), base64: z.string().nullable() })),
  pending: z.number(),
});
export type SecondState = z.infer<typeof State>;

export class DevStack {
  readonly url: string;
  readonly token: string;
  readonly client: string;

  constructor() {
    const need = (name: string): string => {
      const v = process.env[name];
      if (v === undefined || v === "") {
        throw new Error(`${name} is not set — ${HOW}`);
      }
      return v;
    };
    this.url = need("RAVEN_TEST_API_URL").replace(/\/+$/u, "");
    if (!isOnThisMachine(this.url)) {
      throw new Error(`${this.url} is not on this machine — ${HOW}`);
    }
    this.token = need("SYNC_TEST_API_TOKEN");
    this.client = need("RAVEN_TUI_SECOND_CLIENT");
  }

  secondDevice(): SecondDevice {
    return new SecondDevice(this, mkdtempSync(join(tmpdir(), "raven-tui-second-client-")));
  }
}

export class SecondDevice {
  constructor(
    private readonly stack: DevStack,
    private readonly dir: string,
  ) {}

  run(steps: unknown[]): SecondState {
    const out = Bun.spawnSync([process.execPath, this.stack.client, this.dir, JSON.stringify(steps)], {
      env: { PATH: process.env.PATH ?? "", SYNC_TEST_API_URL: this.stack.url, SYNC_TEST_API_TOKEN: this.stack.token, BUN_RUNTIME_TRANSPILER_CACHE_PATH: "0" },
    });
    const stdout = new TextDecoder().decode(out.stdout);
    if (out.exitCode !== 0) {
      throw new Error(`the second device failed on ${JSON.stringify(steps)}:\n${new TextDecoder().decode(out.stderr)}`);
    }
    const parsed = State.safeParse(JSON.parse(stdout.trim().split("\n").at(-1) ?? "null"));
    if (!parsed.success) {
      throw new Error(`the second device printed ${stdout}`);
    }
    return parsed.data;
  }

  sync(): SecondState {
    return this.run([{ op: "sync" }]);
  }
}

export class Device {
  readonly data = new TempData();
  readonly store: Store;
  readonly engine: Engine;
  readonly status = new StatusStore();

  constructor(stack: DevStack, token: string = stack.token) {
    const opened = Store.open(this.data.dbPath());
    if (!opened.ok) {
      throw new Error("the database opens");
    }
    this.store = opened.data;
    this.engine = new Engine(new ApiClient(new HttpClient("loopbackOnly"), stack.url, new Secret(token)), new BlobDir(join(this.data.path, "blobs")));
  }

  async sync(): Promise<void> {
    const r = await this.engine.syncNow(this.store, this.status);
    if (!r.ok) {
      throw new Error(`the terminal app's engine did not sync: ${JSON.stringify(r.error)}`);
    }
    if (this.engine.api.http.blocked().length > 0) {
      throw new Error(`blocked: ${this.engine.api.http.blocked().join(", ")}`);
    }
  }

  pending(): number {
    const r = countPending(this.store);
    return r.ok ? r.data : -1;
  }

  create(title: string, content: string): string {
    const r = this.store.createNote({ title, content });
    if (!r.ok) {
      throw new Error("creates");
    }
    return r.data.id;
  }

  edit(id: string, content: string): void {
    this.store.updateNote(id, { content });
  }

  content(id: string): string | null {
    return this.store.getNote(id)?.content ?? null;
  }

  notesTitled(prefix: string): [string, string][] {
    return this.store
      .listNotes()
      .filter((n) => n.title.startsWith(prefix))
      .map((n): [string, string] => [n.title, n.content])
      .sort(byTitle);
  }

  cached(id: string): Uint8Array | null {
    const dir = join(this.data.path, "blobs", "files", id);
    try {
      const name = readdirSync(dir).find((n) => n.startsWith("original."));
      return name === undefined ? null : new Uint8Array(readFileSync(join(dir, name)));
    } catch {
      return null;
    }
  }

  close(): void {
    this.store.close();
    this.data.remove();
  }
}

function byTitle(a: [string, string], b: [string, string]): number {
  return a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : a[1] < b[1] ? -1 : a[1] > b[1] ? 1 : 0;
}

export function titled(state: SecondState, prefix: string): [string, string][] {
  return state.notes.filter((n) => n.title.startsWith(prefix)).map((n): [string, string] => [n.title, n.content]).sort(byTitle);
}

export function unique(word: string): string {
  return `${word} ${crypto.randomUUID().slice(0, 8)}`;
}
