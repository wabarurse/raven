import { readFileSync, rmSync } from "node:fs";
import { join } from "node:path";
import { ok, type Result } from "../result";
import type { StoreError } from "./errors";
import { createDirOwnerOnly, writeOwnerOnly } from "./fsx";

export function undoFile(dir: string, id: string): string | null {
  const name = Array.from(id)
    .filter((c) => /^[A-Za-z0-9_-]$/.test(c))
    .join("");
  return name === "" ? null : join(dir, name);
}

export function saveUndo(dir: string, id: string, bytes: Uint8Array): Result<null, StoreError> {
  const path = undoFile(dir, id);
  if (path === null) {
    return ok(null);
  }
  if (bytes.length === 0) {
    removeUndo(dir, id);
    return ok(null);
  }
  const c = createDirOwnerOnly(dir);
  if (!c.ok) {
    return c;
  }
  return writeOwnerOnly(path, bytes);
}

export function loadUndo(dir: string, id: string): Uint8Array | null {
  const path = undoFile(dir, id);
  if (path === null) {
    return null;
  }
  try {
    return new Uint8Array(readFileSync(path));
  } catch {
    return null;
  }
}

export function removeUndo(dir: string, id: string): void {
  const path = undoFile(dir, id);
  if (path !== null) {
    rmSync(path, { force: true });
  }
}
