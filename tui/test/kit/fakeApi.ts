import type { Socket, TCPSocketListener } from "bun";
import { arr, bool, field, isObject, optStr, parseJson, str, type Json, type JsonObject } from "./json";
import { Remote } from "./fakeRemote";
import { nowIso, parseIso, queryValue, replyBytes, replyData, replyError, replyNotFound } from "./reply";

export type Call = {
  method: string;
  url: string;
  authorization: string | null;
  accept: string | null;
  body: Uint8Array;
  path(): string;
  json(): Json;
};

export type Reply = { status: number; contentType: string; body: Uint8Array };

export type ServerNote = { revision: number; wire: JsonObject };

export function noteId(n: ServerNote): string {
  return str(n.wire, "id");
}
export function noteTitle(n: ServerNote): string {
  return str(n.wire, "title");
}
export function noteContent(n: ServerNote): string {
  return str(n.wire, "content");
}
export function noteUpdatedAt(n: ServerNote): string {
  return str(n.wire, "updatedAt");
}
export function noteIsDeleted(n: ServerNote): boolean {
  return bool(n.wire, "isDeleted");
}

export type Script = (call: Call) => Reply | null | Promise<Reply | null>;

class State {
  calls: Call[] = [];
  token: string | null = null;
  down = false;
  revision = 0;
  notes = new Map<string, ServerNote>();
  files = new Map<string, { revision: number; row: JsonObject }>();
  blobs = new Map<string, Uint8Array>();
  pushes: Json[][] = [];
  held = false;
  remote = new Remote();

  recordNote(wire: JsonObject): void {
    this.revision += 1;
    const row: JsonObject = { ...wire };
    delete row.baseUpdatedAt;
    for (const key of ["isPinned", "isPublic", "isDeleted"]) {
      if (!(key in row)) {
        row[key] = false;
      }
    }
    this.notes.set(str(row, "id"), { revision: this.revision, wire: row });
  }

  pull(cursor: number): JsonObject {
    const sorted = <T>(m: Map<string, T>): T[] => [...m.entries()].sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)).map(([, v]) => v);
    const notes = sorted(this.notes)
      .filter((n) => n.revision > cursor)
      .map((n) => n.wire);
    const files = sorted(this.files)
      .filter((f) => f.revision > cursor)
      .map((f) => f.row);
    return { cursor: String(this.revision), serverTime: nowIso(), notes, files };
  }

  push(body: Json, origin: string): JsonObject {
    const now = nowIso();
    let appliedNotes = 0;
    const canonical: Json[] = [];
    for (const note of arr(body, "notes")) {
      if (!isObject(note)) {
        continue;
      }
      const id = str(note, "id");
      const updated = parseIso(str(note, "updatedAt"));
      const old = this.notes.get(id);
      if (old !== undefined) {
        const base = optStr(note, "baseUpdatedAt");
        const oldUpdated = parseIso(noteUpdatedAt(old));
        const title = optStr(note, "title");
        const differs = noteContent(old) !== str(note, "content") || (title !== null && title !== noteTitle(old)) || bool(note, "isDeleted");
        if (base !== null && parseIso(base) !== oldUpdated && updated > oldUpdated && !noteIsDeleted(old) && differs) {
          const stamp = now.replace("T", " ").split(":").join("-").replace("Z", "");
          this.recordNote({
            id: `copy-${String(this.revision)}`,
            title: `${noteTitle(old)} (conflict copy ${stamp})`,
            content: noteContent(old),
            isPinned: false,
            isPublic: false,
            isDeleted: false,
            createdAt: now,
            updatedAt: now,
          });
        }
      }
      if (old === undefined || updated > parseIso(noteUpdatedAt(old))) {
        const row: JsonObject = { ...note };
        if (row.title === null || row.title === undefined) {
          row.title = old === undefined ? "" : noteTitle(old);
        }
        this.recordNote(row);
        appliedNotes += 1;
      }
      const stored = this.notes.get(id);
      if (stored !== undefined) {
        canonical.push(stored.wire);
      }
    }
    let appliedFiles = 0;
    for (const file of arr(body, "files")) {
      const id = str(file, "id");
      const updated = parseIso(str(file, "updatedAt"));
      const old = this.files.get(id);
      if (old === undefined || updated > parseIso(str(old.row, "updatedAt"))) {
        this.revision += 1;
        const thumbnail = bool(file, "hasThumbnail") ? `${origin}/api/files/${id}/thumbnail` : null;
        const g = (k: string): Json => field(file, k) ?? null;
        this.files.set(id, {
          revision: this.revision,
          row: {
            id,
            name: g("name"),
            mimeType: g("mimeType"),
            sizeBytes: g("sizeBytes"),
            url: `${origin}/api/files/${id}/content`,
            thumbnailUrl: thumbnail,
            isPinned: g("isPinned"),
            isDeleted: g("isDeleted"),
            createdAt: g("createdAt"),
            updatedAt: g("updatedAt"),
          },
        });
        appliedFiles += 1;
      }
    }
    return { serverTime: now, applied: { notes: appliedNotes, files: appliedFiles }, notes: canonical };
  }
}

