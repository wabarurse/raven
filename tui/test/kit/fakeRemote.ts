import { bool, field, isObject, num, parseJson, str, type Json, type JsonObject } from "./json";
import type { Call, Reply } from "./fakeApi";
import { nowIso, queryValue, replyData, replyError, replyJson } from "./reply";

function withOrigin(value: Json, origin: string): Json {
  if (typeof value === "string") {
    return value.split("{origin}").join(origin);
  }
  if (Array.isArray(value)) {
    return value.map((v) => withOrigin(v, origin));
  }
  if (isObject(value)) {
    const out: JsonObject = {};
    for (const [k, v] of Object.entries(value)) {
      out[k] = withOrigin(v, origin);
    }
    return out;
  }
  return value;
}

function notFound(what: string): Reply {
  return replyError(404, "NOT_FOUND", `${what} not found`);
}

export class Remote {
  private hnoteRows: JsonObject[] = [];
  private pages = new Map<string, Json[]>();
  private blobs = new Map<string, { contentType: string; bytes: Uint8Array }>();
  private linkRows: Json[] = [];
  private inkRows: JsonObject[] | null = null;
  private inkFolderRows: JsonObject[] = [];
  private nextLink = 0;

  addHnote(hnote: JsonObject): void {
    const row: JsonObject = { layout: "pages", isPinned: false, previewUrl: null, ...hnote };
    this.hnoteRows = this.hnoteRows.filter((h) => str(h, "id") !== str(row, "id"));
    this.hnoteRows.push(row);
  }

  setHnotes(hnotes: JsonObject[]): void {
    this.hnoteRows = [];
    for (const h of hnotes) {
      this.addHnote(h);
    }
  }

  hnotes(): JsonObject[] {
    return [...this.hnoteRows];
  }

  setInkFolders(rows: JsonObject[]): void {
    this.inkFolderRows = rows;
  }

  setInknotes(rows: JsonObject[] | null): void {
    this.inkRows = rows;
  }

  setPages(hnote: string, pages: Json[]): void {
    this.pages.set(hnote, pages);
  }

  setBlob(path: string, contentType: string, bytes: Uint8Array): void {
    this.blobs.set(path, { contentType, bytes });
  }

  links(): Json[] {
    return [...this.linkRows];
  }

  addLink(link: Json): void {
    this.linkRows.unshift(link);
  }

  private hnoteList(): JsonObject[] {
    return [...this.hnoteRows].sort((a, b) => {
      const p = Number(bool(b, "isPinned")) - Number(bool(a, "isPinned"));
      if (p !== 0) {
        return p;
      }
      const ca = str(a, "createdAt");
      const cb = str(b, "createdAt");
      return cb < ca ? -1 : cb > ca ? 1 : 0;
    });
  }

  answer(method: string, segments: string[], call: Call, origin: string): Reply | null {
    const [a, b, c] = segments;
    const n = segments.length;
    if (a === "inknotes" && this.inkRows !== null) {
      if (method === "GET" && n === 3 && b === "sync" && c === "snapshot") {
        return replyData({ notebooks: withOrigin(this.inkRows, origin), folders: this.inkFolderRows, revision: this.inkRows.length, serverTime: nowIso() });
      }
      if (method === "GET" && n >= 3) {
        const blob = this.blobs.get(call.path());
        return blob === undefined ? notFound("blob") : { status: 200, contentType: blob.contentType, body: blob.bytes };
      }
    }
    if (method === "GET" && n === 1 && a === "hnotes") {
      return replyData(withOrigin(this.hnoteList(), origin));
    }
    if (method === "GET" && n === 2 && a === "hnotes" && b !== undefined) {
      const h = this.hnoteRows.find((x) => str(x, "id") === b);
      return h === undefined ? notFound("hnote") : replyData(withOrigin(h, origin));
    }
    if (method === "PATCH" && n === 2 && a === "hnotes" && b !== undefined) {
      const body = parseJson(new TextDecoder().decode(call.body));
      const h = this.hnoteRows.find((x) => str(x, "id") === b);
      if (h === undefined) {
        return notFound("hnote");
      }
      const pinned = field(body, "is_pinned");
      if (typeof pinned === "boolean") {
        h.isPinned = pinned;
      }
      const title = field(body, "title");
      if (title !== undefined) {
        h.title = title;
      }
      return replyData(withOrigin(h, origin));
    }
    if (method === "GET" && n === 3 && a === "hnotes" && b !== undefined && c === "pages") {
      if (!this.hnoteRows.some((x) => str(x, "id") === b)) {
        return notFound("hnote");
      }
      const pages = [...(this.pages.get(b) ?? [])].sort((x, y) => num(x, "position") - num(y, "position"));
      return replyData(withOrigin(pages, origin));
    }
    if (method === "GET" && n >= 1 && a === "hnotes") {
      const blob = this.blobs.get(call.path());
      return blob === undefined ? notFound("blob") : { status: 200, contentType: blob.contentType, body: blob.bytes };
    }
    if (method === "GET" && n === 1 && a === "links") {
      const kind = queryValue(call.url, "entity_type");
      const id = queryValue(call.url, "entity_id");
      const rows =
        kind !== null && id !== null
          ? this.linkRows.filter(
              (l) => (str(l, "entityAType") === kind && str(l, "entityAId") === id) || (str(l, "entityBType") === kind && str(l, "entityBId") === id),
            )
          : [...this.linkRows];
      return replyData(rows);
    }
    if (method === "POST" && n === 1 && a === "links") {
      const body = parseJson(new TextDecoder().decode(call.body));
      const at = str(body, "entity_a_type");
      const ai = str(body, "entity_a_id");
      const bt = str(body, "entity_b_type");
      const bi = str(body, "entity_b_id");
      if ([at, ai, bt, bi].some((v) => v.length === 0)) {
        return replyError(400, "VALIDATION", "every entity field is required");
      }
      this.nextLink += 1;
      const link: JsonObject = {
        id: `link-${String(this.nextLink)}`,
        entityAType: at,
        entityAId: ai,
        entityBType: bt,
        entityBId: bi,
        createdAt: nowIso(),
      };
      this.linkRows.unshift(link);
      return replyJson(201, { data: link });
    }
    if (method === "DELETE" && n === 2 && a === "links" && b !== undefined) {
      const before = this.linkRows.length;
      this.linkRows = this.linkRows.filter((l) => str(l, "id") !== b);
      return this.linkRows.length === before ? notFound("link") : replyData({ id: b });
    }
    return null;
  }
}
