import { readFileSync } from "node:fs";
import { z } from "zod";
import { err, errorText, ok, type Result } from "../result";
import { ioError, type StoreError } from "./errors";
import { writeOwnerOnly } from "./fsx";

export const STATE_KEYS = {
  NOTES_SORT: "twozero.notes.sort",
  HNOTES_SORT: "twozero.hnotes.sort",
  NOTES_MODES: "twozero.notes.modes",
  SERVER: "twozero.server",
  NOTES_WORKSPACE: "twozero.notes.workspace",
  NOTES_FILES_WIDTH: "twozero.notes.filesWidth",
  NOTES_POSITIONS: "twozero.notes.positions",
  GRAPH_SETTINGS: "twozero.graph.settings",
  SAVED_GRAPHS: "twozero.saved-graphs",
  LIST_FOLDS: "twozero.tui.listFolds",
};

const Json: z.ZodType<unknown> = z.unknown();
const JsonMap = z.record(z.string(), Json);

export type JsonMapType = Record<string, unknown>;

function same(a: unknown, b: unknown): boolean {
  return JSON.stringify(a) === JSON.stringify(b);
}

export class State {
  path: string;
  values: JsonMapType;

  constructor(path: string, values: JsonMapType) {
    this.path = path;
    this.values = values;
  }

  static load(path: string): Result<State, StoreError> {
    let text: string;
    try {
      text = readFileSync(path, "utf8");
    } catch (e) {
      if (e instanceof Error && "code" in e && e.code === "ENOENT") {
        return ok(new State(path, {}));
      }
      return err(ioError(path, e));
    }
    if (text.trim() === "") {
      return ok(new State(path, {}));
    }
    let raw: unknown;
    try {
      raw = JSON.parse(text);
    } catch (e) {
      return err({ t: "json", path, message: errorText(e) });
    }
    const parsed = JsonMap.safeParse(raw);
    if (!parsed.success) {
      return err({ t: "json", path, message: "invalid type: expected a map" });
    }
    return ok(new State(path, parsed.data));
  }

  static inMemory(): State {
    return new State("", {});
  }

  get(key: string): unknown {
    return this.values[key];
  }

  getStr(key: string): string | null {
    const v = this.values[key];
    return typeof v === "string" ? v : null;
  }

  refresh(): void {
    if (this.path === "") {
      return;
    }
    const fresh = State.load(this.path);
    if (fresh.ok) {
      this.values = fresh.data.values;
    }
  }

  set(key: string, value: unknown): boolean {
    if (key in this.values && same(this.values[key], value)) {
      return false;
    }
    this.values[key] = value;
    return true;
  }

  remove(key: string): boolean {
    if (!(key in this.values)) {
      return false;
    }
    const next: JsonMapType = {};
    for (const [k, v] of Object.entries(this.values)) {
      if (k !== key) {
        next[k] = v;
      }
    }
    this.values = next;
    return true;
  }

  movedTo(path: string): State {
    this.path = path;
    return this;
  }

  save(): Result<null, StoreError> {
    if (this.path === "") {
      return ok(null);
    }
    return writeOwnerOnly(this.path, `${JSON.stringify(this.values, null, 2)}\n`);
  }
}
