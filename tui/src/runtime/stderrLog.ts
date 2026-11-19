import { dlopen, FFIType } from "bun:ffi";
import { closeSync, mkdirSync, openSync } from "node:fs";
import { dirname } from "node:path";

type Libc = { dup: (fd: number) => number; dup2: (from: number, to: number) => number };

function libc(): Libc | null {
  const name = process.platform === "darwin" ? "libSystem.B.dylib" : "libc.so.6";
  try {
    const lib = dlopen(name, { dup: { args: [FFIType.i32], returns: FFIType.i32 }, dup2: { args: [FFIType.i32, FFIType.i32], returns: FFIType.i32 } });
    return { dup: (fd) => lib.symbols.dup(fd), dup2: (from, to) => lib.symbols.dup2(from, to) };
  } catch {
    return null;
  }
}

let saved: { c: Libc; fd: number } | null = null;

export function redirectStderr(path: string): void {
  if (saved !== null) {
    return;
  }
  const c = libc();
  if (c === null) {
    return;
  }
  let file: number;
  try {
    mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
    file = openSync(path, "a", 0o600);
  } catch {
    return;
  }
  const original = c.dup(2);
  if (original >= 0 && c.dup2(file, 2) >= 0) {
    saved = { c, fd: original };
  }
  closeSync(file);
}

export function restoreStderr(): void {
  if (saved === null) {
    return;
  }
  saved.c.dup2(saved.fd, 2);
  closeSync(saved.fd);
  saved = null;
}