function makeCall(method: string, url: string, authorization: string | null, accept: string | null, body: Uint8Array): Call {
  return {
    method,
    url,
    authorization,
    accept,
    body,
    path: () => url.split("?")[0] ?? "",
    json: () => parseJson(new TextDecoder().decode(body)),
  };
}

type Conn = { buf: Uint8Array; done: boolean; out: Uint8Array | null };

function concat(a: Uint8Array, b: Uint8Array): Uint8Array {
  const out = new Uint8Array(a.length + b.length);
  out.set(a, 0);
  out.set(b, a.length);
  return out;
}

function parseRequest(buf: Uint8Array): Call | null {
  let headerEnd = -1;
  for (let i = 0; i + 3 < buf.length; i += 1) {
    if (buf[i] === 13 && buf[i + 1] === 10 && buf[i + 2] === 13 && buf[i + 3] === 10) {
      headerEnd = i;
      break;
    }
  }
  if (headerEnd < 0) {
    return null;
  }
  const head = new TextDecoder().decode(buf.slice(0, headerEnd)).split("\r\n");
  const [method, url] = (head[0] ?? "").split(/\s+/);
  let authorization: string | null = null;
  let accept: string | null = null;
  let length = 0;
  for (const line of head.slice(1)) {
    const colon = line.indexOf(":");
    if (colon < 0) {
      continue;
    }
    const name = line.slice(0, colon).trim().toLowerCase();
    const value = line.slice(colon + 1).trim();
    if (name === "authorization") {
      authorization = value;
    } else if (name === "accept") {
      accept = value;
    } else if (name === "content-length") {
      length = parseInt(value, 10);
    }
  }
  const start = headerEnd + 4;
  if (buf.length < start + length) {
    return null;
  }
  return makeCall(method ?? "", url ?? "", authorization, accept, buf.slice(start, start + length));
}

function encodeReply(reply: Reply): Uint8Array {
  const reasons: Record<number, string> = { 200: "OK", 201: "Created", 302: "Found", 401: "Unauthorized", 404: "Not Found" };
  const reason = reasons[reply.status] ?? "Status";
  const head = `HTTP/1.1 ${String(reply.status)} ${reason}\r\nContent-Type: ${reply.contentType}\r\nContent-Length: ${String(reply.body.length)}\r\nConnection: close\r\n\r\n`;
  return concat(new TextEncoder().encode(head), reply.body);
}

function flush(socket: Socket<Conn>): void {
  const out = socket.data.out;
  if (out === null) {
    return;
  }
  const n = socket.write(out);
  if (n >= out.length) {
    socket.data.out = null;
    socket.end();
  } else {
    socket.data.out = out.slice(Math.max(0, n));
  }
}

export class FakeApi {
  private state = new State();
  private scriptFn: Script | null = null;
  private waiters: Array<() => void> = [];
  private stopping = false;
  readonly port: number;
  private server: TCPSocketListener<Conn>;

  private constructor() {
    this.server = Bun.listen<Conn>({
      hostname: "127.0.0.1",
      port: 0,
      socket: {
        open: (socket) => {
          socket.data = { buf: new Uint8Array(0), done: false, out: null };
        },
        data: (socket, chunk) => {
          if (socket.data.done) {
            return;
          }
          socket.data.buf = concat(socket.data.buf, chunk);
          const call = parseRequest(socket.data.buf);
          if (call === null) {
            return;
          }
          socket.data.done = true;
          this.serve(socket, call).catch(() => socket.end());
        },
        drain: (socket) => {
          flush(socket);
        },
      },
    });
    this.port = this.server.port;
  }

  static start(): FakeApi {
    return new FakeApi();
  }

  stop(): void {
    this.stopping = true;
    this.release();
    this.server.stop(true);
  }

  private async serve(socket: Socket<Conn>, call: Call): Promise<void> {
    if (this.stopping) {
      socket.end();
      return;
    }
    this.state.calls.push(call);
    if (this.state.down) {
      socket.terminate();
      return;
    }
    const script = this.scriptFn;
    const scripted = script === null ? null : await script(call);
    const reply = scripted ?? (await this.answer(call));
    socket.data.out = encodeReply(reply);
    flush(socket);
  }

