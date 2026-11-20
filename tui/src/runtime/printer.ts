import { statSync } from "node:fs";
import { delimiter, isAbsolute, join } from "node:path";
import { fileOpenerFromEnv, OPENER_ENV, type FileOpener } from "./browser";

export const DESKTOP_BIN_ENV = "RAVEN_DESKTOP_BIN";
export const DESKTOP_BIN_NAME = "raven-desktop";

export type Printer = { desktopBin: string | null; opener: FileOpener; home: string | null; pathVar: string | null; cwd: string };

function isFile(path: string): boolean {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

function isDir(path: string): boolean {
  try {
    return statSync(path).isDirectory();
  } catch {
    return false;
  }
}

export function printerFromEnv(v: (name: string) => string | null): Printer {
  let cwd = ".";
  try {
    cwd = process.cwd();
  } catch {
    cwd = ".";
  }
  return { desktopBin: v(DESKTOP_BIN_ENV), opener: fileOpenerFromEnv(v(OPENER_ENV)), home: v("HOME"), pathVar: v("PATH"), cwd };
}

export function desktopBinary(p: Printer): string | null {
  if (p.desktopBin !== null) {
    return p.desktopBin !== "none" && isFile(p.desktopBin) ? p.desktopBin : null;
  }
  const candidates: string[] = [];
  if (process.platform === "darwin") {
    const inside = join("raven.app/Contents/MacOS", DESKTOP_BIN_NAME);
    candidates.push(join("/Applications", inside));
    if (p.home !== null) {
      candidates.push(join(p.home, "Applications", inside));
    }
  }
  if (p.pathVar !== null) {
    for (const dir of p.pathVar.split(delimiter)) {
      candidates.push(join(dir, DESKTOP_BIN_NAME));
    }
  }
  return candidates.find(isFile) ?? null;
}

export function resolvePath(p: Printer, typedIn: string): string {
  const typed = typedIn.trim();
  if (typed.startsWith("~/") && p.home !== null) {
    return join(p.home, typed.slice(2));
  }
  return isAbsolute(typed) ? typed : join(p.cwd, typed);
}

export function defaultDir(p: Printer): string {
  if (p.home !== null && isDir(join(p.home, "Downloads"))) {
    return "~/Downloads";
  }
  if (p.home !== null && isDir(p.home)) {
    return "~";
  }
  return p.cwd;
}
