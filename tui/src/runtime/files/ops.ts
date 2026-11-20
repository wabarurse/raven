import { spawn, type ChildProcess } from "node:child_process";
import { existsSync, readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { basename, dirname, join } from "node:path";
import { attachmentKind, attachmentMarkdown, inferredMime, MAX_VIDEO_BYTES, stableFileUrl, VIDEO_TOO_LARGE } from "../../core/attachments";
import { PREVIEW_SOURCE } from "../../app/hnotes/state";
import { cleanPath, commonPrefix, dirOf } from "../../app/attach/paths";
import type { SaveError } from "../../app/attach/files";
import { errorText, err, ok, type Result } from "../../result";
import { storeErrorText } from "../../store/errors";
import type { BlobDir, Store } from "../../store/repo";
import { resolvePath, type Printer } from "../printer";
import { load, tempCopy } from "./load";

function isDir(path: string): boolean {
  try {
    return statSync(path).isDirectory();
  } catch {
    return false;
  }
}

export function complete(printer: Printer, typed: string): [string, string[]] {
  const [dirTyped, prefix] = dirOf(typed);
  const dir = dirTyped === "" ? printer.cwd : resolvePath(printer, dirTyped);
  let entries: string[];
  try {
    entries = readdirSync(dir);
  } catch {
    return [typed, []];
  }
  const names = entries
    .filter((name) => name.startsWith(prefix) && !(name.startsWith(".") && !prefix.startsWith(".")))
    .map((name) => (isDir(join(dir, name)) ? `${name}/` : name))
    .sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
  if (names.length === 0) {
    return [typed, names];
  }
  return [`${dirTyped}${commonPrefix(names)}`, names];
}

export function attachOne(store: Store, blobs: BlobDir, printer: Printer, typed: string, base: string): Result<string, string | null> {
  const path = resolvePath(printer, cleanPath(typed));
  const name = basename(path);
  let size: number;
  try {
    const meta = statSync(path);
    if (!meta.isFile()) {
      return err(null);
    }
    size = meta.size;
  } catch {
    return err(null);
  }
  const mime = inferredMime(name, "");
  const because = (why: string): string => `${name} (${why})`;
  const kind = attachmentKind(mime, name);
  if (kind === null) {
    return err(because("not an image, a video or a pdf"));
  }
  if (kind === "video" && size > MAX_VIDEO_BYTES) {
    return err(because(VIDEO_TOO_LARGE));
  }
  let bytes: Uint8Array;
  try {
    bytes = new Uint8Array(readFileSync(path));
  } catch (e) {
    return err(because(errorText(e)));
  }
  const id = store.createFileFromBytes(blobs, name, mime, bytes);
  if (!id.ok) {
    return err(because(storeErrorText(id.error)));
  }
  return ok(attachmentMarkdown(name, stableFileUrl(base, id.data), mime));
}

export function save(store: Store, blobs: BlobDir, printer: Printer, src: string, name: string, typed: string, replace: boolean): { ok: true; data: string } | { ok: false; error: SaveError } {
  const loaded = load(store, blobs, src);
  if (!loaded.ok) {
    return { ok: false, error: { t: "failed", why: loaded.error } };
  }
  let path = resolvePath(printer, cleanPath(typed));
  if (isDir(path) || typed.trimEnd().endsWith("/")) {
    path = join(path, name === "" ? loaded.data.name : name);
  }
  if (existsSync(path) && !replace) {
    return { ok: false, error: { t: "exists", typed } };
  }
  try {
    writeFileSync(path, loaded.data.bytes);
    return { ok: true, data: path };
  } catch (e) {
    return { ok: false, error: { t: "failed", why: errorText(e) } };
  }
}

export function shownPath(store: Store, blobs: BlobDir, src: string): Result<[string, string], string> {
  const loaded = load(store, blobs, src);
  if (!loaded.ok) {
    return loaded;
  }
  let path = loaded.data.path;
  if (path === null) {
    return err("save it first: this picture is not a file");
  }
  if (src.startsWith(PREVIEW_SOURCE)) {
    const copy = tempCopy(loaded.data.name, loaded.data.bytes);
    if (!copy.ok) {
      return copy;
    }
    path = copy.data;
  }
  return ok([loaded.data.name, path]);
}

export function run(program: string, args: string[]): Result<ChildProcess, string> {
  try {
    const child = spawn(program, args, { stdio: "ignore" });
    child.on("error", () => undefined);
    return ok(child);
  } catch (e) {
    return err(errorText(e));
  }
}

export function openCommand(printer: Printer, path: string): [string, string[]] | null {
  const o = printer.opener;
  if (o.t === "none") {
    return null;
  }
  if (o.t === "program") {
    return [o.program, [path]];
  }
  return [process.platform === "darwin" ? "open" : "xdg-open", [path]];
}

export function revealCommand(printer: Printer, path: string): [string, string[]] | null {
  const o = printer.opener;
  if (o.t === "none") {
    return null;
  }
  if (o.t === "program") {
    return [o.program, ["-R", path]];
  }
  return process.platform === "darwin" ? ["open", ["-R", path]] : ["xdg-open", [dirname(path)]];
}
