import { mkdirSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { attachmentKind, FILE_GONE, UNAVAILABLE, type Kind } from "../../core/attachments";
import { dataUri } from "../../core/dataUri";
import { guessExtension } from "../../core/image/png";
import { BACKGROUND_MARK, PREVIEW_SOURCE } from "../../app/hnotes/state";
import { fileOf } from "../../app/attach/graphics";
import { err, errorText, ok, type Result } from "../../result";
import { fileOriginalRel, thumbnailRel, type BlobDir, type FileAsset, type Store } from "../../store/repo";

export const NOT_AN_ATTACHMENT = "this picture is not an attachment";

export type Loaded = { name: string; kind: Kind; bytes: Uint8Array; path: string | null; file: FileAsset | null };

export function load(store: Store, blobs: BlobDir, src: string): Result<Loaded, string> {
  const id = fileOf(src);
  if (id !== null) {
    const file = store.getFile(id);
    if (file === null) {
      return err(FILE_GONE);
    }
    const kind = attachmentKind(file.mimeType, file.name);
    if (kind === null) {
      return err(FILE_GONE);
    }
    const rel = fileOriginalRel(file);
    const bytes = blobs.read(rel);
    if (bytes === null) {
      return err(UNAVAILABLE);
    }
    return ok({ name: file.name, kind, bytes, path: blobs.path(rel), file });
  }
  if (src.startsWith(PREVIEW_SOURCE)) {
    const rest = src.slice(PREVIEW_SOURCE.length);
    const mark = rest.indexOf(BACKGROUND_MARK);
    const rel = mark < 0 ? rest : rest.slice(0, mark);
    const bytes = blobs.read(rel);
    if (bytes === null) {
      return err(UNAVAILABLE);
    }
    const name = rel.slice(rel.lastIndexOf("/") + 1);
    return ok({ name: name === "" ? "page" : name, kind: "image", bytes, path: blobs.path(rel), file: null });
  }
  const data = dataUri(src);
  if (data === null) {
    return err(NOT_AN_ATTACHMENT);
  }
  const [mime, bytes] = data;
  const kind = attachmentKind(mime, "");
  if (kind === null) {
    return err(NOT_AN_ATTACHMENT);
  }
  const ext = (mime.split("/").pop() ?? "bin").split("+")[0] ?? "bin";
  return ok({ name: `${kind}.${ext}`, kind, bytes, path: null, file: null });
}

export function pictureBytes(blobs: BlobDir, loaded: Loaded): Result<Uint8Array, string> {
  if (loaded.kind === "image") {
    return ok(loaded.bytes);
  }
  if (loaded.file !== null && loaded.file.hasThumbnail) {
    const bytes = blobs.read(thumbnailRel(loaded.file.id));
    return bytes === null ? err(UNAVAILABLE) : ok(bytes);
  }
  return err("no preview");
}

export function tempCopy(name: string, bytes: Uint8Array): Result<string, string> {
  const ext = guessExtension(bytes) ?? "png";
  const safe = [...name].map((c) => (/^[A-Za-z0-9-]$/u.test(c) ? c : "-")).join("");
  const dir = join(tmpdir(), "raven-tui");
  try {
    mkdirSync(dir, { recursive: true });
    const path = join(dir, `raven-page-${safe}.${ext}`);
    writeFileSync(path, bytes);
    return ok(path);
  } catch (e) {
    return err(`could not open it: ${errorText(e)}`);
  }
}
