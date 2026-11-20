import { dlopen, FFIType } from "bun:ffi";
import { closeSync, ftruncateSync, mkdirSync, openSync, writeSync } from "node:fs";
import { dirname, join } from "node:path";
import { err, ok, type Result } from "../result";
import { ioError, type StoreError } from "./errors";

const LOCK_EX = 2;
const LOCK_NB = 4;

type Libc = { flock: (fd: number, op: number) => number };

let libc: Libc | null = null;

function load(): Libc {
  if (libc !== null) {
    return libc;
  }
  const path = process.platform === "darwin" ? "/usr/lib/libSystem.B.dylib" : "libc.so.6";
  const lib = dlopen(path, { flock: { args: [FFIType.i32, FFIType.i32], returns: FFIType.i32 } });
  const flock = lib.symbols.flock;
  libc = { flock: (fd, op) => flock(fd, op) };
  return libc;
}

function writePid(fd: number): void {
  try {
    ftruncateSync(fd, 0);
    writeSync(fd, `${String(process.pid)}\n`, 0);
  } catch {
    return;
  }
}

export class FileLock {
  readonly path: string;
  private fd: number | null;

  constructor(path: string, fd: number) {
    this.path = path;
    this.fd = fd;
  }

  release(): void {
    if (this.fd !== null) {
      closeSync(this.fd);
      this.fd = null;
    }
  }
}

export function tryLock(path: string): Result<FileLock | null, StoreError> {
  try {
    mkdirSync(dirname(path), { recursive: true });
  } catch (e) {
    return err(ioError(dirname(path), e));
  }
  let fd: number;
  try {
    fd = openSync(path, "a+", 0o600);
  } catch (e) {
    return err(ioError(path, e));
  }
  const rc = load().flock(fd, LOCK_EX | LOCK_NB);
  if (rc !== 0) {
    closeSync(fd);
    return ok(null);
  }
  writePid(fd);
  return ok(new FileLock(path, fd));
}

export function heldElsewhere(path: string): boolean {
  const r = tryLock(path);
  if (r.ok && r.data !== null) {
    r.data.release();
    return false;
  }
  return r.ok;
}

export function noteLockPath(locksDir: string, id: string): string {
  const safe = Array.from(id)
    .map((c) => (/^[A-Za-z0-9-]$/.test(c) ? c : "_"))
    .join("");
  return join(locksDir, `note-${safe}`);
}

export function lockExisting(path: string): Result<FileLock | null | "missing", StoreError> {
  let fd: number;
  try {
    fd = openSync(path, "r+");
  } catch (e) {
    if (e instanceof Error && "code" in e && e.code === "ENOENT") {
      return ok("missing");
    }
    return err(ioError(path, e));
  }
  const rc = load().flock(fd, LOCK_EX | LOCK_NB);
  if (rc !== 0) {
    closeSync(fd);
    return ok(null);
  }
  return ok(new FileLock(path, fd));
}