  private async answer(call: Call): Promise<Reply> {
    const origin = this.url();
    const path = call.path();
    const state = this.state;
    if (path === "/health") {
      return replyData({ status: "ok" });
    }
    const isPublic = path.startsWith("/api/files/") && (path.endsWith("/content") || path.endsWith("/thumbnail"));
    if (path.startsWith("/api/") && !isPublic && state.token !== null && call.authorization !== `Bearer ${state.token}`) {
      return replyError(401, "UNAUTHORIZED", "missing or invalid api token");
    }
    const segments = path.replace(/^\/+|\/+$/g, "").split("/");
    const m = call.method;
    const [s0, s1, s2, s3, s4] = segments;
    const n = segments.length;
    if (m === "GET" && n === 3 && s0 === "api" && s1 === "sync" && s2 === "pull") {
      const raw = queryValue(call.url, "cursor");
      const cursor = raw !== null && /^\d+$/.test(raw) ? parseInt(raw, 10) : 0;
      return replyData(state.pull(cursor));
    }
    if (m === "POST" && n === 3 && s0 === "api" && s1 === "sync" && s2 === "push") {
      const body = call.json();
      state.pushes.push(arr(body, "notes"));
      while (state.held && !this.stopping) {
        await new Promise<void>((resolve) => {
          this.waiters.push(resolve);
        });
      }
      return replyData(state.push(body, origin));
    }
    if (m === "PUT" && n === 5 && s0 === "api" && s1 === "sync" && s2 === "files" && s3 !== undefined && s4 === "blob") {
      if (call.body.length === 0) {
        return replyError(400, "VALIDATION", "blob body is empty");
      }
      const ext = queryValue(call.url, "ext") ?? "";
      state.blobs.set(s3, call.body);
      return replyData({ key: `files/${s3}/original.${ext}`, hasThumbnail: false });
    }
    if (m === "GET" && n === 4 && s0 === "api" && s1 === "files" && s2 !== undefined && s3 === "content") {
      const bytes = state.blobs.get(s2);
      return bytes === undefined ? replyError(404, "NOT_FOUND", "file not found") : replyBytes("application/octet-stream", bytes);
    }
    if (s0 === "api") {
      return state.remote.answer(m, segments.slice(1), call, origin) ?? replyNotFound();
    }
    return replyNotFound();
  }

  url(): string {
    return `http://127.0.0.1:${String(this.port)}`;
  }

  requireToken(token: string | null): void {
    this.state.token = token;
  }

  setDown(down: boolean): void {
    this.state.down = down;
  }

  script(script: Script): void {
    this.scriptFn = script;
  }

  clearScript(): void {
    this.scriptFn = null;
  }

  calls(): Call[] {
    return [...this.state.calls];
  }

  apiCalls(): Call[] {
    return this.calls().filter((c) => c.url.startsWith("/api/"));
  }

  seed(note: JsonObject): void {
    this.state.recordNote(note);
  }

  note(id: string): ServerNote | null {
    return this.state.notes.get(id) ?? null;
  }

  notes(): ServerNote[] {
    return [...this.state.notes.values()].sort((a, b) => a.revision - b.revision);
  }

  file(id: string): JsonObject | null {
    const f = this.state.files.get(id);
    return f === undefined ? null : f.row;
  }

  blob(id: string): Uint8Array | null {
    return this.state.blobs.get(id) ?? null;
  }

  seedFile(id: string, name: string, mimeType: string, bytes: Uint8Array, updatedAt: string): void {
    const origin = this.url();
    this.state.revision += 1;
    this.state.files.set(id, {
      revision: this.state.revision,
      row: {
        id,
        name,
        mimeType,
        sizeBytes: bytes.length,
        url: `${origin}/api/files/${id}/content`,
        thumbnailUrl: null,
        isPinned: false,
        isDeleted: false,
        createdAt: updatedAt,
        updatedAt,
      },
    });
    this.state.blobs.set(id, bytes);
  }

  remote(): Remote {
    return this.state.remote;
  }

  revision(): number {
    return this.state.revision;
  }

  pushes(): Json[][] {
    return [...this.state.pushes];
  }

  hold(): void {
    this.state.held = true;
  }

  release(): void {
    this.state.held = false;
    const w = this.waiters;
    this.waiters = [];
    for (const f of w) {
      f();
    }
  }

  async waitFor(what: string, ready: (api: FakeApi) => boolean): Promise<void> {
    const deadline = Date.now() + 20_000;
    while (!ready(this)) {
      if (Date.now() > deadline) {
        throw new Error(`timed out waiting for ${what}`);
      }
      await Bun.sleep(10);
    }
  }
}
