import { chmodSync, closeSync, existsSync, fsyncSync, mkdirSync, openSync, renameSync, statSync, unlinkSync, writeSync } from "node:fs";
import { basename, dirname, join } from "node:path";
import { err, ok, type Result } from "../result";
import { ioError, type StoreError } from "./errors";

export function createDirOwnerOnly(dir: string): Result<null, StoreError> {
  try {
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    return ok(null);
  } catch (e) {
    return err(ioError(dir, e));
  }
}

export function writeOwnerOnly(path: string, bytes: Uint8Array | string): Result<null, StoreError> {
  const temp = join(dirname(path), `.${basename(path)}.tmp-${String(process.pid)}`);
  try {
    unlinkSync(temp);
  } catch {
    void 0;
  }
  let fd: number;
  try {
    fd = openSync(temp, "wx", 0o600);
  } catch (e) {
    return err(ioError(temp, e));
  }
  try {
    writeSync(fd, typeof bytes === "string" ? new TextEncoder().encode(bytes) : bytes);
    fsyncSync(fd);
  } catch (e) {
    closeSync(fd);
    return err(ioError(temp, e));
  }
  closeSync(fd);
  try {
    renameSync(temp, path);
  } catch (e) {
    return err(ioError(path, e));
  }
  return ok(null);
}

export function createOwnerOnly(path: string, bytes: Uint8Array | string): Result<boolean, StoreError> {
  if (existsSync(path)) {
    return ok(false);
  }
  const w = writeOwnerOnly(path, bytes);
  return w.ok ? ok(true) : w;
}

export function tighten(path: string, dir: boolean): Result<boolean, StoreError> {
  try {
    const mode = statSync(path).mode;
    if ((mode & 0o077) === 0) {
      return ok(false);
    }
    chmodSync(path, dir ? 0o700 : 0o600);
    return ok(true);
  } catch (e) {
    return err(ioError(path, e));
  }
}

export function mode(path: string): number | null {
  try {
    return statSync(path).mode & 0o777;
  } catch {
    return null;
  }
}
